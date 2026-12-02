import 'package:material_ui/material_ui.dart';

/// 设计令牌 — 编译时常量
class Tokens {
  Tokens._();

  static const bgDeep = Color(0xFF060810); // 最深背景 - 加深
  static const bgBase = Color(0xFF0C0F18); // 加深
  /// 视频面底色 — 纯黑 (letterbox 黑边).
  static const bgVideo = Color(0xFF000000);
  static const bgHover = Color(0xFF283045); // hover 高亮
  static const bgGlass = Color(0x8C0C0F18); // 加深

  /// 浮层表面 — OSD/菜单/确认卡等叠在玻璃层之上的次要表面底色.
  /// 比面板底色提亮约一档(Fluent 深色菜单亮度带, 保留 Midnight 蓝黑调性):
  /// Apple HIG 明言深色玻璃叠深色底对比度不足, 浮层必须比被叠层亮一级才可读.
  static const surfaceFloating = Color(0xFF242D3F);

  /// 当前项高亮 — 菜单键盘选中与鼠标 hover 共用同一视觉(hover 跟随的
  /// 统一视觉锚), 比 bgHover 再亮一档, 保证叠在 surfaceFloating 上仍醒目.
  static const surfaceHighlight = Color(0xFF3A4560);

  static const accent = Color.fromARGB(255, 44, 88, 244);
  static const accentBlue = Color(0xFF4A8EFF); // 蓝色辉光（进度条/边框）

  /// 播放列表续播锚点高亮白 (v0.0.6.2) — 停止态"上次播放"条目的边框与
  /// 名称色, 与播放中的 accent 蓝区分两种状态语义.
  /// Playlist resume-anchor highlight white — border/name tint of the
  /// "last played" entry while idle; distinct from the playing accent blue.
  static const playlistAnchorWhite = Color(0xEBFFFFFF);

  static const danger = Color.fromARGB(255, 250, 55, 55);

  // ── 严重级语义色（D-03 语义色分层）──
  /// warning 严重级语义色 — amber 系（可恢复降级条件，如 Phase 4 后的 warning 提示）
  /// Warning severity color — amber family (recoverable degraded condition).
  static const warning = Color.fromARGB(255, 245, 166, 35);

  /// fatal 严重级语义色 — 深红（[danger] 加深，不可恢复错误与普通错误区分）
  /// Fatal severity color — deepened danger red (unrecoverable errors).
  static const dangerFatal = Color.fromARGB(255, 168, 16, 16);

  // ── 边缘微光 — gradient 变体 box-shadow ──
  static const glowHighlightWhite = Color(0x08FFFFFF);
  static const glowBorderBlue = Color(0x0F5078FF);
  static const glowMidBlue = Color(0x0A5078FF);
  static const glowAmbientBlue = Color(0x053C64DC);
  static const glowOuterRing = Color(0x0A5082FF);
  static const glowAccent = Color(0x1F5082FF);

  // ── 边缘微光 — gradient 描边渐变 ──
  static const glowGradientStart = Color(0x2E64A0FF);
  static const glowGradientMid = Color(0x0064A0FF);
  static const glowGradientEnd = Color(0x145078FF);
  static const glowTransparent = Color(0x005082FF); // 全透明，用于渐变端点

  // ── 极光背景 ──
  /// 极光光团色 — 三层蓝色渐变（高→低 alpha）
  static const auroraBlue1 = Color(0x1A4A8EFF);
  static const auroraBlue2 = Color(0x144A8EFF);
  static const auroraBlue3 = Color(0x0F4A8EFF);

  /// 噪点叠加色 — 低 alpha 白色，模拟胶片颗粒
  static const noiseOverlay = Color(0x0AFFFFFF);

  // ── 控制栏装饰 ──
  static const controlBarBg = Color(0x990E111E);

  /// 10% 淡蓝辉光描边（playing 状态，替代白色微光 D-15/D-16）
  static const controlBarBorderWhite = Color(0x0A6496FF);

  /// 2% 淡蓝描边（idle 状态，比 playing 的 10% 更淡，per D-18）
  static const controlBarBorderIdle = Color(0x056496FF);
  static const controlBarShadowBlack = Color(0x1A000000);
  static const controlBarOuterShadow = Color(0x40000000);

  /// idle 状态下中心控件文字色 — 淡化版 textPrimary
  static const controlBarTextPrimaryIdle = Color(0x73FFFFFF);

  /// idle 状态下次要文字色
  static const controlBarTextSecondaryIdle = Color(0x38FFFFFF);

  /// idle 状态下控制栏背景
  static const controlBarBgIdle = Color(0x660E111E);

  /// idle 状态下玻璃边框
  static const glassBorderIdle = Color(0x0A6482FF);

  /// idle 状态下图标色
  static const controlBarIconIdle = Color(0x73FFFFFF);

  // ── 右键菜单 ──

  static const textPrimary = Color(0xEBFFFFFF); // rgba(255,255,255,0.92)
  static const textSecondary = Color(0x73FFFFFF); // rgba(255,255,255,0.45)
  static const textTertiary = Color(0x38FFFFFF); // rgba(255,255,255,0.22)
  static const textDisabled = Color(0xFF444455);

  static const borderHighlight = Color(0x33FFFFFF);
  static const glassBorder = Color(0x146482FF); // rgba(100,130,255,0.08)

  // ── 字体 ──
  // v0.0.9 P0-4：'SF Pro Display' 在 Windows 不存在（实际渲染一直是系统
  // 回退字体），pubspec 注册的 Noto Sans SC 也零引用 — 现已改为真正引用
  // 随包可变字体（英/中/日假名覆盖；谚文缺字形由 Flutter 回退系统字体）。
  static const fontFamily = 'Noto Sans SC';
  static const fontFamilyMono = 'Consolas'; // 等宽（Windows 系统字体）
  static const fontTitle = 18.0;
  static const fontBody = 14.0;
  static const fontCaption = 12.0;
  static const fontOverline = 10.0;
  static const fontBranding = 18.0;

  static const weightExtraLight = FontWeight.w200;
  static const weightRegular = FontWeight.w400;
  static const weightMedium = FontWeight.w500;
  static const weightSemiBold = FontWeight.w600;

  static const iconSm = 16.0;
  static const iconMd = 18.0;
  static const iconLg = 20.0;
  static const iconXl = 28.0;

  static const spXs = 4.0;
  static const spSm = 8.0;

  /// 进度条与右侧时间读数的固定间距，保留 seek 热区的视觉边界。
  static const controlBarTimeGap = spSm;
  static const spMd = 12.0;
  static const spLg = 16.0;
  static const spXl = 24.0;

  static const radiusSm = 8.0; // 按钮、speed 标签
  static const radiusMd = 14.0; // 色板方块、透射卡片图标
  static const radiusLg = 22.0; // 卡片、控制栏、hover 区域
  static const radiusBtn = 4.0;
  static const radiusLarge = 12.0; // 保留兼容
  static const radiusPopup = 8.0;

  // ── 毛玻璃 ──
  // 两档体系 (v0.0.8.2 删 thick 死档 — sigma 字段与 filter 实例值不一致,
  // 全库零生产引用); 若未来需面板专属 sigma 用新命名, 勿复活 thick.
  static const glassBlurThin = 8.0;
  static const glassBlur = 11.5;

  /// 编译期 blur 总开关 — 仅 A/B 取证用 (v0.0.9 P0-3, 协议
  /// docs/audit/glass-perf-ab.md)。
  ///
  /// `--dart-define=SIMPLER_PLAYER_BLUR_OFF=true` 时全应用停用 blur
  /// （走既有降级分支：GlassBlurLayer enabled=false / GlassContainer
  /// ClipRRect 路径）。bool.fromEnvironment 先例 main.dart UAT 开关；
  /// 编译期常量默认 false，正常构建零开销、tree-shake 友好。
  static const blurDisabled = bool.fromEnvironment('SIMPLER_PLAYER_BLUR_OFF');

  // ── 动画 ──
  static const durationFast = 80;
  static const durationNormal = 150;
  static const durationFade = 400;
  // auto-hide 控件淡入淡出专用 — 150ms(独立于
  // durationFade=400,后者驱动 center_controls 中心播放/暂停图标,隔离影响)
  static const durationControlsFade = 150;

  /// 冷启入场淡入时长（毫秒）— 空置态品牌与操作区错峰入场的单段时长，
  /// 独立于 [durationFade]（center_controls 播放/暂停图标保持 400ms）。
  static const durationStartupFade = 550;

  /// 入场统一缓动曲线 — ease-out 减速落位（设计系统入场动效单源）。
  static const Curve curveEntrance = Curves.easeOutCubic;

  /// 冷启入场品牌错峰起点（毫秒）— 极光背景 t=0 就绪后，品牌 t=+100ms 起入场。
  static const staggerEntrance = 100;

  /// 冷启入场操作区（打开按钮/拖拽提示）错峰起点（毫秒，t=+180ms）。
  static const staggerEntranceAction = 180;

  /// 冷启亮窗稳定门控延迟（毫秒）— 首帧挂载后等待窗口/GPU 管线沉淀再启动
  /// 入场动效，缓解 profile 快速首帧在管线预热掉帧期播完淡入的粗糙感。
  static const entranceSettleDelay = 200;

  /// 冷启品牌入场垂直上移距离（逻辑像素）— 复用 [spSm]（8px），单源无裸值。
  static const double entranceBrandingOffsetY = spSm;

  /// 视频面拖窗缩放防抖（毫秒）— MpvVideo 默认 80ms，拖动中短暂停顿就会
  /// 触发一次 mpv 渲染目标重分配（4K 下可能掉帧）；提到 150ms 让停顿不再
  /// 中途重分配，停手后约 150ms 内补出清晰帧。文件切换/首帧走立即路径，
  /// 不受此值影响。
  static const videoResizeDebounceMs = 150;

  // ── 自动隐藏 ──
  // 窗口/全屏统一 3s (原 windowed=5s 偏长)
  static const hideDelayWindowed = 3;
  static const hideDelayFullscreen = 3;

  // (v0.0.4 移除 bottomTriggerZoneHeight=150 — 显现判定收窄到控制栏本体
  // 矩形,见 PlayerVideoControls.isPointerInsideControlBar)

  // ── 全屏动画 ──
  static const durationFullscreenAnim = 200;

  // ── 标题栏 ──
  static const titleBarHeight = 32.0;
  static const titleBarButtonWidth = 36.0;
  static const titleBarHover = Color(0x1AFFFFFF);
  static const titleBarPressed = Color(0x33FFFFFF);
  static const closeHoverBg = Color(0xFFC42B1C);
  static const closePressedBg = Color(0xFFB01C14);

  // ── 控制栏 ──
  static const controlBarHeight = 110.0;

  /// 控制栏在窄窗口中的高度；为标题、时间轴和核心动作保留独立命中区。
  static const controlBarHeightMinimal = 100.0;
  static const controlBarTitleHeightMinimal = 16.0;
  static const controlBarActionsHeightMinimal = 44.0;

  /// 标题跑马灯滚动速度（px/s）— 超长文件名往返滚动的恒定速率
  static const titleMarqueeSpeed = 30.0;

  /// 低于该宽度仅保留核心播放控制，避免动作组发生横向溢出。
  static const controlBarMinimalBreakpoint = 600.0;
  static const controlBarRadius = 22.0; // 修正为 22px（与设计稿一致）
  static const controlBarMarginH = 18.0;
  static const controlBarMarginBottom = 16.0;

  /// 工作区中任务最低宽度，与现有右侧列表 280 槽位等宽。
  static const workspaceTaskMinWidth = 280.0;

  /// 设置面板内容最大宽度。
  ///
  /// 工作区公式让中列随窗口线性变宽（1920 窗口下 960px），单列「标签 +
  /// 控件」行铺满后两端会被拉散、滑块被拉成超长跑道。内容层约束到该值
  /// 并居中，面板矩形本身不变（MD3 max-measure 建议）。
  static const settingsContentMaxWidth = 640.0;

  /// 设置面板灰显 tag 不透明度 (video 分区暂不可达).
  static const settingsTabDisabledOpacity = 0.38;

  /// 设置面板 L0 层退场时向左位移 (px, 乘层动画进度).
  static const settingsLayerSlideOffset = 16.0;

  /// 设置面板 L0 层退场时缩小量 (scale = 1 - delta * 进度).
  static const settingsLayerBackScaleDelta = 0.04;

  /// 工作区角色位移动效独立于控制栏；resize 时宿主直接落位。
  static const workspaceMoveDuration = 150;
  static const controlBarBorder = Color(0x146482FF); // rgba(100,130,255,0.08)

  // ── 进度条 ──
  static const progressBarRadius = 2.0;
  static const progressBarHeight = 31.0;
  static const progressBarThickness = 3.0;
  static const progressBarThicknessDrag = 5.0;
  static const progressPlayed = Color(0xFFFFFFFF); // 白色（与设计稿一致）
  static const Color progressThumb = Color(0xFFFFFFFF);
  static const int progressSeekThrottleMs = 150;

  /// 修 C (事件驱动 v2): position 到达 seek 目标的容差 — 容差内视为 seek 完成, 清 drag.
  /// 比 v1 固定 300ms 定时器更稳, 网络流/慢 seek 不回跳.
  static const int progressSeekArriveToleranceMs = 500;

  /// 修 C (事件驱动 v2): seek 超时兜底 — position 一直未到达 (seek 失败/极慢) 时强制清 drag,
  /// 避免进度条永久卡在 drag 位置. 兜底大于典型 seek 完成时间.
  static const int progressSeekHoldTimeoutMs = 2000;

  static const int progressExpandDurationMs = 200;
  static const double progressDragThreshold = 5.0;
  static const double progressDisabledBgAlpha = 0.3;
  static const double progressDisabledPlayedAlpha = 0.3;

  // ── 缩放 ──
  static const hoverScale = 1.02;
  static const pressScale = 0.98;

  // ── 字体特性 ──
  static const tabularFigures = FontFeature.tabularFigures();

  // ── OSD ──
  static const double osdIconSize = 22;
  static const int osdFadeDurationMs = 200;
  static const int osdDefaultHoldMs = 1200;

  /// Event-time holds: queued feedback never receives a fresh hold on promotion.
  static const int osdSuccessHoldMs = 1600;
  static const int osdWarningHoldMs = 4000;

  /// Shared opaque secondary material, independent of primary glass radii.
  static const double secondarySurfaceRadius = 12;
  static const double osdProgressWidth = 160;
  static const double osdProgressHeight = 4;

  /// OSD 迷你进度条背景轨道色
  static const Color osdTrackColor = Color(0x33FFFFFF);

  // ── 滑块 ──

  // ── 错误卡片（Phase 3）──
  /// 折叠视图 message 文本的最大宽度 —— 长诊断文本省略号截断，
  /// 不横向撑爆左上角卡片。
  static const double errorCardMaxWidth = 320.0;

  /// 展开态详情区最大宽度 —— 比折叠态更宽以容纳调用栈/源码行换行可读性
  /// Expanded details max width — wider than collapsed for stack readability.
  static const double errorCardExpandedMaxWidth = 420.0;

  /// 错误卡片最大高度占窗口高度比例（CR-01 修复配套）——挂载层用窗口高度
  /// × 此比例约束宿主，超出部分由展开详情区的滚动路径消化，卡片不再溢出
  /// 窗口底部。折叠态高度远低于此上界，不受影响。
  static const double errorCardMaxHeightRatio = 0.6;

  // ── 按钮尺寸 ──
  static const double iconButtonSizeSmall = 24;
  static const double iconButtonRadius = 24;
  static const double iconButtonPaddingH = 20;
  static const double iconButtonPaddingV = 12;

  // ── 播放列表 ──

  /// 滚轮滑行动画时长 (v0.0.11 T4) — 拦截 wheel 信号后单 tick 的
  /// easeOutCubic 滑行时长; 连发滚轮时 animateTo 自动取消前段并从
  /// 当前位置接力重算, 形成连续滑行, 替代瞬跳 (flutter#31658).
  static const int playlistWheelGlideMs = 180;

  // ── 控制栏局部布局 ──
  /// 控制栏内容与底部边缘之间的留白。
  static const double controlBarContentBottomPadding = 6.0;

  /// 控制栏顶部装饰渐变条的高度。
  static const double controlBarGradientHeight = 1.0;

  /// 控制栏按钮行的水平留白。
  static const double controlBarButtonRowPadding = 4.0;

  // ── 跳秒（毫秒）──
  // P0' 修复:原 skipSecondsShort/Long(秒命名 + 值 10/30)误传引擎 ms 接口,
  // 实际只跳 10ms/30ms。改名 skipShortMs/skipLongMs + 值改 10000/30000,
  // 与 EngineConstants.defaultSkipMs 的毫秒语义对齐,消除 UI/引擎单位错配。
  static const int skipShortMs = 10000;
  static const int skipLongMs = 30000;

  // ── Tooltip 延迟 ──
  static const int tooltipDelayShort = 400;

  // ── 音量/倍速控件 ──
  static const double volumeSliderWidth = 100;

  /// VolumeSlider 拖拽节流间隔（≤10 次/秒）
  static const int volumeThrottleMs = 100;
  static const double speedButtonWidth = 72;
  static const double speedButtonHeight = 36;
  static const double speedSegmentWidth = 36;
  static const double speedArrowWidth = 18;

  // ── Phase 32 输入模式检测 (NAV-02/NAV-06) ──
  /// InputModeDetector 启发式空闲阈值（秒）—— 鼠标空闲超过此值且出现方向键时
  /// 推断为 gamepad (D-06：无硬编码，InputModeDetector 生产默认读此令牌)。
  static const int inputModeIdleTimeoutSec = 5;

  /// 方向辉光显示窗口（毫秒）—— setArrowGlow 后到此时长自动回 null (NAV-06)，
  /// 复用 osdDefaultHoldMs=1200 的瞬态显示先例。
  static const int arrowGlowDuration = 1200;

  // ── 兜底/提示/空置态等零散视觉值（自硬编码收敛, 数值一致）──────────

  /// 启动失败兜底页主文案色 (Colors.white70).
  static const fallbackTextColor = Colors.white70;

  /// 启动失败兜底页详情文案色 (Colors.white38).
  static const fallbackDetailColor = Colors.white38;

  /// 启动失败兜底页图标色 (Colors.redAccent).
  static const fallbackIconColor = Colors.redAccent;

  /// 启动失败兜底页图标尺寸.
  static const fallbackIconSize = 48.0;

  /// 副标题字号 (启动失败兜底页标题).
  static const fontSubtitle = 16.0;

  /// 拖放提示覆盖层: 图标尺寸 / 边框宽 / 边框 alpha.
  static const dropHintIconSize = 48.0;
  static const dropHintBorderWidth = 2.0;
  static const dropHintBorderAlpha = 0.5;

  /// 空置态: 拖入提示动画进入 / 退出时长 (ms).
  static const emptyDragEnterMs = 300;
  static const emptyDragExitMs = 200;

  /// 空置态: 打开按钮 / 拖拽提示共用的固定高度区.
  static const emptyActionAreaHeight = 56.0;

  /// 空置态: 拖入时打开按钮缩小量 (scale = 1 - delta * 进度).
  static const emptyOpenButtonShrink = 0.05;

  /// About 支持者头像: 圆底直径 / 白色 tint / 玻璃描边宽.
  static const aboutAvatarSize = 32.0;
  static const aboutAvatarTint = Colors.white;
  static const hairlineWidth = 1.0;

  /// 极光光团源图: 边长 (px) / 径向渐变不透明端 / 透明端.
  static const auroraBlobImageSize = 256;
  static const auroraBlobCore = Color(0xFFFFFFFF);
  static const auroraBlobEdge = Color(0x00FFFFFF);
}
