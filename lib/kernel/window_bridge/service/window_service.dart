import 'dart:async';
import 'dart:io' show exit;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../diagnostics/kernel_logger.dart';
import '../../diagnostics/mode_transition_trace.dart';
import '../../persistence/window_persistence.dart';
import '../platform/close_notifier_bridge.dart';
import '../platform/platform_profile.dart';
import '../port/native_window.dart';
import '../port/nativeapi_window.dart';
import '../port/window_resize_edge.dart';
import '../window_mode.dart';
import 'close_sequence.dart';
import 'geometry_restore.dart';
import 'mode_controller.dart';
import 'normal_bounds_tracker.dart';
import 'persist_queue.dart';
import 'resize_session.dart';
import '../../models/window_geometry.dart';

/// 窗口服务 — 门面组合根，行为规格见 ../CONTRACT.md（十条契约）。
///
/// 事件模型（契约 1/2）：不订阅 nativeapi 逐步事件流（三平台共有的拖拽
/// 卡顿根因，取证 docs/audit/resize-drag-ab-2026-11.md）；几何变化检测源 =
/// 引擎指标（[WindowMetricsObserver] → [noteGeometryChanged]），模式靠现查
/// `isMaximized` 校准，关门走 runner 专线（[CloseNotifierBridge]）。
///
/// 本类只做组装与生命周期，行为细节委托协作者：
/// [ResizeSession]（契约 3）、[ModeController]（契约 4）、[GeometryRestore]
/// （契约 5/10）、[PersistQueue]（契约 8）、[CloseSequence]（契约 7）、
/// [NormalBoundsTracker]（契约 9）。
class WindowService {
  /// 创建窗口服务。[bindWindow]/[exitOnClose]/[installCloseNotifier] 为测试
  /// seam：生产分别绑定 [NativeapiWindow.bind]、dart:io exit、
  /// [CloseNotifierBridge.install]。[profile] 缺省生产探测。
  WindowService({
    WindowPersistence? persistence,
    NativeWindow Function()? bindWindow,
    void Function(int code)? exitOnClose,
    WindowPlatformProfile? profile,
    bool Function(void Function() onHostClose)? installCloseNotifier,
  }) : _persistence = persistence ?? WindowPersistence(),
       _installCloseNotifier =
           installCloseNotifier ?? CloseNotifierBridge.install,
       _bindWindow = bindWindow ?? NativeapiWindow.bind,
       _exitOnClose = exitOnClose ?? exit,
       _profile = profile ?? WindowPlatformProfile.detect() {
    // 构造期首挂派生同步钩子：先于一切外部 UI 监听者执行，确保无论订阅
    // mode 还是 isFullscreen 均读到一致新值（D-04 / F1+F2）。
    _mode.attachDerived(_syncFullscreen);
  }

  final WindowPersistence _persistence;
  final NativeWindow Function() _bindWindow;
  final void Function(int code) _exitOnClose;
  final WindowPlatformProfile _profile;
  final bool Function(void Function() onHostClose) _installCloseNotifier;

  NativeWindow? _native;
  bool _revealed = false;
  bool _disposed = false;

  /// runner 关门专线是否已挂上（init 后有效）— 诊断/测试观察位。
  @visibleForTesting
  bool hostCloseBridgeInstalled = false;

  /// 平台画像 — 诊断/测试观察位（UI 经 [needsResizeHotZones] 消费门控）。
  WindowPlatformProfile get platformProfile => _profile;

  bool get needsResizeHotZones => _profile.needsResizeHotZones;

  bool get isContentProtectionSupported =>
      // 走端口成员即可，可答不抛：未绑定（降级模式）下 _native 为 null，
      // 保守 false 是安全真值（UI 隐藏整行；降级态本就无窗口可保护）。
      // 三平台真值（na.Window 静态查询）事实封在 adapter 层——本文件零
      // nativeapi 形状，import 门合规。
      _native?.isContentProtectionSupported ?? false;

  Future<ContentProtectionOutcome> setContentProtection(bool value) async {
    // 形状对齐 setAlwaysOnTop，但刻意不要它的三连早退静默——保护命令的
    // 未绑定必须可见：按弱真相 failed 如实上报，绝不静默 no-op、绝不冒充
    // fullEffect（startDragging 的 _native?. 形态明令禁止复制到这里；
    // UI-SPEC startup-replay backstop 的 kernel 半边）。不做同值去重：
    // 重试语义要求重复应用可达（对照 setAlwaysOnTop 的 value==current 早退）。
    final window = _native;
    if (_disposed || window == null) {
      return ContentProtectionOutcome.failed;
    }
    return window.setContentProtection(value);
  }

  /// 最近一次普通窗口矩形的跟踪器 — 落盘的唯一几何来源（契约 9）。
  /// late final：初始化器需捕获 this（读 _native/_revealed/mode），惰性求值，
  /// 首次使用必在构造完成之后。
  late final NormalBoundsTracker _bounds = NormalBoundsTracker(
    window: () => _native,
    // !_disposed 首项（短路求值次序即防线）：addPostFrameCallback 不可取消，
    // dispose 与 resize 帧尾交叠时滞留回调不得触碰已释放的 mode notifier 与
    // _native —— 与 PersistQueue.isDisposed、noteGeometryChanged 的 disposed
    // 早退同一防线。
    canTrack: () => !_disposed && _revealed && !mode.value.isFullscreen,
    // 帧内 tick 的同步 FFI 采样让位当帧 build/raster：非 idle 相位延后到
    // 帧尾执行（kernel 引用 SchedulerBinding 有先例：resize_frame_metrics.dart）。
    // 防御：binding 未初始化的环境（纯 Dart 测试等）降级为立即采样 —
    // 损失省电时机，不损正确性（与门控降级同哲学）。
    postFrameScheduler: (task) {
      try {
        if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
          task();
        } else {
          SchedulerBinding.instance.addPostFrameCallback((_) => task());
        }
      } on Object {
        task(); // binding 不可用 → 直跑降级
      }
    },
  );

  final _ModeNotifier _mode = _ModeNotifier(WindowMode.windowed);

  /// 窗口模式（单一数据源）。
  ValueNotifier<WindowMode> get mode => _mode;

  /// 派生全屏标志（D-04 / F1+F2 唯一派生源，与 [mode] 同步沿更新）。
  ///
  /// 语义见 ../CONTRACT.md：
  /// - distinct-until-changed：仅在全屏真值边沿通知，`windowed↔maximized`
  ///   来回切换零通知，进/出全屏边沿恰通知一次；
  /// - 与 [mode] 同沿先更：在 [mode] 通知外部监听者前同步落定，UI 侧无论
  ///   读哪一者均见一致新值；
  /// - 供 `PlayerScreen` 外壳与 `CustomTitleBar` 动画壳共享消费，消除最大化
  ///   翻转时的外壳宽重建；[dispose] 时对称摘除同步钩子并释放。
  final ValueNotifier<bool> isFullscreen = ValueNotifier<bool>(
    WindowMode.windowed.isFullscreen,
  );

  final ValueNotifier<bool> isResizing = ValueNotifier(false);
  final ValueNotifier<int> resizeSessionId = ValueNotifier(0);
  final ValueNotifier<bool> isAlwaysOnTop = ValueNotifier(false);

  /// 将最新窗口模式投影到 [isFullscreen]（distinct-until-changed）。
  void _syncFullscreen(WindowMode current) {
    if (_disposed) return;
    final next = current.isFullscreen;
    if (isFullscreen.value != next) {
      isFullscreen.value = next;
    }
  }

  late final ResizeSession _session = ResizeSession(
    isResizing: isResizing,
    sessionId: resizeSessionId,
    onSettled: _onResizeSettled,
  );

  /// G6 过渡诊断 — 非 Release 构造并接入 ModeController 通知 seam
  /// （Release 为 null = 通知调用 `?.` 旁路，零开销直通）。构造只建对象
  /// 不挂 callback（FrameTiming 采集在会话开启时才挂）；dispose 段对称
  /// 摘除（沿本文件 dispose 纪律）。window_bridge→diagnostics 同向先例：
  /// 本文件 kernel_logger import。
  late final ModeTransitionTrace? _trace = kReleaseMode
      ? null
      : ModeTransitionTrace();

  late final ModeController _modeController = ModeController(
    mode: mode,
    window: () => _native,
    onTransitionMoment: _trace?.onMoment,
  );

  late final PersistQueue _persistQueue = PersistQueue(
    persistence: _persistence,
    bounds: _bounds,
    mode: mode,
    isAlwaysOnTop: isAlwaysOnTop,
    supportsWindowPositioning: _profile.supportsWindowPositioning,
    isDisposed: () => _disposed,
  );

  late final GeometryRestore _geometryRestore = GeometryRestore(
    supportsPositioning: _profile.supportsWindowPositioning,
  );

  final List<Future<void> Function()> _closingListeners = [];

  late final CloseSequence _closeSequence = CloseSequence(
    hide: () => _native?.hide(),
    persist: () async {
      // 先等排队中的落盘，避免与关窗落盘交错写同一份快照。
      await _persistQueue.drain();
      await _persistQueue.persistNow();
    },
    closingListeners: () => _closingListeners,
    disposeService: dispose,
    exit: _exitOnClose,
  );

  Future<void>? _initOperation;

  NativeWindow get _bound {
    final window = _native;
    if (window == null) {
      throw StateError('WindowService used before init()');
    }
    return window;
  }

  // --- 生命周期 — init (隐藏态几何恢复) → reveal (亮窗) ---

  /// 绑定窗口并在隐藏态恢复几何。失败可重试，组合根负责降级兜底。
  Future<void> init() {
    if (_disposed) return Future<void>.value();
    return _initOperation ??= _initOnce().catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      _initOperation = null;
      KernelLogger.I.e('[WindowService.init] $error\n$stackTrace');
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  Future<void> _initOnce() async {
    final window = _native ??= _bindWindow();
    // Win10 去 DWM frame 防主题色顶线；先于 hideTitleBar，让原生只重算一次 frame。
    if (_profile.dropDwmFrame) window.hasShadow = false;
    window.hideTitleBar();
    // Win11 圆角精确对齐（不支持平台 no-op）— 自绘 chrome 的圆角语义与
    // 系统窗口轮廓一致；属 chrome 装配的一部分，紧随 hideTitleBar。
    window.applyCornerPreference();
    window.minimumSize = minimumWindowSize;
    // 关门专线注册：用户发起的关窗（Alt+F4/Cmd+W/Cmd+Q/delete-event）→
    // _beginClose（hide-first persist→exit）。注册失败（旧 runner 产物/符号
    // 缺失）仅记日志 — runner 侧放行原生关闭，✕ 按钮的 Dart close() 不受影响。
    hostCloseBridgeInstalled = _installCloseNotifier(
      () => unawaited(_beginClose()),
    );

    final persisted = await _persistence.load();
    if (_disposed) return;
    _bounds.value = _geometryRestore.restore(window, persisted);
    window.isAlwaysOnTop = persisted.alwaysOnTop;
    if (persisted.isMaximized) {
      // 隐藏态 maximize 只记「显示即最大化」标记，不会提前亮窗；runner 首帧
      // Show 直接以最大化形态出现，无普通→最大化闪变。命令同步 marshal，
      // reveal 时按 mode 意图值补发（见 reveal）。
      window.maximize();
    }
    isAlwaysOnTop.value = persisted.alwaysOnTop;
    mode.value = persisted.isMaximized
        ? WindowMode.maximized
        : WindowMode.windowed;
  }

  /// 亮窗 — 首帧栅格化后由组合根调用（v0.0.4 空白窗口修复）。
  /// show + 条件 maximize + focus；同时解除 init 阶段的几何信号抑制。
  Future<void> reveal() async {
    if (_disposed) return;
    _revealed = true;
    final window = _bound..show();
    if (mode.value.isMaximized) {
      window.maximize();
    }
    window.focus();
  }

  /// 降级亮窗 — init/reveal 失败时组合根 best-effort 调用。
  /// 宿主未绑定时无窗口可操作；runner 首帧回调仍会亮窗。
  Future<void> showDegraded() {
    _native?.show();
    return Future<void>.value();
  }

  // --- resize 会话（检测源：引擎指标，契约 2/3/6） ---

  /// 视图尺寸实际变化（引擎指标，来自 [WindowMetricsObserver]）— 拖拽会话
  /// 的默认检测源。didChangeMetrics 由引擎按帧合并，频率远低于原生事件
  /// 洪泛，且不占窗口线程。reveal 前吞掉（契约 6）。
  void noteGeometryChanged() {
    if (_disposed || !_revealed) return;
    // 还原矩形跟踪（tracker 内建节流，60Hz 指标率下开销可忽略）。
    _bounds.noteChanged();
    // 尺寸变化顺带校准一次模式（外部最大化/还原不再依赖事件）。
    _modeController.syncFromNative(revealed: _revealed);
    _session.noteChanged();
  }

  /// 带尺寸几何变化入口（v2，B2 方案② sized seam — 观察者
  /// didChangeMetrics 已在手 physicalSize，直达诊断 trace 几何边沿共采样
  /// [ModeTransitionTrace.noteGeometryEdge]，随后转发既有 [noteGeometryChanged]
  /// —— resize 会话/校准/落盘链路零变化，既有零参入口签名与调用方零改动）。
  /// reveal/disposed 守卫与既有入口同型（契约 6：reveal 前吞掉）。
  void noteGeometryChangedWithSize(Size physicalSize) {
    if (_disposed || !_revealed) return;
    try {
      _trace?.noteGeometryEdge(
        physicalSize.width.round(),
        physicalSize.height.round(),
      );
    } on Object {
      // 诊断面异常不外溢 — 几何共采样不得反噬 resize 会话链路。
    }
    noteGeometryChanged();
  }

  /// 会话结算（ResizeSession 防抖到期，isResizing 已翻 false）。
  void _onResizeSettled() {
    if (_disposed) return;
    // 会话结束再校准一次：覆盖"拖拽中途 isMaximized 翻转但无新指标"的边角。
    _modeController.syncFromNative(revealed: _revealed);
    // 全屏进入/退出触发的 resize 是过渡而非用户意图 — 不落盘。
    if (!mode.value.isFullscreen) _persistQueue.schedule();
  }

  // --- 模式切换 / 置顶 / 最小化 / 拖动（端口命令转发） ---

  Future<void> setMode(WindowMode target) async {
    if (_disposed) return;
    await _modeController.setMode(target);
  }

  Future<void> setAlwaysOnTop(bool value) async {
    final window = _native;
    if (_disposed || window == null || value == isAlwaysOnTop.value) return;
    window.isAlwaysOnTop = value;
    isAlwaysOnTop.value = value;
    _persistQueue.schedule();
  }

  Future<void> minimize() async {
    if (_disposed) return;
    _native?.minimize();
  }

  /// 聚焦窗口 — 二次启动路由（12-02 D-03）纯命令转发，与 minimize/
  /// startResizing 同款端口透传形态。未绑定/已释放静默 no-op（bootstrap
  /// 早期二启聚焦时窗口可能尚未 init 绑定，属正常形态不报错）。
  void focus() {
    if (_disposed) return;
    _native?.focus();
  }

  /// 任务栏进度命令转发（12-02 D-02）— 端口纯命令（契约 1：零事件面），
  /// 与 focus 同款未绑定/已释放静默 no-op 形态。
  void setTaskbarProgress({
    required WindowTaskbarProgress state,
    double? value,
  }) {
    if (_disposed) return;
    _native?.setTaskbarProgress(state: state, value: value);
  }

  Future<void> startDragging() async {
    // 降级模式（init 失败）下窗口未绑定 — 手势回调静默无效，不抛。
    if (!_disposed) _native?.startDragging();
  }

  void startResizing(WindowResizeEdge edge) {
    if (!_disposed) _native?.startResizing(edge);
  }

  void titleBarDoubleClick() {
    if (!_disposed) _native?.performTitleBarDoubleClick();
  }

  // --- 关窗时序（hide-first，契约 7） ---

  Future<void> close() async {
    if (_disposed) return;
    await _beginClose();
  }

  /// 关窗时序的唯一入口 — 重复触发（✕ 连点 / 外部专线回调）共享同一次执行。
  Future<void> _beginClose() {
    _session.cancel();
    return _closeSequence.begin();
  }

  void Function() addClosingListener(Future<void> Function() listener) {
    _closingListeners.add(listener);
    // 移除函数幂等 — remove 对不存在元素是 no-op，重复调用安全。
    return () => _closingListeners.remove(listener);
  }

  // --- 持久化 / 测试观察位 ---

  /// 当前排队中的落盘 — 测试等待落盘完成用，避免依赖真实延时。
  @visibleForTesting
  Future<void> get pendingPersist => _persistQueue.pending;

  /// 关窗序列的执行体 — 测试等待关窗完成用。
  @visibleForTesting
  Future<void>? get closeOperation => _closeSequence.operation;

  /// 关窗监听注册表快照 — 测试观察位（R4 陷阱 R3：注册表私有无观察位时
  /// DI 接线类断言失据；照 pendingPersist/closeOperation 先例形态补最小
  /// 观察面）。只读副本（按注册序）：长度 = 注册计数；调用元素 = 按序手动
  /// 触发（模拟关窗序列第 3 步）；dispose 后长度归零 = 幂等移除证据。
  /// 不改变注册表语义——注册/触发/移除仍走生产路径（[addClosingListener] /
  /// [CloseSequence] / 返回的移除函数）。
  @visibleForTesting
  List<Future<void> Function()> get closingListeners =>
      List.of(_closingListeners);

  // --- 释放 ---

  /// 释放窗口资源；重复调用安全。关窗序列末尾自动调用。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _session.cancel();
    _bounds.dispose();
    _modeController.dispose();
    _trace?.dispose();
    _native?.dispose();
    _mode.detachDerived();
    isFullscreen.dispose();
    mode.dispose();
    isResizing.dispose();
    resizeSessionId.dispose();
    isAlwaysOnTop.dispose();
  }
}

/// 带同步派生钩子的窗口模式通知器 — 支撑 [WindowService.isFullscreen] 唯一
/// 派生源，在不引入窗口层事件回调注册形态的前提下（契约 1 源码扫门合规）
/// 保证派生同步先于外部监听者完成。
class _ModeNotifier extends ValueNotifier<WindowMode> {
  _ModeNotifier(super.value);

  void Function(WindowMode)? _onDerivedSync;

  /// 挂接派生同步回调（构造期调用）。
  void attachDerived(void Function(WindowMode) onSync) {
    _onDerivedSync = onSync;
  }

  /// 对称摘除派生同步回调（释放期调用）。
  void detachDerived() {
    _onDerivedSync = null;
  }

  @override
  void notifyListeners() {
    // 此时 super.value 已落定为新模式：先投影派生全屏标志再广播 mode，
    // 任一侧监听者触发时两个通知器的现值都已同步。
    _onDerivedSync?.call(value);
    super.notifyListeners();
  }

  @override
  void dispose() {
    _onDerivedSync = null;
    super.dispose();
  }
}
