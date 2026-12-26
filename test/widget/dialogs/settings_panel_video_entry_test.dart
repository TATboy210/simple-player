// 视频页入口锁 — VID-01：鼠标可达的一条端到端路径（进入视频页，拖亮度，
// 引擎写入，读数回读）与三条路径共用的可用性判定。
//
// 装配照 settings_panel_test.dart 的 bundle 注入组：SharedPreferences 桩、
// FakeEngine、VideoProcessingService、AppSettingsService、l10nDelegates；
// 等待一律用定时 pump，不 pumpAndSettle（分区标签有跑马灯文字）。
//
// 锁的是什么（把视频入口关回去、把可用性判定的出处改掉、把滑条写入链路
// 断开时变红）：
// - 注入服务时点击视频芯片进入 VideoSettingsContent；亮度 0.37 落到引擎
//   （setVideoEffect(brightness, 0.37)）、读数回读 37、松手后服务状态 0.37。
// - 无服务时芯片保持灰显外观但仍可进入，内容区显示「画面处理不可用」。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';
import 'package:simple_player_flutter/ui/shared/setting_slider_row.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

void main() {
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

  /// 定时 pump 代替 pumpAndSettle（分区标签有跑马灯文字）。
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// 把视频状态的落盘防抖（500 ms）冲掉，用例结束时不留挂起的定时器。
  Future<void> drainVideoWrites(WidgetTester tester) =>
      tester.pump(const Duration(milliseconds: 600));

  /// 生产槽位几何（面板 400×330）。
  Widget host({SettingsServicesBundle? services}) => MaterialApp(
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
            services: services,
          ),
        ),
      ),
    ),
  );

  /// 滑条读数 — 行里跟随显示值重建的那个文本。
  Finder readoutIn(Finder row) => find.descendant(
    of: find.descendant(
      of: row,
      matching: find.byType(ValueListenableBuilder<double>),
    ),
    matching: find.byType(Text),
  );

  String readoutOf(WidgetTester tester, Finder row) =>
      tester.widget<Text>(readoutIn(row)).data!;

  testWidgets('端到端 — 进入视频页，拖亮度到 0.37，引擎写入并读数回读', (tester) async {
    await tester.pumpWidget(
      host(
        services: SettingsServicesBundle(
          videoProcessing: videoProcessing,
          settings: settings,
        ),
      ),
    );
    await settle(tester);

    // 鼠标：点视频芯片一步直达内容层（warnIfMissed: false — 命中与否由下面
    // 的内容层断言判定，不让命中告警盖住真正的失败原因）。
    await tester.tap(
      find.byKey(const ValueKey('settings-tab-video')),
      warnIfMissed: false,
    );
    await settle(tester);
    expect(find.byType(VideoSettingsContent), findsOneWidget);

    // 亮度行 — 第一个滑条行。
    final brightnessRow = find.byType(SettingSliderRow).first;
    final slider = tester.widget<PlainSlider>(
      find.descendant(of: brightnessRow, matching: find.byType(PlainSlider)),
    );

    // 拖动序列：按下 → 拖到 0.37 → 松手（首值立即提交到服务与引擎）。
    final onChanged = slider.onChanged;
    final onChangeEnd = slider.onChangeEnd;
    expect(onChanged, isNotNull, reason: '亮度滑条必须可拖动');
    slider.onChangeStart?.call(slider.value);
    onChanged?.call(0.37);
    await tester.pump();

    expect(engine.lastVideoEffectType, VideoEffectType.brightness);
    expect(engine.lastVideoEffectValue, 0.37);
    expect(readoutOf(tester, brightnessRow), '37');

    onChangeEnd?.call(0.37);
    await tester.pump();
    expect(videoProcessing.state.value.brightness, 0.37);

    await drainVideoWrites(tester);
  });

  testWidgets('无服务 — 芯片保持灰显外观，点击仍进入并显示画面处理不可用', (tester) async {
    await tester.pumpWidget(host());
    await settle(tester);

    final chip = find.byKey(const ValueKey('settings-tab-video'));
    expect(chip, findsOneWidget);
    // 灰显外观保留（不可用的可见状态），但指针不被拦截。
    final opacity = tester.widget<Opacity>(
      find.ancestor(of: chip, matching: find.byType(Opacity)).first,
    );
    expect(opacity.opacity, 0.38);

    await tester.tap(chip, warnIfMissed: false);
    await settle(tester);

    expect(find.byType(VideoSettingsContent), findsNothing);
    expect(find.text('画面处理不可用'), findsOneWidget);
  });
}
