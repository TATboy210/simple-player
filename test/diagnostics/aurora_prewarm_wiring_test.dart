/// `lib/main.dart` 极光预热接线的源码文本契约测试。
///
/// `main()` 不在任何测试进程内执行，组合根的调用次序只有源码文本可以自动化
/// 锁定（形态同 `global_error_hooks_test.dart` 的 hooks-first 序用例）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 把组合根当纯文本读入。
String _mainSource() => File('lib/main.dart').readAsStringSync();

void main() {
  group('Aurora pre-warm wiring', () {
    test(
      'arms the aurora pre-warm after the single-instance lock and the error '
      'hooks',
      () {
        // Arrange
        final source = _mainSource();
        final lock = source.indexOf('SingleInstanceAdapter.requestLock(');
        final hooks = source.indexOf(
          'GlobalErrorHooks.install(ErrorReporterImpl.I)',
        );
        final arm = source.indexOf('EntranceChoreographer.I.arm();');
        final timeline = source.indexOf(
          'final startupTimeline = StartupTimeline();',
        );

        // Assert
        expect(arm, greaterThanOrEqualTo(0));
        expect(lock, greaterThanOrEqualTo(0));
        expect(hooks, greaterThanOrEqualTo(0));
        expect(timeline, greaterThanOrEqualTo(0));
        expect(lock, lessThan(arm));
        expect(hooks, lessThan(arm));
        expect(arm, lessThan(timeline));
        expect(
          source,
          contains("import 'ui/shared/entrance_choreographer.dart';"),
        );
      },
    );

    test(
      'traces the pre-warm only outside Release and keeps its catch inclusive',
      () {
        // Arrange
        final source = _mainSource();

        // Assert
        expect(
          RegExp(
            r'if \(!kReleaseMode\)[\s\S]{0,80}unawaited\(_traceAuroraPrewarm\(\)\)',
          ).hasMatch(source),
          isTrue,
          reason: 'the trace must hang behind the compile-time Release gate',
        );
        expect(
          RegExp(
            r'_traceAuroraPrewarm\(\) async \{[\s\S]{0,1200}?on Object catch \(error\)',
          ).hasMatch(source),
          isTrue,
          reason:
              'the trace catch clause must stay the inclusive single-parameter '
              'on Object',
        );
        expect(source, contains("'aurora_prewarm_ready'"));
        expect(source, contains("'armToReadyMs'"));
      },
    );
  });
}
