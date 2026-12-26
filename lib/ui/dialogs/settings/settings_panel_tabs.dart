part of 'settings_panel.dart';

/// 设置分区 —— 左侧导航的四个条目。
enum _SettingsTab { general, video, audio, about }

/// 面板层级 —— 两级覆盖导航（XMB 交叉模型，通用模式实现）：
/// L0 tag 层（竖排分区入口）→ L1 内容层（从右滑入覆盖，tag 层虚化后退）。
enum _PanelLevel { tags, content }

// 可用性不再有静态分区表：唯一出处是 SettingsTabAvailability（02-04），
// 键盘按它的 `sections` 顺序移动且不按可用性过滤；此处不得再放第二张表。
