import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/perf/slow_frame_trace.dart';

FrameTiming _frame(int number, int total) => FrameTiming(
  frameNumber: number,
  vsyncStart: 100,
  buildStart: 20100,
  buildFinish: 22100,
  rasterStart: 30100,
  rasterFinish: total + 100,
  rasterFinishWallTime: 9000000 + total,
);

void main() {
  test(
    'records the first frame over budget, keeping both waiting intervals',
    () {
      final trace = SlowFrameTrace();
      trace.record([_frame(1, 33333), _frame(2, 33334)]);
      final row = trace.samples.single;
      expect(trace.frames, 2);
      expect(trace.slowFrames, 1);
      expect(row['frameNumber'], 2);
      expect(row['beforeBuildUs'], 20000);
      expect(row['buildUs'], 2000);
      expect(row['beforeRasterUs'], 8000);
      expect(row['rasterUs'], 3334);
      expect(row['totalUs'], 33334);
      expect(row['finishWallUs'], 9033334);
    },
  );

  test(
    'a full buffer keeps the separate worst frame and counts all overruns',
    () {
      final trace = SlowFrameTrace(limit: 1);
      trace.record([_frame(5, 34000)]);
      trace.record([_frame(6, 414930), _frame(7, 34100)]);
      expect(trace.slowFrames, 3);
      expect(trace.samples.single['frameNumber'], 5);
      expect(trace.worst?['frameNumber'], 6);
      expect(trace.worst?['totalUs'], 414930);
      expect(trace.dropped, 2);
    },
  );

  test('an empty batch is not a measured frame', () {
    final trace = SlowFrameTrace();
    trace.record([]);
    expect(trace.worst, isNull);
    expect(trace.frames, 0);
    expect(trace.dropped, 0);
  });
}
