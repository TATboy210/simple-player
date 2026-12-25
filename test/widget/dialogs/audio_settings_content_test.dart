/// AudioSettingsContent 面件测试 — 音频页空壳契约（延迟功能已移除）。
///
/// 经真实 SettingsPanel 注入服务包挂载音频分区（取得生产的行焦点接线），
/// 锁定空页形态：页可达、正常渲染、无内容行（无 SpinControl、无「ms」
/// 延迟读数）；Focus 包装仍在 — 进入即聚焦页级、↑↓/Enter 消费（空页
/// no-op）、← 冒泡面板返回 tag 层。引擎用 FakeEngine。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/audio_settings_content.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/shared/spin_control.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeEngine engine;
  late VideoProcessingService videoProcessing;
  late AppSettingsService settings;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    engine = FakeEngine();
    videoProcessing = VideoProcessingService(engine);
    settings = AppSettingsService(
      engine: engine,
      videoProcessing: videoProcessing,
      store: AppSettingsStore(),
    );
  });

  tearDown(() {
    settings.dispose();
    videoProcessing.dispose();
    engine.dispose();
  });

  /// 定时 pump 代替 pumpAndSettle — L0 摘要跑马灯持续动画，永不稳定。
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// 挂载面板并进入音频分区（默认选中关于 → ↑ 到音频 → → 进 L1，
  /// 进入即聚焦页级 Focus）。
  Future<void> pumpAudio(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              height: 330,
              child: SettingsPanel(
                visible: true,
                onClose: () {},
                services: SettingsServicesBundle(
                  videoProcessing: videoProcessing,
                  settings: settings,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
  }

  /// primaryFocus 是否位于 AudioSettingsContent 子树内 — 焦点拓扑判定
  /// （面板级 Focus 节点的 context 祖先链不含分区内容组件）。
  bool primaryFocusInsideAudio() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    var found = false;
    context.visitAncestorElements((element) {
      if (element.widget is AudioSettingsContent) found = true;
      return !found;
    });
    return found;
  }

  testWidgets('音频页可达且正常渲染 — 无 SpinControl、无「ms」延迟读数、无异常', (tester) async {
    await pumpAudio(tester);

    expect(tester.takeException(), isNull);
    expect(find.byType(AudioSettingsContent), findsOneWidget);
    expect(find.byType(SpinControl), findsNothing, reason: '延迟功能已移除：内容区无行');
    expect(find.textContaining('ms'), findsNothing, reason: '无毫秒延迟读数');
  });

  testWidgets('页级 Focus 仍在 — 进入即聚焦，↑↓/Enter 消费（空页 no-op），← 冒泡返回 tag 层', (
    tester,
  ) async {
    await pumpAudio(tester);
    expect(primaryFocusInsideAudio(), isTrue, reason: 'Focus 包装保留：进入音频分区即聚焦页级');

    final downHandled = await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(downHandled, isTrue, reason: '↓ 由页级 Focus 消费（无行可动的 no-op）');
    expect(primaryFocusInsideAudio(), isTrue);

    final upHandled = await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect(upHandled, isTrue, reason: '↑ 由页级 Focus 消费（无行可动的 no-op）');
    expect(primaryFocusInsideAudio(), isTrue);

    final enterHandled = await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(enterHandled, isTrue, reason: 'Enter 由页级 Focus 消费（无行可激活的 no-op）');
    expect(primaryFocusInsideAudio(), isTrue);

    // ← 内容层 ignored、冒泡面板 — 返回 tag 层（面板级契约不变）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(find.byType(AudioSettingsContent), findsNothing);
  });
}
