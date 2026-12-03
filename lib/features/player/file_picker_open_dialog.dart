import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../kernel/bridge/win32/ime_bridge.dart';

/// file_picker 兜底对话框 — Windows runner 快路径失败时的第二选择
/// （候选 1 笔 1 先建，02-RULING D-03；笔 2 才由
/// native_file_dialog_adapters.dart 接线 —— 先建后删顺序硬约束）。
///
/// Windows：runner 异步 STA 对话框是主路径（~350ms，UI isolate 不阻塞）；
/// runner 符号缺失（旧构建产物）或 `SIMPLER_PLAYER_FILE_DIALOG=legacy` 时，
/// [show] 是降级兜底 —— file_picker 经独立 isolate 跑 COM 对话框（冷 COM
/// 首弹 6~10s 慢路径可接受 —— RULING 裁决「兜底慢弹窗可接受：几乎不被
/// 触发的第二保险」），UI isolate 不被阻塞。macOS/Linux：nativeapi
/// FileDialog 主路径（NativeapiOpenDialog），本类不参与。
///
/// 契约与 RunnerFileDialog / NativeapiOpenDialog 三态口径一致：
/// 返回 `null` = 用户取消；非空 = 选中路径（单选语义，allowMultiple 保持
/// 默认 false）；选中但无可用路径 = [StateError]。扩展名过滤经
/// [PathValidator.supportedExtensions] 同形状直传（无点前缀、小写 — 与
/// file_picker `allowedExtensions` 契约一致，UI 层过滤）；播放链路的路径
/// 校验责任保留（gateway 既有注释契约）。
///
/// IME：经 [Win32ImeBridge.withImeRestored] 包裹（v0.0.8 msctf 空指针崩溃
/// 防御同条件适用 —— 对话框存活期恢复 IMC；ime_bridge 内部自带平台门控，
/// 非 Windows 透传），调用方无需包裹。
abstract final class FilePickerOpenDialog {
  /// pickFiles 注入 seam（测试专用 — 沿仓内 @visibleForTesting seam 惯例）。
  ///
  /// 非 null 时 [show] 以其替代 `FilePicker.platform.pickFiles`，单测零插件
  /// 通道 / isolate 依赖；生产恒 null。签名只取 [FilePickerOpenDialog.show]
  /// 实际透传的两个参数（type / allowedExtensions）。
  ///
  /// file_picker 13.x 起返回 `List<PlatformFile>`（FilePickerResult 类已
  /// 移除；PlatformFile 改 URI 基 abstract base class，path 由 file scheme
  /// uri 派生）——delegate 签名随行。
  @visibleForTesting
  static Future<List<PlatformFile>?> Function({
    required FileType type,
    required List<String>? allowedExtensions,
  })?
  pickFilesDelegate;

  /// file_picker 结果 → 网关契约（纯函数，单元测试覆盖）。
  ///
  /// `null`（用户取消）→ `null`；选中但无可用路径（列表空 / 全部 path 为
  /// null 或空串）→ [StateError]（选了但没有路径 = 异常态）；正常 → 首个
  /// 非空 path —— 与 RunnerFileDialog.mapResult / NativeapiOpenDialog.mapResult
  /// 的三态口径（取消 null / 正常首路径 / 异常 StateError）对齐。
  @visibleForTesting
  static String? mapResult(List<PlatformFile>? result) {
    if (result == null) return null;
    for (final file in result) {
      final path = file.path;
      if (path != null && path.isNotEmpty) return path;
    }
    throw StateError(
      'FilePickerOpenDialog: picked ${result.length} file(s) '
      'but none carries a usable path',
    );
  }

  /// 打开 file_picker 文件对话框（Windows 兜底路径）；返回 `null` = 用户取消。
  ///
  /// `FileType.custom` + `allowedExtensions` 直传入参（调用点经 gateway 传
  /// [PathValidator.supportedExtensions]）；其余参数保持默认
  /// （allowMultiple=false 单选语义、lockParentWindow=false —— 与被替换的
  /// nativeapi 兜底形态一致，不锁父窗）。
  static Future<String?> show({required List<String> extensions}) {
    return Win32ImeBridge.withImeRestored(() async {
      final delegate = pickFilesDelegate;
      final result = delegate != null
          ? delegate(type: FileType.custom, allowedExtensions: extensions)
          : FilePicker.pickFiles(
              type: FileType.custom,
              allowedExtensions: extensions,
            );
      return mapResult(await result);
    });
  }
}
