/// 断点续播起播位置的一次性门闩 — mpv `start` 运行时属性的生命周期状态机.
///
/// 为什么需要：mpv 的 `start` 属性只在目标文件**开始加载**时被读取；装载后
/// 再 seek 会与异步加载竞态而丢失（旧 PlaylistResumeSeeker 的根因）。实测：
/// `start` 设置后紧接着清除会吃掉起播位置；必须等 `playback-restart`（seek
/// 已落定）之后才能清除。
///
/// 生命周期：idle → (arm) armed → (start-file) opening → (playback-restart
/// 或 end-file) idle。
/// - armed：start 已写入，目标文件尚未开始加载。此期间到达的旧文件 end-file
///   不得清除 start（切换时旧文件的结束事件先于新文件的 start-file）。
/// - opening：目标文件已开始加载。playback-restart 表示起播/seek 落定，此时清除。
/// - end-file 也结束 opening：文件装载失败时不会有 playback-restart，必须在
///   这里清除，否则残留的 start 会污染下一次装载。
final class ResumeStartGate {
  _ResumeStartPhase _phase = _ResumeStartPhase.idle;

  /// 是否有待清除的 start（armed 或 opening）。
  bool get isActive => _phase != _ResumeStartPhase.idle;

  /// 写入 start 之后调用。[active] 为 true 表示本次设置的是非零起播位置。
  void arm({required bool active}) {
    _phase = active ? _ResumeStartPhase.armed : _ResumeStartPhase.idle;
  }

  /// start-file 到达：目标文件开始加载，mpv 已读取到 start。
  ///
  /// 仅在 armed 时推进；idle 时到达的 start-file（如 loadfile append 自动起播
  /// 的首条目）与本门闩无关，忽略。
  void onStartFile() {
    if (_phase == _ResumeStartPhase.armed) {
      _phase = _ResumeStartPhase.opening;
    }
  }

  /// playback-restart 或 end-file 到达。返回 true 表示调用方须清除 start 属性。
  bool consumeSettled() {
    if (_phase != _ResumeStartPhase.opening) return false;
    _phase = _ResumeStartPhase.idle;
    return true;
  }
}

/// 门闩的三个阶段（见 [ResumeStartGate] 生命周期说明）。
enum _ResumeStartPhase { idle, armed, opening }
