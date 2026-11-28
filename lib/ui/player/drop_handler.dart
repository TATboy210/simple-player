import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import '../../kernel/services/path_validator.dart';
import '../../l10n/app_localizations.dart';

/// 纯 Dart 拖放事件源抽象 — DropHandler 的注入面（零原生形状）。
///
/// 语义三态：enter（拖入悬停）/ exit（拖离）/ dropped（落下，携带原始路径列表）。
/// 启停生命周期：[start] 注册底层监听（幂等），[stop] 解除（幂等）；实现自管
/// 原生资源，事件必须投递回注册 isolate（UI isolate，setState 安全）。
///
/// 生产实现：`lib/features/player/drop_target_adapters.dart`（nativeapi
/// DropTarget 适配器）；测试假体：FakeDropEventSource（widget 测试零 FFI）。
/// 注入链：PlayerFeature → PlayerScreen → DropHandler（组合根构造，UI 侧透传）。
abstract interface class DropEventSource {
  /// 开始监听底层拖放事件（幂等——重复调用零副作用）。
  void start({
    required void Function() onEnter,
    required void Function() onExit,
    required void Function(List<String> filePaths) onDropped,
  });

  /// 停止监听并释放底层资源（幂等——未 start 或已 stop 时零副作用）。
  void stop();
}

/// 文件拖放处理器 — 接收 OS 级文件拖拽（nativeapi DropTarget 后端，D-01 切换）
///
/// Flutter 原生 DragTarget 不支持 OS 级文件拖放；桌面拖放后端自 2026-11-28
/// 依赖块起为 nativeapi DropTarget（desktop_drop 注释化移除，cross_file 互斥
/// 消除）。本组件只消费纯 Dart [DropEventSource] 事件：后端适配（nativeapi
/// 类型转换、原生路径提取）住在 drop_target_adapters.dart，UI 侧零原生形状。
///
/// 事件管道：enter/exit 驱动悬停态；dropped 携带的原始路径列表经
/// [PathValidator.validate] 白名单过滤（单一校验门不变）后才回调
/// [onFilesDropped]——非白名单文件不入播、无错误噪音（S-W28）。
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

  /// 可空拖放事件源注入 — null = 惰性不监听（零 FFI）。
  ///
  /// widget 测试默认省略（测试经 FakeDropEventSource 驱动事件）；生产由组合根
  /// 传入（PlayerFeature 构造 NativeapiDropEventSource）。源实例（identity）
  /// 替换时旧源停听、新源重启（[DropEventSource] 幂等语义保证安全）。
  final DropEventSource? dropSource;

  const DropHandler({
    super.key,
    required this.child,
    required this.onFilesDropped,
    this.onHoverChanged,
    this.dropSource,
  });

  @override
  State<DropHandler> createState() => _DropHandlerState();
}

class _DropHandlerState extends State<DropHandler> {
  bool _hovering = false;

  @override
  void initState() {
    super.initState();
    _startListening(widget.dropSource);
  }

  @override
  void didUpdateWidget(DropHandler oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 事件源替换（identity 变化）→ 旧源停听、新源重启；悬停态复位——
    // 旧源的悬停断言对新源无意义，新源从静默态起步。
    if (!identical(oldWidget.dropSource, widget.dropSource)) {
      oldWidget.dropSource?.stop();
      if (_hovering) _setHovering(false);
      _startListening(widget.dropSource);
    }
  }

  @override
  void dispose() {
    widget.dropSource?.stop();
    super.dispose();
  }

  /// 向事件源注册三态回调（null 源 = 惰性不监听，零 FFI）。
  void _startListening(DropEventSource? source) {
    source?.start(
      onEnter: () => _setHovering(true),
      onExit: () => _setHovering(false),
      onDropped: _handleDropped,
    );
  }

  /// dropped 事件管道 — drop 后手动同步 hover（后端不保证先发 exit），再经
  /// PathValidator 过滤：validate() 返回 null 表示通过，非 null 表示错误原因。
  void _handleDropped(List<String> rawPaths) {
    _setHovering(false);
    final paths = rawPaths
        .where((p) => PathValidator.validate(p) == null)
        .toList();
    if (paths.isNotEmpty) widget.onFilesDropped(paths);
  }

  void _setHovering(bool hovering) {
    setState(() => _hovering = hovering);
    widget.onHoverChanged?.call(hovering);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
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
    );
  }
}
