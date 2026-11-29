/// G6 过渡诊断 — setMode 五时刻 + 过渡后 ~15 帧闭窗逐帧序列导出。
///
/// [ModeTransitionTrace] 经 mode_controller 的可空通知 seam
/// （`onTransitionMoment`）接收五时刻（intent/uiSwap/suppress/snap/
/// calibrate）；首个 intent/uiSwap 时刻开启一次过渡会话，闭窗采集后续
/// [FrameTiming]（帧数上限 ~15 或墙钟上限 2s，先到即收窗），输出单条
/// `mode_transition_trace` 结构化 debug 记录（research 盘点四 §4.1 +
/// FE-BASE-01 D 列 + 采集规程要点 3：过渡样本 = 一次 setMode 提交 →
/// 后续 ~15 帧闭窗）。
///
/// 输出 schema（字段名在本头注定版，machine-readable，改动须同步
/// mode_transition_trace_test 锁字段用例）：
///
/// - `schemaVersion`: 1
/// - `sessionKind`: 'fullscreen-enter' / 'fullscreen-exit' / 'maximize' /
///   'restore'（与探针 sessionKind 词表对齐）
/// - `intentToUiSwapUs`: intent→uiSwap 偏移 µs，intent 为 0 参考点
///   （intent 仅 fullscreen-enter 会话存在；其余会话为 null）
/// - `uiSwapToSuppressUs` / `uiSwapToSnapUs` / `uiSwapToCalibrateUs`:
///   uiSwap（= mode 提交时刻，D 列口径）→各时刻偏移 µs（时刻未到为 null）
/// - `frameSequence`: 闭窗顺序有界列表 [{index, buildUs, rasterUs,
///   totalSpanUs, jank30}] — index 自 0 起（相对会话开启），jank30 =
///   totalSpanUs 严格超 30fps 预算（沿 ResizeFrameMetricsReducer
///   .frameBudget30Us 口径，恰好等于不记）
/// - `jank30Count` / `sampleCount`: 闭窗内统计
///
/// Debug/Profile 默认启用、Release 默认禁用（零挂载零通知）；dispose 摘
/// timings callback 与墙钟兜底 Timer（幂等，T-07-02）。会话闭窗双上限
/// （帧数 + 墙钟）防引擎不产帧时记录悬挂。不订阅不归因 mpv 侧（纹理归因
/// 列属探针，07-02 域）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../window_bridge/service/mode_controller.dart';
import '../window_bridge/window_mode.dart';
import 'kernel_logger.dart';
import 'resize_frame_metrics.dart' show ResizeFrameMetricsReducer;

/// 单帧过渡时序样本 — 单位统一为微秒。
@immutable
final class ModeTransitionFrameSample {
  /// 创建不可变的帧时序快照（index 为会话内 0 起序号）。
  const ModeTransitionFrameSample({
    required this.index,
    required this.buildUs,
    required this.rasterUs,
    required this.totalSpanUs,
  });

  /// 会话内帧序号（0 起，闭窗顺序）。
  final int index;

  /// Flutter build 阶段耗时。
  final int buildUs;

  /// Flutter raster 阶段耗时。
  final int rasterUs;

  /// 从帧开始到结束的总跨度，包含流水线等待。
  final int totalSpanUs;

  /// jank30 标记 — totalSpan 严格超 30fps 预算（恰好等于预算不记，
  /// 与 ResizeFrameMetricsReducer.frameBudget30Us 同口径）。
  bool get jank30 => totalSpanUs > ResizeFrameMetricsReducer.frameBudget30Us;

  /// 转为稳定的 machine-readable 日志字段（frameSequence 列表元素）。
  Map<String, Object?> toContext() => <String, Object?>{
    'index': index,
    'buildUs': buildUs,
    'rasterUs': rasterUs,
    'totalSpanUs': totalSpanUs,
    'jank30': jank30,
  };
}

/// 过渡会话类 — 与探针 sessionKind 词表对齐的四值枚举。
enum ModeTransitionSessionKind {
  /// 进全屏（intent 开启）。
  fullscreenEnter('fullscreen-enter'),

  /// 退出全屏（uiSwap→windowed 开启，会话内见 suppress 时刻）。
  fullscreenExit('fullscreen-exit'),

  /// windowed→maximized（uiSwap→maximized 开启）。
  maximize('maximize'),

  /// maximized→windowed（uiSwap→windowed 开启且无 suppress 时刻）。
  restore('restore');

  const ModeTransitionSessionKind(this.label);

  /// 结构化日志中的字符串形态。
  final String label;
}

/// 墙钟兜底调度函数形态 — (时长, 回调) → Timer。
typedef ModeTransitionCapScheduler = Timer Function(
  Duration duration,
  void Function() callback,
);

/// 会话式过渡五时刻 + 逐帧序列诊断器。
///
/// 默认在 Debug/Profile 启用、Release 禁用；[enabled] 可注入以验证生命
/// 周期，[monotonicNow] 注入确定性时钟（沿 VideoTextureResizeProbe 先例）。
final class ModeTransitionTrace {
  /// 墙钟兜底默认调度 — 走 [Zone.root] 计时器。
  ///
  /// 为什么不是裸 `Timer(...)`：testWidgets 的 FakeAsync 会捕获测试体内
  /// 创建的一切 Timer，postTest 的「零悬挂 Timer」不变量（flutter_test
  /// binding.dart _verifyInvariants）会把 2s 兜底计时器打红为
  /// 「A Timer is still pending」—— 而既有 widget 测试的服务 dispose 在
  /// group 级 tearDown（晚于 postTest），来不及摘。root-zone Timer 不入
  /// FakeAsync 账本（测试零悬挂），生产语义与普通 Timer 完全一致。回调带
  /// on Object 容纳 — 诊断面收窗异常不得外溢到 root zone（T-07-02）。
  static Timer _defaultCapScheduler(
    Duration duration,
    void Function() callback,
  ) => Zone.root.createTimer(duration, () {
    try {
      callback();
    } on Object {
      // 诊断面收窗异常不外溢 — 会话由下一次过渡或 dispose 收敛。
    }
  });

  /// 创建过渡诊断器 — 构造只建对象与锚点时钟，不挂任何 callback；
  /// FrameTiming 采集与墙钟兜底 Timer 在会话开启时才挂载。
  ///
  /// [logger] 不在构造期解析默认值（StartupTimeline 的 `logger ??
  /// KernelLogger.I` 构造期解析形态在此不适用）：本类经 WindowService
  /// 隐式构造，宿主测试环境可能未 init KernelLoggerImpl —— 构造期访问
  /// `KernelLogger.I` 会以 StateError 反噬 setMode 行为路径（T-07-01
  /// seam 自守纪律）。默认解析延迟到首次输出并带 isInitialized 守卫
  ///（见 [_log]），未初始化环境静默降级。
  ModeTransitionTrace({
    KernelLogger? logger,
    bool enabled = !kReleaseMode,
    Duration Function()? monotonicNow,
    int frameWindowSize = frameWindowSizeDefault,
    Duration wallClockCap = const Duration(seconds: 2),
    // 注入 seam — 单测注入 fakeAsync 原生 Timer 使墙钟收窗可用 elapse
    // 驱动（默认 root-zone Timer 不入 FakeAsync 账本，见上方说明）。
    ModeTransitionCapScheduler scheduleWallClockCap = _defaultCapScheduler,
  }) : _loggerOverride = logger,
       _isEnabled = enabled,
       _stopwatch = monotonicNow == null ? (Stopwatch()..start()) : null,
       _monotonicNow = monotonicNow,
       _frameLimit = frameWindowSize,
       _cap = wallClockCap,
       _scheduleCap = scheduleWallClockCap;

  /// 闭窗帧数上限 — 过渡样本定义（research 采集规程要点 3）：一次
  /// setMode 提交 → 后续 ~15 帧闭窗。
  static const int frameWindowSizeDefault = 15;

  /// 墙钟闭窗上限默认值 — 引擎不产帧时兜底收窗，记录不悬挂（T-07-02）。
  static const Duration wallClockCapDefault = Duration(seconds: 2);

  final KernelLogger? _loggerOverride;
  final bool _isEnabled;

  /// 输出用 logger — 注入优先；缺省在输出时刻带守卫解析（构造期不解析，
  /// 未初始化环境静默降级 — 诊断绝不反噬行为路径）。null = 本次输出跳过。
  KernelLogger? get _log {
    final override = _loggerOverride;
    if (override != null) return override;
    if (!KernelLoggerImpl.isInitialized) return null;
    return KernelLogger.I;
  }

  /// 单调锚点时钟 — 构造即 start 且永不 stop（会话时刻戳 µs 来源）；
  /// 测试注入 [monotonicNow] 时保持 null。
  final Stopwatch? _stopwatch;
  final Duration Function()? _monotonicNow;

  /// 闭窗帧数上限（可注入收窄测试面）。
  final int _frameLimit;

  /// 墙钟闭窗上限（可注入收窄测试面）。
  final Duration _cap;

  /// 墙钟兜底调度 seam（默认 root-zone，见 [_defaultCapScheduler]）。
  final ModeTransitionCapScheduler _scheduleCap;

  bool _sessionActive = false;
  bool _disposed = false;
  ModeTransitionSessionKind? _sessionKind;

  /// 本会话五时刻首现时刻戳（µs）— 同名时刻以首点为准（与 StartupTimeline
  /// mark 的 putIfAbsent 纪律一致）。
  final Map<String, int> _moments = {};

  final List<ModeTransitionFrameSample> _samples = [];
  Timer? _capTimer;

  /// 当前锚点时刻（µs）— 注入时钟优先，缺省读独立锚点 Stopwatch。
  int _nowUs() {
    final injected = _monotonicNow?.call();
    if (injected != null) return injected.inMicroseconds;
    return _stopwatch?.elapsedMicroseconds ?? 0;
  }

  /// 五时刻入口 — mode_controller.onTransitionMoment seam 的接线下游。
  ///
  /// 纯同步：记录单调时刻戳 +（会话开启时）挂 FrameTiming 采集与墙钟
  /// 兜底 Timer。首个 intent/uiSwap 开启会话；无会话时其余时刻忽略
  /// （残留兜底恢复路径无会话归属，见 mode_controller 的兜底分支）。
  void onMoment(String moment, WindowMode target) {
    if (_disposed || !_isEnabled) return;
    if (!_sessionActive) {
      final opens =
          moment == ModeController.momentIntent ||
          moment == ModeController.momentUiSwap;
      if (!opens) return;
      _openSession(moment, target);
    }
    _moments.putIfAbsent(moment, _nowUs);
  }

  /// 开启一次过渡会话 — 挂 FrameTiming 采集 + 启动墙钟兜底。
  ///
  /// sessionKind 开启即定：intent（或 uiSwap 目标为 fullscreen）=
  /// fullscreen-enter；uiSwap 目标 maximized = maximize；uiSwap 目标
  /// windowed 时 fullscreen-exit 与 restore 同形（区分依据 = 会话内是否
  /// 见 suppress 时刻），延迟到收窗时裁决。
  void _openSession(String moment, WindowMode target) {
    _sessionActive = true;
    _moments.clear();
    _samples.clear();
    _sessionKind = moment == ModeController.momentIntent || target.isFullscreen
        ? ModeTransitionSessionKind.fullscreenEnter
        : target.isMaximized
        ? ModeTransitionSessionKind.maximize
        : null; // windowed：收窗时按 suppress 在场裁决
    _frameCount = 0;
    try {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    } on Object {
      // binding 未初始化环境（纯 Dart 测试等）降级 — 无引擎帧可采，
      // 墙钟兜底 Timer 照常收窗（window_service._bounds postFrameScheduler
      // 同款防线；Error 家族一并容纳保证会话路径不因诊断面抛出）。
    }
    _capTimer = _scheduleCap(_cap, _closeSession);
  }

  int _frameCount = 0;

  /// 引擎帧回调 — 逐帧转入有界样本列表，帧数到顶即收窗。
  void _onTimings(List<FrameTiming> timings) {
    if (_disposed || !_sessionActive) return;
    for (final timing in timings) {
      _addSample(
        ModeTransitionFrameSample(
          index: _frameCount,
          buildUs: timing.buildDuration.inMicroseconds,
          rasterUs: timing.rasterDuration.inMicroseconds,
          totalSpanUs: timing.totalSpan.inMicroseconds,
        ),
      );
    }
  }

  /// 样本入列 + 计数收窗 — 真实帧与测试注入 seam 共用同一边界。
  void _addSample(ModeTransitionFrameSample sample) {
    if (_disposed || !_sessionActive) return;
    _samples.add(sample);
    _frameCount++;
    if (_frameCount >= _frameLimit) _closeSession();
  }

  /// 向活跃会话注入确定性帧样本，仅供回归测试避免依赖 Flutter 帧调度
  /// 时序。生产采集始终经由 [_onTimings] 转换 [FrameTiming]；此 seam 保留
  /// 相同的 disposed/active 会话边界，因此测试不会绕过实际生命周期语义
  /// （沿 ResizeFrameMetrics.recordSamplesForTesting 先例）。
  @visibleForTesting
  void recordSamplesForTesting(Iterable<ModeTransitionFrameSample> samples) {
    if (_disposed || !_sessionActive) return;
    for (final sample in samples) {
      _addSample(sample);
    }
  }

  /// 收窗 — 摘 callback 与兜底 Timer，输出单条结构化记录。
  void _closeSession() {
    if (!_sessionActive) return;
    _sessionActive = false;
    _capTimer?.cancel();
    _capTimer = null;
    try {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    } on Object {
      // 与 _openSession 的挂载降级对称 — binding 不可用即无挂载可摘。
    }
    _emit();
  }

  /// 输出 mode_transition_trace — 单条 debug 结构化记录。
  ///
  /// 先构建 context 再清会话状态，最后调用可重入的外部 logger（沿
  /// resize_frame_metrics._endSession 纪律：若日志 sink 同步开启下一次
  /// 过渡，旧收尾不能在返回后清掉新会话已采集的数据）。
  void _emit() {
    final kind =
        _sessionKind ??
        (_moments.containsKey(ModeController.momentSuppress)
            ? ModeTransitionSessionKind.fullscreenExit
            : ModeTransitionSessionKind.restore);
    int? offsetUs(String fromMoment, String toMoment) {
      final from = _moments[fromMoment];
      final to = _moments[toMoment];
      if (from == null || to == null) return null;
      return to - from;
    }

    final frameSequence = <Map<String, Object?>>[
      for (final sample in _samples) sample.toContext(),
    ];
    final jank30Count = _samples.where((sample) => sample.jank30).length;
    final context = <String, Object?>{
      'schemaVersion': 1,
      'sessionKind': kind.label,
      'intentToUiSwapUs': offsetUs(
        ModeController.momentIntent,
        ModeController.momentUiSwap,
      ),
      'uiSwapToSuppressUs': offsetUs(
        ModeController.momentUiSwap,
        ModeController.momentSuppress,
      ),
      'uiSwapToSnapUs': offsetUs(
        ModeController.momentUiSwap,
        ModeController.momentSnap,
      ),
      'uiSwapToCalibrateUs': offsetUs(
        ModeController.momentUiSwap,
        ModeController.momentCalibrate,
      ),
      'frameSequence': frameSequence,
      'jank30Count': jank30Count,
      'sampleCount': _samples.length,
    };
    // 状态先清（新会话可立即开启），context 已快照（可重入安全）。
    _moments.clear();
    _samples.clear();
    _frameCount = 0;
    _sessionKind = null;
    _log?.debug('mode_transition_trace', context: context);
  }

  /// 摘除 timings callback 与墙钟兜底 Timer；重复调用安全（幂等）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _capTimer?.cancel();
    _capTimer = null;
    if (_sessionActive) {
      _sessionActive = false;
      try {
        SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      } on Object {
        // 挂载降级对称 — binding 不可用即无挂载可摘。
      }
    }
    _moments.clear();
    _samples.clear();
    _frameCount = 0;
    _sessionKind = null;
  }
}
