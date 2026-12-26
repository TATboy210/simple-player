/// 渲染器配置接口
///
/// 硬件解码等渲染器级别配置。
/// 用于 UI 层在设置面板中控制渲染行为。
abstract class RendererControl {
  /// 启用/禁用硬件解码
  ///
  /// requires: 无（mpv 运行时写 hwdec 会按需重建解码器并 seek，不需要重新打开媒体）
  /// ensures: 底层解码器配置更新为 enabled（写 mpv `hwdec` 全局属性）
  /// modifies: 无 ValueNotifier（仅委托 mpv 属性；实际结果经
  ///   EngineStateView.hwdecCurrent 回流，本接口不改 notifier）
  void setHardwareDecoding(bool enabled);
}
