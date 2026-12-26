import 'dart:async';

import 'package:flutter/foundation.dart';

/// 调度替身：安排 [fire] 在 [delay] 之后触发，返回取消函数。
///
/// 取消只表示「不再需要」，收不回宿主已经排队的回调 — 与 `OsdScheduler`
/// 同约定；测试据此让被取消的回调迟到。
typedef SliderScheduler = VoidCallback Function(
  Duration delay,
  VoidCallback fire,
);

/// 滑条提交调度器 — 首值立即、窗口内至多送一次最新值、松手补齐末值。
///
/// 输入频率（指针约 16 ms 一帧、键盘自动重复）远高于引擎同步 FFI 能承受
/// 的写入频率，提交必须限频；但限频不能退化成「松手才写」（首值立即），
/// 也不能丢掉窗口里的最后一下（到期提交最新值）。时序只经 [Timer]，
/// 不依赖 widget，可用假时钟逐笔断言。
///
/// 三条不变式各防一种事故：
/// - **单待发值**：窗口里的多次输入只留最后一个。防的是排队积压 — 输入
///   快于提交时待发队列越积越长，松手后还在追写旧值。
/// - **无常驻定时器**：窗口到期时没有待发值就不重开。防的是空转 — 用户
///   停止操作后每 [window] 醒一次却无事可做。
/// - **代次失效**：[invalidate] 让在途回调作废。取消收不回已排队的回调，
///   代次不符的迟到回调不写入 — 防的是复位 / 换片 / 服务重绑之后旧值回写。
final class SliderCommitScheduler {
  /// 提交回调 `commit` 是唯一的写入口，同步执行；`schedule` 是调度 seam，
  /// 默认 [Timer]。
  SliderCommitScheduler({
    required this._commit,
    this.window = const Duration(milliseconds: 50),
    SliderScheduler? schedule,
  }) : _schedule = schedule ?? _productionSchedule;

  final void Function(double value) _commit;

  /// 两次提交之间的最小间隔。
  final Duration window;

  final SliderScheduler _schedule;

  /// 非空即「窗口开着」：它正是当前在途定时器的取消函数，所以至多一个。
  VoidCallback? _cancelTimer;

  /// 每次关窗（取消、到期、失效）加一；在途回调记着自己排期时的代次。
  int _generation = 0;

  /// 窗口内唯一的待发值。
  double? _pending;

  double? _lastCommitted;
  bool _isDisposed = false;

  /// 是否有已输入、尚未提交的值。
  bool get hasPending => _pending != null;

  /// 最近一次提交的值，尚未提交过为 null。
  ///
  /// 行用它区分自己的回声（来源值等于它）与复位、外部新值（不等于）。
  double? get lastCommitted => _lastCommitted;

  /// 输入一个值。
  ///
  /// 没有开窗时立即提交并开窗；窗口开着时只替换待发值、不再开定时器。
  void offer(double value) {
    if (_isDisposed) return;
    if (_cancelTimer != null) {
      _pending = value;
      return;
    }
    final generation = _generation;
    _emit(value);
    // 提交是同步的：监听它的回声里可能就地 invalidate（来源改写了值）。
    if (generation == _generation) _openWindow();
  }

  /// 松手：有待发值就取消定时器并立即提交；没有就什么也不做。
  void finish() {
    if (_isDisposed) return;
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    _closeWindow();
    _emit(pending);
  }

  /// 让一切在途工作过期：代次加一、取消定时器、丢弃待发值（不提交）。
  ///
  /// 复位、换片、服务重绑三条路径共用；切页不走它，切页先提交末值。
  void invalidate() {
    if (_isDisposed) return;
    _closeWindow();
    _pending = null;
  }

  /// 等同 [invalidate] 并标记已释放；之后任何输入都不再提交。
  void dispose() {
    if (_isDisposed) return;
    _closeWindow();
    _pending = null;
    _isDisposed = true;
  }

  void _openWindow() {
    final generation = _generation;
    _cancelTimer = _schedule(window, () => _onWindowEnd(generation));
  }

  /// 窗口到期：先核对代次，再提交待发值；有待发值才重开窗。
  void _onWindowEnd(int generation) {
    if (_isDisposed || generation != _generation) return;
    _cancelTimer = null;
    // 本回调一次性：先作废自己，重复触发或重入都不再通过。
    final epoch = ++_generation;
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    _emit(pending);
    // 回声里若被失效（代次已变）就不再开窗，失效后不留定时器。
    if (epoch == _generation) _openWindow();
  }

  /// 关窗并让在途回调作废 — 取消收不回已排队的回调，靠代次拦。
  void _closeWindow() {
    ++_generation;
    _cancelTimer?.call();
    _cancelTimer = null;
  }

  /// 先记 [lastCommitted] 再写：同步回声里读到的已是这次提交的值。
  void _emit(double value) {
    _lastCommitted = value;
    _commit(value);
  }

  static VoidCallback _productionSchedule(Duration delay, VoidCallback fire) {
    final timer = Timer(delay, fire);
    return timer.cancel;
  }
}
