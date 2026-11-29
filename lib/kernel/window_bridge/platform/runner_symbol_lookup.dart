/// runner 导出符号统一双查 helper（D-02 语义收敛点）。
///
/// 选型理由（研究 §1.3）：单一回调解析器 `lookupRunnerSymbol<T>` ——
/// 惰性打开作用域（命中即短路，比急切构造作用域列表少一次无谓打开）、
/// 查找与调用解耦（`lookupFunction` 的编译期 FFI 签名留在各调用点闭包内，
/// 调用与降级逻辑归属各自模块）、`libraries` 参数天然构成测试 seam。
/// 三个符号常量（句柄 / 关门 / 最小尺寸）不进本文件 —— 符号归属各自模块。
library;

import 'dart:ffi' as ffi;

/// 打开符号查找作用域的加载器（生产默认为 `process` → `executable`）。
typedef RunnerLibraryLoader = ffi.DynamicLibrary Function();

/// 默认双查作用域顺序：先进程全局符号表，失败再回退可执行文件静态符号表
/// （静态链入 exe 的符号在部分平台只对 executable 作用域可见）。
const List<RunnerLibraryLoader> _defaultRunnerLibraryLoaders =
    <RunnerLibraryLoader>[
      ffi.DynamicLibrary.process,
      ffi.DynamicLibrary.executable,
    ];

/// 按 `process()` → `executable()` 顺序双查 runner 导出符号。
///
/// 由调用点经 [resolve] 以具体编译期 FFI 签名调用 `library.lookupFunction<N, D>`
/// （Dart FFI 要求 `lookupFunction` 的类型参数为编译期常量，无法跨泛型透传）。
/// 任一作用域打开失败（如平台不支持 `process()` 抛 `UnsupportedError`）或符号
/// 缺失（`lookupFunction` 抛 `ArgumentError`）均静默尝试下一作用域；全部失败
/// 返回 `null`，交由调用点降级或继续策略链。
///
/// [libraries] 为测试 seam（缺省使用 [_defaultRunnerLibraryLoaders]）。
T? lookupRunnerSymbol<T>(
  T Function(ffi.DynamicLibrary library) resolve, {
  List<RunnerLibraryLoader>? libraries,
}) {
  final loaders = libraries ?? _defaultRunnerLibraryLoaders;
  for (final open in loaders) {
    try {
      return resolve(open());
    } on Object {
      // FFI 边界失败多为 Error 系（ArgumentError / UnsupportedError），
      // 与 geometry_restore.dart 同款：就地容纳并尝试下一作用域。
    }
  }
  return null;
}
