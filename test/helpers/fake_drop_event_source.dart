import 'package:simple_player_flutter/ui/player/drop_handler.dart';

/// [DropEventSource] 测试假体 — 手写 fake（Fakes over mocks 惯例）。
///
/// 记录 start/stop 调用计数与监听态，测试经 emit* 方法泵入三态事件驱动
/// DropHandler 事件管道（widget 测试零 FFI；desktop_drop 时代由
/// flutter_test_config 全局注入的 NativeTransport stub 已随依赖块移除）。
final class FakeDropEventSource implements DropEventSource {
  FakeDropEventSource();

  void Function()? _onEnter;
  void Function()? _onExit;
  void Function(List<String> filePaths)? _onDropped;

  /// start 调用计数（DropHandler 挂载/源替换重启观察位）。
  int startCount = 0;

  /// stop 调用计数（卸载/源替换/dispose 观察位）。
  int stopCount = 0;

  /// 当前是否处于监听态（start 后未 stop）。
  bool get isListening => _onEnter != null;

  /// 泵入 enter 事件（未监听时为 no-op——与真实源静默态一致）。
  void emitEnter() => _onEnter?.call();

  /// 泵入 exit 事件。
  void emitExit() => _onExit?.call();

  /// 泵入 dropped 事件（filePaths 直透，模拟适配器行为）。
  void emitDropped(List<String> filePaths) => _onDropped?.call(filePaths);

  @override
  void start({
    required void Function() onEnter,
    required void Function() onExit,
    required void Function(List<String> filePaths) onDropped,
  }) {
    startCount++;
    _onEnter = onEnter;
    _onExit = onExit;
    _onDropped = onDropped;
  }

  @override
  void stop() {
    stopCount++;
    _onEnter = null;
    _onExit = null;
    _onDropped = null;
  }
}
