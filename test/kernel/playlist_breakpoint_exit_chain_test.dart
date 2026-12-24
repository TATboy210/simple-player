/// 「播放列表断点在 exit(0) 之前落盘」整链回归锁（SET-02 的断点半边）.
///
/// 各环节原本分别有测试（`CloseSequence` 按序 await 关窗监听、`PlayerServices.init`
/// 注册 flushForExit、`PlaylistCoordinator.flushForExit` 绕过节流落盘），但没有
/// 一条用例把三者与真实的 `PlaylistStore` 串起来 —— 现有监听用例里 path_provider
/// 插件没有注入，`PlaylistStore` 解析目录即抛，列表保存静默失败。
///
/// 本文件走完整条链：真实 [WindowService]（内置生产默认参数的真实
/// `CloseSequence`，仅把 `exit` 换成记录回调）+ 真实 [PlayerServices]
/// （FakeEngine）+ 真实 `PlaylistStore`（path_provider 通道指到临时目录）。
/// 场景取的是 flushForExit 存在的理由本身：首次进度已立即落盘，其后的进度还在
/// 5s 节流窗口内（只在内存里）时关窗。断言落在 `exit(0)` 被调用的那一刻：盘上
/// 断点等于关窗前的最新位置（按 [PlaylistCoordinator.effectiveBreakpointMs]
/// 换算）。关窗前先钉住「盘上仍是旧值」，末值断言无法自行通过：去掉
/// `PlayerServices` 关窗监听里的 `coordinator.flushForExit()`，或去掉
/// `flushForExit` 里的落盘，两条用例都停在首次落盘的旧值上变红。
/// 组合根注册的 `ErrorFeedbackSettings.I.flushForExit` 不在此装配 —— 与断点链
/// 互不相干，由 `error_feedback_exit_flush_wiring_test.dart` 单独锁定。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/clock.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/player_services.dart';
import 'package:simple_player_flutter/kernel/services/playlist_coordinator.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';

import '../helpers/fake_engine.dart';
import '../helpers/window_service_test_kit.dart';

/// `PlaylistStore` 默认解析 Application Support 目录所走的平台通道.
const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
const _moviePath = 'D:/media/movie.mp4';

/// 10 分钟 —— 两个样本都远离近 EOF 区（`duration − 5s` 与 `98%` 两条阈值）.
const _durationMs = 600000;

/// 首次进度：节流窗口首次命中，立即落盘.
const _firstPositionMs = 12000;

/// 关窗前的最新位置：仍在同一节流窗口内，只存在于协调器内存里.
const _latestPositionMs = 34567;

/// 关窗前最后一次改动、还停在 500 ms 防抖窗口里的设置值.
const _pendingBrightness = -0.45;

/// 最新位置按近 EOF 规则换算后的断点（样本在中途 → 等于位置本身）.
final int? _latestBreakpointMs = PlaylistCoordinator.effectiveBreakpointMs(
  _latestPositionMs,
  _durationMs,
);

/// 一次真实会话的装配结果与观察位.
typedef _Session = ({
  PlayerServices services,
  FakeEngine engine,
  File playlistFile,
  List<int> exitCodes,
  String? Function() playlistAtExit,
  Future<AppSettingsData>? Function() appSettingsAtExit,
});

/// path_provider 桩 —— `getApplicationSupportDirectory` 指到用例的临时目录.
Future<Object?> _supportDirOf(Directory supportDir, MethodCall call) =>
    Future<Object?>.value(
      call.method == 'getApplicationSupportDirectory' ? supportDir.path : null,
    );

/// 同步读盘；文件缺失或被在飞写入短暂占用（Windows errno 32）→ null.
String? _readSync(File file) {
  try {
    return file.readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

/// 落盘文本里 [_moviePath] 条目的原始字段（文本缺失 / 不可解析 / 无此条 → null）.
Map<String, Object?>? _movieItemJson(String? text) {
  if (text == null) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, Object?>) return null;
  final Object? items = decoded['items'];
  if (items is! List<Object?>) return null;
  for (final Object? item in items) {
    if (item is Map<String, Object?> && item['path'] == _moviePath) return item;
  }
  return null;
}

/// 盘上 [_moviePath] 条目的断点位置（文件缺失 / 条目尚无断点 → null）.
int? _positionOnDisk(File playlistFile) =>
    _movieItemJson(_readSync(playlistFile))?['positionMs'] as int?;

/// 轮询到 [probe] 返回非 null —— 等待协调器 fire-and-forget 的落盘定局. 上限 5s
/// （原子发布比单发写入慢）；到点即以 [what] 报失败，不返回陈旧值，真回归照常红.
Future<T> _untilNotNull<T>(String what, T? Function() probe) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (true) {
    final value = probe();
    if (value != null) return value;
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// 删除临时目录 —— 在飞落盘可能仍握着文件句柄，短暂重试规避 errno 32.
Future<void> _deleteSupportDir(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }
}

/// [PlayerServices] 测试依赖所需的诊断 reporter（沿 player_services_test 先例）.
ErrorReporterImpl _reporter() {
  var sequence = 0;
  return ErrorReporterImpl.forTesting(
    clock: FakeClock(DateTime.utc(2026)),
    eventIdGenerator: () => 'bp-exit-chain-${++sequence}',
    currentMediaPath: () => null,
  );
}

/// 装配一次真实会话 —— 生产顺序：窗口服务 init → `PlayerServices.init`
/// （注册关窗监听）。exit 桩在退出点抓取磁盘与偏好存储（测试 kit 已把真 exit
/// 换成可注入回调，测试进程不死）。tearDown 逆序：`PlayerServices` 先于窗口
/// 服务释放。
Future<_Session> _startSession(Directory supportDir) async {
  final playlistFile = File('${supportDir.path}/playlist.json');
  final exitCodes = <int>[];
  String? playlistAtExit;
  Future<AppSettingsData>? appSettingsAtExit;
  final windowService = makeTestWindowService(
    exitOnClose: (code) {
      // CloseSequence 在 finally 里先 disposeService 再 exit —— 走到这里时
      // 关窗监听已被逐个 await 完毕.
      exitCodes.add(code);
      playlistAtExit = _readSync(playlistFile);
      // 偏好落在内存 mock 存储里：exit 点同步起读（微任务级，早于任何事件
      // 循环轮次），读到的即 exit(0) 时刻的存储内容.
      appSettingsAtExit = AppSettingsStore().load();
    },
  );
  addTearDown(windowService.dispose);
  await windowService.init();

  final engine = FakeEngine();
  final services = PlayerServices(
    windowService: windowService,
    testingDependencies: PlayerServicesDependencies(
      engineFactory: () => engine,
      reporter: _reporter(),
    ),
  );
  addTearDown(services.dispose);
  await services.init();
  // 生产上关窗链上恰好这一笔监听负责设置与断点的退出落盘.
  expect(windowService.closingListeners, hasLength(1));
  // 节流窗口钉死在一个时刻：首次进度立即落盘之后，后续进度恒在 5s 窗口内
  // —— 不依赖真实时间，也不必等节流窗口过去.
  final fixedNow = DateTime(2026);
  services.playlistCoordinator.clock = () => fixedNow;

  return (
    services: services,
    engine: engine,
    playlistFile: playlistFile,
    exitCodes: exitCodes,
    playlistAtExit: () => playlistAtExit,
    appSettingsAtExit: () => appSettingsAtExit,
  );
}

/// 把会话推进到关窗前状态：首次进度已落盘，最新位置还在节流窗口内.
Future<void> _playIntoThrottleWindow(_Session session) async {
  final engine = session.engine;
  engine.configureMedia(durationMs: _durationMs);
  await engine.openPlaylist(const [_moviePath]);
  expect(engine.queuePaths.value, const [_moviePath], reason: '装载成功才有当前条目可记');

  // 首次进度 → 节流窗口首次命中 → 立即把断点刷进元数据并落盘.
  engine.position.value = _firstPositionMs;
  await _untilNotNull('the first breakpoint to reach the disk', () {
    final onDisk = _positionOnDisk(session.playlistFile);
    return onDisk == _firstPositionMs ? onDisk : null;
  });

  // 仍在同一节流窗口内 → 不落盘，最新位置只存在于协调器内存里.
  engine.position.value = _latestPositionMs;
}

/// 关窗前的必要性钉子：最新位置此刻只在内存里，盘上仍是首次落盘的旧值.
void _expectLatestStillMemoryOnly(_Session session) {
  expect(
    _positionOnDisk(session.playlistFile),
    _firstPositionMs,
    reason: 'the latest position must still be memory-only before close',
  );
}

/// 关窗后断言：exit 恰好一次且退出码 0；exit(0) 那一刻盘上已是最新断点；
/// 关窗结束后磁盘不再变化.
void _expectExitFlushedLatest(_Session session) {
  expect(session.exitCodes, [0], reason: 'exit exactly once, code 0');
  final atExit = _movieItemJson(session.playlistAtExit());
  expect(atExit, isNotNull, reason: 'playlist.json must exist at exit(0)');
  expect(atExit?['positionMs'], _latestBreakpointMs);
  expect(atExit?['durationMs'], _durationMs);
  expect(_readSync(session.playlistFile), session.playlistAtExit());
}

void main() {
  // PlayerServices.init 在 debug 构建下挂帧采样器，需要 SchedulerBinding（沿先例）.
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // 诊断单例测试惯例：先复位再 init（关窗序列与 store 的告警走 KernelLogger）.
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  group('playlist breakpoint is on disk before exit(0)', () {
    late Directory supportDir;

    setUp(() async {
      // 每个用例独立的真实临时目录；列表落盘绝不指向用户真实目录.
      supportDir = await Directory.systemTemp.createTemp('bp-exit-chain-');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            _pathProviderChannel,
            (MethodCall call) => _supportDirOf(supportDir, call),
          );
    });

    tearDown(() async {
      // LIFO：此刻 PlayerServices 与窗口服务都已释放，没有在飞的落盘.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_pathProviderChannel, null);
      await _deleteSupportDir(supportDir);
    });

    test('the latest position, still inside the throttle window at close, '
        'is the breakpoint on disk when exit(0) runs', () async {
      final session = await _startSession(supportDir);
      await _playIntoThrottleWindow(session);
      // 样本须在中途（不落近 EOF 区），否则「按规则换算」的断言没有区分力.
      expect(_latestBreakpointMs, _latestPositionMs);
      _expectLatestStillMemoryOnly(session);

      // 不等节流窗口，立刻关窗.
      await session.services.windowService.close();

      _expectExitFlushedLatest(session);
    });

    test('a settings value still in its 500 ms debounce window and the latest '
        'breakpoint are both final at exit(0)', () async {
      final session = await _startSession(supportDir);
      await _playIntoThrottleWindow(session);
      // 亮度进入 500 ms 防抖窗口 —— 关窗序列走不完这么久，关窗时仍在待写.
      session.services.videoProcessing.updateBrightness(_pendingBrightness);
      expect(
        (await AppSettingsStore().load()).video.brightness,
        0.0,
        reason: 'the brightness change must still sit in the debounce window',
      );
      _expectLatestStillMemoryOnly(session);

      await session.services.windowService.close();

      _expectExitFlushedLatest(session);
      // 偏好存储在 exit(0) 之前也已是末值；关窗结束后仍是末值.
      final appSettingsAtExit = session.appSettingsAtExit();
      expect(appSettingsAtExit, isNotNull, reason: 'exit(0) must have run');
      expect((await appSettingsAtExit!).video.brightness, _pendingBrightness);
      expect(
        (await AppSettingsStore().load()).video.brightness,
        _pendingBrightness,
      );
    });
  });
}
