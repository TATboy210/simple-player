/// resize 期间帧时序诊断与纯统计归约。
///
/// Debug/Profile 模式监听 resize 会话并采集 [FrameTiming]；Release 默认禁用，
/// 不注册 listener 或 timings callback。统计层与 Flutter 帧对象解耦，便于用整数
/// 微秒稳定比较 build/raster/totalSpan 的尾部延迟。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../window_bridge/window_bridge.dart';
import 'fullscreen_session_kind.dart';
import 'kernel_logger.dart';

/// 单帧 resize 时序样本，单位统一为微秒。
@immutable
final class ResizeFrameSample {
  /// 创建不可变的帧时序快照。
  const ResizeFrameSample({
    required this.buildUs,
    required this.rasterUs,
    required this.totalSpanUs,
  });

  /// Flutter build 阶段耗时。
  final int buildUs;

  /// Flutter raster 阶段耗时。
  final int rasterUs;

  /// 从帧开始到结束的总跨度，包含流水线等待。
  final int totalSpanUs;
}

/// 某一时序维度的聚合统计，单位为微秒。
@immutable
final class ResizeTimingSummary {
  /// 创建聚合结果。
  const ResizeTimingSummary({
    required this.avgUs,
    required this.p50Us,
    required this.p95Us,
    required this.p99Us,
    required this.maxUs,
  });

  /// 空样本使用的零值结果。
  const ResizeTimingSummary.zero()
    : avgUs = 0,
      p50Us = 0,
      p95Us = 0,
      p99Us = 0,
      maxUs = 0;

  final int avgUs;
  final int p50Us;
  final int p95Us;
  final int p99Us;
  final int maxUs;

  @override
  bool operator ==(Object other) =>
      other is ResizeTimingSummary &&
      avgUs == other.avgUs &&
      p50Us == other.p50Us &&
      p95Us == other.p95Us &&
      p99Us == other.p99Us &&
      maxUs == other.maxUs;

  @override
  int get hashCode => Object.hash(avgUs, p50Us, p95Us, p99Us, maxUs);
}

/// 一次 resize `drag+settle` 会话的完整摘要。
@immutable
final class ResizeFrameSummary {
  /// 创建不可变的会话摘要。
  const ResizeFrameSummary({
    required this.sampleCount,
    required this.build,
    required this.raster,
    required this.totalSpan,
    required this.jank60Count,
    required this.jank30Count,
  });

  /// 结构化日志固定字段；修改字段时测试会显式提示 schema 变化。
  static const Set<String> contextKeys = {
    'schemaVersion',
    'sessionId',
    'sessionKind',
    'sampleCount',
    'buildAvgUs',
    'buildP50Us',
    'buildP95Us',
    'buildP99Us',
    'buildMaxUs',
    'rasterAvgUs',
    'rasterP50Us',
    'rasterP95Us',
    'rasterP99Us',
    'rasterMaxUs',
    'totalAvgUs',
    'totalP50Us',
    'totalP95Us',
    'totalP99Us',
    'totalMaxUs',
    'jank60Count',
    'jank60Ratio',
    'jank30Count',
    'jank30Ratio',
  };

  final int sampleCount;
  final ResizeTimingSummary build;
  final ResizeTimingSummary raster;
  final ResizeTimingSummary totalSpan;
  final int jank60Count;
  final int jank30Count;

  double get jank60Ratio => sampleCount == 0 ? 0 : jank60Count / sampleCount;

  double get jank30Ratio => sampleCount == 0 ? 0 : jank30Count / sampleCount;

  /// 转为稳定的 machine-readable 日志字段。
  ///
  /// [sessionKind] 缺省 drag+settle（字面量仅此一处 — 硬编码已参数化，G2）
  /// 逐字保持既有输出；未注入 windowMode 的既有构造/用例零变化，注入后由
  /// 共享全屏分类器传入实际判定。键集与缺省值不变 — schema 稳定是
  /// FE-BASELINE 同 schema 可对比的前提。
  Map<String, Object?> toContext({
    required int sessionId,
    String sessionKind = 'drag+settle',
  }) => {
    'schemaVersion': 1,
    'sessionId': sessionId,
    'sessionKind': sessionKind,
    'sampleCount': sampleCount,
    'buildAvgUs': build.avgUs,
    'buildP50Us': build.p50Us,
    'buildP95Us': build.p95Us,
    'buildP99Us': build.p99Us,
    'buildMaxUs': build.maxUs,
    'rasterAvgUs': raster.avgUs,
    'rasterP50Us': raster.p50Us,
    'rasterP95Us': raster.p95Us,
    'rasterP99Us': raster.p99Us,
    'rasterMaxUs': raster.maxUs,
    'totalAvgUs': totalSpan.avgUs,
    'totalP50Us': totalSpan.p50Us,
    'totalP95Us': totalSpan.p95Us,
    'totalP99Us': totalSpan.p99Us,
    'totalMaxUs': totalSpan.maxUs,
    'jank60Count': jank60Count,
    'jank60Ratio': jank60Ratio,
    'jank30Count': jank30Count,
    'jank30Ratio': jank30Ratio,
  };
}

/// 将无序帧样本归约为可比较的 resize 指标摘要。
abstract final class ResizeFrameMetricsReducer {
  /// 60fps 的整数微秒预算；恰好等于预算不记为 jank。
  static const int frameBudget60Us = 16667;

  /// 30fps 的整数微秒预算；恰好等于预算不记为 jank。
  static const int frameBudget30Us = 33333;

  /// 使用 nearest-rank 计算 P50/P95/P99，并统计严格超预算的帧。
  static ResizeFrameSummary reduce(Iterable<ResizeFrameSample> samples) {
    final snapshot = List.unmodifiableOf(samples);
    if (snapshot.isEmpty) {
      return const ResizeFrameSummary(
        sampleCount: 0,
        build: ResizeTimingSummary.zero(),
        raster: ResizeTimingSummary.zero(),
        totalSpan: ResizeTimingSummary.zero(),
        jank60Count: 0,
        jank30Count: 0,
      );
    }

    final builds = snapshot.map((sample) => sample.buildUs).toList()..sort();
    final rasters = snapshot.map((sample) => sample.rasterUs).toList()..sort();
    final totals = snapshot.map((sample) => sample.totalSpanUs).toList()
      ..sort();

    return ResizeFrameSummary(
      sampleCount: snapshot.length,
      build: _summarize(builds),
      raster: _summarize(rasters),
      totalSpan: _summarize(totals),
      jank60Count: totals.where((us) => us > frameBudget60Us).length,
      jank30Count: totals.where((us) => us > frameBudget30Us).length,
    );
  }

  static ResizeTimingSummary _summarize(List<int> sortedUs) =>
      ResizeTimingSummary(
        avgUs: _average(sortedUs),
        p50Us: _nearestRank(sortedUs, 50),
        p95Us: _nearestRank(sortedUs, 95),
        p99Us: _nearestRank(sortedUs, 99),
        maxUs: sortedUs.last,
      );

  static int _average(List<int> values) {
    var sum = 0;
    for (final value in values) {
      sum += value;
    }
    return sum ~/ values.length;
  }

  static int _nearestRank(List<int> sortedUs, int percentile) {
    // nearest-rank 是 1-based；减一后限制在合法下标，兼容单样本。
    final rank = (percentile * sortedUs.length / 100).ceil();
    final index = math.max(0, rank - 1);
    return sortedUs[index];
  }
}

/// 会话式 resize 帧时序诊断器。
///
/// 默认在 Debug/Profile 启用、Release 禁用；[enabled] 可注入以验证生命周期。
/// 注入 [windowMode] 后，会话摘要 sessionKind 由共享全屏分类器
/// （[FullscreenSessionKindResolver]，G2）与探针同源判定；未注入时缺省
/// drag+settle 与既有输出逐字同。
final class ResizeFrameMetrics {
  /// 绑定 resize 状态，并在构造时同步当前值以避免漏掉已开始的会话。
  ResizeFrameMetrics({
    required this._isResizing,
    required this._resizeSessionId,
    this._windowMode,
    this._logger,
    this._enabled = !kReleaseMode,
    this._extraContext,
    Duration Function()? monotonicNow,
  }) : _stopwatch = monotonicNow == null ? (Stopwatch()..start()) : null,
       _monotonicNow = monotonicNow {
    if (_enabled) {
      _isResizing.addListener(_onResizingChanged);
      _onResizingChanged();
      _mode = _windowMode?.value;
      _windowMode?.addListener(_onWindowModeChanged);
    }
  }

  final ValueListenable<bool> _isResizing;
  final ValueListenable<int> _resizeSessionId;
  final KernelLogger? _logger;
  final bool _enabled;

  /// 窗口模式观察源 — 会话摘要 sessionKind 与探针同源分类的喂入面（G2）。
  final ValueListenable<WindowMode>? _windowMode;

  /// 全屏边沿与会话类判定 — 与探针共享的单点分类器（G2 提取）。
  final FullscreenSessionKindResolver _sessionKindResolver =
      FullscreenSessionKindResolver();

  /// 当前窗口模式 — 边沿判定的迁移起点。
  WindowMode? _mode;

  /// 会话开始时的窗口模式 — 与会话结束时的 mode 组合出 sessionKind。
  WindowMode? _modeAtStart;
  Duration _sessionStart = Duration.zero;
  final Stopwatch? _stopwatch;
  final Duration Function()? _monotonicNow;

  /// 会话结束时附加到日志的归因上下文（播放状态/面板/尺寸等）。
  ///
  /// 在摘要 schema 之外追加，不改变 [ResizeFrameSummary.contextKeys]；
  /// 返回值必须是可 JSON 序列化的简单值。
  final Map<String, Object?> Function()? _extraContext;
  final List<ResizeFrameSample> _samples = [];

  /// raster 重尾帧阈值（微秒）— 8ms 约为 60Hz 帧预算的一半，
  /// 单帧 raster 超过它基本就是 jank 候选。
  static const int heavyRasterUs = 8000;

  /// "淡出阶段"帧数 — 会话开始后控制栏 150ms 淡出约 9~10 帧，
  /// 用于区分重尾帧集中在淡出期（blur）还是均匀分布（视频帧导入）。
  static const int fadePhaseFrames = 10;

  bool _sessionActive = false;
  bool _disposed = false;
  int _sessionId = 0;

  void _onResizingChanged() {
    if (_disposed || !_enabled) return;
    if (_isResizing.value) {
      if (!_sessionActive) _startSession();
      return;
    }
    if (_sessionActive) _endSession();
  }

  /// 模式边沿喂入共享分类器 — 与探针同源（G2）。
  void _onWindowModeChanged() {
    if (_disposed || !_enabled) return;
    final previous = _mode;
    _mode = _windowMode?.value;
    _sessionKindResolver.notifyModeChanged(previous, _mode, _now());
  }

  Duration _now() =>
      _monotonicNow?.call() ?? _stopwatch?.elapsed ?? Duration.zero;

  void _startSession() {
    // 在收到上升沿时冻结 ID，避免下一会话开始后污染本次摘要归属。
    _sessionId = _resizeSessionId.value;
    // 同帧冻结模式与起点时刻 — sessionKind 判定的组合输入（G2）。
    _modeAtStart = _windowMode?.value;
    _sessionStart = _now();
    _sessionActive = true;
    _samples.clear();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void _onTimings(List<FrameTiming> timings) {
    if (_disposed || !_sessionActive) return;
    _samples.addAll(
      timings.map(
        (timing) => ResizeFrameSample(
          buildUs: timing.buildDuration.inMicroseconds,
          rasterUs: timing.rasterDuration.inMicroseconds,
          totalSpanUs: timing.totalSpan.inMicroseconds,
        ),
      ),
    );
  }

  /// 向活跃会话注入确定性样本，仅供回归测试避免依赖 Flutter 帧调度时序。
  ///
  /// 生产采集始终经由 [_onTimings] 转换 [FrameTiming]；此 seam 保留相同的
  /// disposed/active 会话边界，因此测试不会绕过实际生命周期语义。
  @visibleForTesting
  void recordSamplesForTesting(Iterable<ResizeFrameSample> samples) {
    if (_disposed || !_sessionActive) return;
    _samples.addAll(samples);
  }

  void _endSession() {
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _sessionActive = false;
    final summary = ResizeFrameMetricsReducer.reduce(_samples);
    final heavy = <int>[
      for (var i = 0; i < _samples.length; i++)
        if (_samples[i].rasterUs > heavyRasterUs) i,
    ];
    final extra = _extraContext?.call() ?? const <String, Object?>{};
    // 先清除旧会话样本，再调用可重入的外部 logger；若日志 sink 同步开启下一次
    // resize，旧收尾不能在返回后清掉新会话已采集的帧。
    _samples.clear();
    (_logger ?? KernelLogger.I).debug(
      'resize_frame_metrics',
      context: {
        ...summary.toContext(
          sessionId: _sessionId,
          // 未注入 windowMode 时分类器退化 drag+settle（缺省逐字同）。
          sessionKind: _sessionKindResolver.classify(
            _modeAtStart,
            _windowMode?.value,
            _sessionStart,
          ),
        ),
        // 归因字段：重尾帧总数 / 其中落在淡出阶段的数量。
        'heavyRasterCount': heavy.length,
        'heavyRasterInFadePhase': heavy
            .where((index) => index < fadePhaseFrames)
            .length,
        ...extra,
      },
    );
  }

  /// 移除 timings callback 与 resize listener；重复调用安全。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_enabled) {
      if (_sessionActive) {
        SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      }
      _isResizing.removeListener(_onResizingChanged);
      _windowMode?.removeListener(_onWindowModeChanged);
    }
    _sessionActive = false;
    _samples.clear();
  }
}
