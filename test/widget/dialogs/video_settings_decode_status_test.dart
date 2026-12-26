import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/features/player/models/video_processing_state.dart';
import 'package:simple_player_flutter/kernel/models/aspect_ratio_mode.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/l10n/app_localizations_zh.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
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
        expect(tester.getSemantics(spoken).getSemanticsData().value, label);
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
