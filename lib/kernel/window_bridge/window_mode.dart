/// 窗口模式：普通窗口、最大化或全屏。
///
/// R4 主合并（REFA-02 步骤 a）自旧接口文件 window_bridge.dart 拆出——枚举
/// 连同三个便捷 getter 与 doc comment 原样迁入，行为语义不变（契约 4 的
/// 意图/状态载体；[WindowService.mode] 为其单一数据源）。
enum WindowMode {
  /// 普通窗口。
  windowed,

  /// 最大化窗口。
  maximized,

  /// 原生全屏 (标题栏收起、视频铺满)。
  fullscreen;

  bool get isWindowed => this == WindowMode.windowed;
  bool get isMaximized => this == WindowMode.maximized;
  bool get isFullscreen => this == WindowMode.fullscreen;
}
