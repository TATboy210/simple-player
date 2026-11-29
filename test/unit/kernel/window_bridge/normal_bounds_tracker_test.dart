import 'dart:ui';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/normal_bounds_tracker.dart';

import '../../../helpers/fake_native_window.dart';

void main() {
  late FakeNativeWindow window;
  late bool canTrack;
  late NormalBoundsTracker tracker;

  setUp(() {
    window = FakeNativeWindow();
    canTrack = true;
    tracker = NormalBoundsTracker(
      window: () => window,
      canTrack: () => canTrack,
    );
    addTearDown(tracker.dispose);
  });

  group('noteChanged', () {
    test('samples immediately on the first event', () {
      window.boundsValue = const Rect.fromLTWH(10, 20, 900, 500);

      tracker.noteChanged();

      expect(tracker.value, const Rect.fromLTWH(10, 20, 900, 500));
    });

    test('coalesces a burst into one leading and one trailing read', () {
      fakeAsync((async) {
        for (var i = 0; i < 40; i++) {
          window.boundsValue = Rect.fromLTWH(0, 0, 800.0 + i, 500);
          tracker.noteChanged();
          async.elapse(const Duration(milliseconds: 2));
        }
        // 冷却期（120ms）内 40 个事件（共 80ms）: 首沿 1 次，尾沿尚未到期。
        expect(window.boundsReads, 1);

        async.elapse(const Duration(milliseconds: 200));

        expect(window.boundsReads, 2);
        // 尾沿采到的是最新矩形。
        expect(tracker.value.width, 839);
      });
    });

    test('does not schedule a trailing read when nothing changed after', () {
      fakeAsync((async) {
        tracker.noteChanged();
        async.elapse(const Duration(seconds: 1));

        expect(window.boundsReads, 1);
      });
    });
  });

  group('postFrameScheduler seam（D1 注入式采样延迟）', () {
    test('默认构造行为与 HEAD 逐字节同义：突发合并 1 首沿 + 1 尾沿', () {
      fakeAsync((async) {
        for (var i = 0; i < 40; i++) {
          window.boundsValue = Rect.fromLTWH(0, 0, 800.0 + i, 500);
          tracker.noteChanged();
          async.elapse(const Duration(milliseconds: 2));
        }
        expect(window.boundsReads, 1);
        async.elapse(const Duration(milliseconds: 200));
        expect(window.boundsReads, 2);
        expect(tracker.value.width, 839);
      });
    });

    test('注入捕获型调度器：帧内多次 tick 只排 1 个延迟采样 task（pending 守卫）', () {
      final scheduled = <void Function()>[];
      final gated = NormalBoundsTracker(
        window: () => window,
        canTrack: () => canTrack,
        postFrameScheduler: (task) => scheduled.add(task),
      );
      addTearDown(gated.dispose);
      window.boundsValue = const Rect.fromLTWH(10, 20, 900, 500);

      gated.noteChanged(); // 首沿：采样经 seam 排延迟 task
      gated.noteChanged(); // 冷却内置脏
      gated.noteChanged(); // 同帧重复 tick — pending 守卫：不重复排

      expect(scheduled.length, 1);
      expect(window.boundsReads, 0); // 尚未执行

      scheduled.single(); // 帧尾手动执行延迟采样
      expect(window.boundsReads, 1);
      expect(gated.value, const Rect.fromLTWH(10, 20, 900, 500));
    });

    test('注入直跑型调度器：收到 task 立即执行（模拟 idle 快路径）', () {
      final gated = NormalBoundsTracker(
        window: () => window,
        canTrack: () => canTrack,
        postFrameScheduler: (task) => task(),
      );
      addTearDown(gated.dispose);
      window.boundsValue = const Rect.fromLTWH(30, 40, 700, 400);

      gated.noteChanged();
      expect(window.boundsReads, 1);
      expect(gated.value, const Rect.fromLTWH(30, 40, 700, 400));
    });

    test('注入 seam 后冷却尾沿语义不变：突发后 elapse 尾沿补采恰一次', () {
      fakeAsync((async) {
        final scheduled = <void Function()>[];
        final gated = NormalBoundsTracker(
          window: () => window,
          canTrack: () => canTrack,
          postFrameScheduler: (task) => scheduled.add(task),
        );
        addTearDown(gated.dispose);
        for (var i = 0; i < 40; i++) {
          window.boundsValue = Rect.fromLTWH(0, 0, 800.0 + i, 500);
          gated.noteChanged();
          async.elapse(const Duration(milliseconds: 2));
        }
        expect(scheduled.length, 1); // pending 守卫：同帧只排一次
        scheduled.single(); // 帧尾执行
        expect(window.boundsReads, 1);
        async.elapse(const Duration(milliseconds: 200)); // 冷却尾沿（帧外）
        expect(window.boundsReads, 2);
        expect(gated.value.width, 839);
      });
    });

    test('dispose 复位 pending 采样标志 — 后续首沿重新可排', () {
      final scheduled = <void Function()>[];
      final gated = NormalBoundsTracker(
        window: () => window,
        canTrack: () => canTrack,
        postFrameScheduler: (task) => scheduled.add(task),
      );
      gated.noteChanged(); // 排 1 个 task（pending = true）
      gated.dispose(); // pending 一并复位
      gated.noteChanged(); // pending 已复位 → 重新可排
      expect(scheduled.length, 2);
      gated.dispose();
    });

    test('canTrack=false / window null 早退 — 不排调度不耗冷却窗；恢复后首沿立即排期', () {
      final scheduled = <void Function()>[];
      canTrack = false;
      final gated = NormalBoundsTracker(
        window: () => window,
        canTrack: () => canTrack,
        postFrameScheduler: (task) => scheduled.add(task),
      );
      addTearDown(gated.dispose);
      window.boundsValue = const Rect.fromLTWH(10, 20, 900, 500);

      fakeAsync((async) {
        gated.noteChanged(); // 全屏期（canTrack=false）：首行早退
        expect(scheduled, isEmpty, reason: 'canTrack=false 不得排帧调度闭包');
        expect(window.boundsReads, 0, reason: '没有读就没有冷却窗');
        async.elapse(const Duration(milliseconds: 50)); // 冷却窗内恢复
        expect(window.boundsReads, 0, reason: '无挂起冷却 Timer — 尾沿无动作');

        canTrack = true; // 退出全屏：首个正常首沿立即排期（不被残留冷却吞掉）
        gated.noteChanged();
        expect(scheduled.length, 1);
        scheduled.single(); // 帧尾执行
        expect(window.boundsReads, 1);
        expect(gated.value, const Rect.fromLTWH(10, 20, 900, 500));

        // 未绑定窗口同理不排。
        final detached = NormalBoundsTracker(
          window: () => null,
          canTrack: () => true,
          postFrameScheduler: (task) => scheduled.add(task),
        );
        addTearDown(detached.dispose);
        detached.noteChanged();
        expect(scheduled.length, 1, reason: 'window null 同理不排调度');
      });
    });
  });

  group('sample', () {
    test('skips maximized, minimized and untrackable states', () {
      tracker.value = const Rect.fromLTWH(1, 2, 3, 4);

      window
        ..maximized = true
        ..boundsValue = const Rect.fromLTWH(0, 0, 1920, 1040);
      tracker.sample();
      expect(tracker.value, const Rect.fromLTWH(1, 2, 3, 4));

      window
        ..maximized = false
        ..minimized = true
        ..boundsValue = const Rect.fromLTWH(-32000, -32000, 160, 28);
      tracker.sample();
      expect(tracker.value, const Rect.fromLTWH(1, 2, 3, 4));

      window
        ..minimized = false
        ..boundsValue = const Rect.fromLTWH(5, 5, 500, 300);
      canTrack = false;
      tracker.sample();
      expect(tracker.value, const Rect.fromLTWH(1, 2, 3, 4));
    });

    test('ignores an all-zero rect from a failed native read', () {
      tracker.value = const Rect.fromLTWH(1, 2, 3, 4);
      window.boundsValue = Rect.zero;

      tracker.sample();

      expect(tracker.value, const Rect.fromLTWH(1, 2, 3, 4));
    });
  });
}
