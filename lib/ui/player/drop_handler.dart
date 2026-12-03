import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import '../../kernel/services/path_validator.dart';
import '../../l10n/app_localizations.dart';

/// 文件拖放处理器 — 使用 desktop_drop 0.9 类型化 API 接收 OS 级文件拖拽
///
/// Flutter 原生 DragTarget 不支持 OS 级文件拖放，desktop_drop 经平台通道
/// 监听窗口级 Drop 事件。0.9 起拖入内容为类型化 [DropItem]（密封类：
/// file / string / directory），本地播放器只消费携带真实文件系统路径的条目。
///
/// 【标注】不启用 nativeapi 自带的 drop_target.dart：2026-11-22 实验失败，
/// 根因待定位——初判"缺 StartEventListening 导出"已被源码核验推翻
/// （EventEmitter::AddListenerEntry 惰性激活，证据链见 pubspec.yaml
/// nativeapi 条目注释）；候选机制为 RegisterDragDrop 单 HWND 冲突 /
/// OLE 初始化失败 / 包装窗口句柄无效。插桩复现定位后可重启双后端实验。
class DropHandler extends StatefulWidget {
  /// The widget subtree wrapped with drop detection.
  final Widget child;

  /// Called with validated file paths after a successful drop.
  ///
  /// Only paths that pass [PathValidator.validate] are included.
  final void Function(List<String> paths) onFilesDropped;

  /// 拖拽悬停状态回调（暴露给父组件，用于子组件联动动效）
  ///
  /// 当提供此回调时，DropHandler 不再显示自己的 overlay，
  /// 由子组件（如 EmptyState）自行处理拖拽视觉反馈。
  final void Function(bool hovering)? onHoverChanged;

  const DropHandler({
    super.key,
    required this.child,
    required this.onFilesDropped,
    this.onHoverChanged,
  });

  @override
  State<DropHandler> createState() => _DropHandlerState();
}

class _DropHandlerState extends State<DropHandler> {
  bool _hovering = false;

  /// 从类型化 drop items 提取本地文件系统路径
  ///
  /// 0.9 起 [DropItem] 不再继承 XFile：常规文件条目经 [DropFileItem.fromPath]
  /// 构造（localPath 非空）；provider/虚拟文件（[DropFileItem.file] 有引用但
  /// 无落地路径）localPath 为 null，本地播放器无法播放，直接丢弃。目录条目
  /// 同样取 localPath 透传，最终是否可播由 PathValidator 扩展名白名单裁决，
  /// 与 0.8.x 行为一致。
  static List<String> _extractLocalPaths(List<DropItem> items) => [
    for (final item in items)
      switch (item) {
        DropFileItem(:final localPath) => localPath,
        DropDirectoryItem(:final localPath) => localPath,
        DropStringItem() => null,
      },
  ].whereType<String>().toList();

  void _setHovering(bool hovering) {
    setState(() => _hovering = hovering);
    widget.onHoverChanged?.call(hovering);
  }

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      // 只接受文件/目录；文本拖放（string kind）不响应，与 0.8.x 行为一致
      acceptedKinds: const {DropItemKind.file, DropItemKind.directory},
      onEnter: (_) => _setHovering(true),
      onLeave: () => _setHovering(false),
      onDrop: (details) {
        // 插件在 drop 后只清自身 hover 状态，本地 hover 需手动同步
        _setHovering(false);
        // PathValidator 过滤逻辑：路径长度检查、空字节检查、合法字符验证
        // validate() 返回 null 表示通过，非 null 表示错误原因
        final paths = _extractLocalPaths(details.items)
            .where((p) => PathValidator.validate(p) == null)
            .toList();
        if (paths.isNotEmpty) widget.onFilesDropped(paths);
      },
      child: Stack(
        children: [
          widget.child,
          // 有 onHoverChanged 时不显示 overlay（子组件自行处理）
          if (_hovering && widget.onHoverChanged == null)
            Positioned.fill(
              child: Container(
                margin: const EdgeInsets.all(Tokens.spMd),
                decoration: BoxDecoration(
                  color: Tokens.bgGlass,
                  borderRadius: BorderRadius.circular(Tokens.radiusLarge),
                  border: Border.all(
                    color: Tokens.accent.withValues(
                      alpha: Tokens.dropHintBorderAlpha,
                    ),
                    width: Tokens.dropHintBorderWidth,
                  ),
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.file_download_outlined,
                        size: Tokens.dropHintIconSize,
                        color: Tokens.accent,
                      ),
                      const SizedBox(height: Tokens.spMd),
                      Text(
                        AppLocalizations.of(context).dragHint,
                        style: const TextStyle(
                          color: Tokens.textPrimary,
                          fontSize: Tokens.fontBody,
                          fontWeight: Tokens.weightMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
