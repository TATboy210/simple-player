import 'settings_panel.dart';

/// 设置分区可用性的唯一判定出处 — 鼠标、键盘、会话恢复三条路径共用.
///
/// 纯函数：不依赖任何 widget、不持有状态，只读 [SettingsServicesBundle] 判定
/// 某个分区是否可用。别处不得再放第二张可用分区表或第二套判定。
abstract final class SettingsTabAvailability {
  /// 分区顺序 — 与面板分区枚举同序（general、video、audio、about），键盘上下键
  /// 按这个顺序移动.
  static const List<String> sections = <String>[
    'general',
    'video',
    'audio',
    'about',
  ];

  /// 该分区在给定服务集合下是否可用 — 鼠标、键盘、会话恢复三条路径共用的唯一
  /// 判定出处，别处不得再放第二张表.
  ///
  /// video 当且仅当注入了 videoProcessing 才可用；general、audio、about 恒可用
  /// （音频缺 settings 时进入空视图是既有行为，本阶段不改）；其他名字不可用。
  /// 不提供「过滤出可用分区」的列表函数：按工作假设，不可用的视频分区仍可进入
  /// （内容区显示说明），键盘不在可用性上过滤。
  static bool isAvailable(String section, SettingsServicesBundle? services) {
    if (section == 'video') return services?.videoProcessing != null;
    return section == 'general' || section == 'audio' || section == 'about';
  }
}
