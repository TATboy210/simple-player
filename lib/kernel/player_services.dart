/// 播放器服务容器 — 依赖注入与生命周期管理.
///
/// Player service container — dependency injection and lifecycle management.
///
/// Implements the service container pattern:
/// 1. Creates and owns all playback service instances (Engine,
///    PlaybackController, VideoProcessingService).
/// 2. Provides init/dispose lifecycle management.
///
/// Design principles:
/// - Single responsibility: only creates, initializes, and destroys services;
///   no UI state involvement.
/// - Dependency injection: all services injected via constructor or [init],
///   replaceable in tests.
/// - Reverse-order disposal: dispose order is the reverse of init
///   (window → videoProcessing → controller → engine).
///
/// Architecture: PlayerFeature/PlayerViewModel → **PlayerServices** → concrete services.
/// Dependency chain: PlayerServices → MpvKitEngine → mpv_kit/libmpv native.
///
/// 队列/断点/持久化由 [PlaylistCoordinator] 持有, 本容器只负责创建与释放.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show PaintingBinding;

import 'diagnostics/clock.dart';
import 'diagnostics/error_reporter.dart';
import 'diagnostics/kernel_logger.dart';
import 'diagnostics/player_error_report_bridge.dart';
import 'diagnostics/memory_monitor.dart';
import 'diagnostics/rss_provider.dart';
import 'diagnostics/steady_state_frame_sampler.dart';

import 'window_bridge/service/window_service.dart';
import 'engine/media_engine.dart';
import 'engine/mpv_kit_engine.dart';
import 'persistence/playlist_store.dart';
import 'persistence/settings_store.dart';
import 'services/app_settings_service.dart';
import 'services/playback_controller.dart';
import 'services/playlist_coordinator.dart';
import 'services/subtitle_service.dart';
import 'services/track_preference_service.dart';
import 'services/thumbnail_service.dart';
import 'services/video_processing_service.dart';

/// 播放器服务容器 — 创建并管理所有播放服务的生命周期.
///
/// DI container for core playback services. Holds:
/// - [engine] — media rendering engine ([MediaEngine])
/// - [controller] — playback orchestrator ([PlaybackController])
/// - [videoProcessing] — video effects ([VideoProcessingService])
/// - [windowService] — Win32 window bridge ([WindowService])
///
/// No UI state, no BuildContext — independently unit-testable.
class PlayerServices {
  PlayerServices({required this.windowService, this._testingDependencies});

  /// 异步创建并初始化 PlayerServices 实例.
  ///
  /// Async factory — creates and fully initializes a [PlayerServices] instance.
  /// Static factory pattern because Dart constructors cannot be async;
  /// [init] 只初始化运行时服务，不执行用户设置 I/O。
  static Future<PlayerServices> create({
    required WindowService windowService,
  }) async {
    final services = PlayerServices(windowService: windowService);
    await services.init();
    return services;
  }

  /// Test-only dependency seam; production keeps native construction unchanged.
  final PlayerServicesDependencies? _testingDependencies;

  /// 视频渲染引擎实例.
  ///
  /// Media rendering engine (mpv_kit/libmpv wrapper).
  MediaEngine? _engine;

  /// 内存治理状态锚点监听 (v0.0.9, debug/profile) — dispose 时摘除。
  void Function()? _engineStateListener;

  /// G1 稳态帧采样器 (debug/profile 常驻 60s 滚动窗) — dispose 时对称摘除。
  SteadyStateFrameSampler? _frameSampler;

  /// G5 模式切换 RSS 锚点监听 (debug/profile) — dispose 时摘除。
  void Function()? _modeAnchorListener;

  MediaEngine get engine => _engine!;

  /// 播放控制编排器 — 打开/停止门面 (同目录自动装载队列).
  ///
  /// Playback orchestrator — open/stop facade over the engine.
  PlaybackController? _controller;

  PlaybackController get controller => _controller!;

  /// Sole diagnostics ingress bridge owned with the engine/controller lifetime.
  PlayerErrorReportBridge? _playerErrorBridge;

  /// 视频处理服务 — 亮度/对比度/饱和度/色调/旋转/宽高比/去隔行.
  ///
  /// Video processing — brightness, contrast, saturation, hue, rotation,
  /// aspect ratio, deinterlace.
  VideoProcessingService? _videoProcessing;

  VideoProcessingService get videoProcessing => _videoProcessing!;

  /// 播放列表协调器 — 队列视图/断点/持久化 (v0.0.5).
  ///
  /// Playlist coordinator — queue view, resume breakpoints, persistence.
  PlaylistCoordinator? _playlistCoordinator;

  PlaylistCoordinator get playlistCoordinator => _playlistCoordinator!;

  /// 应用偏好编排服务 (v0.0.6) — 设置持久化 + 断点开关持有.
  ///
  /// App settings orchestration — persisted preferences + resume switch.
  AppSettingsService? _settings;

  AppSettingsService get settings => _settings!;

  /// Win32 窗口桥接服务.
  ///
  /// Win32 window bridge service.
  final WindowService windowService;

  /// mpv_kit 引擎实例 — UI 视频面 ([MpvVideo]) 与控制层端口的取材处.
  ///
  /// 测试注入 fake 引擎时为 null (UI 走 videoSurfaceBuilder 测试缝).
  MpvKitEngine? get mpvKitEngine => _mpvKitEngine;
  MpvKitEngine? _mpvKitEngine;

  bool _initialized = false;
  bool _disposed = false;
  bool _engineCreated = false;
  bool _controllerCreated = false;
  bool _videoProcessingCreated = false;
  bool _playlistCoordinatorCreated = false;
  Future<void>? _initOperation;

  /// F7 readiness 门 (FE-RESP-01 attach 前命令门禁) — 惰性 Completer:
  /// [_initOnce] 成功路径完成 / 失败路径以错误完成 (让排队方优雅退出).
  ///
  /// 惰性 = init 前 [whenReady] 不完成; 成功前多次取 [whenReady] 返回同一
  /// Future (重复调用同一完成态, 幂等).
  final Completer<void> _readyCompleter = Completer<void>();

  /// 服务图是否已就绪 — `_initialized` 直读 (init 成功完成即 true).
  ///
  /// F7 门禁判定面: 未就绪时 UI 命令入口不得触达 `_engine!`/`_controller!`
  /// 等 bang getter (T-10-01 崩溃面), 须先排队待 [whenReady].
  bool get isReady => _initialized;

  /// 就绪 Future — init 成功后完成; init 失败以错误完成.
  ///
  /// 排队方约定: `whenReady.then(..., onError: ...)` — 失败路径收到 init
  /// 原始错误, 据此清空待处理意图 (成功路径恰分发一次).
  Future<void> get whenReady => _readyCompleter.future;

  /// 关窗持久化监听摘除函数 (v0.0.6.2) — init 时注册 flushForExit,
  /// dispose 时先摘除 (借用规则: notifier 持有者销毁前解除窗口回调).
  void Function()? _removeClosingListener;

  /// 初始化所有播放服务.
  ///
  /// Initialization order (F8 FE-RESP-02 — 设置初始化与 attachVideo 并行):
  /// 1. MemoryMonitor using the logger initialized by the composition root
  /// 2. Engine + videoProcessing (同步廉价构造) + 设置初始化启动 (不 await)
  /// 3. attachVideo — 与设置盘 I/O 重叠执行
  /// 4. join 设置初始化 → controller → coordinator (resumeEnabled 已持久值)
  Future<void> init() {
    if (_disposed) return Future<void>.value();
    if (_initialized) return Future<void>.value();
    return _initOperation ??= _initOnce();
  }

  Future<void> _initOnce() async {
    // F8 (FE-RESP-02) — 在途设置初始化 Future 引用: 启动处立即挂日志型
    // 容纳 (W2), 覆盖同步失败 (join 前无监听窗口) 与「attachVideo 先失败
    // 上抛、在途设置 Future 滞后失败」两种 unhandled 形态 → 零 unhandled。
    Future<void>? settingsInitialize;
    try {
      // Release 构建不构造 MemoryMonitor：快照数据唯一运行时消费方是
      // DebugExporter（debug 快捷键导出），release 下无消费者，30s 定时器
      // 只产生 RSS 读取与日志噪音。DebugExporter 侧以 isInitialized 探针守卫。
      if (!kReleaseMode) {
        final memoryMonitor = MemoryMonitor(
          rssProvider: const ProcessInfoRssProvider(),
          clock: const SystemClock(),
          logger: KernelLoggerImpl.I,
          // G5 缓存统计 — imageCache 条数/字节 + 缩略图 LRU 长度（Dart 侧
          // 缓存 vs mpv 缓冲占比归因面）；只读、非 Release 门内、随 30s 周期
          // tick 一次性读取。cacheLength 为诊断只读访问器（@visibleForTesting
          // 标注沿测试缝先例；此处为 G5 约定的生产读取面，ignore 为有据豁免，
          // 缓存文件零改动）。
          cacheStats: () => {
            'imageCacheCount': PaintingBinding.instance.imageCache.currentSize,
            'imageCacheBytes':
                PaintingBinding.instance.imageCache.currentSizeBytes,
            // ignore: invalid_use_of_visible_for_testing_member
            'thumbnailLruLength': ThumbnailService.cacheLength,
          },
        );
        MemoryMonitor.init(memoryMonitor);
        // G1 稳态采样器 — 常驻 60s 滚动窗 FrameTiming 聚合（稳态 jank30 与
        // raster 分位基线采集面），Release 门内构造、dispose 对称摘除。
        _frameSampler = SteadyStateFrameSampler(logger: KernelLoggerImpl.I);
      }

      _throwIfDisposed();
      final dependencies = _testingDependencies;
      _engine = dependencies?.engineFactory() ?? MpvKitEngine();
      _mpvKitEngine = switch (_engine) {
        final MpvKitEngine mpvKitEngine => mpvKitEngine,
        _ => null,
      };
      _engineCreated = true;

      _throwIfDisposed();
      // F8 (FE-RESP-02) 并行化前置 — videoProcessing 构造同步廉价且只依赖
      // engine 引用, 提前到设置构造之前 (设置构造依赖其实例)。
      final videoProcessing = VideoProcessingService(engine);
      _videoProcessing = videoProcessing;
      _videoProcessingCreated = true;

      _throwIfDisposed();
      // v0.0.6: 偏好回放先于 controller/coordinator — 后者构造时
      // resumeEnabled 已是持久值 (依赖单向: settings 只依赖 engine/videoProcessing).
      // 防录屏 apply/重放走 windowService 桥 (D4) — 生产时序上本容器在
      // 组合根 WindowService.init() 之后才创建, bridge-dep 重放天然晚于绑定.
      // F8 并行化 (inventory 判定: 设置初始化只依赖 engine 对象引用与 store,
      // 不依赖 attachVideo 产物) — 构造后立即启动异步初始化, 与下方
      // attachVideo 重叠执行, 消除设置盘 I/O 对 attach 的串行等待;
      // join 于 PlaylistCoordinator 构造前 (resumeEnabled 届时已是持久值)。
      // 会话内轨道偏好先于设置服务构造 — 设置的字幕延迟写通道把它作为
      // 镜像接收方 (换片恢复不再回放更早的快捷键值), 控制器复用同一实例。
      final trackPreference = TrackPreferenceService(engine);
      final settingsFactory = dependencies?.settingsFactory;
      _settings = settingsFactory != null
          ? settingsFactory(engine, videoProcessing)
          : AppSettingsService(
              engine: engine,
              videoProcessing: videoProcessing,
              store: AppSettingsStore(),
              windowService: windowService,
              onSubtitleDelayChanged: trackPreference.recordSubtitleDelay,
            );
      settingsInitialize = _settings!.initialize();
      // W2 错误容纳 — 启动即挂日志型监听: 设置初始化若同步失败, join 前存在
      // 无监听窗口 (attach await 让出微任务队列) → unhandled async error;
      // 错误多路投递 — join await 与本监听各自收到一次, 两处均视为已处理。
      // 滞后失败 (本容器 catch/回滚后才完成) 亦由此监听消化, 只记 warn
      // 保留可观测面, 不以 unhandled 形态逸出。
      unawaited(
        settingsInitialize.catchError((Object settingsError) {
          KernelLogger.I.w(
            '[PlayerServices] settings init failed',
            context: <String, Object?>{'error': '$settingsError'},
          );
        }),
      );

      // 视频渲染上下文异步创建 (Vulkan 零拷贝, 失败回退软件); 失败走
      // 下方统一清理路径, 由 PlayerFeature 呈现初始化错误.
      // F8 — 设置初始化已先行启动 (上方), 本步等待与设置盘 I/O 并行;
      // 测试缝注入时替换该步以记录时点 (fake 引擎无 MpvKit 实体)。
      final attachStep = dependencies?.attachVideoStep;
      if (attachStep != null) {
        await attachStep();
      } else {
        await _mpvKitEngine?.attachVideo();
      }

      // 内存治理锚点 (v0.0.9, debug/profile) — 播放状态每次变化即时采样
      // RSS 并带状态名入日志, 切曲 +60MB 阶梯可直接归因到具体状态事件。
      if (!kReleaseMode) {
        _engineStateListener = () {
          if (MemoryMonitor.isInitialized) {
            MemoryMonitor.I.sampleNow('state:${_engine?.state.value.name}');
          }
        };
        _engine?.state.addListener(_engineStateListener!);
        // G5 模式切换锚点 — 窗口模式每次变化即时采样 RSS 并带模式名入日志
        // (沿上方 state: 锚点先例; 模式切换低频事件不加节流)。window_bridge
        // 零改动 — 监听只在 player_services 侧挂/摘, dispose 对称解除。
        _modeAnchorListener = () {
          if (MemoryMonitor.isInitialized) {
            MemoryMonitor.I.sampleNow('mode:${windowService.mode.value.name}');
          }
        };
        windowService.mode.addListener(_modeAnchorListener!);
      }

      _throwIfDisposed();
      // F8 join — attachVideo 完成后等待设置初始化完成; 二者全部完成后才
      // 构造 controller/coordinator。失败与串行版一致: 同一 try 块, 走下方
      // 统一回滚并 rethrow 原始错误。
      await settingsInitialize;

      _throwIfDisposed();
      _playerErrorBridge = PlayerErrorReportBridge(
        engine: engine,
        reporter: dependencies?.reporter ?? ErrorReporterImpl.I,
        currentMediaPath: () => _controller?.currentPath.value,
      );
      // 外挂字幕自动检测 + 会话内轨道偏好恢复: 二者无外部 I/O 依赖
      // (偏好仅存于会话内存, UI 经 controller.trackPreferenceService 记录),
      // 只持有 engine 引用 — 无需 dispose, 随 controller 一并被丢弃.
      _controller = PlaybackController(
        engine: engine,
        onError: _playerErrorBridge?.reportControllerError,
        subtitleService: SubtitleService(engine),
        trackPreferenceService: trackPreference,
      );
      _controllerCreated = true;

      _throwIfDisposed();
      _playlistCoordinator = PlaylistCoordinator(
        engine: engine,
        store: PlaylistStore(),
        resumeEnabled: _settings!.resumeEnabled,
      );
      _playlistCoordinatorCreated = true;
      // v0.0.6.2: 退出前断点落盘 — 注册到窗口关窗链 (第 2.5 步被 await),
      // 消除"最后一次切曲后 5s 节流窗口内强杀进程"的断点缝隙.
      // 闭包判空而非 `!` — dispose 置空 coordinator 后残留触发不得崩.
      _removeClosingListener = windowService.addClosingListener(() async {
        final coordinator = _playlistCoordinator;
        final settings = _settings;
        await Future.wait<void>([
          if (settings != null) settings.flushForExit(),
          if (coordinator != null) coordinator.flushForExit(),
        ]);
      });
      // F7 readiness 缝 (test-only) — 生产恒 null 零时序影响; widget 测试
      // 经此构造 pre-ready 窗口锁门禁排队行为 (readinessBarrier 注入先例 =
      // engineFactory 同款协作对象).
      final barrier = dependencies?.readinessBarrier;
      if (barrier != null) {
        await barrier;
      }
      _initialized = true;
      _readyCompleter.complete();
    } catch (error, stackTrace) {
      // Cleanup must be best-effort: a failure in one disposer must not mask
      // the initialization error or prevent dependent resources from closing.
      _disposeCreatedResources();
      _settings = null;
      _videoProcessing = null;
      _controller = null;
      _engine = null;
      _mpvKitEngine = null;
      // F7 失败路径 — whenReady 以 init 原始错误完成 (排队方优雅退出清空
      // 待处理意图); .ignore() 兜底无监听者情形防 zone 未处理错误,
      // 后续真实监听者仍各自收到该错误.
      if (!_readyCompleter.isCompleted) {
        _readyCompleter.completeError(error, stackTrace);
        _readyCompleter.future.ignore();
      }
      rethrow;
    } finally {
      _initOperation = null;
    }
  }

  void _throwIfDisposed() {
    if (_disposed) throw StateError('PlayerServices disposed during init');
  }

  void _disposeCreatedResources() {
    // 先摘关窗监听 — coordinator/notifier 即将销毁, 关窗链不得再触发其
    // flushForExit (借用规则: 借用方销毁前解除对被借方的回调引用).
    _removeClosingListener?.call();
    _removeClosingListener = null;
    // 摘内存锚点监听 — engine 即将销毁, 不得再触发采样。
    if (_engineStateListener != null) {
      _engine?.state.removeListener(_engineStateListener!);
      _engineStateListener = null;
    }
    // 摘模式锚点监听 — windowService 为组合根借入依赖 (notifier 生命周期更长),
    // 但保持借用规则: 借用方销毁前解除回调引用 (G5, 与上方挂载对称)。
    if (_modeAnchorListener != null) {
      windowService.mode.removeListener(_modeAnchorListener!);
      _modeAnchorListener = null;
    }
    if (_videoProcessingCreated) _disposeSafely(_videoProcessing?.dispose);
    // Detach diagnostics before disposing either notifier owner or callback user.
    _disposeSafely(_playerErrorBridge?.dispose);
    _playerErrorBridge = null;
    if (_playlistCoordinatorCreated) {
      _disposeSafely(_playlistCoordinator?.dispose);
    }
    _playlistCoordinator = null;
    // settings 在 coordinator 之后释放 (coordinator 借用其 resumeEnabled
    // notifier; dispose 需先解除借用方再释放 notifier 持有者).
    _disposeSafely(_settings?.dispose);
    _settings = null;
    if (_controllerCreated) _disposeSafely(_controller?.dispose);
    if (_engineCreated) _disposeSafely(_engine?.dispose);
    // 摘稳态采样 callback — 与非 Release 块构造对称 (G1)。
    _frameSampler?.dispose();
    _frameSampler = null;
    MemoryMonitor.disposeStatic();
    _videoProcessingCreated = false;
    _playlistCoordinatorCreated = false;
    _controllerCreated = false;
    _engineCreated = false;
  }

  void _disposeSafely(void Function()? disposer) {
    if (disposer == null) return;
    try {
      disposer();
    } on Object catch (_) {
      // Preserve the original init failure while continuing reverse cleanup.
    }
  }

  /// 释放所有服务资源.
  ///
  /// Disposes all services in reverse init order
  /// (window → videoProcessing → controller → engine),
  /// ensuring dependents are released before their dependencies.
  /// Each dispose is idempotent (safe to call multiple times).
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // The in-flight init observes this flag after each await and rolls back
    // resources before publishing a ready service. dispose remains synchronous
    // to preserve the existing composition-root contract.
    // WindowService is borrowed from the composition root; PlayerServices must
    // never dispose a dependency it did not create. If init is awaiting an
    // async dependency, let its catch/finally path perform rollback so dispose
    // cannot race the same resource teardown.
    if (_initOperation == null) {
      _disposeCreatedResources();
    }
  }
}

/// Test-only construction collaborators for lifecycle behavior without libmpv.
@visibleForTesting
final class PlayerServicesDependencies {
  /// Creates test dependencies while preserving production defaults by omission.
  const PlayerServicesDependencies({
    required this.engineFactory,
    required this.reporter,
    this.readinessBarrier,
    this.settingsFactory,
    this.attachVideoStep,
  });

  /// Creates the project-owned [MediaEngine] substitute.
  final MediaEngine Function() engineFactory;

  /// Receives diagnostics from the one owned bridge.
  final ErrorReporter reporter;

  /// Test-only readiness barrier — 挂起 [_initOnce] 于 `_initialized` 置位前,
  /// 供 widget 测试构造 pre-ready 窗口锁 F7 门禁排队行为; 生产恒 null
  /// (`await` 不执行, 零时序影响).
  final Future<void>? readinessBarrier;

  /// Test-only 设置服务工厂 — 生产恒 null (容器内以真实 [AppSettingsStore]
  /// 构造 [AppSettingsService]); 注入时替换构造 (fake 服务覆写 initialize
  /// 带可控延迟/失败钩子 — F8 并行时序锁的观察面, 沿 engineFactory 先例)。
  final AppSettingsService Function(
    MediaEngine engine,
    VideoProcessingService videoProcessing,
  )?
  settingsFactory;

  /// Test-only attach 步缝 — 生产恒 null (init 链直调 MpvKit 的视频输出
  /// attach); 注入时替换该步 (记录时点 + 可控延迟钩子 — F8 并行时序锁的
  /// attachVideo 完成观察面, fake 引擎侧无 MpvKit 实体, 沿 readinessBarrier
  /// 先例)。
  final Future<void> Function()? attachVideoStep;
}
