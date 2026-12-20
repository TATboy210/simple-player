import 'dart:ui';

import 'package:simple_player_flutter/kernel/diagnostics/resize_frame_metrics.dart';

/// 仅供独立 Profile 入口使用。回调内保留原始帧，结束后才分配报告和写文件。
/// 单独保存最慢帧，避免它刚好出现在明细容量耗尽以后。
final class SlowFrameTrace {
  SlowFrameTrace({this.limit = 64}) : assert(limit >= 0);

  final int limit;
  final _samples = <FrameTiming>[];
  FrameTiming? _worst;
  int _maxUs = -1;
  int _frames = 0;
  int _slowFrames = 0;
  final _cost = Stopwatch();

  int get frames => _frames;
  int get slowFrames => _slowFrames;
  int get dropped => _slowFrames - _samples.length;
  int get callbackUs => _cost.elapsedMicroseconds;
  List<Map<String, int>> get samples => _samples.map(_describe).toList();
  Map<String, int>? get worst => _worst == null ? null : _describe(_worst!);

  void record(List<FrameTiming> batch) {
    _cost.start();
    _frames += batch.length;
    for (final frame in batch) {
      final total =
          frame.timestampInMicroseconds(FramePhase.rasterFinish) -
          frame.timestampInMicroseconds(FramePhase.vsyncStart);
      if (total > _maxUs) {
        _maxUs = total;
        _worst = frame;
      }
      if (total <= ResizeFrameMetricsReducer.frameBudget30Us) continue;
      _slowFrames++;
      if (_samples.length < limit) _samples.add(frame);
    }
    _cost.stop();
  }

  /// 同一帧的相邻时间戳相减。墙钟仅用于与播放事件对时，不参与耗时计算。
  static Map<String, int> _describe(FrameTiming frame) {
    final at = frame.timestampInMicroseconds;
    final vsync = at(FramePhase.vsyncStart);
    final build = at(FramePhase.buildStart);
    final built = at(FramePhase.buildFinish);
    final raster = at(FramePhase.rasterStart);
    final end = at(FramePhase.rasterFinish);
    return {
      'frameNumber': frame.frameNumber,
      'vsyncStartUs': vsync,
      'buildStartUs': build,
      'buildFinishUs': built,
      'rasterStartUs': raster,
      'rasterFinishUs': end,
      'finishWallUs': at(FramePhase.rasterFinishWallTime),
      'beforeBuildUs': build - vsync,
      'buildUs': built - build,
      'beforeRasterUs': raster - built,
      'rasterUs': end - raster,
      'totalUs': end - vsync,
    };
  }
}
