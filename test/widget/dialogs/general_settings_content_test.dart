/// GeneralSettingsContent 通用设置行的行为测试（SET-01/03 UI 收口，G-04-1 后形态）。
///
/// Behavioral tests for the general settings rows after the G-04-1 removal:
/// the error-card toggle (flip-then-persist) is the only row, and the removed
/// log-path surface (input field / browse button / validation status /
/// effective-path line) is asserted absent (G-04-1 UI 面，UAT Test 3/5 对应
/// 自动化证据).
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_log_location.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporting_dependencies.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/diagnostic_log_target.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/error_feedback_settings.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/general_settings_content.dart';
import 'package:simple_player_flutter/ui/player/workspace_menu_session.dart';
import 'package:simple_player_flutter/ui/shared/secondary_surface.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

void main() {
  late Directory root;
  late File settingsFile;
  late DelegatingDiagnosticLogEffect delegate;
  late File activeFile;

  // 固定中文 locale —— 断言文案不随宿主环境漂移。
  Widget buildSubject() {
    return const MaterialApp(
      locale: Locale('zh'),
      localizationsDelegates: l10nDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 420,
          height: 320,
          child: GeneralSettingsContent(),
        ),
      ),
    );
  }

  /// 交替推进 fake 微任务与真实 I/O 直到 [condition] 成立。
  ///
  /// widget 测试的 FakeAsync zone 不派发真实文件事件：pump 冲刷 fake 微任务
  /// （推进持久化链的续体），runAsync 窗口放行真实 I/O 完成事件。
  Future<void> pumpUntil(WidgetTester tester, bool Function() condition) async {
    for (var i = 0; i < 100; i++) {
      if (condition()) {
        await tester.pump();
        return;
      }
      await tester.pump(const Duration(milliseconds: 5));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    fail('condition not met after 100 pump cycles');
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('general-content-');
    addTearDown(() async {
      try {
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
      } on FileSystemException {
        // 清理失败不致命（OS 兜底回收）：fire-and-forget 持久化的未完成
        // 写句柄可能短暂占用临时目录，不阻塞测试判定。
      }
    });
    // store seam 指向用例临时 settings.json，避免触碰真实设置（04-03 惯例）。
    settingsFile = File('${root.path}${Platform.pathSeparator}settings.json');
    ErrorFeedbackSettings.I.resetForTesting(settingsFile: () => settingsFile);
    addTearDown(() => ErrorFeedbackSettings.I.resetForTesting());
    // 协调器重绑：真实 delegate + 临时落点（04-02 测试惯例）。provider 形参
    // 已随 G-04-1 重定向面移除，resetForTesting 只重绑 effect 缝。
    delegate = DelegatingDiagnosticLogEffect();
    final activeDir = Directory('${root.path}${Platform.pathSeparator}active')
      ..createSync();
    activeFile = File(
      '${activeDir.path}${Platform.pathSeparator}'
      '${ErrorLogLocation.logFileName}',
    );
    DiagnosticLogTarget.I.resetForTesting(effect: delegate);
    DiagnosticLogTarget.I.activateResolved(file: activeFile);
    // dispose 的内部 await 链（drain）在 body 结束后的 teardown 阶段无 pump
    // 推进 —— FakeAsync 微任务饥饿会让 await 永不完成（10 分钟超时实证）。
    // fire-and-forget：dispose 的同步段立即复位 activate 一次性锁与 notifier，
    // sink 不持 OS 句柄，残余链无害；下一用例 setUp 的 resetForTesting 重绑。
    addTearDown(() => unawaited(delegate.dispose()));
    addTearDown(() => ErrorFeedbackSettings.I.resetForTesting());
  });

  testWidgets('toggle row flips the store and persists to settings.json', (
    tester,
  ) async {
    await tester.pumpWidget(buildSubject());

    // 初始 Switch 为开（store 默认 true）。
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(ErrorFeedbackSettings.I.state.value.errorCardEnabled, isFalse);

    // fire-and-forget 持久化可观测：临时 settings.json 已被写入 false。
    await pumpUntil(tester, () => settingsFile.existsSync());
    final persisted = await tester.runAsync(() => settingsFile.readAsString());
    expect(persisted, contains('"errorCardEnabled":false'));

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(ErrorFeedbackSettings.I.state.value.errorCardEnabled, isTrue);

    // 收尾排空串行持久化链（含 _persist 的 finally tmp 清理段）：whenComplete
    // 旗标 + pump+runAsync 交替。只等「文件内容出现」会在 rename 落盘与
    // finally 完成之间留下未排空链 —— 残留写会在下一用例的重绑 seam 上
    // 落盘，污染其 settings.json 内容与基于存在性的等待条件（04-04 协议）。
    var drained = false;
    unawaited(
      ErrorFeedbackSettings.I.pendingPersist.whenComplete(() => drained = true),
    );
    await pumpUntil(tester, () => drained);
  });

  testWidgets('general tab renders the toggle row only; the removed log-path '
      'surface is absent (G-04-1)', (tester) async {
    await tester.pumpWidget(buildSubject());

    // 路径配置面整体缺席（G-04-1）：文本输入框 / 浏览按钮 / 行内校验状态 /
    // 有效路径行在任何形态下都不渲染。
    expect(find.byType(TextField), findsNothing);
    expect(
      find.byKey(const ValueKey('settings-log-path-browse')),
      findsNothing,
    );
    expect(find.text('校验中…'), findsNothing);
    expect(find.text('目录可写'), findsNothing);
    expect(find.text('无法写入该目录'), findsNothing);
    expect(find.text('无法打开目录选择器'), findsNothing);
    expect(find.textContaining('当前有效路径'), findsNothing);

    // 开关行仍是唯一设置行且行为不变：翻转置 store 并可等待持久化。
    // 持久化等待沿用 04-04 协议：pendingPersist 的续体驻留 fake-zone 微任务
    // 队列，runAsync 内直接 await 会微任务饥饿死锁（10 分钟超时实证）——
    // 以 settings.json 落盘出现为 pump+runAsync 交替的完成锚点。
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(ErrorFeedbackSettings.I.state.value.errorCardEnabled, isFalse);
    await pumpUntil(tester, () => settingsFile.existsSync());
    final persisted = await tester.runAsync(() => settingsFile.readAsString());
    expect(persisted, contains('"errorCardEnabled":false'));
  });

  testWidgets('两块已挂载的通用面板在记忆进度、错误卡与语言变更后保持一致', (tester) async {
    // 生产里窗口态与全屏态各挂一块设置面板（共享会话分区，内容各自挂载）；
    // 任何一块上的变更都必须立刻反映到另一块。引擎用 FakeEngine。
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final engine = FakeEngine();
    final videoProcessing = VideoProcessingService(engine);
    final settings = AppSettingsService(
      engine: engine,
      videoProcessing: videoProcessing,
      store: AppSettingsStore(),
    );
    addTearDown(settings.dispose);
    addTearDown(videoProcessing.dispose);
    addTearDown(engine.dispose);
    final menus = WorkspaceMenuSession();
    addTearDown(menus.dispose);

    const window = ValueKey('window');
    const full = ValueKey('full');
    // 两块 420 宽的面板并排 —— 视口放宽到 1200，避免测试壳自身溢出。
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: WorkspaceMenuScope(
          session: menus,
          onEscape: () {},
          child: Scaffold(
            body: Row(
              children: [
                for (final key in const [window, full])
                  SizedBox(
                    width: 420,
                    height: 320,
                    child: GeneralSettingsContent(key: key, settings: settings),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 每块面板两个开关：先是错误提示卡片，后是记住播放位置。
    Finder switches(Key key) =>
        find.descendant(of: find.byKey(key), matching: find.byType(Switch));
    Switch cardSwitch(Key key) => tester.widget<Switch>(switches(key).first);
    Switch resumeSwitch(Key key) => tester.widget<Switch>(switches(key).last);
    expect(resumeSwitch(full).value, isTrue);
    expect(cardSwitch(full).value, isTrue);

    // 记忆播放进度：在窗口面板翻转 → 全屏面板与开关服务同步。
    await tester.tap(switches(window).last);
    await tester.pump();
    expect(settings.resumeEnabled.value, isFalse);
    expect(resumeSwitch(full).value, isFalse, reason: '另一块面板跟随记忆进度开关');
    expect(cardSwitch(full).value, isTrue, reason: '错误卡开关不受影响');

    // 错误提示卡片：在全屏面板翻转 → 窗口面板同步。
    await tester.tap(switches(full).first);
    await tester.pump();
    expect(ErrorFeedbackSettings.I.state.value.errorCardEnabled, isFalse);
    expect(cardSwitch(window).value, isFalse, reason: '另一块面板跟随错误卡开关');

    // 语言：在窗口面板选 English → 两块面板的触发按钮文案都更新。
    await tester.tap(
      find.descendant(
        of: find.byKey(window),
        matching: find.byKey(const ValueKey('language-menu-trigger')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(SecondarySurface),
        matching: find.text('English'),
      ),
    );
    await tester.pumpAndSettle();
    expect(ErrorFeedbackSettings.I.state.value.language, AppLanguage.english);
    for (final key in const [window, full]) {
      expect(
        find.descendant(of: find.byKey(key), matching: find.text('English')),
        findsOneWidget,
        reason: '面板 $key 显示新语言',
      );
    }

    // 排空串行持久化链（语言与开关各一次写入），避免残留写到用例清理之后。
    var drained = false;
    unawaited(
      ErrorFeedbackSettings.I.pendingPersist.whenComplete(() => drained = true),
    );
    await pumpUntil(tester, () => drained);
  });
}
