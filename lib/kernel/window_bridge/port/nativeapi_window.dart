import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:ui';

import 'package:nativeapi/nativeapi.dart' as na;

import '../../bridge/win32/dwm_frame_bridge.dart';
import '../../diagnostics/kernel_logger.dart';
import '../platform/platform_profile.dart';
import '../platform/runner_symbol_lookup.dart';
import '../platform/window_handle_locator.dart';
import 'native_window.dart';
import 'window_resize_edge.dart';

/// [NativeWindow] 的生产实现 — nativeapi 的 [na.Window]，**纯命令通道**。
///
/// nativeapi 适配器之一（窗口命令通道）；文件/字幕对话框适配器另见
/// `features/player/native_file_dialog_adapters.dart`。其余代码只见
/// [NativeWindow] 与 `showSystemOpenDialog`。
///
/// 契约 1（CONTRACT.md）：**不注册**任何事件监听 — nativeapi 在窗口线程
/// 按步构建 Moved/Resized 并跨语言投递，是边缘拖拽"内容追边框"的主犯
/// （三平台共有设计，取证 docs/audit/resize-drag-ab-2026-11.md）。
/// 几何变化检测走 WindowMetricsObserver（引擎指标），关门走
/// CloseNotifierBridge（runner 专线），模式落定用现查校准。
class NativeapiWindow implements NativeWindow {
  NativeapiWindow._(this._window, this._windowsBuildNumber, this._hwnd);

  /// 绑定当前 runner 窗口。
  ///
  /// 句柄定位 = [WindowHandleLocator] 策略链：runner 导出符号
  /// （SimplerPlayerGetMainWindowHandle，隐藏态可用）优先，平台 fallback
  /// 兜底（Windows=FindWindowExW 枚举；macOS/Linux=WindowManager
  /// getCurrent/getAll — 注意 getCurrent 在隐藏态/非属主线程可能为 null，
  /// 因此仅作符号缺失时的降级）。找不到窗口抛 [StateError]。
  ///
  /// [locateHandle]/[windowsBuildNumber] 均为测试 seam（生产为 null → 默认
  /// 策略链/默认探针；后者供内容保护三态分类注入 build 号）。
  factory NativeapiWindow.bind({
    int? Function()? locateHandle,
    int? Function()? windowsBuildNumber,
  }) {
    final locate =
        locateHandle ??
        WindowHandleLocator(
          defaultHandleStrategies(managerFallback: _managerFallbackHandle),
        ).locate;
    // 保留定位到的原始 HWND：DWM 属性 API 需要真实窗口句柄，而 nativeapi
    // 包装对象的 nativeHandle 并非 HWND（实测 DwmSetWindowAttribute 返回 E_HANDLE）。
    final handle = locate();
    final window = _wrap(handle);
    if (window == null || handle == null) {
      throw StateError('window: Flutter host window not found');
    }
    return NativeapiWindow._(
      window,
      windowsBuildNumber ?? _defaultWindowsBuildNumber,
      handle,
    );
  }

  static na.Window? _wrap(int? handle) {
    if (handle == null || handle == 0) return null;
    return na.Window.createWithNativeWindow(
      ffi.Pointer<ffi.Void>.fromAddress(handle),
    );
  }

  /// nativeapi WindowManager 兜底 — 返回窗口句柄地址（供 locator 统一
  /// 走 int? 协议）。nativeapi 类型不出本文件。
  static int? _managerFallbackHandle() {
    final manager = na.WindowManager.instance;
    final window = manager.getCurrent() ?? manager.getAll().firstOrNull;
    return window?.nativeNumber;
  }

  /// 必须长期持有同一个 [na.Window]：最小尺寸 handler 与其寿命绑定。
  final na.Window _window;

  /// bind 时定位到的原生 HWND（DWM 属性 API 用；非 nativeapi 包装对象句柄）。
  final int _hwnd;

  /// Windows build 号探针（恒非空；bind 内以默认链兜底）— 内容保护三态
  /// 分类的唯一输入：BOOL 只作应用成败证据，全效与否只认 build 号
  /// （CAP-01，pre-19041 的 BOOL true 实为 WDA_MONITOR 降级）。
  final int? Function() _windowsBuildNumber;

  /// 生产默认 build 探针 — 仅 Windows 解析 Platform.operatingSystemVersion
  /// （`Build (\d+)` 正则的单一格式假设源在
  /// [WindowPlatformProfile.parseWindowsBuild]）；非 Windows / 解析失败
  /// 返回 null（null 在分类器处按 degraded 弱真相兜底，fail-safe）。
  static int? _defaultWindowsBuildNumber() => Platform.isWindows
      ? WindowPlatformProfile.parseWindowsBuild(Platform.operatingSystemVersion)
      : null;

  @override
  void show() => _window.show();
  @override
  void hide() => _window.hide();
  @override
  void focus() => _window.focus();

  @override
  void maximize() => _window.maximize();
  @override
  void unmaximize() => _window.unmaximize();
  @override
  void minimize() => _window.minimize();
  @override
  bool get isMaximized => _window.isMaximized;
  @override
  bool get isMinimized => _window.isMinimized;

  @override
  bool get isFullScreen => _window.isFullScreen;
  @override
  set isFullScreen(bool value) => _window.isFullScreen = value;

  @override
  bool get isAlwaysOnTop => _window.isAlwaysOnTop;
  @override
  set isAlwaysOnTop(bool value) => _window.isAlwaysOnTop = value;

  @override
  Rect get bounds => _window.bounds.toRect();
  @override
  set bounds(Rect value) => _window.bounds = value.toNative();

  @override
  void setSize(Size size) => _window.setSize(size.toNative(), false);
  @override
  void center() => _window.center();

  @override
  set minimumSize(Size value) {
    // Windows：走 runner 导出符号 + WM_GETMINMAXINFO，不走 nativeapi 的
    // minimumSize setter — 后者注册 WindowMessageDispatcher handler 时对
    // 宿主窗口做 GWLP_WNDPROC 全量替换，拖拽热路径每条消息都付 dispatcher
    // 互斥锁税（事件钩子家族问题：libnativeapi/nativeapi#40；修复经
    // nativeapi-core PR #96/#97 + Dart PR #43，已随 nativeapi 0.6.2 发版
    // 2026-11-22 落地——绕行保留，重估需 A/B 证据：按 resize-drag-ab 方法学
    // 对比 0.6.2 setter 路径与 runner 符号路径的帧时序，达标方可简化）。
    // WM_GETMINMAXINFO 是 DefWindowProc 的既有查询点，零额外开销。
    // 符号缺失（旧 runner 产物）或平台异常时降级回 nativeapi setter，
    // 保底约束不丢。
    // macOS/Linux：dispatcher 不参与 resize 热路径（GTK/AppKit 机制不同），
    // 直接走 nativeapi。
    if (Platform.isWindows && _setRunnerMinSize(value)) return;
    _window.minimumSize = value.toNative();
  }

  /// runner 导出符号 `SimplerPlayerSetMinWindowSize`（flutter_window.cpp，
  /// 与 [WindowHandleLocator] 的 runner 符号同款模式）；查不到返回 false。
  ///
  /// 查找经统一双查 helper 收口（runner_symbol_lookup.dart：进程全局查不到
  /// 再试可执行文件静态符号表，与关门桥/句柄定位同语义单点）；查找与调用
  /// 解耦 — 调用异常不再触发第二次查找。
  static bool _setRunnerMinSize(Size value) {
    final setMinSize = lookupRunnerSymbol(
      (lib) =>
          lib.lookupFunction<
            ffi.Void Function(ffi.Int32, ffi.Int32),
            void Function(int, int)
          >('SimplerPlayerSetMinWindowSize'),
    );
    if (setMinSize == null) return false;
    try {
      setMinSize(value.width.round(), value.height.round());
      return true;
    } on Object {
      // 平台调用异常时同样由调用方降级回 nativeapi setter，保底约束不丢。
      return false;
    }
  }

  @override
  set hasShadow(bool value) => _window.hasShadow = value;

  @override
  void hideTitleBar() => _window.titleBarStyle = na.TitleBarStyle.hidden;

  @override
  void applyCornerPreference() {
    // Win11 圆角精确对齐：显式请求 DWM 标准圆角（round），自绘 chrome 的
    // 圆角语义与系统窗口轮廓一致；最大化/全屏时 DWM 自动回方角。不支持
    // 圆角偏好的平台（Win10、语义不同的 macOS/Linux）no-op。
    if (!na.Window.isCornerPreferenceSupported()) return;
    _window.setCornerPreference(na.WindowCornerPreference.round);
  }

  @override
  void setFullscreenFrameSuppressed(bool suppressed) {
    // FS-01③ 门控加固（D-03，FULLSCREEN-GAP-PROBE §7.3）：门控 =
    // 「Platform.isWindows + 桥内 HRESULT 判定」。旧的构建号解析门控
    // （_windowsBuildNumber() == null → 静默 no-op）在 build 号解析失败时
    // 会让全屏抑制整个静默失效（缝隙复发且无任何信号），故移除 — 失败
    // 语义由 setDwmFrameSuppressed 桥内如实上报（失败记日志返回 false）。
    // Platform.isWindows 在 adapter 层是既准例外（上方 minimumSize 分支
    // 先例），不扩散到 service/port 其他文件。[_hwnd] 为 bind 时定位的 HWND。
    if (!Platform.isWindows) return;
    setDwmFrameSuppressed(_hwnd, suppressed: suppressed);
  }

  @override
  bool get isContentProtectionSupported =>
      na.Window.isContentProtectionSupported();

  @override
  ContentProtectionOutcome setContentProtection(bool enabled) {
    // 三态如实上报（CAP-01）：nativeapi 的 BOOL 在 pre-19041 Windows 也返回
    // true（WDA_MONITOR 黑块降级，RESEARCH §0.6.2 源码核实）——BOOL 一律不
    // 作全效证据，全效与否由 build 号分类，不可解析按 degraded 弱真相兜底。
    if (!na.Window.isContentProtectionSupported()) {
      // 防御性收口（理论不可达：不支持的平台上 UI 已隐藏开关）。
      return ContentProtectionOutcome.failed;
    }
    final applied = _window.setContentProtection(enabled);
    // OFF 方向的清除失败同样如实 failed——research sketch 的 !enabled 早退
    // 会吞掉这个失败（checker 建议 3）；保护命令上不存在静默 no-op 形态。
    if (!applied) return ContentProtectionOutcome.failed;
    // 关闭成功即全效——清除无降级语义（WDA_NONE 没有弱真相形态）。
    if (!enabled) return ContentProtectionOutcome.fullEffect;
    // macOS 结构性全效（sharingType 写入自校验）；Linux 由上面的 supported
    // 门拦（stub false），不会走到这里。
    if (!Platform.isWindows) return ContentProtectionOutcome.fullEffect;
    return classifyContentProtectionOnWindows(_windowsBuildNumber());
  }

  @override
  List<Rect> get workAreas => na.DisplayManager.instance
      .getAll()
      .map((display) => display.workArea.toRect())
      .toList(growable: false);

  @override
  void startDragging() => _window.startDragging();

  /// taskbar 不可用降级只告警一次（Taskbar API 不可用平台 — Window.taskbar
  /// getter 返回 null；重复 setTaskbarProgress 不刷日志，静默降级纪律）。
  bool _taskbarUnavailableLogged = false;

  /// 任务栏进度命令（D-02 仅进度族）— na.Window.taskbar 纯命令转发。
  ///
  /// state 映射 na.TaskbarProgressState（none/normal/paused；indeterminate/
  /// error 不暴露——D-02 裁决）。契约 1 纯命令：零监听零订阅（thumbnail
  /// 按钮/overlay 族不触碰）。T-12-05 防线②：越界 value 不出 FFI（映射层
  /// clamp 为防线①）；none 态拒绝携带 value（端口契约）。
  @override
  void setTaskbarProgress({
    required WindowTaskbarProgress state,
    double? value,
  }) {
    final na.WindowTaskbar? taskbar = _window.taskbar;
    if (taskbar == null) {
      if (!_taskbarUnavailableLogged) {
        _taskbarUnavailableLogged = true;
        KernelLogger.I.w(
          '[NativeapiWindow] taskbar progress unavailable '
          '(Window.taskbar == null) — setTaskbarProgress degraded to no-op',
        );
      }
      return;
    }
    final nativeState = switch (state) {
      WindowTaskbarProgress.none => na.TaskbarProgressState.none,
      WindowTaskbarProgress.normal => na.TaskbarProgressState.normal,
      WindowTaskbarProgress.paused => na.TaskbarProgressState.paused,
    };
    taskbar.setProgressState(nativeState);
    if (value != null && state != WindowTaskbarProgress.none) {
      taskbar.setProgressValue(value.clamp(0.0, 1.0).toDouble());
    }
  }

  @override
  void startResizing(WindowResizeEdge edge) =>
      _window.startResizing(edge.toNative());

  @override
  void performTitleBarDoubleClick() => _window.performTitleBarDoubleClick();

  /// 无监听器可摘、无流可关（契约 1：零订阅）；保留方法满足端口契约。
  @override
  // ignore: no-empty-block
  void dispose() {}
}

// nativeapi 自带 Point/Size/Rectangle，与 dart:ui 同名 — 在此做最小转换，
// 窗口几何全部以逻辑像素进出（匿名扩展按接收者类型隐式解析）。
extension on Rect {
  na.Rectangle toNative() =>
      na.Rectangle(x: left, y: top, width: width, height: height);
}

extension on na.Rectangle {
  Rect toRect() => Rect.fromLTWH(x, y, width, height);
}

extension on Size {
  na.Size toNative() => na.Size(width: width, height: height);
}

extension on WindowResizeEdge {
  na.ResizeEdge toNative() => switch (this) {
    WindowResizeEdge.top => na.ResizeEdge.top,
    WindowResizeEdge.bottom => na.ResizeEdge.bottom,
    WindowResizeEdge.left => na.ResizeEdge.left,
    WindowResizeEdge.right => na.ResizeEdge.right,
    WindowResizeEdge.topLeft => na.ResizeEdge.topLeft,
    WindowResizeEdge.topRight => na.ResizeEdge.topRight,
    WindowResizeEdge.bottomLeft => na.ResizeEdge.bottomLeft,
    WindowResizeEdge.bottomRight => na.ResizeEdge.bottomRight,
  };
}
