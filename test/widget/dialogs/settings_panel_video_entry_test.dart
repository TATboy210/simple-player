// 视频页入口锁 — VID-01：鼠标可达的一条端到端路径（进入视频页，拖亮度，
// 引擎写入，读数回读）、三条路径共用的可用性判定与视频页行导航键盘旅程。
//
// 沿用 settings_panel_test.dart 的服务装配，定时 pump 避开标签跑马灯。
// 同时验证窄屏和常规宽度的焦点归属，重复键不泄漏到外层播放器。
// - 注入服务时点击视频芯片进入 VideoSettingsContent；亮度 0.37 落到引擎
//   （setVideoEffect(brightness, 0.37)）、读数回读 37、松手后服务状态 0.37。
// - 无服务时芯片保持灰显外观但仍可进入，内容区显示「画面处理不可用」。
// - 有服务 / 无服务两组下，鼠标、键盘、会话恢复三条路径读同一个判定。
// - 视频页 ↑↓ 在页内控件间移动焦点，←→ 由焦点所在控件处理。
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
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel_session.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';
import 'package:simple_player_flutter/ui/shared/setting_slider_row.dart';
import 'package:simple_player_flutter/ui/shared/spin_control.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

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

  /// 覆盖常规与最窄槽位。记录冒泡到播放器宿主的按键。
  Widget host({
    SettingsServicesBundle? services,
    SettingsPanelSession? session,
    double width = 400,
    List<LogicalKeyboardKey>? escaped,
  }) => MaterialApp(
    locale: const Locale('zh'),
    localizationsDelegates: l10nDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          height: 330,
          child: Focus(
            canRequestFocus: false,
            onKeyEvent: (_, event) {
              if (event is! KeyUpEvent) escaped?.add(event.logicalKey);
              return KeyEventResult.ignored;
            },
            child: SettingsPanel(
              visible: true,
              onClose: () {},
              services: services,
              session: session,
            ),
          ),
        ),
      ),
    ),
  );

  /// 当前 L0 高亮的分区名（L0 缓存 key 带分区名）。
  String selectedTab(WidgetTester tester) {
    for (final name in ['general', 'video', 'audio', 'about']) {
      final boundary = find.byKey(ValueKey('settings-l0-boundary-$name'));
      if (boundary.evaluate().isNotEmpty) return name;
    }
    return '?';
  }

  /// primaryFocus 是否落在 [target] 子树内。
  bool focusInside(Finder target) {
    final focus = FocusManager.instance.primaryFocus;
    final elements = target.evaluate();
    final focusContext = focus?.context;
    if (focusContext == null || elements.isEmpty) return false;
    final element = elements.first;
    var found = false;
    focusContext.visitAncestorElements((ancestor) {
      if (identical(ancestor, element)) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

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

  testWidgets('有服务 — 芯片不灰显且不忽略指针，键盘与会话恢复都进视频页', (tester) async {
    final session = SettingsPanelSession();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      host(
        services: SettingsServicesBundle(
          videoProcessing: videoProcessing,
          settings: settings,
        ),
        session: session,
      ),
    );
    await settle(tester);

    // 鼠标路径：芯片外观与命中都取同一个可用性判定。
    final chip = find.byKey(const ValueKey('settings-tab-video'));
    final opacity = tester.widget<Opacity>(
      find.ancestor(of: chip, matching: find.byType(Opacity)).first,
    );
    final pointer = tester.widget<IgnorePointer>(
      find.ancestor(of: chip, matching: find.byType(IgnorePointer)).first,
    );
    expect(opacity.opacity, 1.0);
    expect(pointer.ignoring, isFalse);

    // 键盘路径：从关于按 ↑ 依次到音频、视频、通用（探针 A1 翻转）。
    expect(selectedTab(tester), 'about');
    for (final expected in ['audio', 'video', 'general']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
      expect(selectedTab(tester), expected);
    }

    // 会话路径：写 navigate('video', true) 后内容层是视频页。
    session.navigate('video', true);
    await settle(tester);
    expect(find.byType(VideoSettingsContent), findsOneWidget);

    await drainVideoWrites(tester);
  });

  testWidgets('无服务 — 三条路径都进入并看到同一句说明，会话不被回写', (tester) async {
    final session = SettingsPanelSession();
    addTearDown(session.dispose);
    await tester.pumpWidget(host(session: session));
    await settle(tester);

    final chip = find.byKey(const ValueKey('settings-tab-video'));
    final opacity = tester.widget<Opacity>(
      find.ancestor(of: chip, matching: find.byType(Opacity)).first,
    );
    final pointer = tester.widget<IgnorePointer>(
      find.ancestor(of: chip, matching: find.byType(IgnorePointer)).first,
    );
    expect(opacity.opacity, Tokens.settingsTabDisabledOpacity);
    expect(pointer.ignoring, isFalse, reason: '灰显只改外观，不拦截指针');

    // 鼠标：点击进入 → 说明。
    await tester.tap(chip, warnIfMissed: false);
    await settle(tester);
    expect(find.text('画面处理不可用'), findsOneWidget);

    // 键盘：← 回 L0，↑ 到通用，↓ 停在视频，→ 进入 → 同一句说明。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect(selectedTab(tester), 'general');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(selectedTab(tester), 'video');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(find.text('画面处理不可用'), findsOneWidget);

    // 会话：指向 video 时显示说明，且会话仍是 video（不回落、不回写）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    session.navigate('video', true);
    await settle(tester);
    expect(find.text('画面处理不可用'), findsOneWidget);
    expect(session.value.section, 'video');
    expect(session.value.isContent, isTrue);
  });

  testWidgets('视频行导航 — ↑↓ 在页内控件间移动，←→ 由焦点所在控件处理', (tester) async {
    await tester.pumpWidget(
      host(
        services: SettingsServicesBundle(
          videoProcessing: videoProcessing,
          settings: settings,
        ),
      ),
    );
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('settings-tab-video')),
      warnIfMissed: false,
    );
    await settle(tester);
    expect(find.byType(VideoSettingsContent), findsOneWidget);

    // 进入时焦点落在视频行节点上（不是某个控件）。
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'SettingsPanelVideoRows',
    );

    // 视频 ↔ 音频来回切换两次没有重复附着断言（← 在行节点上冒泡回面板）。
    for (var round = 0; round < 2; round++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
      expect(find.byType(AudioSettingsContent), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
      expect(find.byType(VideoSettingsContent), findsOneWidget);
    }
    expect(tester.takeException(), isNull);

    // ↓ 把焦点移到第一个控件（亮度滑条）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(focusInside(find.byType(SettingSliderRow).at(0)), isTrue);

    // 继续 ↓ 依次经过其余三个滑条、旋转、比例、去隔行、硬解行。
    final rows = <Finder>[
      find.byType(SettingSliderRow).at(1),
      find.byType(SettingSliderRow).at(2),
      find.byType(SettingSliderRow).at(3),
      find.byType(SpinControl).at(0),
      find.byType(SpinControl).at(1),
      find.byType(Switch).at(0),
      find.byType(Switch).at(1),
    ];
    for (final row in rows) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(focusInside(row), isTrue, reason: '↓ 没有把焦点移到这一行');
    }

    // 首尾回绕：再 ↓ 回到亮度行，→ 由滑条自己处理（步进并提交）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(focusInside(find.byType(SettingSliderRow).at(0)), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(videoProcessing.state.value.brightness, closeTo(0.01, 1e-9));
    expect(engine.lastVideoEffectValue, closeTo(0.01, 1e-9));

    await drainVideoWrites(tester);
  });

  Future<void> openVideo(
    WidgetTester tester,
    List<LogicalKeyboardKey> escaped, {
    double width = 400,
  }) async {
    await tester.pumpWidget(
      host(
        width: width,
        escaped: escaped,
        services: SettingsServicesBundle(
          videoProcessing: videoProcessing,
          settings: settings,
        ),
      ),
    );
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('settings-tab-video')),
      warnIfMissed: false,
    );
    await settle(tester);
  }

  testWidgets('280 宽下方向键直达滑条并滚入视口', (tester) async {
    await openVideo(tester, [], width: 280);
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      final target = find.byType(PlainSlider).at(i);
      expect(focusInside(target), isTrue, reason: '滑条 $i');
      expect(target.hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
      expect(engine.lastVideoEffectValue, closeTo(.01, 1e-9));
    }
    expect(engine.setVideoEffectCallCount, 4);
    await drainVideoWrites(tester);
  });

  testWidgets('长按上下导航不改色，滑条左右可连调，旋转重复键不传给播放器', (tester) async {
    final escaped = <LogicalKeyboardKey>[];
    await openVideo(tester, escaped);
    Future<void> repeat(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(key);
      await tester.pump();
      await tester.sendKeyRepeatEvent(key);
      await tester.sendKeyUpEvent(key);
      await settle(tester);
    }

    await repeat(LogicalKeyboardKey.arrowDown);
    expect(engine.setVideoEffectCallCount, 0);
    await repeat(LogicalKeyboardKey.arrowRight);
    expect(videoProcessing.state.value.brightness, closeTo(.02, 1e-9));
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    expect(focusInside(find.byType(SpinControl).first), isTrue);
    await repeat(LogicalKeyboardKey.arrowRight);
    expect(escaped, isEmpty);
    await drainVideoWrites(tester);
  });

  testWidgets('面板内可用空格与回车切换去隔行、硬解并整组复位', (tester) async {
    final escaped = <LogicalKeyboardKey>[];
    await openVideo(tester, escaped);
    for (var i = 0; i < 7; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    expect(focusInside(find.byType(Switch).first), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(tester);
    expect(videoProcessing.state.value.deinterlaceEnabled, isTrue);
    final original = settings.hardwareDecoding.value;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
    await settle(tester);
    expect(settings.hardwareDecoding.value, !original);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(focusInside(find.byType(TextButton)), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(videoProcessing.state.value.deinterlaceEnabled, isFalse);
    expect(settings.hardwareDecoding.value, !original);
    expect(escaped.where((key) => key != LogicalKeyboardKey.tab), isEmpty);
    await drainVideoWrites(tester);
  });

  testWidgets('服务实例替换 — 视频芯片的灰显随新服务更新，内容区跟着换', (tester) async {
    // 先挂无服务的 bundle：芯片灰显。
    await tester.pumpWidget(host());
    await settle(tester);
    final chip = find.byKey(const ValueKey('settings-tab-video'));
    expect(
      tester
          .widget<Opacity>(
            find.ancestor(of: chip, matching: find.byType(Opacity)).first,
          )
          .opacity,
      Tokens.settingsTabDisabledOpacity,
    );

    // 换入带服务的 bundle：标签层缓存与内容层缓存都失效 → 芯片不再灰显。
    await tester.pumpWidget(
      host(
        services: SettingsServicesBundle(
          videoProcessing: videoProcessing,
          settings: settings,
        ),
      ),
    );
    await settle(tester);
    expect(
      tester
          .widget<Opacity>(
            find.ancestor(of: chip, matching: find.byType(Opacity)).first,
          )
          .opacity,
      1.0,
    );

    // 内容区跟着换到新服务的视频页。
    await tester.tap(chip, warnIfMissed: false);
    await settle(tester);
    expect(find.byType(VideoSettingsContent), findsOneWidget);

    await drainVideoWrites(tester);
  });
}
