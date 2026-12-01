import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mpv_kit_video/mpv_kit_video.dart';

import '../../kernel/window_bridge/window_bridge.dart';
import '../../kernel/diagnostics/kernel_logger.dart';
import '../../kernel/diagnostics/resize_frame_metrics.dart';
import '../../kernel/diagnostics/video_texture_resize_probe.dart';
import '../../kernel/engine/engine_state.dart';
import '../../kernel/engine/mpv_kit_engine.dart';
import '../../kernel/services/playback_controller.dart';
import '../../kernel/services/playlist_coordinator.dart';
import '../../kernel/services/subtitle_path_validator.dart';
import '../theme/tokens.dart';
import '../dialogs/settings/settings_panel.dart';
import '../window/custom_title_bar.dart';
import '../window/resize_hot_zones.dart';
import 'exit_repaint_fuse.dart';
import 'mpv_kit_player_port.dart';
import 'player_video_controls.dart';
import 'drop_handler.dart';
import 'player_actions.dart';
import 'player_screen_actions.dart';
import 'player_keyboard_actions.dart';
import 'panel_workspace_controller.dart';
import 'workspace_menu_session.dart';
import '../shared/glass_backdrop_scope.dart';
import '../shared/secondary_surface_visibility.dart';
import '../dialogs/settings/settings_panel_session.dart';

/// 播放器主屏幕 — 组合窗口壳、视频 surface、键盘与控制层。
///
/// 控制层与 [MpvVideo] 纹理同处一个 Stack，全屏由窗口模式驱动（无独立 route）；
/// 测试 surface 注入和 resize 期间 Element identity 均保持稳定。
class PlayerScreen extends StatefulWidget {
  final MediaEngine engine;

  /// mpv_kit 引擎 — 视频面 ([MpvVideo]) 与控制层端口的取材处. 透传自 PlayerServices.
  ///
  /// 生产组合层必须提供；仅当 [videoSurfaceBuilder] 注入测试渲染面时可为 null，
  /// 避免 widget test 绑定 libmpv 原生运行时。
  final MpvKitEngine? mpvKitEngine;

  /// 可替换的视频渲染面 (测试缝)；默认路径使用 [MpvVideo]。
  final Widget Function()? videoSurfaceBuilder;

  /// 测试渲染面配套的 controls 端口；仅在 [videoSurfaceBuilder] 注入时使用。
  ///
  /// 生产路径使用 [MpvKitVideoControlsPort]，本端口仅供测试注入，避免 widget
  /// test 绑定 libmpv 原生运行时。
  final VideoControlsPort? testVideoControls;

  final PlaybackController controller;

  /// 播放列表协调器 (v0.0.5) — 面板数据源与队列动作入口.
  /// null 时面板与切曲入口整体隐藏 (测试/单文件退路).
  final PlaylistCoordinator? playlistCoordinator;

  /// 设置服务集合 (v0.0.6) — null 时设置 video/audio 分区灰显 (测试退路).
  final SettingsServicesBundle? settingsServices;
  final WindowService windowService;
  final Map<String, String> customBindings;
  final VoidCallback? onOpenFile;
  final void Function(List<String> paths)? onFilesDropped;

  /// 拖拽悬停状态回调，转发给 [DropHandler] 驱动空状态视觉反馈。
  final void Function(bool hovering)? onDragHoverChanged;

  /// 测试可注入字幕选择器，避免 widget test 依赖原生 FilePicker 平台通道。
  ///
  /// `null` 表示用户取消选择；生产路径省略时由 [_pickSubtitlePath] 打开系统选择器。
  final Future<String?> Function()? pickSubtitlePath;
  final Widget? emptyState;

  /// build 计数探针（v0.0.9 P0-2）— rebuild boundary 测试用。
  ///
  /// 仿 [PlayerVideoControls.onBuild] 先例：生产 null 零成本，测试注入
  /// 计数回调观测 PlayerScreen 层重建次数。
  final VoidCallback? debugOnBuild;

  const PlayerScreen({
    super.key,
    required this.engine,
    this.mpvKitEngine,
    this.videoSurfaceBuilder,
    this.testVideoControls,
    required this.controller,
    this.playlistCoordinator,
    this.settingsServices,
    required this.windowService,
    this.customBindings = const {},
    this.onOpenFile,
    this.onFilesDropped,
    this.onDragHoverChanged,
    this.pickSubtitlePath,
    this.emptyState,
    this.debugOnBuild,
  }) : assert(mpvKitEngine != null || videoSurfaceBuilder != null),
       assert(testVideoControls == null || videoSurfaceBuilder != null);

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  /// 视频面最近一次布局的逻辑高度 — 字幕避让 (sub-margin-y) 的换算基准.
  double _surfaceHeight = 0;

  /// 生产控制层端口 — 首次构造后复用 (保持 PlayerVideoControls 子树 identity).
  MpvKitVideoControlsPort? _mpvControlsPort;

  /// 空置页刚出现时暂时隔离所有“打开文件”入口的倒计时机制已移除；
  /// 停止即瞬间切换空置态（用户决策：三段过渡动画撤除）。

  /// 拖窗纹理重建诊断探针 — 并联 ResizeFrameMetrics, 区分 native 纹理重建(甲)
  /// vs 纯合成缩放(乙). 仅 debug 生效; controller 为 null (测试注入 surface) 时跳过.
  VideoTextureResizeProbe? _textureProbe;

  /// O10 退出重绘保险丝 — fullscreen→非全屏边沿单发 post-frame 强制重绘
  /// （S-W04 合成/布局侧兜底；命中经 KernelLogger debug 记录，供 08-03
  /// fire 日志裁决）。dispose 摘除；WindowService 替换时随 didUpdateWidget
  /// 迁移。Phase 9 F1/F2 派生 isFullscreen 重构须保留本边沿触发语义
  /// （每过渡一次的有界单发重建，非 tick 级）。
  ExitRepaintFuse? _exitFuse;

  /// resize 帧时序采集器 — 并联 [_textureProbe] 的纹理信号,debug/profile 自启、
  /// release 禁用。每次拖窗 drag+settle 会话输出 build/raster/totalSpan 的
  /// P50/P95/P99 + 60/30fps jank 比例,作为代码侧可重复基线。
  ResizeFrameMetrics? _resizeMetrics;

  /// 稳定化的播放器回调集合 — initState 构造一次，供 controls builder 捕获。
  ///
  /// builder 不在本 State 的 build 上下文内执行，因此回调对象保持稳定，易变播放
  /// 状态继续由 PlayerVideoControls 订阅的 stream/listenable 驱动。
  late final PlayerActions _actions;

  /// 播放列表面板可见性 (v0.0.5) — 共享 notifier: L 键/按钮/点视频区
  /// 翻转; controls builder 内的面板(含全屏 route 复制实例)统一消费它.
  final ValueNotifier<bool> _playlistVisible = ValueNotifier<bool>(false);

  /// 跨 controls 全屏实例共享纯会话数据，不共享 Element/FocusNode。
  final PanelWorkspaceController _workspace = PanelWorkspaceController();
  final SettingsPanelSession _settingsSession = SettingsPanelSession();
  final WorkspaceMenuSession _menus = WorkspaceMenuSession();

  /// D-01 冻结毛玻璃底图捕获控制器 — 仅绑定视频源 RepaintBoundary（不含控制层），
  /// 经 GlassBackdropScope（Scaffold 层）向下透传给控制栏/播放列表/设置面板。
  /// F2 的 resize 会话源在 initState 接线（字段初始化器不可访问 widget）。
  final GlassBackdropScopeController _backdropController =
      GlassBackdropScopeController(
        boundaryKey: GlobalKey(debugLabel: 'player-video-backdrop'),
      );

  /// 缓存标题栏 widget，避免窗口模式或 resize 导致父级 build 时重新创建标题栏子树。
  ///
  /// 标题栏内部仍自行监听窗口状态；这里只固定外层 widget identity，缩小无关
  /// 重建范围，不冻结全屏透明度、置顶图标和最大化图标等必要更新。
  late Widget _titleBar;

  /// 缓存视频内容子树（v0.0.9 P0-2 名实相符）— initState 构造一次，
  /// 作为 [AnimatedBuilder.child] 传入：窗口模式翻转只重组外层窗口壳，
  /// 视频链（Row→DropHandler→Stack→Video）widget identity 恒定，Element
  /// 全复用。此前"缓存"实为 build 局部变量，父级每次 build 都重构造整链。
  ///
  /// 依赖失效：[didUpdateWidget] 经 [_videoContentDepsMatch] 比对数据源
  /// 身份，替换时重建。resize 画质切换由子树内部 isResizing listenable
  /// 驱动，不经过此层。
  late Widget _videoContent;

  /// 构造标题栏（含 resize 期间的语义排除）。
  ///
  /// 窗口拖拽缩放时右侧按钮 rect 每帧移动，会让语义树逐帧重发
  /// （控制台 AXTree error 44 洪流）；resize 期间条件排除语义。
  /// ⚠ 只能条件排除：恒定排除会让引擎语义根缺失、debug 下 CHECK abort
  /// （0532fa1b）；排除边界在 builder 外层、child 经参数传入以保持 identity
  /// 稳定（4e0eb23a），仅 resize 上下沿各翻转一次。
  Widget _createTitleBar() {
    return ValueListenableBuilder<bool>(
      valueListenable: widget.windowService.isResizing,
      child: RepaintBoundary(
        child: CustomTitleBar(windowService: widget.windowService),
      ),
      builder: (context, resizing, child) =>
          ExcludeSemantics(excluding: resizing, child: child),
    );
  }

  /// 选择并加载外部字幕；取消或不可加载的路径不会传给底层解析器。
  Future<void> _openSubtitle() async {
    final selectPath = widget.pickSubtitlePath ?? pickSubtitleFile;
    final path = await selectPath();
    if (path == null || !mounted) return;

    // 文件可能在 picker 返回后被替换，因此紧邻原生加载前复核类型与大小。
    final isLoadable = await SubtitlePathValidator.isLoadableLocalFile(path);
    if (!isLoadable || !mounted) return;

    widget.engine.setExternalSubtitle(path);
  }

  @override
  void initState() {
    super.initState();
    // F2 冻结帧会话级刷新接线 — windowService 替换时 didUpdateWidget 重挂。
    _backdropController.attachResizeSessionListenable(
      widget.windowService.resizeSessionId,
    );
    // 稳定化 actions — initState 构造一次,纯播放/项目回调闭包现读 widget 字段
    // 避免陈旧捕获. playModeIcon/Label 已下沉, 不需 l10n/context.
    _titleBar = _createTitleBar();
    _actions = buildPlayerScreenActions(
      current: () => widget,
      workspace: _workspace,
      menus: _menus,
      playlistVisible: _playlistVisible,
      openSubtitle: () => unawaited(_openSubtitle()),
    );
    // 字幕 padding 由 PlayerVideoControls 内 _autoHide.visible 自驱,
    // 本层无需联动.
    // 拖窗纹理重建诊断 — 并联 ResizeFrameMetrics，分类只描述 Dart 侧
    // controller 信号。测试渲染面没有 controller 时仍创建 probe，以输出
    // probeUnavailable 摘要而非将观测源缺失误记成无信号变化。
    _createTextureProbe();
    _attachExitFuse();
    _videoContent = _createVideoContent();
  }

  /// 构造并挂载 O10 退出重绘保险丝（initState 与 WindowService 替换共用）。
  void _attachExitFuse() {
    _exitFuse?.dispose();
    _exitFuse = ExitRepaintFuse(
      mode: widget.windowService.mode,
      nudge: () => setState(() {}),
      onFire: _logExitRepaintFuse,
    );
  }

  /// 保险丝命中记录 — KernelLogger 未初始化时静默（UI 面 logger 守卫纪律，
  /// 07-01 偏差 1 口径）；Release 下 KernelLogger.debug 自动 no-op。
  void _logExitRepaintFuse() {
    if (!KernelLoggerImpl.isInitialized) return;
    KernelLogger.I.debug('exit_repaint_fuse', context: {'fired': true});
  }

  /// 创建与当前窗口桥和视频控制器绑定的 resize 诊断探针。
  ///
  /// windowMode 注入后,会话摘要按模式跨越分类(fullscreen-enter/exit/
  /// resize/drag+settle) — 全屏退出单帧异常的取证维度(C3):退出会话若
  /// 伴随 textureId 变化,指向 native 纹理重建;否则指向合成/布局侧。
  /// G3: 归因可用性以 textureId 在场为准 — 生产形态 rect:null 下
  /// textureId 监听照常挂载,归因信号不再恒空。
  void _createTextureProbe() {
    // mpv_kit 纹理在 resize 时原地重分配 (textureId 恒定), 无 rect notifier —
    // rect 保持 null, textureId-only 归因已接通(G3)。
    _textureProbe = VideoTextureResizeProbe(
      isResizing: widget.windowService.isResizing,
      resizeSessionId: widget.windowService.resizeSessionId,
      rect: null,
      textureId: widget.mpvKitEngine?.textureId,
      windowMode: widget.windowService.mode,
    );
    // 并联纹理探针:采集同一 resize 会话的 build/raster 帧时序(debug/profile)。
    // 复用探针已绑定的 isResizing/resizeSessionId 信号源;windowMode 注入使
    // metrics 会话摘要 sessionKind 与探针同源分类(G2);dispose 在 dispose() 内。
    _resizeMetrics?.dispose();
    _resizeMetrics = ResizeFrameMetrics(
      isResizing: widget.windowService.isResizing,
      resizeSessionId: widget.windowService.resizeSessionId,
      windowMode: widget.windowService.mode,
      extraContext: _resizeAttributionContext,
    );
  }

  /// resize 会话结束时附加到 `resize_frame_metrics` 日志的归因字段 —
  /// 区分 raster 重尾帧来自播放中的视频帧导入、面板 blur 还是窗口尺寸。
  /// 仅 Debug/Profile 的诊断器调用；每个会话一次，开销可忽略。
  Map<String, Object?> _resizeAttributionContext() {
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    final video = widget.engine.mediaInfo.video;
    return {
      'mediaState': widget.engine.state.value.name,
      'videoWidth': video?.width,
      'videoHeight': video?.height,
      'playlistOpen': _playlistVisible.value,
      'workspaceOpen': _workspace.value.hasTasks,
      'windowPhysicalWidth': view?.physicalSize.width.round(),
      'windowPhysicalHeight': view?.physicalSize.height.round(),
    };
  }

  /// idle 既可能表示尚未加载，也可能表示 stop 正在卸载；两种情况都先隔离打开入口。
  /// （倒计时门禁已随“打开入口常驻”需求移除 — 打开入口不再有任何隔离窗口。）

  @override
  void didUpdateWidget(covariant PlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.windowService != widget.windowService) {
      // WindowService 是标题栏和 resize probe 的外部依赖；替换时一起迁移，
      // 避免稳定 widget identity 继续持有旧窗口服务的 notifier。
      _titleBar = _createTitleBar();
      // 保险丝同样只认当前服务的 mode notifier — 随服务替换重挂，防悬空
      // 监听旧 notifier（边沿语义不变）。
      _attachExitFuse();
      // F2 冻结帧会话源随服务迁移 — 防悬空监听旧服务 session id。
      _backdropController.attachResizeSessionListenable(
        widget.windowService.resizeSessionId,
      );
    }

    // probe 同时监听窗口 resize 与 controller 的 rect/id；任一来源替换时
    // 都必须解除旧监听，否则诊断会把新窗口会话与旧纹理状态混合。
    if (oldWidget.windowService != widget.windowService ||
        oldWidget.mpvKitEngine != widget.mpvKitEngine) {
      _textureProbe?.dispose();
      _createTextureProbe();
    }

    // 视频子树数据源替换 — 集中比对防漏判（漏判 = DropHandler 持陈旧
    // 回调，拖放丢失）。windowService 已在上面分支处理，此处补其余五源。
    if (!_videoContentDepsMatch(oldWidget)) {
      // 控制端口捕获了 engine 与 windowService.mode — 任一替换都必须丢弃缓存的
      // 端口，否则新控制层仍绑旧引擎/旧窗口模式。
      _mpvControlsPort = null;
      _videoContent = _createVideoContent();
    }
  }

  /// 视频子树缓存失效比对 — 覆盖 [_createVideoContent] 读取的全部
  /// widget 数据源（identity 比较）。单一入口防新增依赖时漏判。
  bool _videoContentDepsMatch(PlayerScreen oldWidget) {
    return oldWidget.windowService == widget.windowService &&
        oldWidget.onFilesDropped == widget.onFilesDropped &&
        oldWidget.onDragHoverChanged == widget.onDragHoverChanged &&
        oldWidget.mpvKitEngine == widget.mpvKitEngine &&
        oldWidget.videoSurfaceBuilder == widget.videoSurfaceBuilder &&
        oldWidget.testVideoControls == widget.testVideoControls;
  }

  @override
  void dispose() {
    // 探针先于其余 listener 移除 — 它监听 windowService.isResizing 与
    // controller.rect/id, 须在二者 dispose 前解除绑定 (此处二者生命周期更长,
    // 但保持 dispose 顺序一致性).
    _textureProbe?.dispose();
    _resizeMetrics?.dispose();
    _exitFuse?.dispose();
    _backdropController.dispose();
    _playlistVisible.dispose();
    _workspace.dispose();
    _settingsSession.dispose();
    _menus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 重建探针只服务测试/调试; kReleaseMode 是编译期常量, Release 下整支树摇剔除
    if (!kReleaseMode) widget.debugOnBuild?.call();
    return AnimatedBuilder(
      animation: widget.windowService.isFullscreen,
      // 视频子树经 child 参数传入 — AnimatedBuilder 的 child 在动画帧间
      // 原样透传；订阅 WindowService 派生全屏标志（D-04/F1），仅全屏边沿
      // 才重组 builder 内的窗口壳，最大化翻转外壳零重跑，视频链零重建。
      child: RepaintBoundary(child: _videoContent),
      builder: (context, videoContent) {
        // BUG-02 / D-04 (F1): isFullscreen 由 WindowService 派生源按全屏边沿
        // 过滤，最大化翻转不再触发外壳 builder 重跑，结构性保证最大化不触发
        // 全屏 auto-hide 与禁用拖拽。
        final isFullscreen = widget.windowService.isFullscreen.value;
        final keyboardHandler = _buildKeyboard(
          context,
          isFullscreen: isFullscreen,
          child: _buildScaffold(isFullscreen, videoContent),
        );
        // 边缘缩放：Windows/macOS 上 nativeapi 隐藏标题栏保留原生 resize
        // 边缘（Windows sizing frame + 顶边 HTTOP；macOS hidden 保留 frame），
        // Flutter 层不自建热区。Linux frameless（decorated=FALSE）无系统边缘，
        // 经 needsResizeHotZones 门控挂不可见 ResizeHotZones（CONTRACT.md D7）；
        // 全屏时窗口占满屏幕，热区会抢屏幕边缘控制层点击 — 不挂。
        // 全屏鼠标隐藏由 PlayerVideoControls 内 _autoHide.visible 驱动。
        return MouseRegion(
          cursor: isFullscreen ? SystemMouseCursors.basic : MouseCursor.defer,
          child: !isFullscreen && widget.windowService.needsResizeHotZones
              ? Stack(
                  children: <Widget>[
                    keyboardHandler,
                    Positioned.fill(
                      child: ResizeHotZones(
                        windowService: widget.windowService,
                      ),
                    ),
                  ],
                )
              : keyboardHandler,
        );
      },
    );
  }

  /// 窗口壳 — 标题栏 + 视频区。[videoContent] 为 AnimatedBuilder 透传的缓存子树.
  ///
  /// D-01 冻结毛玻璃作用域挂在此层（2026-12-01 用户指令「统一设计语言，播放器
  /// 其他面板向控制栏的设计看齐」的 scope 上提）：控制栏/播放列表/设置面板
  /// 三玻璃消费面同处 Scaffold body 子树，经 context 查找自动获得捕获控制器；
  /// 捕获源（视频面 [RepaintBoundary]）仍锚定 _createVideoSurface 视频子树不变。
  Widget _buildScaffold(bool isFullscreen, Widget? videoContent) {
    return GlassBackdropScope(
      controller: _backdropController,
      child: Scaffold(
        backgroundColor: Tokens.bgBase,
        body: Column(
          children: [
            // 标题栏 widget identity 在 initState 固定；窗口模式变化只更新
            // 标题栏内部真正依赖 mode 的局部节点，不重建整棵标题栏子树。
            SecondarySurfaceOwner(visible: !isFullscreen, child: _titleBar),
            // 播放列表面板在控制层内 (player_video_controls),
            // 与视频同属此 Stack, 全屏下同样可见.
            Expanded(child: Stack(children: [?videoContent])),
          ],
        ),
      ),
    );
  }

  /// 键盘层 — 包裹窗口壳 [child]，装配全部播放器快捷键.
  Widget _buildKeyboard(
    BuildContext context, {
    required bool isFullscreen,
    required Widget child,
  }) {
    return buildPlayerKeyboardActions(
      engine: widget.engine,
      controller: widget.controller,
      actions: _actions,
      // Same borrowed session as route-local controls; keep video cache intact.
      menuSession: _menus,
      customBindings: widget.customBindings,
      isFullscreen: isFullscreen,
      context: context,
      // O 键与空置页按钮共享同一稳定窗口，不能绕过媒体释放延迟。
      onOpenFile: () => widget.onOpenFile?.call(),
      // [ ] 字幕延迟 — 设置服务在场时路由到持久化通道 (v0.0.6)。
      onAdjustSubtitleDelay: subtitleDelayAdjuster(widget),
      child: child,
    );
  }

  /// 创建视频内容子树 — 仅在 initState 与 [_videoContentDepsMatch] 判定
  /// 依赖替换时调用（构造快照，非每 build）。
  ///
  /// DropHandler 包裹视频渲染面（控制层与 emptyState 由 [_createVideoSurface]
  /// 一并装配）。
  ///
  /// ⚠ 兜底闭包在此固化 — `onFilesDropped ?? (_) {}` 若放进 build 会让
  /// 缓存比对（原始可空值 identity）与实际消费值脱节。
  Widget _createVideoContent() {
    // ignore: no-empty-block
    final onFilesDropped = widget.onFilesDropped ?? (_) {};
    final onHoverChanged = widget.onDragHoverChanged;
    final surface = _createVideoSurface();
    return Row(
      children: [
        Expanded(
          child: DropHandler(
            onFilesDropped: onFilesDropped,
            onHoverChanged: onHoverChanged,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // surface 内含 PlayerVideoControls + emptyState;
                // 测试可注入无原生依赖 surface (videoSurfaceBuilder).
                surface,
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 创建视频渲染面 — [MpvVideo] 纹理与控制层同处一个 Stack.
  ///
  /// mpv_kit 无独立全屏 route: 全屏由窗口模式驱动原生窗口全屏,
  /// 控制层无需随 route 复制, 始终挂在此处. MpvVideo 按物理像素渲染并
  /// 自带 resize 防抖, 不再需要 resize 期间切 filterQuality.
  Widget _createVideoSurface() {
    final testSurface = widget.videoSurfaceBuilder;
    if (testSurface != null) {
      final surface = testSurface();
      final testVideo = widget.testVideoControls;
      if (testVideo == null) return surface;
      // 测试模式叠加真实 controls widget，端口由纯 Dart fake 提供。
      // scope 已上提至 _buildScaffold（D-02 全量统一：控制栏/播放列表/设置
      // 三玻璃面经同一祖先 context 查找即达）；此处仅保留捕获源边界。
      return Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(key: _backdropController.boundaryKey, child: surface),
          _controlsFor(testVideo),
        ],
      );
    }

    final engine = widget.mpvKitEngine;
    final video = engine?.videoController;
    if (engine == null || video == null) return const SizedBox.expand();
    final port = _mpvControlsPort ??= MpvKitVideoControlsPort(
      engine: engine,
      windowMode: widget.windowService.mode,
      surfaceHeight: () => _surfaceHeight,
    );
    final controls = _controlsFor(port);
    return LayoutBuilder(
      builder: (_, constraints) {
        // 只记录, 不 setState — 端口在字幕避让同步时按需读取.
        _surfaceHeight = constraints.maxHeight;
        return Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(
              key: _backdropController.boundaryKey,
              child: ColoredBox(
                color: Tokens.bgVideo,
                child: MpvVideo(
                  controller: video,
                  resizeDebounce: const Duration(
                    milliseconds: Tokens.videoResizeDebounceMs,
                  ),
                ),
              ),
            ),
            controls,
          ],
        );
      },
    );
  }

  /// 控制层装配的**唯一**入口 — 测试 seam 与生产路径复用同一
  /// 构造，防止双路径漂移 (v0.0.6 修复: 生产路径曾漏传 settingsServices,
  /// 导致"记住播放位置"的面板门控失效)。
  Widget _controlsFor(VideoControlsPort video) {
    return PlayerVideoControls(
      video: video,
      engine: widget.engine,
      actions: _actions,
      currentFileName: widget.controller.currentFileName,
      mediaIdentity: widget.controller.currentPath,
      windowMode: widget.windowService.mode,
      playlistVisible: _playlistVisible,
      workspace: _workspace,
      settingsSession: _settingsSession,
      menuSession: _menus,
      playlistCoordinator: widget.playlistCoordinator,
      settingsServices: widget.settingsServices,
      emptyState: widget.emptyState,
      resizing: widget.windowService.isResizing,
    );
  }
}
