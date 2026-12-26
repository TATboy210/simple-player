/// 模块级概览：播放器功能组件 — MVVM 架构的 View 层
///
/// 本文件是 MVVM 模式中的 View 层，负责：
/// 1. 持有 [PlayerServices] 实例（DI 容器），管理其生命周期
/// 2. 管理 UI 状态：ready（初始化完成）、error（错误状态）、
///    dragHovering（拖拽悬停）、customBindings（自定义快捷键）
/// 3. 提供业务回调：文件选择与单文件拖放
/// 4. 组合 [PlayerScreen] —— 实际的播放器 UI
///
/// 与 [PlayerViewModel] 的区别：
/// - PlayerFeature 是 StatefulWidget，直接参与 Widget 树，持有 BuildContext
/// - PlayerViewModel 是 ChangeNotifier，不涉及 BuildContext，可独立测试
/// - 本文件同时承担 View 和部分 ViewModel 职责（历史遗留，后续重构目标）
///
/// 架构位置：App → **PlayerFeature** → PlayerScreen（启动链两层直挂，见 app.dart）
/// 依赖链：PlayerFeature → PlayerServices → PlaybackController → MpvKitEngine
library;

import 'dart:async' show unawaited;

import 'package:material_ui/material_ui.dart';

import '../../kernel/window_bridge/service/window_service.dart';
import '../../kernel/diagnostics/kernel_logger.dart';
import '../../kernel/lifecycle/single_instance_adapter.dart';
import '../../kernel/diagnostics/startup_timeline.dart';
import '../../kernel/engine/engine_state.dart';
import '../../kernel/player_services.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/theme/tokens.dart';
import '../../ui/dialogs/settings/settings_panel.dart';
import '../../ui/player/player_screen.dart';
import '../../ui/shared/empty_state.dart';
import 'file_picker_coordinator.dart';
import 'native_file_dialog_adapters.dart';
import 'taskbar_progress_controller.dart';

/// 播放器功能组件 — UI 状态管理 + PlayerScreen 组合
///
/// 作为 MVVM 的 View 层，[PlayerFeature] 负责：
/// - 创建并持有 [PlayerServices]（服务容器）
/// - 管理 UI 级状态：初始化就绪、错误信息、拖拽悬停、自定义快捷键
/// - 提供文件选择与单文件拖放回调
/// - 在初始化完成后组合渲染 [PlayerScreen]
///
/// 需要 MaterialApp 级 [BuildContext] 的回调（设置面板、右键菜单）
/// 由上层 App 通过构造函数传入，避免 PlayerFeature 对全局 context 的直接依赖。
class PlayerFeature extends StatefulWidget {
  /// 启动计时器 — 服务初始化完成后由本组件打点并输出 Timeline 日志。
  final StartupTimeline startupTimeline;

  /// Win32 窗口桥接服务，用于全屏/窗口控制等原生操作
  final WindowService windowService;

  /// Test-only 依赖缝 — 透传 [PlayerServicesDependencies]（沿
  /// PlayerServices testingDependencies 先例）：引擎工厂注入让 widget 测试
  /// 在无 libmpv 下泵真实 PlayerFeature（F7 延后时序 + 门禁行为锁）。
  /// 生产默认 null，构造链零变化。
  // 跨库类型标注 use（kernel 测试缝类型经 features 层透传）— 有据豁免:
  // ignore: invalid_use_of_visible_for_testing_member
  // （沿 ThumbnailService.cacheLength 生产读取面同款 ignore 先例）。
  @visibleForTesting
  // ignore: invalid_use_of_visible_for_testing_member
  final PlayerServicesDependencies? testingDependencies;

  /// Test-only 文件选择器缝 — pre-ready 门禁行为锁注入 fake picker；
  /// 生产默认 null（原生 FilePickerMediaGateway）。
  @visibleForTesting
  final FilePickerGateway? testFilePickerGateway;

  /// Test-only 渲染面缝 — FakeEngine 注入时 [PlayerServices.mpvKitEngine]
  /// 为 null，PlayerScreen 断言要求测试渲染面（PlayerScreen.videoSurfaceBuilder
  /// 同款先例）；生产默认 null（真实 MpvVideo 纹理面）。
  @visibleForTesting
  final Widget Function()? testVideoSurfaceBuilder;

  const PlayerFeature({
    super.key,
    required this.startupTimeline,
    required this.windowService,
    this.testingDependencies,
    this.testFilePickerGateway,
    this.testVideoSurfaceBuilder,
  });

  @override
  State<PlayerFeature> createState() => _PlayerFeatureState();
}

class _PlayerFeatureState extends State<PlayerFeature> {
  /// 服务容器，持有 engine/controller/videoProcessing 等播放服务
  late final PlayerServices _services;

  /// 单开系统文件选择器会话及其 attention 协调器。
  late final FilePickerCoordinator _filePickerCoordinator;

  /// 任务栏进度控制器（12-02 D-02）— init 成功后创建（引擎通知器同源
  /// 直订），dispose 收口置 none 不留脏进度。
  TaskbarProgressController? _taskbarProgress;

  /// 设置面板控制器 — 由组合根构造，传入 PlayerScreen 挂载覆盖层壳（D-02）

  /// 初始化是否完成（控制 build 渲染：未就绪时显示空 widget）
  bool _ready = false;

  /// 初始化是否出错（显示错误状态 UI）
  bool _error = false;

  /// 错误信息文本（显示在错误状态 UI 中）
  String _errorMessage = '';

  /// 文件拖拽悬停状态源（v0.0.9 P0-2）— 替代旧 bool+setState 路径。
  ///
  /// hover 翻转直写 notifier，EmptyState 经 listenable 自驱动画，
  /// **不触发 PlayerFeature.setState** — 否则每次拖入悬停都会重建整棵
  /// PlayerScreen 子树（新 PlayerScreen/EmptyState/闭包链，见
  /// _buildPlayerScreen）。
  final ValueNotifier<bool> _dragHovering = ValueNotifier<bool>(false);

  /// 空置态实例缓存 — hover 改经 listenable 驱动后 EmptyState 的参数
  /// 全部生命周期稳定（notifier/tear-off 闭包），实例可恒定 identity
  /// （同 _settingsBundle 先例：每次 build 新建会侵蚀子树缓存）。
  /// fadeInOnMount: true — post-ready 换订时居中内容挂载即经
  /// Tokens.durationFade (400ms, Curves.easeOut) 统一淡入，与极光壳平滑衔接。
  late final EmptyState _emptyState = EmptyState(
    onOpenFile: () => unawaited(_openFile()),
    dragHoveringListenable: _dragHovering,
    engineState: _services.engine.state,
    fadeInOnMount: true,
  );

  /// F10 渐进壳实例 — 未就绪期挂载（pre-ready 渐进挂载，纯极光壳：
  /// 仅渲染 AuroraBackground，无品牌文字/打开按钮/拖拽提示）。与 post-ready
  /// 真源 [_emptyState] 双实例策略：壳实例 engineState 置 null（壳期引擎
  /// 安全 — 不触引擎 bang 读法；Aurora ticker 壳期常驱仅启动数秒，可接受）。
  /// late final + 全生命周期稳定参数 — 实例恒定 identity（同 [_emptyState]
  /// 注释纪律），壳期内 build 重建不侵蚀子树缓存。
  late final EmptyState _progressiveShell = const EmptyState(
    engineState: null,
    shellMode: true,
  );

  /// F7 attach 前命令门禁 — pre-ready 待处理意图单槽（latest-wins）。
  ///
  /// wave 1 为结构护航（T-10-01：`_engine!`/`_controller!` bang 崩溃面
  /// 零触达）；wave 2 F10 起渐进壳首帧即可交互，壳的打开按钮经本门禁
  /// 成为用户可达路径（T-10-03 mitigation）。
  /// 后到意图覆盖前到意图（沿 coordinator「用户恢复前拖入文件快照让位」
  /// 语义），ready 后恰分发一次；init 失败清空待处理意图走既有错误 UI。
  _PendingMediaCommand? _pendingMediaCommand;

  /// 内置快捷键映射，移除用户设置后不再从磁盘读取。
  static const Map<String, String> _customBindings = {};

  @override
  void initState() {
    super.initState();
    // 创建服务容器（同步构造），然后异步初始化
    _services = PlayerServices(
      windowService: widget.windowService,
      testingDependencies: widget.testingDependencies,
    );
    _filePickerCoordinator = FilePickerCoordinator(
      picker: widget.testFilePickerGateway ?? const FilePickerMediaGateway(),
      attention: const MethodChannelFilePickerAttention(),
      openAndPlay: (path) async {
        await _services.controller.openAndPlay(path);
      },
    );
    // 二次启动路由挂接（12-02 D-03）— 注册外部路径投递缝（routeExternal-
    // Paths）。位置约束：必须在 _services 构造之后——hub pending 单槽的
    // 注册冲刷是同步直投（routeExternalPaths → _onFilesDropped →
    // _services.isReady 门禁），_services 未初始化时冲刷即
    // LateInitializationError（早投递行为锁测试实证）。早于本注册到达的
    // hub pending 在此冲刷恰一次（latest-wins），feature 自身 pre-ready
    // 门禁（_PendingMediaCommand 单槽）继续兜引擎未就绪窗口，双层缓冲
    // 语义一致。
    SecondInstanceRouteHub.registerPlayPathsSink(routeExternalPaths);
    _init();
    // G4 首内容帧锚（F10 触发点前移）— 渐进壳首帧即打点。post-frame 只进
    // 诊断面，零 UI/时序副作用；语义「首个非空壳内容帧」不变（壳为纯极光
    // 背景），触发点从 _ready 置位帧提前到壳帧，口径为 **壳帧**。真实内容帧
    // 口径另由 ready 块的 contentReady 锚承载（同口径对照锚）；输出触发在
    // startup_timeline 侧（B1：锚齐才输出，壳帧先到不产生带 null 字段的记录）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.startupTimeline.anchor(StartupTimeline.phaseFirstContentFrame);
    });
  }

  /// 异步初始化播放器服务
  ///
  /// 初始化序列：
  /// 1. 等待首帧栅格化（F7 / FE-RESP-01 — 引擎构造移出首帧关键路径）
  /// 2. 调用 PlayerServices.init() — 初始化引擎、控制器与视频处理服务
  /// 3. 恢复播放列表 (v0.0.5) — 从磁盘读队列/断点/模式, 不装载不自动播
  /// 4. 打点 playerInit 并输出启动 Timeline 日志
  ///
  /// 错误处理：任何步骤失败都会捕获异常，设置 _error 状态显示错误 UI，
  /// 不会向上传播导致 App 崩溃。使用 Stopwatch 记录初始化耗时用于性能分析。
  Future<void> _init() async {
    final sw = Stopwatch()..start();
    try {
      // F7 (FE-RESP-01) — 引擎构造移出首帧关键路径: 本函数同步前缀止于
      // endOfFrame 等待, libmpv DLL 加载 + mpv_initialize + attachVideo 整段
      // 落到首帧栅格化之后（此前 initState 同步构造 = 启动最大单墙）。
      // startup_timeline 打点 API 零改动（schemaVersion 1 守恒）。
      await WidgetsBinding.instance.endOfFrame;
      // 打点细化 (v0.0.9 P1) — playerServices 段独立可观测, 此前
      // 粗粒度 playerInit 无法区分慢在 engine/settings 哪一步.
      widget.startupTimeline.mark(StartupTimeline.phasePlayerServices);
      await _services.init();
      // 任务栏进度接线（12-02 D-02）— init 成功后引擎存在（F7 门禁保证
      // _engine! bang 安全）；与 ProgressBar 同源的引擎 ValueNotifier 直订
      // （不复制 F4 监听结构），sink 经 windowService 端口透传（零 nativeapi
      // import——本文件只 import 项目内端口类型）。
      _taskbarProgress = TaskbarProgressController(
        positionMs: _services.engine.position,
        durationMs: _services.engine.duration,
        mediaState: _services.engine.state,
        sink: widget.windowService.setTaskbarProgress,
      );
      // 恢复移出启动关键路径 (v0.0.9 P1) — restore 语义"不装载不自动
      // 播", 空置页无需等待磁盘 JSON; Coordinator 内置引擎队列非空
      // 守卫, 用户在恢复完成前已拖入文件时快照自动让位.
      widget.startupTimeline.mark(StartupTimeline.phaseRestoreDispatch);
      unawaited(_services.playlistCoordinator.restoreFromDisk());
    } on Object catch (e, stackTrace) {
      // 刻意接 Object（含 Error）: 与 main.dart 组合根同口径 — init 任何失败都
      // 必须落到可见的兜底页, 否则 Error 逸出后界面永远停在未就绪态且无提示.
      KernelLogger.I.e(
        '[PlayerFeature] init failed: $e',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() {
          _error = true;
          _errorMessage = '$e';
        });
      }
      return;
    }
    KernelLogger.I.d(
      '[PlayerFeature] init completed in ${sw.elapsedMilliseconds}ms',
    );
    // 启动时序收尾 — playerInit 打点后输出整条 Timeline 日志（幂等）。
    widget.startupTimeline.mark(StartupTimeline.phasePlayerInit);
    widget.startupTimeline.ready();
    if (mounted) {
      setState(() => _ready = true);
      // G4 contentReady 锚（F10 additive，B1-2）— _ready 置位后的首帧 =
      // 真实内容帧（post-ready 真源实例挂载），与 FE-BASELINE 真实内容帧
      // 口径同口径对照；firstContentFrame（壳帧口径）与本锚差值即
      // 「壳 → 真实内容」段。post-frame 打点只进诊断面，零 UI/时序副作用；
      // 锚点走 StartupTimeline 独立锚点时钟（ready() 已停既有停表 — 禁复用
      // 已停表，锚点时钟 ready 后仍递增）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.startupTimeline.anchor(StartupTimeline.phaseContentReady);
      });
    }
  }

  /// 拖拽悬停翻转入口 — tear-off 引用（identity 稳定），直写 notifier。
  ///
  /// 不 setState：EmptyState 经 listenable 自驱动画，上层零重建。
  void _onDragHoverChanged(bool hovering) => _dragHovering.value = hovering;

  /// 打开媒体文件选择器，或在选择器已显示时请求其获得 attention。
  ///
  /// 选择、路径过滤与顺序播放由 [FilePickerCoordinator] 统一处理，确保按钮和
  /// 快捷键触发同一单开会话语义。
  /// F7 门禁：未就绪时意图入单槽排队（latest-wins），ready 后分发。
  Future<void> _openFile() {
    if (!_services.isReady) {
      _queuePendingMediaCommand(
        const _PendingMediaCommand(_PendingMediaCommandKind.openFile),
      );
      return Future<void>.value();
    }
    _pendingMediaCommand = null; // 直达分发让更早的排队意图让位（latest-wins）
    return _filePickerCoordinator.open();
  }

  /// 处理文件拖放事件 (v0.0.5 队列语义).
  ///
  /// 单文件 → [PlaybackController.openAndPlay] (自动装载同目录队列);
  /// 多文件 → 按拖入顺序整体装载队列并从第一个起播。路径安全校验统一
  /// 由引擎装载前各层执行 (多文件路径交引擎镜像, 单文件走 controller 安检)。
  /// F7 门禁：单文件分支未就绪时排队，多文件分支在 _openDroppedQueue 门禁。
  void _onFilesDropped(List<String> paths) {
    if (paths.isEmpty) return;
    if (paths.length == 1) {
      if (!_services.isReady) {
        _queuePendingMediaCommand(
          _PendingMediaCommand(_PendingMediaCommandKind.playFile, paths),
        );
        return;
      }
      _pendingMediaCommand = null; // 直达分发让更早的排队意图让位
      unawaited(_services.controller.openAndPlay(paths.first));
      return;
    }
    unawaited(_openDroppedQueue(paths));
  }

  /// 多文件拖入 → 整体装载队列 (替换语义), 从第一个起播.
  /// F7 门禁：未就绪时意图入单槽排队（latest-wins），ready 后分发。
  Future<void> _openDroppedQueue(List<String> paths) async {
    if (!_services.isReady) {
      _queuePendingMediaCommand(
        _PendingMediaCommand(_PendingMediaCommandKind.openQueue, paths),
      );
      return;
    }
    _pendingMediaCommand = null; // 直达分发让更早的排队意图让位
    final engine = _services.engine;
    final result = await engine.openPlaylist(paths, startIndex: 0);
    switch (result) {
      case OpenSuccess():
        engine.play();
      case OpenError(:final error):
        _services.controller.onError?.call(error);
      case OpenSuperseded():
        break;
    }
  }

  /// F7 门禁排队 — 记录待处理意图并挂 whenReady 分发回调。
  ///
  /// 单槽 latest-wins：新意图直接覆盖 `_pendingMediaCommand`；whenReady 完成
  /// 后各回调按注册序取槽，非空者分发并清槽（恰好一次）；空槽者静默退出。
  /// init 失败（whenReady 以错误完成）→ 清空待处理意图，错误 UI 已由
  /// _init 的 catch 呈现，排队方优雅退出。
  void _queuePendingMediaCommand(_PendingMediaCommand command) {
    _pendingMediaCommand = command;
    unawaited(
      _services.whenReady.then(
        (_) {
          if (!mounted) return;
          final pending = _pendingMediaCommand;
          if (pending == null) return;
          _pendingMediaCommand = null;
          _dispatchPendingMediaCommand(pending);
        },
        onError: (Object error) {
          // init 失败: 清空待处理意图（既有错误 UI 已呈现, 零分发）
          _pendingMediaCommand = null;
        },
      ),
    );
  }

  /// F7 门禁分发 — 复用三个命令入口（此时 isReady 恒 true, 直达分支）。
  void _dispatchPendingMediaCommand(_PendingMediaCommand command) {
    switch (command.kind) {
      case _PendingMediaCommandKind.openFile:
        unawaited(_openFile());
      case _PendingMediaCommandKind.playFile:
        unawaited(_services.controller.openAndPlay(command.paths!.single));
      case _PendingMediaCommandKind.openQueue:
        unawaited(_openDroppedQueue(command.paths!));
    }
  }

  /// Test-only 门禁触发面 — wave 1 pre-ready 无交互面（build 返回空壳），
  /// 结构护航行为锁经本缝直触发命令入口（生产路径零改动；wave 2 F10 挂载
  /// 可交互壳后门禁经既有 UI 回调自然触达）。
  @visibleForTesting
  Future<void> debugOpenFile() => _openFile();

  /// Test-only 门禁触发面 — 拖放入口直触发（同上）。
  @visibleForTesting
  void debugFilesDropped(List<String> paths) => routeExternalPaths(paths);

  /// 外部路径入播公开缝 — 二次启动白名单参数投递面（12-02 D-03）。
  ///
  /// 由 [SecondInstanceRouteHub.registerPlayPathsSink] 在 initState 挂接；
  /// 语义与拖入完全同路径（_onFilesDropped：PathValidator 缝内双门一致性
  /// 再过滤无害 + F7 pre-ready 单槽 pending 兜底）。debugFilesDropped 同形
  /// 提升为本正式公开方法，别名保留（零行为变更，12-02 计划授权命名自主）。
  void routeExternalPaths(List<String> paths) => _onFilesDropped(paths);

  @override
  void dispose() {
    SecondInstanceRouteHub.unregisterPlayPathsSink(routeExternalPaths);
    _taskbarProgress?.dispose();
    _filePickerCoordinator.dispose();
    _services.dispose();
    _dragHovering.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error) return _buildErrorState(context);
    // F10 渐进挂载 — 未就绪分支挂纯极光渐进壳（AuroraBackground only），
    // 窗口出现即有极光呼吸背景；壳实例 engineState 为 null（壳期引擎安全），
    // ready 后换订为淡入的 post-ready 真源 [_emptyState]。
    if (!_ready) return _progressiveShell;
    return _buildPlayerScreen();
  }

  /// 构建错误状态 UI — 显示错误图标、本地化错误标题和详细错误信息
  Widget _buildErrorState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.error_outline,
            color: Tokens.fallbackIconColor,
            size: Tokens.fallbackIconSize,
          ),
          const SizedBox(height: Tokens.spLg),
          Text(
            AppLocalizations.of(context).playerInitFailed,
            style: const TextStyle(
              color: Tokens.fallbackTextColor,
              fontSize: Tokens.fontSubtitle,
            ),
          ),
          const SizedBox(height: Tokens.spSm),
          Text(
            _errorMessage,
            style: const TextStyle(
              color: Tokens.fallbackDetailColor,
              fontSize: Tokens.fontCaption,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  /// 设置服务包缓存 (v0.0.8.2 审查 MEDIUM-1) — 每次 build 新建实例会让
  /// SettingsPanel 的 services identity 失效比较恒不等, 侵蚀其内容层
  /// 子树缓存（拖拽悬停等日常 setState 即触发重建）。成员来自
  /// late final 的 _services（应用生命周期稳定），构造一次即可。
  SettingsServicesBundle? _settingsBundle;

  /// 构建播放器主界面，将单文件播放服务注入 [PlayerScreen]。
  Widget _buildPlayerScreen() {
    final engine = _services.engine;

    return PlayerScreen(
      engine: engine,
      mpvKitEngine: _services.mpvKitEngine,
      controller: _services.controller,
      playlistCoordinator: _services.playlistCoordinator,
      // v0.0.6: 设置页服务注入 — video/audio 分区 + 断点续播开关启用.
      settingsServices: _settingsBundle ??= SettingsServicesBundle(
        videoProcessing: _services.videoProcessing,
        settings: _services.settings,
        // 换片信号（队列代数，单通知点）— 视频页据此让待发值过期.
        queueRevision: _services.engine.queueRevision,
        hwdecCurrent: _services.engine.hwdecCurrent,
        deinterlaceActive: _services.engine.deinterlaceActive,
      ),
      customBindings: _customBindings,
      windowService: _services.windowService,
      // Test-only 渲染面缝透传 — FakeEngine 下 mpvKitEngine 为 null,
      // PlayerScreen 断言要求测试渲染面 (生产恒 null, 真实 MpvVideo 纹理面).
      videoSurfaceBuilder: widget.testVideoSurfaceBuilder,
      onOpenFile: () => unawaited(_openFile()),
      onFilesDropped: _onFilesDropped,
      // hover 直写 notifier（不 setState）— PlayerFeature.build 仅在
      // _ready/_error 翻转时运行，拖拽悬停零上层重建。
      onDragHoverChanged: _onDragHoverChanged,
      emptyState: _emptyState,
    );
  }
}

/// F7 attach 前命令门禁 — 待处理媒体命令意图（单槽 latest-wins 载荷）。
enum _PendingMediaCommandKind {
  /// 文件选择器入口（[FilePickerCoordinator.open]）。
  openFile,

  /// 单文件拖放（[PlaybackController.openAndPlay]）。
  playFile,

  /// 多文件拖放队列（引擎 openPlaylist 装载 + 起播）。
  openQueue,
}

/// 待处理意图 — [openFile] 无路径载荷, 其余持拖入路径列表。
class _PendingMediaCommand {
  const _PendingMediaCommand(this.kind, [this.paths]);

  final _PendingMediaCommandKind kind;

  /// 拖入路径 — openFile 为 null；playFile 恰 1 条；openQueue ≥ 2 条。
  final List<String>? paths;
}
