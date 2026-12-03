import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import '../../features/player/drop_target_adapters.dart';
import '../../l10n/app_localizations.dart';

/// 文件拖放处理器 — nativeapi DropTarget 单后端。
///
/// D-04（12-nativeapi-capabilities，2026-12-03）：回退后端已随真手 UAT 签核
/// 退役（拖放清单 D1-D5 全 PASS，D3 冻结专项三位置 ≥10s 全过——顶层 HWND
/// 注册残留面实机排除），本类直连 [NativeapiDropTargetAdapter]；env 后端
/// 选择器与回退分支代码一并拆除——「不启用 nativeapi」旧标注作废
/// （重开裂决 D-01 见 12-01，退役裁决 D-04 见 12-03）。
///
/// 【绑定】命令式 API 实例化于 State.initState（build 重建即重复
/// RegisterDragDrop 红线）；绑定失败（无 HWND / native 注册失败）就地容纳 +
/// debugPrint 存证不吞错——单后端下拖放能力随绑定失败不可用（无回退分支）。
///
/// 【hover 视觉】悬停高亮 overlay（Tokens.dropHint* 全家 + dragHint 文案）
/// 与 onHoverChanged 联动逻辑逐字不变（S-W28 口径：拖放行为语义零回归）。
class DropHandler extends StatefulWidget {
  /// The widget subtree wrapped with drop detection.
  final Widget child;

  /// Called with validated file paths after a successful drop.
  ///
  /// Only paths that pass PathValidator.validate are included.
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

/// 绑定会话注入点（测试专用 seam — 沿 systemOpenDialogIsWindowsOverride 全局
/// 注入先例）：非 null 时 initState 直接以其返回值为会话，绕过真实 HWND 定位
/// 链（widget 测试主机无 runner 窗口）；生产恒 null。
@visibleForTesting
NativeapiDropTargetSession Function({
  required void Function(bool hovering) onHoverChanged,
  required void Function(List<String> paths) onFilesDropped,
})?
dropBindSessionOverride;

class _DropHandlerState extends State<DropHandler> {
  bool _hovering = false;

  /// nativeapi 后端会话（initState 绑定；绑定失败 null → 拖放不可用）。
  NativeapiDropTargetSession? _nativeapiSession;

  @override
  void initState() {
    super.initState();
    try {
      _nativeapiSession =
          dropBindSessionOverride?.call(
            onHoverChanged: _setHovering,
            onFilesDropped: (paths) => widget.onFilesDropped(paths),
          ) ??
          NativeapiDropTargetAdapter.bind(
            onHoverChanged: _setHovering,
            // 经 State 转发读 widget 现值——父 rebuild 换闭包不脱钩；路径过滤
            // 已在适配器内完成（PathValidator 单一校验门），此处不重复过滤。
            onFilesDropped: (paths) => widget.onFilesDropped(paths),
          );
      // 12-03 UAT 后端存证锚（T-12-07）：绑定成功一行存证——退役后 nativeapi
      // 是唯一后端，此行即拖放链路在位的机器证词（round 日志 grep 面）。
      assert(() {
        debugPrint('DropHandler: nativeapi 后端已绑定（拖放事件走 nativeapi seam）');
        return true;
      }());
    } on Object catch (error) {
      // FFI 边界容纳（StateError 系环境性失败——HWND 定位失败/注册失败；
      // 与 lookupRunnerSymbol/main.dart 容纳先例同款：就地容纳不吞错）。
      debugPrint('DropHandler: nativeapi 后端绑定失败（拖放不可用）— $error');
    }
  }

  @override
  void dispose() {
    _nativeapiSession?.dispose();
    _nativeapiSession = null;
    super.dispose();
  }

  void _setHovering(bool hovering) {
    setState(() => _hovering = hovering);
    widget.onHoverChanged?.call(hovering);
  }

  @override
  Widget build(BuildContext context) {
    // nativeapi 后端：事件经 initState 会话异步投递（NativeCallable.listener
    // post 回主 isolate），widget 树无监听面——build 重建零副作用；绑定失败时
    // 拖放不可用但子树照常渲染（无回退分支）。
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
