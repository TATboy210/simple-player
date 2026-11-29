/// G1 稳态帧采样器 — 常驻 FrameTiming 滚动窗聚合（60s 窗，单条结构化输出）。
///
/// research FE-CODEBASE-INVENTORY G1：resize_frame_metrics 只在 resize 会话内
/// 挂 timings callback，播放中/空闲的稳态 jank30 与 raster 分位整列缺失 —
/// 本采样器 Debug/Profile 常驻挂一个 timings callback，按时间滚动窗聚合
/// [ResizeFrameSample]（样本结构沿 resize_frame_metrics.dart 语义），窗满经
/// [ResizeFrameMetricsReducer.reduce] 归约后输出单条 `steady_state_frames`
/// 结构化记录（复用 Reducer — 非二次实现），Release 禁用（构造默认
/// `!kReleaseMode`，player_services 在 kReleaseMode 门内构造）。
///
/// 基线 B 列字段口径（FE-BASE 提案）：60s 窗 ×3 场景采样；输出 build/raster/
/// total 的 avg/P50/P95/P99/max（整数微秒，nearest-rank）+ jank60/30 的
/// count/ratio（严格超 16667us/33333us 预算计 jank）。
///
/// 零业务交互：不订阅 mode/resize — 纯时间驱动，滚动窗按单调时刻推进，
/// 完全空闲的窗静默跳过（不产空记录）。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'kernel_logger.dart';
import 'resize_frame_metrics.dart';

/// 稳态帧滚动窗采样器 — Debug/Profile 常驻，Release 禁用。
final class SteadyStateFrameSampler {
  /// 结构化日志固定字段；修改字段时测试会显式提示 schema 变化。
  ///
  /// 字段与 resize_frame_metrics 摘要同构（schemaVersion/windowIndex/
  /// sampleCount + build/raster/total 分位 + jank60/30 count/ratio），
  /// 差异仅在无 sessionId/sessionKind（非会话面）与新增 windowIndex。
  static const Set<String> contextKeys = {
    'schemaVersion',
    'windowIndex',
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

  /// 创建采样器；[enabled] 时挂常驻 timings callback。
  ///
  /// [enabled] 默认 `!kReleaseMode`（Release 禁用）；[windowSize] 滚动窗长
  /// 默认 60s（基线 B 列口径，测试可注入短窗）；[monotonicNow] 可注入
  /// 确定性时钟；[logger] 结构化日志门面。
  SteadyStateFrameSampler({
    this._enabled = !kReleaseMode,
    this._windowSize = const Duration(seconds: 60),
    Duration Function()? monotonicNow,
    this._logger,
  }) : _stopwatch = monotonicNow == null ? (Stopwatch()..start()) : null,
       _monotonicNow = monotonicNow {
    if (_enabled) {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    }
  }

  final bool _enabled;
  final Duration _windowSize;
  final KernelLogger? _logger;
  final Stopwatch? _stopwatch;
  final Duration Function()? _monotonicNow;

  final List<ResizeFrameSample> _samples = [];
  Duration _windowStart = Duration.zero;
  int _windowIndex = 0;
  bool _disposed = false;

  Duration _now() =>
      _monotonicNow?.call() ?? _stopwatch?.elapsed ?? Duration.zero;

  void _onTimings(List<FrameTiming> timings) {
    if (_disposed || !_enabled) return;
    _rotateIfNeeded();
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

  /// 向当前滚动窗注入确定性样本，仅供回归测试避免依赖 Flutter 帧调度时序。
  ///
  /// 生产采集始终经由 [_onTimings] 转换 [FrameTiming]；此 seam 保留相同的
  /// disposed/enabled 边界与闭窗时序（先旋转再入窗），测试不绕过实际
  /// 生命周期语义（沿 resize_frame_metrics.dart seam 先例）。
  @visibleForTesting
  void recordSamplesForTesting(Iterable<ResizeFrameSample> samples) {
    if (_disposed || !_enabled) return;
    _rotateIfNeeded();
    _samples.addAll(samples);
  }

  /// 窗满旋转 — 输出上一窗归约记录并开启新窗；空闲窗静默跳过。
  ///
  /// 窗超时但无样本时不产空记录，仅推进窗起点与序号（基线采集按活动窗
  /// 落盘，零样本窗无统计意义）。
  void _rotateIfNeeded() {
    if (_now() - _windowStart < _windowSize) return;
    if (_samples.isNotEmpty) {
      _emit(_windowIndex, ResizeFrameMetricsReducer.reduce(_samples));
      _samples.clear();
    }
    _windowStart = _now();
    _windowIndex++;
  }

  void _emit(int windowIndex, ResizeFrameSummary summary) {
    (_logger ?? KernelLogger.I).debug(
      'steady_state_frames',
      context: <String, Object?>{
        'schemaVersion': 1,
        'windowIndex': windowIndex,
        'sampleCount': summary.sampleCount,
        'buildAvgUs': summary.build.avgUs,
        'buildP50Us': summary.build.p50Us,
        'buildP95Us': summary.build.p95Us,
        'buildP99Us': summary.build.p99Us,
        'buildMaxUs': summary.build.maxUs,
        'rasterAvgUs': summary.raster.avgUs,
        'rasterP50Us': summary.raster.p50Us,
        'rasterP95Us': summary.raster.p95Us,
        'rasterP99Us': summary.raster.p99Us,
        'rasterMaxUs': summary.raster.maxUs,
        'totalAvgUs': summary.totalSpan.avgUs,
        'totalP50Us': summary.totalSpan.p50Us,
        'totalP95Us': summary.totalSpan.p95Us,
        'totalP99Us': summary.totalSpan.p99Us,
        'totalMaxUs': summary.totalSpan.maxUs,
        'jank60Count': summary.jank60Count,
        'jank60Ratio': summary.jank60Ratio,
        'jank30Count': summary.jank30Count,
        'jank30Ratio': summary.jank30Ratio,
      },
    );
  }

  /// 摘除 timings callback；重复调用安全（幂等）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_enabled) {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    }
    _samples.clear();
  }
}
