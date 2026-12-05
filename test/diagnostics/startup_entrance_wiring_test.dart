/// `lib/main.dart` 启动门接线 + `lib/ui/shared/startup_entrance.dart` 无原型
/// 残留的源码文本契约测试。
///
/// `main()` 不在任何测试进程内执行，组合根的调用次序只有源码文本可以自动化
/// 锁定（形态同 `aurora_prewarm_wiring_test.dart` / `global_error_hooks_test.dart`
/// 的 indexOf 序用例）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 把组合根当纯文本读入。
String _mainSource() => File('lib/main.dart').readAsStringSync();

/// 把启动门模块当纯文本读入。
String _entranceSource() =>
    File('lib/ui/shared/startup_entrance.dart').readAsStringSync();

void main() {
  group('Startup entrance wiring', () {
    test('opens the gate after windowService.init and before runApp, with the '
        'raised first-frame reveal budget', () {
      // Arrange
      final source = _mainSource();

      // Act — 全部取首次出现位置（源码序的唯一可自动化锁）。
      final gate = source.indexOf('StartupEntrance.I.openGate();');
      final windowInit = source.indexOf('await windowService.init();');
      final arm = source.indexOf('EntranceChoreographer.I.arm();');
      final runApp = source.indexOf('runApp(');

      // Assert — 门必须在位且位置正确。
      expect(gate, greaterThanOrEqualTo(0));
      expect(windowInit, greaterThanOrEqualTo(0));
      expect(arm, greaterThanOrEqualTo(0));
      expect(runApp, greaterThanOrEqualTo(0));
      expect(windowInit, lessThan(gate));
      expect(arm, lessThan(gate));
      expect(gate, lessThan(runApp));
      expect(source, contains("import 'ui/shared/startup_entrance.dart';"));

      // Assert — 亮窗超时预算 800 → 1200（所有者 2026-12-05 裁决）。
      expect(
        source,
        contains(
          'const _firstFrameRevealTimeout = Duration(milliseconds: 1200);',
        ),
      );
      expect(source, isNot(contains('milliseconds: 800')));
    });

    test('leaves no prototype A/B switch or temporary marker in production '
        'sources', () {
      // Arrange
      final sources = <String, String>{
        'lib/main.dart': _mainSource(),
        'lib/ui/shared/startup_entrance.dart': _entranceSource(),
      };

      // Assert — 原型的 A/B 行为开关环境变量名与临时标记注释一律不得进入
      // 生产代码（环境变量只允许开启像素探针诊断）。
      for (final MapEntry<String, String> entry in sources.entries) {
        expect(
          entry.value,
          isNot(contains('SIMPLER_PLAYER_AURORA_PROTO')),
          reason: '${entry.key} must not carry the prototype A/B switch',
        );
        expect(
          entry.value,
          isNot(contains('SIMPLER_PLAYER_AURORA_FRAME_DUMP')),
          reason: '${entry.key} must not carry the prototype frame dump',
        );
        expect(
          entry.value,
          isNot(contains('PROTOTYPE-TEMP')),
          reason: '${entry.key} must not carry the prototype temp marker',
        );
      }
    });
  });
}
