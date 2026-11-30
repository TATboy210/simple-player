/// App 级 F3 重建边界测试：非语言设置写入不再触发 MaterialApp 全树重建。
///
/// 装配先例沿 test/widget/player/error_card_host_test.dart:72-80：
/// 真实 [App] 组合根 + [makeTestWindowService] + `windowInitError` 降级文字态
/// home（避开 headless mdk/mpv FFI 初始化，同时完整运行 App.build 内的
/// ValueListenableBuilder 与 MaterialApp）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/app.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/startup_timeline.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/error_feedback_settings.dart';
import 'package:simple_player_flutter/ui/player/error_capture_snapshot.dart';

import '../helpers/window_service_test_kit.dart';

void main() {
  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late WindowService windowService;

  setUp(() async {
    await ErrorReporterImpl.resetForTesting();
    ErrorCaptureSnapshot.I.resetForTesting();
    ErrorReporterImpl.init(effects: [ErrorCaptureSnapshot.I.record]);

    // 设置文件 seam 隔离到临时目录，绝不污染项目 cwd 旁 settings.json。
    final settingsTmp = await Directory.systemTemp.createTemp(
      'app_locale_rebuild_settings_',
    );
    addTearDown(() async {
      ErrorFeedbackSettings.I.resetForTesting();
      try {
        await settingsTmp.delete(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不致命。
      }
    });
    ErrorFeedbackSettings.I.resetForTesting(
      settingsFile: () =>
          File('${settingsTmp.path}${Platform.pathSeparator}settings.json'),
    );

    windowService = makeTestWindowService();
    addTearDown(windowService.dispose);
  });

  Widget buildApp() => App(
    startupTimeline: StartupTimeline(),
    windowService: windowService,
    windowInitError: 'headless locale rebuild fixture',
  );

  testWidgets(
    'F3: errorCardEnabled writes preserve MaterialApp identity; language switch rebuilds',
    (tester) async {
      await tester.pumpWidget(buildApp());
      await tester.pump();

      final materialAppInitial = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(materialAppInitial.locale, isNull);

      // 非语言设置翻转 ×2：VLB 订阅 localeListenable 不重跑 → MaterialApp 零重建。
      ErrorFeedbackSettings.I.setCardEnabled(false);
      await tester.pump();
      expect(
        identical(
          materialAppInitial,
          tester.widget<MaterialApp>(find.byType(MaterialApp)),
        ),
        isTrue,
        reason: 'errorCardEnabled=false 不得触发 MaterialApp 全树重建（F3）',
      );

      ErrorFeedbackSettings.I.setCardEnabled(true);
      await tester.pump();
      expect(
        identical(
          materialAppInitial,
          tester.widget<MaterialApp>(find.byType(MaterialApp)),
        ),
        isTrue,
        reason: 'errorCardEnabled=true 同样不得触发 MaterialApp 全树重建（F3）',
      );

      // 正向控制面（T-09-04）：真正切换语言必须重建 MaterialApp 并更新 locale。
      ErrorFeedbackSettings.I.setLanguage(AppLanguage.english);
      await tester.pump();
      final materialAppEnglish = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(
        identical(materialAppInitial, materialAppEnglish),
        isFalse,
        reason: '语言切换必须重建 MaterialApp 以同帧切换 locale',
      );
      expect(materialAppEnglish.locale, const Locale('en'));

      // 非 system 语言状态下再改 errorCardEnabled，依然不触发重建。
      ErrorFeedbackSettings.I.setCardEnabled(false);
      await tester.pump();
      expect(
        identical(
          materialAppEnglish,
          tester.widget<MaterialApp>(find.byType(MaterialApp)),
        ),
        isTrue,
      );

      // 切回 system → locale 回到 null 且重建发生。
      ErrorFeedbackSettings.I.setLanguage(AppLanguage.system);
      await tester.pump();
      final materialAppSystem = tester.widget<MaterialApp>(
        find.byType(MaterialApp),
      );
      expect(identical(materialAppEnglish, materialAppSystem), isFalse);
      expect(materialAppSystem.locale, isNull);
    },
  );
}
