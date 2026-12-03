import 'dart:io' show Platform;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import '../../features/player/drop_target_adapters.dart';
import '../../kernel/services/path_validator.dart';
import '../../l10n/app_localizations.dart';

/// 文件拖放处理器 — 双后端：nativeapi DropTarget（默认）+ desktop_drop（回退）
///
/// D-01（12-nativeapi-capabilities，2026-12-03）：nativeapi 0.6.3 上游修复
/// #57 真根因（OLE 注册跑在无消息循环 isolate 线程 → RunOnOwningThread 挪回
/// HWND 属主线程）后重开 drop_target 为默认拖放后端；desktop_drop 0.9 类型化
/// API 路径原样保留为共存期回退（env 切换 + nativeapi 绑定失败自动降级），
/// UAT 签核后 12-03 退役。
///
/// 【后端选择】`SIMPLER_PLAYER_DROP_BACKEND` 环境变量：未设置或 `nativeapi`
/// → nativeapi 后端（命令式 API，实例化于 State.initState——build 重建即重复
/// RegisterDragDrop 红线）；`desktop_drop` → 既有 [DropTarget] widget 路径；
/// 其他值 → 按 nativeapi 处理并 debugPrint 警告（不静默吞）。选择每次
/// DropHandler 挂载读一次（无缓存，测试经 [dropBackendOverride] 注入）。
///
/// 【hover 视觉】悬停高亮 overlay（Tokens.dropHint* 全家 + dragHint 文案）
/// 与 onHoverChanged 联动逻辑逐字不变（S-W28 口径：拖放行为语义零回归）。
///
/// desktop_drop 分支：0.9 起拖入内容为类型化 [DropItem]（密封类：file /
/// string / directory），本地播放器只消费携带真实文件系统路径的条目。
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

/// D-01 拖放后端枚举 — nativeapi 默认 / desktop_drop 回退。
enum DropBackend { nativeapi, desktopDrop }

/// 后端选择注入点（测试专用 seam — 沿 systemOpenDialogIsWindowsOverride
/// 先例）：非 null 时直接以其为选择结果，绕过环境变量读取；生产恒 null。
@visibleForTesting
DropBackend? dropBackendOverride;

/// env 开关名（12-nativeapi-capabilities D-01 对齐裁决）。
const String kDropBackendEnvVar = 'SIMPLER_PLAYER_DROP_BACKEND';

/// env 值 → 后端纯映射（单测三形态覆盖）。
///
/// null（未设置）/ `nativeapi` → [DropBackend.nativeapi]；`desktop_drop` →
/// [DropBackend.desktopDrop]；其他值 → 按 nativeapi 处理并 debugPrint 记录
/// 未知值警告（不静默吞——T-12-02：desktop_drop 值本身是用户逃生舱）。
@visibleForTesting
DropBackend mapDropBackendEnv(String? value) {
  switch (value) {
    case null:
    case 'nativeapi':
      return DropBackend.nativeapi;
    case 'desktop_drop':
      return DropBackend.desktopDrop;
    default:
      debugPrint('DropHandler: 未知 $kDropBackendEnvVar="$value"，按 nativeapi 处理');
      return DropBackend.nativeapi;
  }
}

/// 后端选择器 — 每次 DropHandler State 构建读一次（Platform.environment
/// 直读，无缓存；[dropBackendOverride] seam 供测试注入）。
DropBackend resolveDropBackend() =>
    dropBackendOverride ??
    mapDropBackendEnv(Platform.environment[kDropBackendEnvVar]);

class _DropHandlerState extends State<DropHandler> {
  bool _hovering = false;

  /// 本次挂载解析出的后端（initState 读一次；build 分流复用）。
  DropBackend _backend = DropBackend.desktopDrop;

  /// nativeapi 后端会话（initState 绑定；绑定失败 null → 降级 desktop_drop）。
  NativeapiDropTargetSession? _nativeapiSession;

  /// nativeapi 分支是否实际生效 —— 会话绑定成功才走命令式路径；
  /// 绑定失败（无 HWND / native 注册失败）自动降级 desktop_drop，拖放能力
  /// 不丢（S-W28 口径），debugPrint 存证不吞错。
  bool get _nativeBackendActive => _nativeapiSession != null;

  @override
  void initState() {
    super.initState();
    _backend = resolveDropBackend();
    // 12-03 UAT 后端存证锚（T-12-07）：每次挂载一行，实证本轮实际生效分支——
    // 降级线缺席 + 本行在位 = nativeapi 真在测；desktop_drop 回退轮同此存证。
    assert(() {
      debugPrint(
        'DropHandler: backend=$_backend '
        '(env $kDropBackendEnvVar='
        '${Platform.environment[kDropBackendEnvVar] ?? '<unset>'})',
      );
      return true;
    }());
    if (_backend != DropBackend.nativeapi) return;
    try {
      _nativeapiSession = NativeapiDropTargetAdapter.bind(
        onHoverChanged: _setHovering,
        // 经 State 转发读 widget 现值——父 rebuild 换闭包不脱钩；路径过滤
        // 已在适配器内完成（PathValidator 单一校验门），此处不重复过滤。
        onFilesDropped: (paths) => widget.onFilesDropped(paths),
      );
      assert(() {
        debugPrint('DropHandler: nativeapi 后端已绑定（拖放事件走 nativeapi seam）');
        return true;
      }());
    } on Object catch (error) {
      // FFI 边界容纳（StateError 系环境性失败——HWND 定位失败/注册失败；
      // 与 lookupRunnerSymbol/main.dart 容纳先例同款：就地容纳 + 降级）。
      debugPrint('DropHandler: nativeapi 后端绑定失败，降级 desktop_drop — $error');
    }
  }

  @override
  void dispose() {
    _nativeapiSession?.dispose();
    _nativeapiSession = null;
    super.dispose();
  }

  /// 从类型化 drop items 提取本地文件系统路径（desktop_drop 分支专用）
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
    final content = Stack(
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
    // nativeapi 后端：事件经 initState 会话异步投递（NativeCallable.listener
    // post 回主 isolate），widget 树无监听面——build 重建零副作用。
    if (_nativeBackendActive) return content;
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
      child: content,
    );
  }
}
