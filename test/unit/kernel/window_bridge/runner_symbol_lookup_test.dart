import 'dart:ffi' as ffi;

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/window_bridge/platform/runner_symbol_lookup.dart';

void main() {
  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  // 作用域实例判定口径（研究 §1.5 活体复测）：同作用域两次打开相互 `==`
  // 为真、跨作用域 `==` 为假；`identical` 对 DynamicLibrary 恒为假，
  // 照写必假绿 — 禁用。
  group('lookupRunnerSymbol（默认双查：process → executable）', () {
    test('① 默认双查顺序：首作用域收进程全局实例、次作用域收可执行文件实例', () {
      final seen = <ffi.DynamicLibrary>[];
      final result = lookupRunnerSymbol<String>((lib) {
        seen.add(lib);
        if (seen.length == 1) {
          if (lib != ffi.DynamicLibrary.process()) {
            throw StateError('first scope is not process() — order broken');
          }
          // 首作用域（进程全局）缺符号 — 抛 ArgumentError 逼出第二作用域。
          throw ArgumentError('__no_such_runner_symbol__');
        }
        if (lib != ffi.DynamicLibrary.executable()) {
          throw StateError('second scope is not executable() — order broken');
        }
        return 'sentinel';
      });

      expect(result, 'sentinel');
      expect(seen, hasLength(2));
    });

    test('② 命中短路：首作用域即返回哨兵，第二 loader 未触达', () {
      final seen = <ffi.DynamicLibrary>[];
      final result = lookupRunnerSymbol<String>((lib) {
        seen.add(lib);
        return 'sentinel';
      });

      expect(result, 'sentinel');
      // 记录恰为 ['process']：恰 1 项且 == 进程全局实例。
      expect(seen, hasLength(1));
      expect(seen.single, equals(ffi.DynamicLibrary.process()));
    });

    test('③ 首 loader 打开自身抛 UnsupportedError → 仍尝试第二 loader', () {
      var secondOpened = false;
      final result = lookupRunnerSymbol<String>(
        (_) => 'sentinel',
        libraries: <RunnerLibraryLoader>[
          () => throw UnsupportedError('process() unsupported (forced)'),
          () {
            secondOpened = true;
            return ffi.DynamicLibrary.executable();
          },
        ],
      );

      expect(result, 'sentinel');
      expect(secondOpened, isTrue);
    });

    test('④ 两 loader 均抛（UnsupportedError/StateError 各一）→ 返回 null 不抛', () {
      final result = lookupRunnerSymbol<String>(
        (_) => 'sentinel',
        libraries: <RunnerLibraryLoader>[
          () => throw UnsupportedError('boom-1'),
          () => throw StateError('boom-2'),
        ],
      );

      expect(result, isNull);
    });

    test('⑤ 真实缺失符号走默认 loaders → 两作用域查找均抛 → null（真 FFI 口径）', () {
      final result = lookupRunnerSymbol<ffi.Pointer<ffi.Void> Function()>(
        (lib) =>
            lib.lookupFunction<
              ffi.Pointer<ffi.Void> Function(),
              ffi.Pointer<ffi.Void> Function()
            >('__no_such_runner_symbol__'),
      );

      expect(result, isNull);
    });
  });
}
