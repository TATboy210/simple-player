/// 「错误提示 / 语言设置在关窗前被等待」接线的回归锁（SET-02）。
///
/// 组合根 `lib/main.dart` 在 `await windowService.init();` 之后把
/// `ErrorFeedbackSettings.I.flushForExit` 注册为关窗监听。`main()` 不在任何
/// 测试进程内执行——在这把锁之前，没有任何用例经过这条接线，去掉那三行
/// 没有测试会变红。
///
/// 1. 源码契约：把组合根当纯文本审读（形态同
///    `aurora_prewarm_wiring_test.dart`）——注册语句恰好一次，且位于
///    `await windowService.init();` 之后、同一 `try` 块内（其后第一个
///    `catch` / `finally` 子句之前）。匹配容忍空白、换行与尾逗号，不绑行号；
///    注释与字符串内容不参与计数。
/// 2. 行为：真实 `WindowService`（`makeTestWindowService`）+ 真实
///    [ErrorFeedbackSettings] + 真实 `CloseSequence` 串起来——语言与错误卡
///    开关的写入还在串行链上、尚未落盘时关窗，`exit(0)` 之前与关窗完成后
///    磁盘内容即末值。落盘位置注入临时目录，不触用户真实偏好。同组的反事实
///    用例走同一场景但不注册监听，钉住正例断言的必要性。
///
/// 变异验证缝：环境变量 [_mainSourceOverrideEnv] 指向一份组合根副本时，
/// 源码契约改审该副本（被审路径印在 group 名里）。把「去掉接线」的副本
/// 喂给同一把锁即可复现变红：
/// `SIMPLER_PLAYER_MAIN_SOURCE_OVERRIDE=<副本> flutter test <本文件>`。
/// 不设置（常规运行 / CI）即审仓库内的 `lib/main.dart`。
///
/// 3. 双监听：生产上关窗链挂着两个监听 —— 组合根注册的
///    [ErrorFeedbackSettings.flushForExit] 与 [PlayerServices.init] 注册的
///    设置/断点监听（`CloseSequence` 按注册序逐个 await）。用真实
///    [PlayerServices]（`makeTestWindowService` + FakeEngine）按生产顺序把两个
///    都注册上，改语言与一个设置后关窗，断言两处存储在 `exit(0)` 之前都已
///    是末值。同组反事实用例不注册组合根那一笔，钉住正例断言的必要性。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/clock.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/player_services.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/error_feedback_settings.dart';

import '../helpers/fake_engine.dart';
import '../helpers/window_service_test_kit.dart';

/// 变异验证缝的环境变量名（见库文档）：值 = 替代 `lib/main.dart` 的文件路径。
const _mainSourceOverrideEnv = 'SIMPLER_PLAYER_MAIN_SOURCE_OVERRIDE';

const _doubleQuote = 0x22;
const _singleQuote = 0x27;
const _backslash = 0x5C;

final _identifierOrDot = RegExp(r'[A-Za-z0-9_$.]');

/// 被锁的注册语句 —— 容忍空白、换行与尾逗号。
final _registration = RegExp(
  r'windowService\s*\.\s*addClosingListener\s*\(\s*'
  r'ErrorFeedbackSettings\s*\.\s*I\s*\.\s*flushForExit\s*,?\s*\)\s*;',
);

final _windowInit = RegExp(r'await\s+windowService\s*\.\s*init\s*\(\s*\)\s*;');

/// try 块子句的起点：`catch` / `finally` 关键字，或省略 catch 的 `} on <T>`。
final _tryClause = RegExp(r'\b(?:catch|finally)\b|\}\s*on\s+[A-Za-z_]');

/// 语句级命中：语句首字符之前不是标识符字符或 `.`（排除
/// `myWindowService.…` 这类后缀命中）。
///
/// 边界逐个命中核对，不并进正则的前导字符组——并进去的话相邻两条语句共用
/// 同一个分隔符，非重叠匹配会漏数第二条（重复注册被当成恰好一次）。
Iterable<Match> _statements(RegExp pattern, String code) {
  return pattern.allMatches(code).where((match) {
    return match.start == 0 ||
        !_identifierOrDot.hasMatch(code[match.start - 1]);
  });
}

/// 被审读的组合根文件 —— 缺省 `lib/main.dart`，可经环境变量整体替换。
File _auditedMainFile() {
  final override = Platform.environment[_mainSourceOverrideEnv] ?? '';
  return File(override.isEmpty ? 'lib/main.dart' : override);
}

/// 审读一份组合根文本；返回违规说明，空列表 = 接线合规。
///
/// 违规即红：注册语句不是恰好一次；或它不在最近一次 `await
/// windowService.init();` 之后；或它已越过该 try 块的 `catch` / `finally`
/// 子句（不在守护 init 的块内）。文本锁保守——等价重构（如先取出 tear-off
/// 再注册）同样会红，届时同步更新本锁。
List<String> _auditExitFlushWiring(String source) {
  const statement =
      'windowService.addClosingListener(ErrorFeedbackSettings.I.flushForExit);';
  final code = _codeSkeleton(source);
  final registrations = _statements(_registration, code).toList();
  if (registrations.length != 1) {
    return <String>[
      'expected exactly one $statement, found ${registrations.length}',
    ];
  }
  final registration = registrations.single.start;
  final precedingInits = _statements(
    _windowInit,
    code,
  ).where((match) => match.end <= registration).toList();
  if (precedingInits.isEmpty) {
    return <String>[
      'the registration does not follow await windowService.init();',
    ];
  }
  final init = precedingInits.last;
  final clause = _tryClause.firstMatch(code.substring(init.end));
  if (clause == null) {
    return <String>[
      'no catch/finally clause follows await windowService.init();',
    ];
  }
  if (registration >= init.end + clause.start) {
    return <String>[
      'the registration sits after the catch/finally clause of the try '
          'block that guards windowService.init()',
    ];
  }
  return const <String>[];
}

/// 只留代码骨架：去掉 `//` 与 `/* */` 注释（块注释可嵌套），字符串字面量
/// 整段换成等长空白。契约只数代码——注释里复述的语句、注释或字符串里的
/// `catch` / `finally` 字样都不得干扰计数与边界。
String _codeSkeleton(String source) {
  final skeleton = StringBuffer();
  var index = 0;
  while (index < source.length) {
    if (source.startsWith('//', index)) {
      final newline = source.indexOf('\n', index);
      index = newline < 0 ? source.length : newline;
    } else if (source.startsWith('/*', index)) {
      index = _blockCommentEnd(source, index);
    } else if (source.codeUnitAt(index) == _doubleQuote ||
        source.codeUnitAt(index) == _singleQuote) {
      final end = _stringLiteralEnd(source, index);
      skeleton.write(' ' * (end - index));
      index = end;
    } else {
      skeleton.writeCharCode(source.codeUnitAt(index));
      index += 1;
    }
  }
  return skeleton.toString();
}

/// 块注释的结束下标（`*/` 之后）。
int _blockCommentEnd(String source, int start) {
  var depth = 1;
  var index = start + 2;
  while (index < source.length && depth > 0) {
    if (source.startsWith('/*', index)) {
      depth += 1;
      index += 2;
    } else if (source.startsWith('*/', index)) {
      depth -= 1;
      index += 2;
    } else {
      index += 1;
    }
  }
  return index;
}

/// 字符串字面量的结束下标（闭合引号之后）。
///
/// 转义序列按非 raw 语义跳过即可：合法 Dart 的 raw 字符串同样终止于下一个
/// 同类引号，无需区分。
int _stringLiteralEnd(String source, int start) {
  final quote = source[start];
  final delimiter = source.startsWith(quote * 3, start) ? quote * 3 : quote;
  var index = start + delimiter.length;
  while (index < source.length && !source.startsWith(delimiter, index)) {
    index += source.codeUnitAt(index) == _backslash ? 2 : 1;
  }
  final end = index + delimiter.length;
  return end < source.length ? end : source.length;
}

/// 上次会话的落盘值（english / 错误卡开）。
const _previousSession = <String, Object?>{
  'version': 1,
  'errorCardEnabled': true,
  'language': 'english',
};

/// 本次会话的末值：语言 japanese → chinese，错误卡 关。
const _lastWrite = <String, Object?>{
  'version': 1,
  'errorCardEnabled': false,
  'language': 'chinese',
};

/// 一次会话的装配结果：真实窗口服务 + 观察位。
typedef _Session = ({
  WindowService windowService,
  List<int> exitCodes,
  String? Function() diskAtExit,
  Future<AppSettingsData>? Function() appSettingsAtExit,
});

/// 装配一次真实会话：磁盘预置上次会话的值，窗口服务已 init；exit 桩在
/// 退出点抓取磁盘内容（测试 kit 已把真 exit 换成 no-op，测试进程不死）。
Future<_Session> _startSession(File settingsFile) async {
  await settingsFile.writeAsString(jsonEncode(_previousSession));
  ErrorFeedbackSettings.I.resetForTesting(settingsFile: () => settingsFile);
  await ErrorFeedbackSettings.I.load();
  String? diskAtExit;
  Future<AppSettingsData>? appSettingsAtExit;
  final exitCodes = <int>[];
  final windowService = makeTestWindowService(
    exitOnClose: (code) {
      exitCodes.add(code);
      diskAtExit = settingsFile.readAsStringSync();
      // 偏好落在内存 mock 存储里：exit 点同步起读（微任务级，早于任何
      // 事件循环轮次），读到的即 exit(0) 时刻的存储内容。
      appSettingsAtExit = AppSettingsStore().load();
    },
  );
  await windowService.init();
  return (
    windowService: windowService,
    exitCodes: exitCodes,
    diskAtExit: () => diskAtExit,
    appSettingsAtExit: () => appSettingsAtExit,
  );
}

/// 生产同款注册顺序的真实会话：组合根在 init 后先注册
/// [ErrorFeedbackSettings.flushForExit]（[withExitFlush] 为 false 即「组合根
/// 丢掉那三行」的等价变异），随后 [PlayerServices.init] 注册设置/断点监听。
/// 装配后改语言与一个设置，一次也不等落盘。
Future<({PlayerServices services, _Session session})> _startPlayerSession(
  File settingsFile, {
  bool withExitFlush = true,
}) async {
  final session = await _startSession(settingsFile);
  // 被锁的接线 —— 组合根在 init 成功后的同一笔注册。
  if (withExitFlush) {
    session.windowService.addClosingListener(
      ErrorFeedbackSettings.I.flushForExit,
    );
  }
  final services = PlayerServices(
    windowService: session.windowService,
    testingDependencies: PlayerServicesDependencies(
      engineFactory: FakeEngine.new,
      reporter: _reporter(),
    ),
  );
  await services.init();
  _queuePendingWrites();
  // 画面亮度进入 500 ms 防抖窗口 —— 关窗序列走不完这么久，关窗时仍在待写。
  services.videoProcessing.updateBrightness(-0.45);
  return (services: services, session: session);
}

/// [PlayerServices] 的测试依赖所需的诊断 reporter（沿 player_services_test 先例）。
ErrorReporterImpl _reporter() {
  var sequence = 0;
  return ErrorReporterImpl.forTesting(
    clock: FakeClock(DateTime.utc(2026)),
    eventIdGenerator: () => 'wiring-${++sequence}',
    currentMediaPath: () => null,
  );
}

/// 连改语言与错误卡开关（japanese → 关 → chinese），一次也不等落盘。
void _queuePendingWrites() {
  ErrorFeedbackSettings.I
    ..setLanguage(AppLanguage.japanese)
    ..setCardEnabled(false)
    ..setLanguage(AppLanguage.chinese);
}

Map<String, Object?> _decoded(String text) =>
    jsonDecode(text) as Map<String, Object?>;

void main() {
  // 双监听组会 init 真实 PlayerServices —— debug 构建下它挂帧采样器，需要
  // SchedulerBinding（沿 player_services_test 先例）。
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // 诊断单例测试惯例：先复位再 init（关窗序列的告警走 KernelLogger）。
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  // 被审读的组合根路径印进 group 名——每次运行的输出都自证审的是哪份文件
  // （变异验证经环境变量换成副本时，红绿输出里看得见副本路径）。
  final auditedSource = _auditedMainFile();

  group('error-feedback exit flush wiring (${auditedSource.path})', () {
    test('registers ErrorFeedbackSettings.I.flushForExit exactly once, after '
        'await windowService.init(), inside the same try block', () {
      // Assert
      expect(_auditExitFlushWiring(auditedSource.readAsStringSync()), isEmpty);
    });

    test('the contract has teeth: every broken wiring shape goes red', () {
      // Arrange — 最小组合根骨架：before 在 init 之前、inside 在 init 之后
      // 同一块内、after 在 catch 之后。
      const registration =
          'windowService.addClosingListener(ErrorFeedbackSettings.I.flushForExit);';
      const init = 'await windowService.init();';
      String compositionRoot(String before, String inside, String after) =>
          '''
Future<void> main() async {
  try {
    $before$init
    $inside
  } on Object catch (error, stackTrace) {}
  $after
}
''';

      // Assert — 合规形态放行：单行，或换行 + 尾逗号 + 注释复述语句并提到
      // catch（注释不参与计数与边界）。
      expect(
        _auditExitFlushWiring(compositionRoot('', registration, '')),
        isEmpty,
      );
      expect(
        _auditExitFlushWiring(
          compositionRoot('', '''
// windowService.addClosingListener(ErrorFeedbackSettings.I.flushForExit);
// 失败由下方的 catch 容纳。
windowService.addClosingListener(
  ErrorFeedbackSettings.I.flushForExit,
);
''', ''),
        ),
        isEmpty,
      );

      // Assert — 三行被删 / 相邻两条重复注册（共用一个分隔符）/ 同形语句
      // 落在别的接收者上 / 挪到 init 之前 / 挪到 catch 之后。
      final rejected = <String, String>{
        'registration removed': compositionRoot('', '', ''),
        'registration duplicated': compositionRoot('', registration * 2, ''),
        'registration on another receiver': compositionRoot(
          '',
          registration.replaceFirst('windowService', 'myWindowService'),
          '',
        ),
        'registration before init': compositionRoot('$registration\n', '', ''),
        'registration after the catch': compositionRoot('', '', registration),
      };
      for (final MapEntry<String, String> entry in rejected.entries) {
        expect(
          _auditExitFlushWiring(entry.value),
          isNotEmpty,
          reason: '${entry.key} must be rejected',
        );
      }
    });
  });

  group('window close waits for in-flight error-feedback writes', () {
    late Directory root;
    late File settingsFile;

    setUp(() async {
      // Arrange — 每个用例独立的真实临时目录；落盘绝不指向用户真实偏好。
      root = await Directory.systemTemp.createTemp('ef-exit-flush-');
      settingsFile = File('${root.path}${Platform.pathSeparator}settings.json');
    });

    tearDown(() async {
      // 在飞的写入落定后再清理，避免与临时目录删除交错；随后复位单例
      // （循 resetForTesting 惯例）。
      await ErrorFeedbackSettings.I.pendingPersist;
      ErrorFeedbackSettings.I.resetForTesting();
      await root.delete(recursive: true);
    });

    test('language and error-card changes still queued in the serial chain '
        'reach the disk as the last values before exit(0)', () async {
      // Arrange
      final session = await _startSession(settingsFile);
      addTearDown(session.windowService.dispose);
      final windowService = session.windowService;
      // 被锁的接线 —— 组合根在 init 成功后的同一笔注册。
      windowService.addClosingListener(ErrorFeedbackSettings.I.flushForExit);

      // Act — 三次写入排在串行链上、一次也没等，随即关窗。
      _queuePendingWrites();
      expect(
        _decoded(settingsFile.readAsStringSync()),
        _previousSession,
        reason: 'the writes must still be queued, not yet on disk',
      );
      await windowService.close();

      // Assert — exit(0) 之前磁盘已是末值；关窗完成后仍是末值。
      expect(session.exitCodes, [0]);
      expect(session.diskAtExit(), isNotNull);
      expect(_decoded(session.diskAtExit()!), _lastWrite);
      expect(_decoded(settingsFile.readAsStringSync()), _lastWrite);
    });

    test(
      'counterfactual: without the registration, exit(0) runs while the '
      'writes are still in flight and the disk still holds the previous values',
      () async {
        // Arrange — 同一场景，唯独不注册 flushForExit（= 组合根丢掉那三行）。
        final session = await _startSession(settingsFile);
        addTearDown(session.windowService.dispose);

        // Act
        _queuePendingWrites();
        await session.windowService.close();

        // Assert — 关窗序列不认识设置存储的串行链：没有监听时 hide / persist
        // 两步只需微任务即可走完，整个序列在同一轮微任务排空内到达 exit(0)，
        // 而设置落盘要等真实文件 I/O 的事件循环轮次——此刻磁盘仍是上次会话
        // 的值，正例的两条末值断言在这个形态下必然变红。
        expect(session.exitCodes, [0]);
        expect(_decoded(session.diskAtExit()!), _previousSession);

        // 写入本身没有丢，只是没有被关窗等待——真实进程走到 exit(0) 就没有
        // 这次机会了。
        await ErrorFeedbackSettings.I.pendingPersist;
        expect(_decoded(settingsFile.readAsStringSync()), _lastWrite);
      },
    );
  });

  group('window close runs both production closing listeners', () {
    late Directory root;
    late File settingsFile;

    setUp(() async {
      // Arrange — 每个用例独立的真实临时目录；落盘绝不指向用户真实偏好。
      root = await Directory.systemTemp.createTemp('ef-both-listeners-');
      settingsFile = File('${root.path}${Platform.pathSeparator}settings.json');
    });

    tearDown(() async {
      // 在飞的写入落定后再清理；随后复位单例（同上一组的收尾）。
      await ErrorFeedbackSettings.I.pendingPersist;
      ErrorFeedbackSettings.I.resetForTesting();
      await root.delete(recursive: true);
    });

    test(
      'with the composition-root flush and the PlayerServices listener both '
      'registered, each store holds its last values before exit(0)',
      () async {
        // Arrange — tearDown 逆序执行：先写窗口服务，后写 PlayerServices，
        // 保证 PlayerServices.dispose 先于窗口服务释放。
        final player = await _startPlayerSession(settingsFile);
        addTearDown(player.session.windowService.dispose);
        addTearDown(player.services.dispose);
        expect(
          _decoded(settingsFile.readAsStringSync()),
          _previousSession,
          reason: 'the error-feedback writes must still be queued, not on disk',
        );
        expect(
          (await AppSettingsStore().load()).video.brightness,
          0,
          reason: 'the brightness change must still sit in the debounce window',
        );

        // Act
        await player.session.windowService.close();

        // Assert — exit(0) 之前两处都已是末值；关窗完成后仍是末值。
        expect(player.session.exitCodes, [0]);
        expect(_decoded(player.session.diskAtExit()!), _lastWrite);
        expect(
          (await player.session.appSettingsAtExit()!).video.brightness,
          -0.45,
        );
        expect(_decoded(settingsFile.readAsStringSync()), _lastWrite);
        expect((await AppSettingsStore().load()).video.brightness, -0.45);
      },
    );

    test('counterfactual: without the composition-root registration, exit(0) '
        'runs while the error-feedback writes are still in flight; the '
        'PlayerServices listener alone saves only the app settings', () async {
      // Arrange — 同一场景，唯独不注册 flushForExit（= 组合根丢掉那三行）。
      final player = await _startPlayerSession(
        settingsFile,
        withExitFlush: false,
      );
      addTearDown(player.session.windowService.dispose);
      addTearDown(player.services.dispose);

      // Act
      await player.session.windowService.close();

      // Assert — 正例里关于 settings.json 的末值断言在这个形态下必然变红
      // （exit(0) 时磁盘仍是上次会话的值）；偏好一侧由 PlayerServices 自己
      // 的监听照常落盘，两处存储互不替代。
      expect(player.session.exitCodes, [0]);
      expect(_decoded(player.session.diskAtExit()!), _previousSession);
      expect(
        (await player.session.appSettingsAtExit()!).video.brightness,
        -0.45,
      );

      // 写入本身没有丢，只是没有被关窗等待。
      await ErrorFeedbackSettings.I.pendingPersist;
      expect(_decoded(settingsFile.readAsStringSync()), _lastWrite);
    });
  });
}
