import 'dart:ui' show SemanticsAction;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/app.dart' show buildErrorCardMount;
import 'package:simple_player_flutter/features/player/models/video_processing_state.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/player_error_report_bridge.dart';
import 'package:simple_player_flutter/kernel/models/aspect_ratio_mode.dart';
import 'package:simple_player_flutter/kernel/models/player_error.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/l10n/app_localizations_zh.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/error_feedback_settings.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel_session.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
import 'package:simple_player_flutter/ui/player/error_capture_snapshot.dart';
import 'package:simple_player_flutter/ui/player/error_card.dart';
import 'package:simple_player_flutter/ui/shared/spin_control.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 服务会合并相同值，直接记录界面发起的每次写入才能发现旧值被重复选中。
class _RecordingVideoService extends VideoProcessingService {
  _RecordingVideoService(super.engine);

  final writes = <AspectRatioMode>[];

  @override
  void updateAspectRatio(AspectRatioMode mode) {
    writes.add(mode);
    super.updateAspectRatio(mode);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  group('AppLocalizations', () {
    test('中文区分未验证的比例、解码方式与去隔行实际状态', () {
      final AppLocalizations l10n = AppLocalizationsZh();
      expect(l10n.aspectFillUnverified, '拉伸与裁剪填充尚未在实机验证，暂不可用。');
      expect(l10n.aspectModeUnverified('拉伸'), '拉伸（未验证）');
      expect(l10n.hwdecActual('软件解码'), '实际解码：软件解码');
      expect(l10n.hwdecSoftware, '软件解码');
      expect(l10n.decodeStatusNone, '暂无视频');
      expect(l10n.hwdecFallbackHint, '已开启硬件解码，但当前视频使用软件解码。');
      expect(l10n.deinterlaceStatus('生效中'), '去隔行：生效中');
      expect(l10n.deinterlaceActiveWord, '生效中');
      expect(l10n.deinterlaceInactiveWord, '未生效');
      expect(l10n.deinterlaceMismatchHint, '去隔行已开启，但当前未生效。');
    });
  });

  group('视频页实际状态', () {
    final l10n = AppLocalizationsZh();
    final fallback = find.text(l10n.hwdecFallbackHint);
    final mismatch = find.text(l10n.deinterlaceMismatchHint);
    late FakeEngine engine;
    late VideoProcessingService video;
    late AppSettingsService settings;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      engine = FakeEngine();
      video = VideoProcessingService(engine);
      settings = AppSettingsService(
        engine: engine,
        videoProcessing: video,
        store: AppSettingsStore(),
      );
    });

    tearDown(() {
      settings.dispose();
      video.dispose();
      engine.dispose();
    });

    Future<void> mount(WidgetTester tester, {bool errorHost = false}) async {
      final session = SettingsPanelSession()..navigate('video', true);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: errorHost ? buildErrorCardMount : null,
          home: Scaffold(
            body: Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                width: 400,
                height: 330,
                child: SettingsPanel(
                  visible: true,
                  onClose: () {},
                  session: session,
                  services: SettingsServicesBundle(
                    videoProcessing: video,
                    settings: settings,
                    hwdecCurrent: engine.hwdecCurrent,
                    deinterlaceActive: engine.deinterlaceActive,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> toggle(WidgetTester tester, String label) async {
      final row = find.text(label);
      await tester.ensureVisible(row);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(row);
      await tester.pump(const Duration(milliseconds: 16));
    }

    testWidgets('画面仍在但实际属性不可用时显示未知，卸载后才显示暂无视频', (tester) async {
      await mount(tester);
      engine.videoPresent.value = true;
      await tester.pump();
      expect(find.text('实际解码：未知'), findsOneWidget);
      expect(find.text('去隔行：未知'), findsOneWidget);
      expect(fallback, findsNothing);
      expect(mismatch, findsNothing);

      engine.videoPresent.value = false;
      await tester.pump();
      expect(find.text('实际解码：暂无视频'), findsOneWidget);
      expect(find.text('去隔行：暂无视频'), findsOneWidget);
    });

    testWidgets('硬解开启时显示回流方式和说明，换片清空后显示暂无视频', (tester) async {
      engine.hwdecCurrent.value = 'd3d11va';
      await mount(tester);
      expect(find.text(l10n.hardwareDecodingDesc), findsOneWidget);
      expect(find.text('实际解码：d3d11va'), findsOneWidget);
      expect(fallback, findsNothing);
      engine.hwdecCurrent.value = null;
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('实际解码：暂无视频'), findsOneWidget);
      expect(fallback, findsNothing);
      expect(engine.setHardwareDecodingCallCount, 0);
    });

    testWidgets('硬解偏好开而实际软解时显示回退提示，关闭后提示消失', (tester) async {
      engine.hwdecCurrent.value = 'no';
      await mount(tester);
      expect(find.text('实际解码：软件解码'), findsOneWidget);
      expect(fallback, findsOneWidget);
      await toggle(tester, l10n.hardwareDecoding);
      expect(settings.hardwareDecoding.value, isFalse);
      expect(find.text('实际解码：软件解码'), findsOneWidget);
      expect(fallback, findsNothing);
      await tester.pump(const Duration(milliseconds: 600));
    });

    testWidgets('打开硬解后仍按回流提示软解，收到硬解方式才撤销提示', (tester) async {
      settings.hardwareDecoding.value = false;
      engine.hwdecCurrent.value = 'no';
      await mount(tester);
      expect(fallback, findsNothing);
      await toggle(tester, l10n.hardwareDecoding);
      expect(settings.hardwareDecoding.value, isTrue);
      expect(find.text('实际解码：软件解码'), findsOneWidget);
      expect(fallback, findsOneWidget);
      engine.hwdecCurrent.value = 'd3d11va';
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('实际解码：d3d11va'), findsOneWidget);
      expect(fallback, findsNothing);
      expect(engine.setHardwareDecodingCallCount, 1);
    });

    testWidgets('去隔行偏好开而实际未生效时提示，跟随生效与换片清空', (tester) async {
      engine.deinterlaceActive.value = false;
      await mount(tester);
      expect(find.text('去隔行：未生效'), findsOneWidget);
      expect(mismatch, findsNothing);
      await toggle(tester, l10n.enableDeinterlace);
      expect(video.state.value.deinterlaceEnabled, isTrue);
      expect(find.text('去隔行：未生效'), findsOneWidget);
      expect(mismatch, findsOneWidget);
      engine.deinterlaceActive.value = true;
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('去隔行：生效中'), findsOneWidget);
      expect(mismatch, findsNothing);
      engine.deinterlaceActive.value = null;
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('去隔行：暂无视频'), findsOneWidget);
      expect(mismatch, findsNothing);
      expect(engine.setDeinterlaceCallCount, 1);
    });

    testWidgets('状态与提示合并为单个实时语义节点，调色不重建状态', (tester) async {
      engine.hwdecCurrent.value = 'no';
      await mount(tester);
      expect(fallback, findsOneWidget);
      await tester.ensureVisible(fallback);
      await tester.pump(const Duration(milliseconds: 16));
      final actual = find.text('实际解码：软件解码');
      final live = find.ancestor(
        of: actual,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.liveRegion == true,
        ),
      );
      expect(live, findsOneWidget);
      final label = tester.getSemantics(live).getSemanticsData().label;
      expect(label, contains('实际解码：软件解码'));
      expect(label, contains(l10n.hwdecFallbackHint));
      final before = tester.widget<Text>(actual);
      video.updateBrightness(0.25);
      engine.deinterlaceActive.value = true;
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.widget<Text>(actual), same(before));
    });

    testWidgets('属性写入失败时错误卡遵循偏好，设置面板仍能切换硬解', (tester) async {
      await ErrorReporterImpl.resetForTesting();
      addTearDown(ErrorReporterImpl.resetForTesting);
      ErrorCaptureSnapshot.I.resetForTesting();
      addTearDown(ErrorCaptureSnapshot.I.resetForTesting);
      ErrorReporterImpl.init(effects: [ErrorCaptureSnapshot.I.record]);
      final bridge = PlayerErrorReportBridge(
        engine: engine,
        reporter: ErrorReporterImpl.I,
        currentMediaPath: () => null,
      );
      addTearDown(bridge.dispose);
      final feedback = ErrorFeedbackSettings.I;
      feedback.resetForTesting();
      addTearDown(feedback.resetForTesting);
      await mount(tester, errorHost: true);
      expect(find.byType(ErrorCard), findsNothing);
      const message = 'mpv 属性应用失败: hwdec=auto';
      engine.lastError.value = UnknownError(
        message,
        StateError('setProperty'),
        ErrorContext(action: 'setProperty', module: 'MpvKitEngine'),
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(ErrorCard), findsOneWidget);
      // 折叠态按 error.unknown 本地化，报告本身保留属性写入错误。
      expect(find.text(l10n.errorUnknown), findsOneWidget);
      expect(
        tester.widget<ErrorCard>(find.byType(ErrorCard)).report.message,
        message,
      );
      await toggle(tester, l10n.hardwareDecoding);
      expect(settings.hardwareDecoding.value, isFalse);
      // 只改内存偏好，避免测试写入用户的设置文件。
      feedback.state.value = feedback.state.value.copyWith(
        errorCardEnabled: false,
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(ErrorCard), findsNothing);
      expect(find.byType(VideoSettingsContent), findsOneWidget);
    });
  });

  group('VideoSettingsContent 宽高比', () {
    const verified = [
      AspectRatioMode.keepOriginal,
      AspectRatioMode.ratio4_3,
      AspectRatioMode.ratio16_9,
      AspectRatioMode.ratio21_9,
    ];
    final note = find.text(AppLocalizationsZh().aspectFillUnverified);
    final spin = find.byType(SpinControl).last;
    late FakeEngine engine;
    late _RecordingVideoService service;

    setUp(() {
      engine = FakeEngine();
      service = _RecordingVideoService(engine);
    });

    tearDown(() {
      service.dispose();
      engine.dispose();
    });

    /// 按持久化恢复路径装入初值，聚焦宽高比步进器。
    Future<void> mount(
      WidgetTester tester, [
      AspectRatioMode mode = AspectRatioMode.keepOriginal,
    ]) async {
      service.loadFrom(VideoProcessingState(aspectRatioMode: mode));
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 280,
              height: 330,
              child: VideoSettingsContent(videoProcessing: service),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      final value = find.descendant(of: spin, matching: find.byType(Text));
      Focus.of(tester.element(value)).requestFocus();
      await tester.pump(const Duration(milliseconds: 16));
    }

    /// 先让新值上屏，再走完步进器切换动画，避免同时读到旧值。
    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('旋转显示角度，读屏能增减且边界按钮不接受点击', (tester) async {
      await mount(tester);
      final rotation = find.byType(SpinControl).first;
      await tester.ensureVisible(rotation);
      await tester.pump();
      final spoken = find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '旋转',
      );
      final buttons = find.descendant(
        of: rotation,
        matching: find.byType(InkWell),
      );
      expect(tester.widget<InkWell>(buttons.first).onTap, isNull);
      final start = tester.getSemantics(spoken);
      expect(start.value, '0°');
      expect(start.getSemanticsData().increasedValue, '90°');
      expect(
        start.getSemanticsData().hasAction(SemanticsAction.decrease),
        isFalse,
      );
      start.owner!.performAction(start.id, SemanticsAction.increase);
      await tester.pump();
      expect(service.state.value.rotation, 90);
      final middle = tester.getSemantics(spoken);
      expect(middle.value, '90°');
      expect(middle.getSemanticsData().decreasedValue, '0°');
      middle.owner!.performAction(middle.id, SemanticsAction.decrease);
      await tester.pump();
      expect(service.state.value.rotation, 0);
      service.updateRotation(270);
      await tester.pump();
      expect(tester.widget<InkWell>(buttons.last).onTap, isNull);
      final end = tester.getSemantics(spoken).getSemanticsData();
      expect(end.value, '270°');
      expect(end.hasAction(SemanticsAction.increase), isFalse);
      expect(end.decreasedValue, '180°');
    });

    testWidgets('只列四个选项，原始向右进入 4:3，说明常驻', (tester) async {
      await mount(tester);
      final control = tester.widget<SpinControl>(spin);
      expect(control.options, verified.map((mode) => mode.name));
      expect(find.text('原始'), findsOneWidget);
      expect(note, findsOneWidget);
      expect(
        tester.getTopLeft(note).dy,
        greaterThan(tester.getBottomLeft(spin).dy),
      );
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(service.writes, [AspectRatioMode.ratio4_3]);
      expect(find.text('4:3'), findsOneWidget);
      expect(note, findsOneWidget);
    });

    testWidgets('改变亮度不重建比例说明', (tester) async {
      await mount(tester);
      expect(note, findsOneWidget);
      final before = tester.widget<Text>(note);
      service.updateBrightness(0.25);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<Text>(note), same(before));
    });

    for (final (mode, label) in const [
      (AspectRatioMode.stretch, '拉伸（未验证）'),
      (AspectRatioMode.cropFill, '裁剪填充（未验证）'),
    ]) {
      testWidgets('旧值 ${mode.name} 显示并朗读未验证，向右离开后无法回选', (tester) async {
        await mount(tester, mode);
        final control = tester.widget<SpinControl>(spin);
        expect(
          find.descendant(of: spin, matching: find.text(label)),
          findsOneWidget,
        );
        expect(find.text('原始'), findsNothing);
        expect(control.options, [mode.name, for (final m in verified) m.name]);
        expect(control.currentIndex, 0);
        final spoken = find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.value == label,
        );
        expect(spoken, findsOneWidget);
        final data = tester.getSemantics(spoken).getSemanticsData();
        expect(data.label, '宽高比');
        expect(data.value, label);
        expect(data.increasedValue, '原始');
        expect(data.hasAction(SemanticsAction.decrease), isFalse);
        expect(note, findsOneWidget);
        await press(tester, LogicalKeyboardKey.arrowLeft);
        expect(service.writes, isEmpty);
        expect(service.state.value.aspectRatioMode, mode);
        await press(tester, LogicalKeyboardKey.arrowRight);
        expect(service.writes, [AspectRatioMode.keepOriginal]);
        expect(find.text('原始'), findsOneWidget);
        expect(find.textContaining('（未验证）'), findsNothing);
        await press(tester, LogicalKeyboardKey.arrowLeft);
        expect(service.writes, [AspectRatioMode.keepOriginal]);
        service.updateAspectRatio(AspectRatioMode.ratio16_9);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('16:9'), findsOneWidget);
        expect(find.textContaining('（未验证）'), findsNothing);
        expect(note, findsOneWidget);
      });
    }

    testWidgets('左右往返与两端按键只写入四个已验证模式', (tester) async {
      await mount(tester);
      for (final key in [
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowLeft,
      ]) {
        for (var i = 0; i < verified.length; i++) {
          await press(tester, key);
        }
      }
      expect(service.writes, [
        ...verified.skip(1),
        ...verified.reversed.skip(1),
      ]);
      expect(service.state.value.aspectRatioMode, AspectRatioMode.keepOriginal);
    });
  });
}
