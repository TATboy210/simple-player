import 'dart:async' show Completer;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:nativeapi/nativeapi.dart' as na;

import '../../kernel/bridge/win32/ime_bridge.dart';
import '../../kernel/services/path_validator.dart';
import 'file_picker_coordinator.dart';

const _filePickerAttentionChannel = MethodChannel(
  'com.simple_player/file_picker_attention',
);

/// [showSystemOpenDialog] 的平台判定注入点（测试专用 seam — 沿仓内
/// @visibleForTesting seam 惯例）：非 null 时以其返回值替代
/// `Platform.isWindows`，使 Windows / 非 Windows 两路路由分支在任意测试
/// 主机上可驱动；生产恒 null。
@visibleForTesting
bool Function()? systemOpenDialogIsWindowsOverride;

/// 系统文件对话框统一入口 — 全项目文件/字幕选择的唯一后端。
///
/// Windows：优先 runner 异步 STA 对话框（预热线程，点击→对话框 ~350ms，
/// UI isolate 不阻塞）；runner 符号缺失（旧构建产物）或
/// `SIMPLER_PLAYER_FILE_DIALOG=legacy` 时兜底切 nativeapi FileDialog
/// （2026-12-03 file_picker 退役后全平台统一 nativeapi——0.6.3 修复
/// `FileDialog::Open` COM 初始化（#53/#60/#69）使兜底可靠性达标；
/// 兜底对话框为模态语义，存活期 Dart isolate 阻塞（A.1 已知形态），
/// 仅在 runner 主路径不可用的边缘场景触发，可接受）。
/// macOS/Linux：nativeapi FileDialog 主路径不动（NSOpenPanel / GTK）。
///
/// 返回 `null` = 用户取消；非空 = 选中路径（当前调用点均为单选语义）。
/// IME 恢复（v0.0.8 msctf 崩溃防御）在内部完成，调用方无需包裹。
Future<String?> showSystemOpenDialog({
  required List<String> extensions,
  bool lockParentWindow = false,
}) async {
  final isWindows =
      systemOpenDialogIsWindowsOverride?.call() ?? Platform.isWindows;
  if (isWindows) {
    final result = await RunnerFileDialog.show(
      extensionSpec: extensions.join(';'),
      lockParentWindow: lockParentWindow,
    );
    if (result != RunnerFileDialog.fallback) return result;
    // runner 符号缺失（旧构建产物）/ legacy → 兜底接底人 = nativeapi
    // FileDialog（2026-12-03 file_picker 退役；0.6.3 COM 初始化修复达标）。
    return NativeapiOpenDialog.show(extensions: extensions);
  }
  return NativeapiOpenDialog.show(extensions: extensions);
}

/// nativeapi FileDialog 的同步模态封装（macOS/Linux 主路径 + Windows 兜底）。
///
/// 2026-12-03 file_picker 退役后本类承担全部非 runner 对话框（Windows
/// 兜底 + mac/Linux 主路径）；0.6.3 的 `FileDialog::Open` COM 初始化
/// 修复（#53/#60/#69）使 Windows 兜底可靠性达标（候选 1 笔 2 当年选择
/// file_picker 的原因——cold COM 6~10s——已在 0.6.3 修复面内）。
///
/// [na.FileDialog.open] 阻塞至对话框结束（模态语义），返回时 result 已
/// 定型。父窗口取 [na.WindowManager.getCurrent]，隐藏态为 null 时由
/// nativeapi 内部落到后备 owner 窗口。对话框期间临时恢复 IME — 窗口
/// IMC 已解除（flutter_window.cpp），原生文件对话框在 NULL IMC 下触发
/// msctf 空指针崩溃（v0.0.8 闪退）。
abstract final class NativeapiOpenDialog {
  /// [show] 注入 seam（测试专用 — 路由测试驱动「非 Windows → nativeapi
  /// 主路径」分支；真实 show 需 nativeapi 原生库，测试主机不可得）；
  /// 生产恒 null。
  @visibleForTesting
  static Future<String?> Function({required List<String> extensions})?
  showDelegate;

  /// nativeapi 结果 → 网关契约（纯函数，单元测试覆盖）。
  ///
  /// accepted → 首个路径；cancelled → null（用户取消）；failed / none →
  /// [StateError]（[lastError] 入消息）。
  @visibleForTesting
  static String? mapResult(
    na.FileDialogResult result,
    List<String> paths,
    String? lastError,
  ) => switch (result) {
    na.FileDialogResult.accepted => paths.firstOrNull,
    na.FileDialogResult.cancelled => null,
    na.FileDialogResult.failed => throw StateError(
      'NativeapiOpenDialog: dialog failed (${lastError ?? 'no detail'})',
    ),
    na.FileDialogResult.none => throw StateError(
      'NativeapiOpenDialog: dialog returned before completion',
    ),
  };

  /// 打开 nativeapi 文件对话框（阻塞至结束）；返回 `null` = 用户取消。
  static Future<String?> show({required List<String> extensions}) {
    final delegate = showDelegate;
    if (delegate != null) return delegate(extensions: extensions);
    return Win32ImeBridge.withImeRestored(() async {
      final dialog = na.FileDialog.create(na.FileDialogMode.openFile);
      if (dialog == null) {
        throw StateError('NativeapiOpenDialog: FileDialog.create 返回 null');
      }
      try {
        dialog.setParentWindow(na.WindowManager.instance.getCurrent());
        if (!dialog.setFileTypes(extensions)) {
          // 过滤器被拒只影响 UI 层过滤；播放链路的路径校验仍在。
          debugPrint('NativeapiOpenDialog: setFileTypes 被拒绝 — 用默认过滤器');
        }
        if (!dialog.open()) {
          throw StateError(
            'NativeapiOpenDialog: open 失败: ${dialog.lastError ?? 'unknown'}',
          );
        }
        return mapResult(dialog.result, dialog.paths, dialog.lastError);
      } finally {
        dialog.dispose();
      }
    });
  }
}

/// 基于 runner 原生对话框（Windows）+ nativeapi（兜底/其余平台）的
/// 媒体路径选择器。
///
/// 扩展名来自 [PathValidator]；picker 仅做 UI 层过滤，播放链路仍保留
/// 原有路径校验责任。
class FilePickerMediaGateway implements FilePickerGateway {
  const FilePickerMediaGateway();

  @override
  Future<List<String>?> pickMediaPaths() async {
    final path = await showSystemOpenDialog(
      extensions: PathValidator.supportedExtensions,
      lockParentWindow: true,
    );
    // 用户取消为 null —— gateway 契约的取消，上游 coordinator 语义不变。
    return path == null ? null : <String>[path];
  }
}

/// 通过原生 channel 请求现有文件选择器获得 attention。
///
/// 各平台均将结果视为 best-effort：Windows 尝试激活 Common Dialog 并响铃，
/// macOS 定位 attached `NSOpenPanel`，Linux 仅播放 GTK 系统 bell。
class MethodChannelFilePickerAttention implements FilePickerAttention {
  const MethodChannelFilePickerAttention();

  @override
  Future<void> requestAttention() async {
    await _filePickerAttentionChannel.invokeMethod<void>('focusExistingPicker');
  }
}

/// runner 原生对话框通道（性能修复，A.2 异步版）。
///
/// `SimplerPlayerShowOpenDialogAsync`（windows/runner/flutter_window.cpp）
/// 在**独立 STA 线程**跑 IFileOpenDialog 并立即返回 —— UI isolate 不被
/// 阻塞（A.1 同步版的 Show() 模态循环把 UI isolate 冻结在 FFI 里整个
/// 对话框存活期：ESC 失效、点击积压"关了又弹"）。避开 windows_file_picker
/// 的 compute-isolate 冷 COM（点击→对话框 6~10s）。
///
/// 结果经 `NativeCallable.listener` 回投（任意线程可调）：runner 的
/// `DialogResultFn(request_id, code, path)` —— path 由 C++ `new wchar_t[]`
/// 分配，Dart 读取后调 `SimplerPlayerFreeString` 释放（与 `delete[]` 配对）。
///
/// IME：enable 在触发前同步执行，disable 在结果回调后 —— 异步时序下
/// 对话框整个存活期 IMC 在位（v0.0.8 msctf 崩溃防御保持）。
///
/// 返回码协议（runner 侧）：1=选中（path 含完整路径）、0=取消、
/// -1=参数错误、其他负数=HRESULT。
/// 符号缺失（旧 runner 产物）→ 返回 [fallback] 触发调用方切 file_picker
/// 兜底（候选 1 笔 2，D-03）。
/// runner 结果回调签名（NativeCallable.listener 持有）。
typedef DialogResultNativeFn = ffi.Void Function(
  ffi.Int32,
  ffi.Int32,
  ffi.Pointer<ffi.Uint16>,
);
typedef DialogResultDartFn = void Function(int, int, ffi.Pointer<ffi.Uint16>);

abstract final class RunnerFileDialog {
  /// 降级哨兵 — runner 符号缺失时返回，调用方切 file_picker 兜底路径
  /// （候选 1 笔 2，D-03）。
  static const String fallback = '\u0000runner-dialog-fallback\u0000';

  /// [show] 注入 seam（测试专用 — 路由测试驱动「runner 正常返回 / fallback
  /// 哨兵」两分支；真实 show 需 runner 导出符号，测试主机不可得）；
  /// 生产恒 null。
  @visibleForTesting
  static Future<String?> Function({
    required String extensionSpec,
    required bool lockParentWindow,
  })?
  showDelegate;

  static bool get _useNative =>
      Platform.environment['SIMPLER_PLAYER_FILE_DIALOG'] != 'legacy';

  static final ffi.DynamicLibrary _process = ffi.DynamicLibrary.process();

  static int _nextRequestId = 1;
  static final Map<int, Completer<String?>> _pendingCompleters = {};
  static final Map<int, ffi.NativeCallable<DialogResultNativeFn>>
  _callbackKeepalive = {};

  /// runner 返回码 → 语义结果（纯函数，单元测试覆盖）。
  ///
  /// 1=选中（[path] 即完整路径）；0=取消（null）；-1=参数错误；
  /// 其他负数 = HRESULT（低 32 位取反还原后以十六进制入错误消息）。
  @visibleForTesting
  static String? mapResult(int code, String path) => switch (code) {
    1 => path,
    0 => null,
    -1 => throw StateError('RunnerFileDialog: dialog argument error (code=-1)'),
    _ => throw StateError(
      'RunnerFileDialog: IFileOpenDialog failed '
      '(hr=0x${(-code).toRadixString(16)})',
    ),
  };

  /// 结果回调 — runner 线程经 NativeCallable.listener 唤起。
  static void _onDialogResult(
    int requestId,
    int code,
    ffi.Pointer<ffi.Uint16> pathPtr,
  ) {
    final path = pathPtr == ffi.nullptr
        ? null
        : pathPtr.cast<Utf16>().toDartString();
    RunnerDialogFreeString.call(pathPtr);
    _pendingCompleters.remove(requestId)?.complete(mapResult(code, path ?? ''));
  }

  /// 打开 runner 原生对话框（异步 — UI 不冻结）；返回 `null` = 用户取消。
  ///
  /// 返回 [fallback] 哨兵表示 runner 未导出符号或显式 legacy 退路
  /// （调用方切 file_picker 兜底路径 — 候选 1 笔 2，D-03）；其他非空
  /// 字符串 = 选中的媒体路径。HRESULT 错误抛 [StateError]。
  static Future<String?> show({
    required String extensionSpec,
    required bool lockParentWindow,
  }) async {
    final delegate = showDelegate;
    if (delegate != null) {
      return delegate(
        extensionSpec: extensionSpec,
        lockParentWindow: lockParentWindow,
      );
    }
    if (!_useNative) return fallback;
    final process = _process;
    final showAsync = process
        .lookupFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Uint16>,
            ffi.Int32,
            ffi.Int32,
            ffi.Pointer<ffi.NativeFunction<DialogResultNativeFn>>,
          ),
          int Function(
            ffi.Pointer<ffi.Uint16>,
            int,
            int,
            ffi.Pointer<ffi.NativeFunction<DialogResultNativeFn>>,
          )
        >('SimplerPlayerShowOpenDialogAsync');
    final requestId = _nextRequestId++;
    final completer = Completer<String?>();
    _pendingCompleters[requestId] = completer;
    final callback = ffi.NativeCallable<DialogResultNativeFn>.listener(
      _onDialogResult,
    );
    _callbackKeepalive[requestId] = callback;

    final specPtr = extensionSpec.toNativeUtf16();
    try {
      final accepted = showAsync(
        specPtr.cast<ffi.Uint16>(),
        lockParentWindow ? 1 : 0,
        requestId,
        callback.nativeFunction,
      );
      // runner 已在独立 STA 线程打开对话框；结果经 callback 回投。
      // （accepted != 0 仅为参数校验失败，正常路径恒为 0。）
      if (accepted != 0) {
        throw StateError(
          'RunnerFileDialog: async dialog rejected (code=$accepted)',
        );
      }
    } on ArgumentError {
      // 符号未导出（旧 runner 产物）— 返回哨兵，调用方切 file_picker 兜底。
      _pendingCompleters.remove(requestId);
      _callbackKeepalive.remove(requestId);
      callback.close();
      calloc.free(specPtr);
      return fallback;
    } finally {
      calloc.free(specPtr);
    }

    try {
      final result = await completer.future;
      return result;
    } finally {
      _pendingCompleters.remove(requestId);
      _callbackKeepalive.remove(requestId);
      callback.close();
    }
  }
}

/// C++ 分配的路径字符串释放（与 runner 的 `new wchar_t[]` 配对）。
abstract final class RunnerDialogFreeString {
  static final _free = RunnerFileDialog._process
      .lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Uint16>),
        int Function(ffi.Pointer<ffi.Uint16>)
      >('SimplerPlayerFreeString');

  static void call(ffi.Pointer<ffi.Uint16> pathPtr) {
    if (pathPtr != ffi.nullptr) _free(pathPtr);
  }
}
