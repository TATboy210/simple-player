/// 播放器服务容器 — 依赖注入与生命周期管理.
///
/// Player service container — dependency injection and lifecycle management.
///
/// Implements the service container pattern:
/// 1. Creates and owns all playback service instances (Engine, Playlist,
///    PlaybackController, VideoProcessingService).
/// 2. Provides init/dispose lifecycle management.
///
/// Design principles:
/// - Single responsibility: only creates, initializes, and destroys services;
///   no UI state involvement.
/// - Dependency injection: all services injected via constructor or [init],
///   replaceable in tests.
/// - Reverse-order disposal: dispose order is the reverse of init
///   (playlistGeneration → window → videoProcessing → controller → engine).
///
/// Architecture: PlayerFeature/PlayerViewModel → **PlayerServices** → concrete services.
/// Dependency chain: PlayerServices → FvpEngine → fvp/MDK native library.
library;

import 'package:flutter/foundation.dart';
import 'diagnostics/clock.dart';
import 'diagnostics/diagnostics_bundle.dart';
import 'diagnostics/event_log_slot.dart';
import 'diagnostics/kernel_logger.dart';
import 'diagnostics/memory_monitor.dart';
import 'diagnostics/metrics_slot.dart';
import 'diagnostics/rss_provider.dart';
import 'engine/engine_state.dart';

import 'adapter/kernel_adapter.dart';
import 'bridge/window_bridge.dart';
import 'engine/fvp_engine.dart';
import 'persistence/settings_store.dart';
import 'playlist/playlist.dart';
import 'services/playback_controller.dart';
import 'services/video_processing_service.dart';

/// 播放器服务容器 — 创建并管理所有播放服务的生命周期.
///
/// DI container for core playback services. Holds:
/// - [engine] — media rendering engine ([MediaEngine])
/// - [playlist] — playlist management ([Playlist])
/// - [controller] — playback orchestrator ([PlaybackController])
/// - [videoProcessing] — video effects ([VideoProcessingService])
/// - [windowService] — Win32 window bridge ([WindowBridge])
///
/// No UI state, no BuildContext — independently unit-testable.
class PlayerServices {
  PlayerServices({required this.windowService});

  /// 异步创建并初始化 PlayerServices 实例.
  ///
  /// Async factory — creates and fully initializes a [PlayerServices] instance.
  /// Static factory pattern because Dart constructors cannot be async;
  /// [init] involves `SettingsStore.load()` (async I/O).
  static Future<PlayerServices> create({
    required WindowBridge windowService,
  }) async {
    final services = PlayerServices(
      windowService: windowService,
    );
    await services.init();
    return services;
  }

  /// 视频渲染引擎实例.
  ///
  /// Media rendering engine (fvp/MDK wrapper).
  late final MediaEngine engine;

  /// 播放列表管理器.
  ///
  /// Playlist model — play mode logic, item management.
  late final Playlist playlist;

  /// 播放控制编排器 — 编排 engine + playlist 的交互.
  ///
  /// Playback orchestrator — coordinates engine and playlist interactions.
  late final PlaybackController controller;

  /// 视频处理服务 — 亮度/对比度/饱和度/色调/旋转/宽高比/去隔行.
  ///
  /// Video processing — brightness, contrast, saturation, hue, rotation,
  /// aspect ratio, deinterlace.
  late final VideoProcessingService videoProcessing;

  /// Win32 窗口桥接服务.
  ///
  /// Win32 window bridge service.
  final WindowBridge windowService;

  /// 播放列表版本号 — 每次播放列表变化时递增，触发 UI 重建.
  ///
  /// Playlist generation counter — incremented on each playlist change
  /// to trigger UI rebuilds. Uses `ValueNotifier<int>` (not
  /// `ValueNotifier<Playlist>`) as a lightweight change signal;
  /// UI reads `playlist.items` directly for current data.
  final ValueNotifier<int> playlistGeneration = ValueNotifier(0);

  /// 初始化所有播放服务.
  ///
  /// Initialization order (sequential — each step depends on the previous):
  /// 1. KernelLogger + MemoryMonitor (diagnostics, must precede FvpEngine)
  /// 2. DiagnosticsBundle + FvpEngine + KernelAdapter (engine)
  /// 3. Playlist + PlaybackController (orchestration)
  /// 4. SettingsStore.load() → controller.init(settings)
  /// 5. VideoProcessingService (video effects)
  Future<void> init() async {
    // Phase 17: 初始化 KernelLogger 静态实例 — 必须在 FvpEngine 创建之前,
    // 确保所有内核代码从启动第一刻起就能通过 KernelLoggerImpl.I 输出日志。
    // kDebugMode 门控: debug 模式 CompositeSink([DebugPrintSink, DevToolsSink]),
    // release 模式 NullSink (零输出, 可 tree-shake)。
    KernelLoggerImpl.init();

    // Phase 19: 创建实例化 MemoryMonitor 并设置静态 I 访问器,
    // 使 DebugExporter 等遗留调用点可通过 MemoryMonitor.I.snapshot() 访问。
    final memoryMonitor = MemoryMonitor(
      rssProvider: const ProcessInfoRssProvider(),
      clock: const SystemClock(),
      logger: KernelLoggerImpl.I,
    );
    MemoryMonitor.init(memoryMonitor);

    // Strangler Fig seam (Phase 16, ADAPT-01/02): 用 KernelAdapter 包裹同一个
    // FvpEngine 实例，legacy/migrated 均指向它 (D13/D19 — NewFvpEngine 尚不存在，
    // 零额外原生资源)。policy 全量路由到 legacy，行为与直接使用 FvpEngine 完全
    // 一致；bundle 传递真实 KernelLogger + 真实 MemoryMonitor，其余 2 插槽 noop (P20 激活)。
    // Phase 20 将把 migrated 换成 NewFvpEngine 并翻转 policy，此处即为切换点。
    // Phase 20 D2: 创建 bundle 在 FvpEngine 之前，注入到引擎构造函数
    final bundle = DiagnosticsBundle(
      logger: KernelLoggerImpl.I,
      memoryMonitor: memoryMonitor,
      metrics: const NullMetricsSlot(),
      eventLog: const NullEventLogSlot(),
    );
    final fvp = FvpEngine(bundle: bundle);
    // Phase 21-07: DelegationPolicy 全量翻转到 migrated — 激活 Phase 20 迁移。
    // 7 个 capability 字段全部路由到 KernelMode.migrated;
    // migratedMethods 包含全部 26 个 MediaEngine 方法 (PlaybackControl 10 +
    // TrackControl 2 + SubtitleConfig 6 + VideoEffectControl 4 +
    // RendererControl 2 + VolumeControl 2), 与 dual_track_regression_test
    // 的 _allMediaEngineMethods 集合一致。
    // 回退: 改回 DelegationPolicy.all(KernelMode.legacy) 或运行 rollback.sh。
    engine = KernelAdapter(
      legacy: fvp,
      migrated: fvp,
      policy: const DelegationPolicy(
        stateView: KernelMode.migrated,
        playback: KernelMode.migrated,
        track: KernelMode.migrated,
        subtitle: KernelMode.migrated,
        videoEffect: KernelMode.migrated,
        renderer: KernelMode.migrated,
        volume: KernelMode.migrated,
        migratedMethods: {
          // PlaybackControl (10 methods)
          'open', 'play', 'pause', 'stop', 'togglePlayPause',
          'seekTo', 'setPlaybackRate', 'setRange', 'skipForward', 'skipBack',
          // TrackControl (2 methods)
          'getAudioTracks', 'switchAudioTrack',
          // SubtitleConfig (6 methods)
          'getSubtitleTracks', 'switchSubtitleTrack', 'toggleSubtitle',
          'setExternalSubtitle', 'setSubtitleDelay', 'setEqualizer',
          // VideoEffectControl (4 methods)
          'setVideoEffect', 'rotate', 'setAspectRatio', 'setDeinterlace',
          // RendererControl (2 methods)
          'setD3d11SyncEnabled', 'setHardwareDecoding',
          // VolumeControl (2 methods)
          'setVolume', 'setMute',
        },
      ),
      bundle: bundle,
    );
    playlist = Playlist();
    controller = PlaybackController(
      engine: engine,
      playlist: playlist,
      onNeedRebuild: () => playlistGeneration.value++,
    );
    final settings = await SettingsStore.load();
    await controller.init(settings: settings);
    videoProcessing = VideoProcessingService(engine, initialSettings: settings);
  }

  /// 释放所有服务资源.
  ///
  /// Disposes all services in reverse init order
  /// (playlistGeneration → window → videoProcessing → controller → engine),
  /// ensuring dependents are released before their dependencies.
  /// Each dispose is idempotent (safe to call multiple times).
  void dispose() {
    playlistGeneration.dispose();
    windowService.dispose();
    videoProcessing.dispose();
    controller.dispose();
    engine.dispose();
  }
}
