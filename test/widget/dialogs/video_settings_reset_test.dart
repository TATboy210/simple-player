// 视频页复位与失效锁 — 02-06（VID-03 / VID-02）。
//
// 沿用 video_settings_content_test.dart 的装配，定时 pump 验证写入时序。
// 覆盖连续调色、单项与整组复位、读屏反馈和换片。
// - 四个调色行各有一个带项目名的单项复位按钮：该项回中性，其余三项不变，
//   引擎只多一次该字段写 0；已是 0 时不产生写入。
// - 单项与整组复位都先让待发值过期再写（探针 B4 翻转：待发值落在 50 ms
//   窗口里时复位，60 ms 后仍是中性）。
// - 整组复位覆盖 resetAll() 的 7 个字段，硬解偏好不变、引擎没有收到
//   setHardwareDecoding；页面有「重置画面不会更改硬件解码」说明；整组复位
//   按钮的读屏名称带项目名且经 Tab 可达。
// - 复位按钮的读屏名称带项目名，值带符号数值与当前状态词。
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/features/player/models/video_processing_state.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/models/aspect_ratio_mode.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel_session.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
import 'package:simple_player_flutter/ui/shared/glass_container.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 记录完整调用序列，避免只检查终值时漏掉中途的过期写入。
class _RecordingEngine extends FakeEngine {
  final effectWrites = <(VideoEffectType, double)>[];

  @override
  void setVideoEffect(VideoEffectType effect, double value) {
    effectWrites.add((effect, value));
    super.setVideoEffect(effect, value);
  }
}

/// 计数写入的视频处理服务 — 页面每调一次 updateBrightness 记一笔。
///
/// 状态值相等时服务层不会通知引擎（`VideoProcessingState` 重写了 ==），
/// 只有这一层能看出「复位有没有重复写入」。
class _CountingVideoProcessingService extends VideoProcessingService {
  _CountingVideoProcessingService(super.engine);

  int brightnessWrites = 0;

  @override
  void updateBrightness(double v) {
    brightnessWrites++;
    super.updateBrightness(v);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late _RecordingEngine engine;
  late _CountingVideoProcessingService videoProcessing;
  late AppSettingsService settings;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    engine = _RecordingEngine();
    videoProcessing = _CountingVideoProcessingService(engine);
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

  /// 定时 pump 代替 pumpAndSettle。
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// 把视频状态的落盘防抖（500 ms）冲掉，用例结束时不留挂起的定时器。
  Future<void> drainVideoWrites(WidgetTester tester) =>
      tester.pump(const Duration(milliseconds: 600));

  /// 挂上视频页（生产内容区大小 400×330）；[queueRevision] 是换片信号。
  Widget host({ValueListenable<int>? queueRevision}) => MaterialApp(
    locale: const Locale('zh'),
    localizationsDelegates: l10nDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 400,
          height: 330,
          child: VideoSettingsContent(
            videoProcessing: videoProcessing,
            settings: settings,
            queueRevision: queueRevision,
          ),
        ),
      ),
    ),
  );

  /// 挂上面板（生产槽位几何 400×330）— 切页用例照 02-05 的装配装。
  Widget panelHost({SettingsPanelSession? session}) => MaterialApp(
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
              queueRevision: engine.queueRevision,
            ),
            session: session,
          ),
        ),
      ),
    ),
  );

  /// 四个调色行的单项复位按钮（整组复位是 TextButton，不在此列）。
  final resets = find.byType(GlassButton);

  /// 把键盘焦点放到第 [index] 个滑条上。
  Future<void> focusSlider(WidgetTester tester, int index) async {
    final focus = tester.widget<Focus>(
      find
          .descendant(
            of: find.byType(PlainSlider).at(index),
            matching: find.byType(Focus),
          )
          .first,
    );
    focus.focusNode!.requestFocus();
    await tester.pump();
  }

  /// 连按两次 →：第一步立即提交到服务，第二步落在 50 ms 窗口里成为待发值。
  ///
  /// 从 -0.01 起步时第一步正好落在中性（0.0），复位时服务状态不变 ——
  /// 正是探针 B4 的竞态条件（ValueNotifier 值相等不通知）。
  Future<void> stepTwiceIntoPending(WidgetTester tester) async {
    videoProcessing.updateBrightness(-0.01);
    await tester.pumpWidget(host());
    await settle(tester);
    await focusSlider(tester, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(videoProcessing.state.value.brightness, 0.0);
  }

  group('video reset strings', () {
    test(
      'the seven reset and state getters exist with the Chinese wording',
      () {
        // 八个语言都要有这七个 getter（模板缺键时生成物编译失败即红）。
        for (final code in const [
          'en',
          'es',
          'fr',
          'ja',
          'ko',
          'ms',
          'vi',
          'zh',
        ]) {
          final each = lookupAppLocalizations(Locale(code));
          expect(each.resetVideoField('x'), isNotEmpty, reason: code);
          expect(each.resetAllVideoSemantics, isNotEmpty, reason: code);
          expect(each.resetVideoNote, isNotEmpty, reason: code);
          expect(each.videoValueNeutral, isNotEmpty, reason: code);
          expect(each.videoValueAbove, isNotEmpty, reason: code);
          expect(each.videoValueBelow, isNotEmpty, reason: code);
          expect(each.videoValueSemantic('+37', 'x'), isNotEmpty, reason: code);
        }

        final l10n = lookupAppLocalizations(const Locale('zh'));
        expect(l10n.resetVideoField('亮度'), '重置亮度');
        expect(l10n.resetAllVideoSemantics, '重置亮度、对比度、饱和度、色相、旋转、比例与去隔行');
        expect(l10n.resetVideoNote, '重置画面不会更改硬件解码。');
        expect(l10n.videoValueNeutral, '中性');
        expect(l10n.videoValueAbove, '高于中性');
        expect(l10n.videoValueBelow, '低于中性');
        expect(l10n.videoValueSemantic('+37', '高于中性'), '+37，高于中性');
      },
    );
  });

  testWidgets(
    '100 drag updates reach the engine in order until a file change',
    (tester) async {
      await tester.pumpWidget(host(queueRevision: engine.queueRevision));
      await settle(tester);
      final sliders = find.byType(PlainSlider);
      final brightness = tester.widget<PlainSlider>(sliders.first);
      final expected = [(VideoEffectType.brightness, 0.01)];
      brightness.onChangeStart!(0);

      // 每 5 ms 输入一次。每个窗口第 49 ms 仍无新写入，第 50 ms 只送最新值。
      for (var i = 1; i <= 100; i++) {
        brightness.onChanged!(i / 100);
        if (i == 1) expect(engine.effectWrites, expected);
        final lastInWindow = i % 10 == 0;
        await tester.pump(Duration(milliseconds: lastInWindow ? 4 : 5));
        if (!lastInWindow) continue;
        expect(engine.effectWrites, expected);
        if (i == 100) break;
        await tester.pump(const Duration(milliseconds: 1));
        expected.add((VideoEffectType.brightness, i / 100));
        expect(engine.effectWrites, expected);
      }
      // 最后一个窗口提前 1 ms 松手，不推帧就应补齐末值。
      brightness.onChangeEnd!(1);
      expected.add((VideoEffectType.brightness, 1.0));
      expect(engine.effectWrites, expected);
      await tester.pump(const Duration(milliseconds: 100));
      expect(engine.effectWrites, expected);

      // 换片先于第二次拖动的松手。迟到的松手和定时器都不能补写 -0.8。
      final contrast = tester.widget<PlainSlider>(sliders.at(1));
      contrast.onChangeStart!(0);
      contrast.onChanged!(-0.2);
      contrast.onChanged!(-0.8);
      expected.add((VideoEffectType.contrast, -0.2));
      expect(engine.effectWrites, expected);
      engine.queueRevision.value++;
      contrast.onChangeEnd!(-0.8);
      await drainVideoWrites(tester);
      expect(engine.effectWrites, expected);
    },
  );

  group('per-row reset', () {
    testWidgets(
      'a row reset returns that row to neutral and leaves the others alone',
      (tester) async {
        videoProcessing.updateBrightness(0.5);
        videoProcessing.updateContrast(0.2);
        await tester.pumpWidget(host());
        await settle(tester);
        expect(resets, findsNWidgets(4));

        final effectCalls = engine.setVideoEffectCallCount;
        await tester.tap(resets.first);
        await tester.pump();

        expect(videoProcessing.state.value.brightness, 0.0);
        expect(videoProcessing.state.value.contrast, 0.2);
        expect(engine.setVideoEffectCallCount, effectCalls + 1);
        expect(engine.lastVideoEffectType, VideoEffectType.brightness);
        expect(engine.lastVideoEffectValue, 0.0);
        await drainVideoWrites(tester);
      },
    );

    testWidgets('a row reset preempts the pending keyboard step', (
      tester,
    ) async {
      await stepTwiceIntoPending(tester);

      // 50 ms 窗口内点单项复位：待发值必须过期，60 ms 后仍是中性。
      await tester.tap(resets.first);
      await tester.pump(const Duration(milliseconds: 60));

      expect(videoProcessing.state.value.brightness, 0.0);
      expect(engine.lastVideoEffectValue, 0.0);
      await drainVideoWrites(tester);
      expect(engine.effectWrites, [
        (VideoEffectType.brightness, -0.01),
        (VideoEffectType.brightness, 0.0),
      ]);
    });

    testWidgets('a row reset at the neutral value issues no write', (
      tester,
    ) async {
      await tester.pumpWidget(host());
      await settle(tester);

      final writes = videoProcessing.brightnessWrites;
      final effectCalls = engine.setVideoEffectCallCount;
      await tester.tap(resets.first);
      await tester.pump();

      expect(videoProcessing.brightnessWrites, writes);
      expect(engine.setVideoEffectCallCount, effectCalls);
      expect(videoProcessing.state.value.brightness, 0.0);
      await drainVideoWrites(tester);
    });

    testWidgets(
      'the row reset announces the item name and the state word and answers '
      'Tab plus Enter',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(host());
        await settle(tester);

        // 读屏名称带项目名，值是带符号数值加状态词。
        final labelled = find.bySemanticsLabel('重置亮度').first;
        final data = tester.getSemantics(labelled).getSemanticsData();
        expect(data.label, '重置亮度');
        expect(data.value, '0，中性');

        // Tab 走得到这个按钮（恒在焦点序列里）。
        final node = tester.widget<GlassButton>(resets.first).focusNode!;
        await focusSlider(tester, 0);
        var reached = false;
        for (var i = 0; i < 24 && !reached; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          reached = identical(FocusManager.instance.primaryFocus, node);
        }
        expect(reached, isTrue, reason: 'Tab 走不到单项复位按钮');

        // Enter 触发：亮度回中性。
        videoProcessing.updateBrightness(0.5);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(videoProcessing.state.value.brightness, 0.0);

        handle.dispose();
        await drainVideoWrites(tester);
      },
    );
  });

  group('reset all', () {
    testWidgets('reset all preempts the pending keyboard step', (tester) async {
      await stepTwiceIntoPending(tester);

      // 按钮在内容区底部（生产 400×330 视口要滚动才看得到）：滚进视口再点，
      // 滚动用零时长跳转，不推进时钟，待发值仍在 50 ms 窗口里。
      await tester.ensureVisible(find.byType(TextButton));
      await tester.pump();
      await tester.tap(find.byType(TextButton));
      await tester.pump(const Duration(milliseconds: 60));

      expect(videoProcessing.state.value.brightness, 0.0);
      expect(engine.lastVideoEffectType, VideoEffectType.brightness);
      expect(engine.lastVideoEffectValue, 0.0);
      await drainVideoWrites(tester);
    });

    testWidgets(
      'reset all returns the seven fields to defaults and leaves hardware '
      'decoding alone',
      (tester) async {
        videoProcessing
          ..updateBrightness(0.5)
          ..updateContrast(0.2)
          ..updateSaturation(0.3)
          ..updateHue(0.4)
          ..updateRotation(90)
          ..updateAspectRatio(AspectRatioMode.ratio16_9)
          ..updateDeinterlace(true);
        await tester.pumpWidget(host());
        await settle(tester);

        final handle = tester.ensureSemantics();
        // 硬解单列：页面明示「重置画面不会更改硬件解码」。
        expect(find.text('重置画面不会更改硬件解码。'), findsOneWidget);
        // 整组复位按钮的读屏名称带项目名。
        expect(
          tester.getSemantics(find.byType(TextButton)).getSemanticsData().label,
          '重置亮度、对比度、饱和度、色相、旋转、比例与去隔行',
        );

        final hardwareBefore = settings.hardwareDecoding.value;
        await tester.ensureVisible(find.byType(TextButton));
        await tester.pump();
        await tester.tap(find.byType(TextButton));
        await tester.pump();

        expect(videoProcessing.state.value, VideoProcessingState.defaults);
        expect(settings.hardwareDecoding.value, hardwareBefore);
        expect(engine.setHardwareDecodingCallCount, 0);

        // Tab 走得到整组复位按钮。
        final node = tester
            .widget<TextButton>(find.byType(TextButton))
            .focusNode!;
        await focusSlider(tester, 0);
        var reached = false;
        for (var i = 0; i < 24 && !reached; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          reached = identical(FocusManager.instance.primaryFocus, node);
        }
        expect(reached, isTrue, reason: 'Tab 走不到整组复位按钮');

        handle.dispose();
        await drainVideoWrites(tester);
      },
    );
  });

  group('pending values around page changes', () {
    testWidgets('a file change expires the pending keyboard step', (
      tester,
    ) async {
      await tester.pumpWidget(host(queueRevision: engine.queueRevision));
      await settle(tester);
      await focusSlider(tester, 0);
      // 第一步立即提交（0.01），第二步落在 50 ms 窗口里成为待发值。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(videoProcessing.state.value.brightness, closeTo(0.01, 1e-9));

      // 换片信号到达：待发值过期，不写任何值。
      engine.queueRevision.value++;
      await tester.pump(const Duration(milliseconds: 60));

      expect(videoProcessing.state.value.brightness, closeTo(0.01, 1e-9));
      await drainVideoWrites(tester);
    });

    testWidgets('unmounting the page commits the last pending value', (
      tester,
    ) async {
      await tester.pumpWidget(host());
      await settle(tester);
      await focusSlider(tester, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);

      // 50 ms 窗口内卸载视频页：行在 dispose 里先提交末值。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));

      expect(videoProcessing.state.value.brightness, closeTo(0.02, 1e-9));
      expect(tester.takeException(), isNull);
      await drainVideoWrites(tester);
    });

    testWidgets('leaving the page for the tags commits the last value', (
      tester,
    ) async {
      final session = SettingsPanelSession();
      addTearDown(session.dispose);
      await tester.pumpWidget(panelHost(session: session));
      await settle(tester);
      session.navigate('video', true);
      await settle(tester);
      expect(find.byType(VideoSettingsContent), findsOneWidget);

      // 进入内容层后按一次 ↓：面板把焦点下沉到视频行节点；把它记下来，
      // 步进后再还回去，← 才会回到标签层（焦点在滑条上时 ← 由滑条自己消费）。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      final rowsNode = FocusManager.instance.primaryFocus!;
      expect(rowsNode.debugLabel, 'SettingsPanelVideoRows');
      await focusSlider(tester, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);

      rowsNode.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      expect(videoProcessing.state.value.brightness, closeTo(0.02, 1e-9));
      await tester.pump(const Duration(milliseconds: 300));

      // 切页不作废：服务值等于第二次步进的值，其后没有写入。
      expect(videoProcessing.state.value.brightness, closeTo(0.02, 1e-9));
      final writes = videoProcessing.brightnessWrites;
      await tester.pump(const Duration(milliseconds: 200));
      expect(videoProcessing.brightnessWrites, writes);
      expect(tester.takeException(), isNull);
      await drainVideoWrites(tester);
    });
  });
}
