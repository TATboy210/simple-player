/// F7 (FE-RESP-01) PlayerFeature 延后初始化 + attach 前命令门禁行为锁.
///
/// 锁死三条契约 (10-01-PLAN Task 2 / ROADMAP SC2 前半 + 门禁护航子句):
/// 1. 延后时序 — 引擎构造晚于首帧栅格化: 首帧完成时 engineFactory 计数为 0
///    (旧行为 initState 同步构造, 计数在首帧前已为 1);
/// 2. 门禁排队 — pre-ready 命令零异常零分发, ready 后恰一次分发,
///    单槽 latest-wins (沿 coordinator 快照让位语义), init 失败清空待处理意图;
/// 3. 回放保序 — startup_timeline 打点序 playerServices → restoreDispatch →
///    playerInit 不变 (restoreFromDisk 保持 unawaited 于 services.init() 后).
///
/// 测试缝 (全部沿既有 test-only 先例, 生产默认值零变化):
/// - PlayerServicesDependencies.engineFactory — 计数引擎工厂 (kernel 同款);
/// - PlayerServicesDependencies.readinessBarrier — 挂起就绪置位构造 pre-ready 窗口;
/// - PlayerFeature.testingDependencies — 依赖缝透传 (沿 PlayerServices 先例);
/// - PlayerFeature.testFilePickerGateway — fake picker 注入;
/// - PlayerFeature.testVideoSurfaceBuilder — FakeEngine 下 mpvKitEngine 为 null,
///   PlayerScreen 断言要求测试渲染面 (PlayerScreen.videoSurfaceBuilder 同款).
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/features/player/file_picker_coordinator.dart';
import 'package:simple_player_flutter/features/player/player_feature.dart';
import 'package:simple_player_flutter/kernel/diagnostics/clock.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/startup_timeline.dart';
import 'package:simple_player_flutter/kernel/player_services.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/player_screen.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_kernel_logger.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;
import '../../helpers/window_service_test_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('F7 延后时序', () {
    testWidgets('首帧栅格化完成时引擎构造计数为 0, 初始化完成后为 1', (tester) async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      // 首帧完成瞬间采样计数 — 引擎构造若仍同步发生在 initState (旧行为),
      // 此采样恒为 1; F7 endOfFrame 延后落地后为 0.
      var buildsAtFrameEnd = -1;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        buildsAtFrameEnd = harness.engineBuilds;
      });

      await tester.pumpWidget(harness.build());

      expect(
        buildsAtFrameEnd,
        0,
        reason:
            'F7: 引擎构造必须晚于首帧栅格化 '
            '(playerServicesMs 从此不含引擎同步构造墙)',
      );
      await tester.pump(); // endOfFrame 延后段续跑 → services.init() 完成
      expect(harness.engineBuilds, 1, reason: '初始化完成后引擎恰构造一次');
      expect(find.byType(PlayerScreen), findsOneWidget);
    });
  });

  group('F7 attach 前命令门禁', () {
    testWidgets('pre-ready 文件选择器回调 — 零异常零分发, ready 后恰好分发一次', (tester) async {
      final barrier = Completer<void>();
      // 真实临时媒体文件 — controller.openAndPlay 校验/同目录扫描走真实 IO,
      // 假路径会被校验拒收 (engine.open 永不触达)
      final mediaDir = Directory.systemTemp.createTempSync('f7_picker_gate_');
      addTearDown(() => mediaDir.deleteSync(recursive: true));
      final media = File('${mediaDir.path}${Platform.pathSeparator}gate.mp4')
        ..createSync();
      final harness = _Harness(
        readinessBarrier: barrier,
        pickerPaths: <String>[media.path],
      );
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build());
      final dynamic state = tester.state(find.byType(PlayerFeature));

      // 门关 (barrier 挂起) — 触发文件选择器入口
      await state.debugOpenFile();
      expect(harness.pickerCalls, 0, reason: 'pre-ready 不得触碰 picker');
      expect(
        harness.engine.openPlaylistCallCount,
        0,
        reason: 'pre-ready 不得分发播放',
      );

      barrier.complete();
      await _driveRealIoChain(tester, harness);

      expect(harness.pickerCalls, 1, reason: 'ready 后排队请求恰好分发一次');
      // controller.openAndPlay → 同目录扫描 → engine.openPlaylist (单文件
      // 也不走 engine.open) — 分发恰一次的引擎侧可观察面
      expect(harness.engine.openPlaylistCallCount, 1, reason: 'ready 后恰好分发一次');
      expect(harness.engine.lastOpenPlaylistPaths, <String>[media.path]);
      expect(find.byType(PlayerScreen), findsOneWidget);
    });

    testWidgets('latest-wins — pre-ready 先后两笔多文件队列, ready 后仅最后一笔分发', (
      tester,
    ) async {
      final barrier = Completer<void>();
      final harness = _Harness(readinessBarrier: barrier);
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build());
      final dynamic state = tester.state(find.byType(PlayerFeature));

      state.debugFilesDropped(<String>['D:/media/a.mp4', 'D:/media/b.mp4']);
      state.debugFilesDropped(<String>['D:/media/c.mp4', 'D:/media/d.mp4']);
      expect(harness.engine.openPlaylistCallCount, 0);

      barrier.complete();
      await tester.pump();
      await tester.pump();

      expect(harness.engine.openPlaylistCallCount, 1, reason: '恰好分发一次');
      expect(harness.engine.lastOpenPlaylistPaths, <String>[
        'D:/media/c.mp4',
        'D:/media/d.mp4',
      ], reason: '单槽 latest-wins: 后到意图让前到意图让位');
    });

    testWidgets('latest-wins — pre-ready 先后两笔单文件, ready 后仅后笔分发', (
      tester,
    ) async {
      final barrier = Completer<void>();
      // 真实临时媒体文件且分居两目录 — 同目录扫描各自退化单元素队列,
      // lastOpenPlaylistPaths 即可无歧义判定分发的是哪一笔请求
      final dirA = Directory.systemTemp.createTempSync('f7_gate_a_');
      final dirB = Directory.systemTemp.createTempSync('f7_gate_b_');
      addTearDown(() => dirA.deleteSync(recursive: true));
      addTearDown(() => dirB.deleteSync(recursive: true));
      final first = File('${dirA.path}${Platform.pathSeparator}first.mp4')
        ..createSync();
      final second = File('${dirB.path}${Platform.pathSeparator}second.mp4')
        ..createSync();
      final harness = _Harness(readinessBarrier: barrier);
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build());
      final dynamic state = tester.state(find.byType(PlayerFeature));

      state.debugFilesDropped(<String>[first.path]);
      state.debugFilesDropped(<String>[second.path]);
      expect(harness.engine.openPlaylistCallCount, 0);

      barrier.complete();
      await _driveRealIoChain(tester, harness);

      expect(harness.engine.openPlaylistCallCount, 1, reason: '恰好分发一次');
      expect(harness.engine.lastOpenPlaylistPaths, <String>[
        second.path,
      ], reason: '单槽 latest-wins: 仅后到请求分发');
    });

    testWidgets('init 失败 — 待处理意图清空走既有错误 UI, 零分发', (tester) async {
      final barrier = Completer<void>();
      final harness = _Harness(readinessBarrier: barrier);
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build());
      final dynamic state = tester.state(find.byType(PlayerFeature));

      state.debugFilesDropped(<String>['D:/media/pending.mp4']);

      barrier.completeError(StateError('init boom'));
      await tester.pump();
      await tester.pump();

      expect(
        find.byIcon(Icons.error_outline),
        findsOneWidget,
        reason: 'init 失败走既有错误兜底页',
      );
      expect(harness.engine.openCallCount, 0, reason: '失败路径清空待处理意图');
    });

    testWidgets('ready 后命令直达分发 — 零排队语义不变', (tester) async {
      final harness = _Harness(); // 无 barrier — 正常完成初始化
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build());
      await tester.pump();
      expect(find.byType(PlayerScreen), findsOneWidget);
      final dynamic state = tester.state(find.byType(PlayerFeature));

      state.debugFilesDropped(<String>['D:/media/x.mp4', 'D:/media/y.mp4']);
      await tester.pump();
      await tester.pump();

      expect(harness.engine.openPlaylistCallCount, 1);
      expect(harness.engine.lastOpenPlaylistPaths, <String>[
        'D:/media/x.mp4',
        'D:/media/y.mp4',
      ]);
    });
  });

  group('F7 回放保序', () {
    testWidgets(
      'startup_timeline 打点序 playerServices → restoreDispatch → playerInit 不变',
      (tester) async {
        final harness = _Harness();
        addTearDown(harness.dispose);
        final timeline = StartupTimeline(
          logger: KernelLoggerImpl(harness.logSink),
        );
        await tester.pumpWidget(harness.build(timeline: timeline));
        await tester.pump();
        await tester.pump();

        final record = harness.logSink.records.firstWhere(
          (r) => r.$2 == 'startup_timeline',
        );
        final keys = record.$3!.keys.toList();
        final iPs = keys.indexOf('playerServicesMs');
        final iRd = keys.indexOf('restoreDispatchMs');
        final iPi = keys.indexOf('playerInitMs');
        expect(iPs, isNonNegative, reason: 'playerServices 段标记在案');
        expect(
          iRd,
          greaterThan(iPs),
          reason: 'restoreDispatch 于 init 完成后打点 (保序)',
        );
        expect(
          iPi,
          greaterThan(iRd),
          reason: 'playerInit 收尾锚随后 (restoreFromDisk unawaited 不阻塞)',
        );
      },
    );
  });
}

/// F7 行为锁测试台 — FakeEngine 计数工厂 + fake picker + 录制日志 sink.
class _Harness {
  _Harness({Completer<void>? readinessBarrier, List<String>? pickerPaths})
    : _barrierCompleter = readinessBarrier,
      _pickerPaths = pickerPaths ?? <String>['D:/media/gate.mp4'] {
    _dependencies = PlayerServicesDependencies(
      engineFactory: () {
        engineBuilds++;
        return engine;
      },
      reporter: _makeReporter(),
      readinessBarrier: _barrierCompleter?.future,
    );
    _timelineServices = _HarnessServices(
      windowService: makeTestWindowService(),
    );
  }

  final FakeEngine engine = FakeEngine();
  final RecordingLogSink logSink = RecordingLogSink();
  final Completer<void>? _barrierCompleter;
  final List<String> _pickerPaths;
  late final PlayerServicesDependencies _dependencies;
  late final _HarnessServices _timelineServices;
  int engineBuilds = 0;
  int pickerCalls = 0;

  Widget build({StartupTimeline? timeline}) {
    return MaterialApp(
      localizationsDelegates: l10nDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: PlayerFeature(
        startupTimeline:
            timeline ?? StartupTimeline(logger: KernelLoggerImpl(logSink)),
        windowService: _timelineServices.windowService,
        testingDependencies: _dependencies,
        testFilePickerGateway: _FakePicker(
          onPick: () => pickerCalls++,
          paths: _pickerPaths,
        ),
        testVideoSurfaceBuilder: () => const SizedBox.expand(),
      ),
    );
  }

  void dispose() {
    _timelineServices.dispose();
    engine.dispose();
  }
}

/// 测试台借入服务 — 只为集中持有 windowService 生命周期 (逐测试构造销毁).
class _HarnessServices {
  _HarnessServices({required this.windowService});

  final WindowService windowService;

  void dispose() => windowService.dispose();
}

/// fake picker — 记录调用次数, 返回注入路径 (默认占位路径).
class _FakePicker implements FilePickerGateway {
  _FakePicker({required this.onPick, this._paths});

  final VoidCallback onPick;
  final List<String>? _paths;

  @override
  Future<List<String>?> pickMediaPaths() async {
    onPick();
    return _paths;
  }
}

ErrorReporterImpl _makeReporter() {
  var sequence = 0;
  return ErrorReporterImpl.forTesting(
    clock: FakeClock(DateTime.utc(2026, 12, 2)),
    eventIdGenerator: () => 'f7-deferred-${++sequence}',
    currentMediaPath: () => null,
  );
}

/// 驱动 controller.openAndPlay 的多段真实 IO 链（路径校验 → 同目录扫描
/// FolderScanner → engine.openPlaylist）— 泵推进 fake 微任务段，runAsync
/// 放行真实 IO 段，交替轮询直至引擎侧计数翻转（有界，防真实 IO 停滞时挂测）。
Future<void> _driveRealIoChain(WidgetTester tester, _Harness harness) async {
  for (var i = 0; i < 20 && harness.engine.openPlaylistCallCount == 0; i++) {
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
  }
  await tester.pump();
}
