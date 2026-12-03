import 'dart:ui';

import 'window_resize_edge.dart';

/// 任务栏进度状态 — 应用域枚举（不泄漏 na.* 类型，沿 WindowResizeEdge/
/// ContentProtectionOutcome 端口先例）。
///
/// D-02 仅进度族：na.TaskbarProgressState 的 indeterminate/error 不暴露
/// （overlay/缩略图工具栏/自定义缩略图整族不做——12-PLAN-INDEX D-02 裁决，
/// 独立增量候选入 Deferred）。
enum WindowTaskbarProgress {
  /// 无进度（无媒体/播完/关闭 — 任务栏不显示进度）。
  none,

  /// 播放中（绿色进度）。
  normal,

  /// 暂停（任务栏进度条转 paused 呈现态）。
  paused,
}

/// 原生窗口命令端口 — [WindowService] 依赖的全部窗口能力。
///
/// 几何一律为逻辑像素。生产实现见 `nativeapi_window.dart`；测试用手写 fake。
///
/// **纯命令通道**（契约 1）：不含任何事件流成员 — nativeapi 的逐步几何事件
/// 是边缘拖拽卡顿根因，本层三平台统一零订阅；几何变化检测走引擎指标
/// （WindowMetricsObserver），关门走 runner 专线（CloseNotifierBridge）。
/// 模式落定不等待事件：nativeapi 命令为同步 FFI marshal，状态用现查
/// （[isMaximized] 等）校准。
///
/// 约束：会跨线程 marshal 的属性（如 [isFullScreen]）读写可能阻塞窗口线程，
/// 不要放进 resize 事件热路径。
abstract interface class NativeWindow {
  void show();
  void hide();
  void focus();

  void maximize();
  void unmaximize();
  void minimize();
  bool get isMaximized;
  bool get isMinimized;

  bool get isFullScreen;
  set isFullScreen(bool value);

  bool get isAlwaysOnTop;
  set isAlwaysOnTop(bool value);

  /// 窗口外框矩形（含位置）。
  Rect get bounds;
  set bounds(Rect value);

  /// 仅改尺寸，位置由 [center] 另行决定。
  void setSize(Size size);
  void center();

  /// 窗口最小尺寸。注意它与窗口对象寿命绑定，实现需长期持有同一窗口。
  set minimumSize(Size value);

  /// 关闭 DWM 阴影/边框（Win10 防主题色顶线）。须先于 [hideTitleBar] 调用。
  set hasShadow(bool value);

  /// 隐藏原生标题栏。Windows 保留 sizing frame 与 Aero Snap；Linux 转为
  /// decorated(FALSE)（边缘 resize 由 UI 热区经 [startResizing] 补）；
  /// macOS 隐藏标题栏外观并强制 setMovable:NO（拖动走 [startDragging]）。
  void hideTitleBar();

  /// Win11 圆角精确对齐 — 显式请求 DWM 标准圆角（round），使系统顶层窗口
  /// 的圆角语义与自绘 chrome 一致；最大化/全屏时 DWM 自动回方角，无需手动
  /// 切换。不支持圆角偏好的平台（Win10 等）实现须 no-op。
  void applyCornerPreference();

  /// 全屏时抑制 / 恢复 DWM 非客户区框架（消除全屏四周细缝）。
  ///
  /// Windows 上 DWM 会在窗口四边画灰色边框线，全屏时线落在屏幕边缘形成缝隙；
  /// 抑制后边缘与内容一致。只应由 [ModeController] 在全屏切换时调用：进入全屏
  /// 先于原生全屏抑制，退出全屏后再恢复。非 Windows 或无 DWM 的平台实现须 no-op。
  void setFullscreenFrameSuppressed(bool suppressed);

  /// 内容保护 UI 隐藏门 — 当前平台能否真实把窗口从录屏/截屏画面排除。
  ///
  /// 三平台真值：Windows = DWM 组合开启（Win8+ 恒真）；macOS = 恒 true
  /// （sharingType 自校验）；Linux = stub false。bind 前可答（静态平台
  /// 查询，不依赖窗口绑定）。不支持的平台上 UI 须整行隐藏而非置灰
  /// （CAP-02）。
  bool get isContentProtectionSupported;

  /// 应用/清除内容保护 — 同步 FFI marshal，返回三态真实结果（[CAP-01]
  /// 如实上报；无事件成员，契约 1）。不支持的平台上实现须返回
  /// [ContentProtectionOutcome.failed] 且不触底层调用；OFF 方向的清除
  /// 失败同样如实上报 failed，绝不静默 no-op。
  ContentProtectionOutcome setContentProtection(bool enabled);

  /// 各显示器的工作区（不含任务栏）。查询失败可抛 Exception，调用方降级。
  List<Rect> get workAreas;

  /// 进入系统拖动循环（Aero Snap / Wayland 移动由系统处理）。
  void startDragging();

  /// 任务栏进度命令（D-02 仅进度族 — 12-nativeapi-capabilities）。
  ///
  /// 契约 1 纯命令语义：零监听零订阅（thumbnail 按钮/overlay 不做即零事件
  /// 面）。[value] 仅在有进度状态且已知进度时有意义，实现须 clamp 到
  /// 0.0–1.0（T-12-05 防线②，映射层为防线①）；[WindowTaskbarProgress.none]
  /// 时 [value] 必须为 null。不支持任务栏进度的平台实现须静默降级（一次
  /// 日志存证，不重复刷）。
  void setTaskbarProgress({
    required WindowTaskbarProgress state,
    double? value,
  });

  /// 从指定边缘进入系统 resize 循环 — Linux frameless 的热区专用入口
  /// （Windows/macOS 有系统 resize 边缘，UI 不挂热区）。
  void startResizing(WindowResizeEdge edge);

  /// 执行系统标题栏双击动作（最大化/还原）。
  void performTitleBarDoubleClick();

  /// 释放资源；重复调用安全。
  void dispose();
}

/// 内容保护全效门槛 — Windows 10 2004（build 19041）起，WDA_EXCLUDEFROMCAPTURE
/// 才能真实把窗口从录屏/截屏画面排除；此前的 WDA_MONITOR 只在捕获画面中呈现
/// 黑块（内容不泄露、窗口不可见），属降级而非全效。与 platform_profile 的
/// `kWindows11Build` 同风格：比较用整型常量。
const int kContentProtectionFullBuild = 19041;

/// 内容保护应用结果 — 三态如实上报（CAP-01：弱真相绝不冒充全效）。
///
/// 应用域枚举，定义于端口文件而非 adapter——契约 1 的 import 门只放行
/// `nativeapi_window.dart` 内的 nativeapi 类型。
enum ContentProtectionOutcome {
  /// 平台真实排除（Windows build ≥ [kContentProtectionFullBuild] =
  /// WDA_EXCLUDEFROMCAPTURE；macOS = NSWindowSharingNone 自校验）。
  fullEffect,

  /// 降级生效（pre-19041 Windows = WDA_MONITOR：录屏/截屏画面中为黑块，
  /// 内容不泄露但窗口不可见）。
  degraded,

  /// 应用失败（平台 API 拒绝 / BOOL false / 平台不支持）。
  failed,
}

/// Windows 侧内容保护三态分类 — 纯函数（FFI-free，CI 可跑）。
///
/// 仅在 Windows 上下文调用（非 Windows 由 adapter 提前短路为全效/失败）。
/// [build] 为 Windows build 号；null/0/不可解析一律按
/// [ContentProtectionOutcome.degraded] 弱真相上报 —— 精度 backstop：
/// 不可解析的 build 字符串在任何路径都分类不出 fullEffect。
ContentProtectionOutcome classifyContentProtectionOnWindows(int? build) =>
    build != null && build >= kContentProtectionFullBuild
    ? ContentProtectionOutcome.fullEffect
    : ContentProtectionOutcome.degraded;
