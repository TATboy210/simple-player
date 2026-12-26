import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/ui/shared/slider_commit_scheduler.dart';

/// 调度替身 — 取消只打标记，被取消的回调仍会迟到触发。
///
/// 取消收不回宿主已经排队的回调；这里把它们留着按需触发，用来验证代次
/// 失效（与 `test/ui/shared/osd_service_test.dart` 的 `_Clock` 同约定）。
class _LateClock {
  Duration now = Duration.zero;
  final List<_Job> jobs = [];

  /// 同时在途（未取消、未触发）的定时器个数的峰值。
  int maxOutstanding = 0;

  VoidCallback schedule(Duration delay, VoidCallback fire) {
    final job = _Job(now + delay, fire);
    jobs.add(job);
    final outstanding = jobs.where((j) => !j.canceled && !j.fired).length;
    if (outstanding > maxOutstanding) maxOutstanding = outstanding;
    return () => job.canceled = true;
  }

  /// 推进假时间：到期的回调照常触发，被取消的回调到点也照样触发。
  void advance(Duration by) {
    now += by;
    // 遍历拷贝：回调到期会重开窗，往 jobs 里追加。
    for (final job in List<_Job>.of(jobs)) {
      if (!job.fired && job.at <= now) job.fire();
    }
  }

  /// 让已被取消的回调立刻迟到触发。
  void fireCanceled() {
    // 遍历拷贝：被放行的旧回调会重开窗，往 jobs 里追加。
    for (final job in List<_Job>.of(jobs)) {
      if (job.canceled && !job.fired) job.fire();
    }
  }
}

class _Job {
  _Job(this.at, this.callback);

  final Duration at;
  final VoidCallback callback;
  bool canceled = false;
  bool fired = false;

  /// 排过队的回调只跑一次。
  void fire() {
    if (fired) return;
    fired = true;
    callback();
  }
}

/// SliderCommitScheduler 的提交时序 — 首值立即、窗口内至多一次最新值、
/// 松手补齐、单待发值、无常驻定时器、代次失效，全部用假时钟断言到每一笔。
void main() {
  const window = Duration(milliseconds: 50);
  const frame = Duration(milliseconds: 16);

  group('SliderCommitScheduler', () {
    test('首次输入立即提交，49 ms 内不再提交，第 50 ms 提交窗口内最新值', () {
      fakeAsync((async) {
        final commits = <double>[];
        final scheduler = SliderCommitScheduler(commit: commits.add);

        scheduler.offer(0.1);
        expect(commits, [0.1]);
        expect(scheduler.lastCommitted, 0.1);

        scheduler.offer(0.2);
        scheduler.offer(0.3);
        scheduler.offer(0.4);
        expect(scheduler.hasPending, isTrue);
        async.elapse(const Duration(milliseconds: 49));
        expect(commits, [0.1]);

        async.elapse(const Duration(milliseconds: 1));
        expect(commits, [0.1, 0.4]);
        expect(scheduler.hasPending, isFalse);
        expect(scheduler.lastCommitted, 0.4);
        scheduler.dispose();
      });
    });

    test('十次 16 ms 输入在第 0、50、100、150 ms 各提交一次最新值', () {
      fakeAsync((async) {
        final start = DateTime.utc(2026);
        final clock = async.getClock(start);
        final commits = <(int, double)>[];
        final scheduler = SliderCommitScheduler(
          commit: (value) => commits.add((
            clock.now().millisecondsSinceEpoch - start.millisecondsSinceEpoch,
            value,
          )),
        );
        for (var i = 1; i <= 10; i++) {
          scheduler.offer(i / 10);
          async.elapse(frame);
        }
        expect(commits, [(0, 0.1), (50, 0.4), (100, 0.7), (150, 1.0)]);
        scheduler.dispose();
      });
    });

    test('百次 16 ms 输入加松手：提交不超过 34 次且末值等于最后一次输入', () {
      fakeAsync((async) {
        final commits = <double>[];
        final scheduler = SliderCommitScheduler(commit: commits.add);
        for (var i = 1; i <= 100; i++) {
          if (i > 1) async.elapse(frame);
          scheduler.offer(i / 100);
        }
        // 松手时末值仍在窗口里待发，由 finish 立即提交。
        scheduler.finish();
        final total = commits.length;
        // 上界 1 + 1600/50 + 1 钉住写入频率；下界排除「只在松手时写一笔」。
        expect(total, inInclusiveRange(30, 34));
        expect(commits.last, 1.0);
        expect(async.pendingTimers, isEmpty);
        async.elapse(const Duration(milliseconds: 100));
        expect(commits, hasLength(total));
        expect(async.pendingTimers, isEmpty);
        scheduler.dispose();
      });
    });

    test('松手立即补齐末值，之后 100 ms 内没有新提交也没有定时器', () {
      fakeAsync((async) {
        final commits = <double>[];
        final scheduler = SliderCommitScheduler(commit: commits.add);
        scheduler.offer(0.3);
        scheduler.offer(0.6);
        expect(async.pendingTimers, hasLength(1));

        scheduler.finish();
        expect(commits, [0.3, 0.6]);
        expect(scheduler.hasPending, isFalse);
        expect(async.pendingTimers, isEmpty);

        async.elapse(const Duration(milliseconds: 100));
        expect(commits, [0.3, 0.6]);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('任意时刻在途定时器至多一个', () {
      fakeAsync((async) {
        final commits = <double>[];
        final scheduler = SliderCommitScheduler(commit: commits.add);
        for (var i = 1; i <= 60; i++) {
          scheduler.offer(i / 60);
          expect(async.pendingTimers.length, lessThanOrEqualTo(1));
          // 交替 16 ms（密输入）与 49 ms（贴着窗口到期）推进。
          async.elapse(i.isEven ? frame : const Duration(milliseconds: 49));
          expect(async.pendingTimers.length, lessThanOrEqualTo(1));
        }
        // 松手后仍开着的窗口到点即收，不留常驻定时器。
        scheduler.finish();
        async.elapse(window);
        expect(async.pendingTimers, isEmpty);
        scheduler.dispose();
      });
    });

    test('invalidate 之后推进 200 ms 没有提交', () {
      fakeAsync((async) {
        final commits = <double>[];
        final scheduler = SliderCommitScheduler(commit: commits.add);
        scheduler.offer(0.3);
        scheduler.offer(0.6);

        scheduler.invalidate();
        expect(commits, [0.3]);
        expect(scheduler.hasPending, isFalse);
        expect(async.pendingTimers, isEmpty);

        async.elapse(const Duration(milliseconds: 200));
        expect(commits, [0.3]);
        scheduler.dispose();
      });
    });

    test('被取消的旧回调迟到时不写入新一轮的待发值', () {
      final clock = _LateClock();
      final commits = <double>[];
      final scheduler = SliderCommitScheduler(
        commit: commits.add,
        schedule: clock.schedule,
      );
      scheduler.offer(1);
      scheduler.offer(2);
      scheduler.invalidate();
      // 失效后立刻开始新一轮：旧窗口的回调此时才迟到。
      scheduler.offer(3);
      scheduler.offer(4);

      clock.fireCanceled();
      expect(commits, [1, 3]);
      expect(scheduler.hasPending, isTrue);

      clock.advance(window);
      expect(commits, [1, 3, 4]);
      clock.advance(const Duration(milliseconds: 200));
      expect(commits, [1, 3, 4]);
      expect(clock.maxOutstanding, 1);
      scheduler.dispose();
    });

    test('没有松手的单次输入立即提交，之后 200 ms 没有定时器也没有提交', () {
      fakeAsync((async) {
        final commits = <double>[];
        final scheduler = SliderCommitScheduler(commit: commits.add);
        scheduler.offer(0.7);
        expect(commits, [0.7]);

        async.elapse(const Duration(milliseconds: 200));
        expect(commits, [0.7]);
        expect(async.pendingTimers, isEmpty);
      });
    });

    for (final atWindowEnd in [false, true]) {
      test('提交的同步回声里 invalidate 后不再留窗，atWindowEnd=$atWindowEnd', () {
        fakeAsync((async) {
          final commits = <double>[];
          late final SliderCommitScheduler scheduler;
          var calls = 0;
          scheduler = SliderCommitScheduler(
            commit: (value) {
              commits.add(value);
              // 只在某一笔的回声里失效：首值那笔或窗口到期那笔。
              final nth = atWindowEnd ? 2 : 1;
              if (++calls == nth) scheduler.invalidate();
            },
          );
          scheduler.offer(0.5);
          if (atWindowEnd) {
            scheduler.offer(0.6);
            async.elapse(window);
          }
          expect(commits, atWindowEnd ? [0.5, 0.6] : [0.5]);
          expect(async.pendingTimers, isEmpty);

          // 失效之后的新输入仍按首值立即提交，不被残留窗口压住。
          scheduler.offer(0.9);
          expect(commits.last, 0.9);
          expect(async.pendingTimers, hasLength(1));
          scheduler.dispose();
          expect(async.pendingTimers, isEmpty);
        });
      });
    }

    test('dispose 等同 invalidate，释放后的输入不再提交', () {
      fakeAsync((async) {
        final commits = <double>[];
        final scheduler = SliderCommitScheduler(commit: commits.add);
        scheduler.offer(0.3);
        scheduler.offer(0.6);

        scheduler.dispose();
        expect(commits, [0.3]);
        expect(scheduler.hasPending, isFalse);
        expect(async.pendingTimers, isEmpty);

        scheduler.offer(0.9);
        scheduler.finish();
        async.elapse(const Duration(milliseconds: 200));
        expect(commits, [0.3]);
        expect(async.pendingTimers, isEmpty);
      });
    });
  });
}
