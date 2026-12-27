import 'dart:io';

import 'package:flutter/rendering.dart';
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
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

const _panelSize = Size(280, 330);
const _frame = Duration(milliseconds: 16);

/// 外框在面板内并不保证多行文字完整，逐行检查实际字形范围。
void _expectFullLabel(WidgetTester tester, Finder label, double scale) {
  final p = tester.renderObject<RenderParagraph>(label);
  final text = p.text.toPlainText();
  expect(p.textScaler.scale(14), closeTo(14 * scale, 0.1));
  expect(p.didExceedMaxLines, isFalse, reason: text);
  // 自动换行处的尾随空格可能超出段落宽度，它没有可见字形。
  for (final word in RegExp(r'\S+').allMatches(text)) {
    final boxes = p.getBoxesForSelection(
      TextSelection(baseOffset: word.start, extentOffset: word.end),
    );
    expect(boxes, isNotEmpty);
    for (final box in boxes) {
      _expectInside(box.toRect(), Offset.zero & p.size, '$text ×$scale');
    }
  }
}

double _sampleWidth(String? family) {
  final painter = TextPainter(
    text: TextSpan(
      text: 'Settings Settings v0.0.14',
      style: TextStyle(fontFamily: family, fontSize: Tokens.fontBody),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// 捕获挂载时仅报告一次的溢出。先恢复测试框架的处理器，再断言。
Future<void> _mount(WidgetTester tester, Widget app) async {
  final overflows = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    final message = details.exceptionAsString();
    if (message.contains('RenderFlex overflowed')) {
      overflows.add(message);
    } else {
      previous!(details);
    }
  };
  try {
    await tester.pumpWidget(app);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  } finally {
    FlutterError.onError = previous;
  }
  expect(overflows, isEmpty);
}

void _expectInside(Rect box, Rect bounds, String name) {
  final limit = bounds.inflate(0.5);
  expect(limit.contains(box.topLeft), isTrue, reason: '$name $box / $bounds');
  expect(
    limit.contains(box.bottomRight),
    isTrue,
    reason: '$name $box / $bounds',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
    final font = File('assets/fonts/NotoSansSC-Variable.ttf');
    final bytes = ByteData.sublistView(font.readAsBytesSync());
    final loader = FontLoader(Tokens.fontFamily)..addFont(Future.value(bytes));
    await loader.load();
  });

  test('随包字体确实替换了测试字体', () {
    expect(
      _sampleWidth(Tokens.fontFamily) / _sampleWidth(null),
      lessThan(0.75),
    );
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('${locale.toLanguageTag()} 视频页窄面板容纳状态、说明和五个复位按钮', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final engine = FakeEngine();
      addTearDown(engine.dispose);
      engine.hwdecCurrent.value = 'd3d11va-copy';
      engine.deinterlaceActive.value = false;
      final video = VideoProcessingService(engine);
      addTearDown(video.dispose);
      video.loadFrom(
        const VideoProcessingState(
          brightness: -1,
          deinterlaceEnabled: true,
          aspectRatioMode: AspectRatioMode.stretch,
        ),
      );
      final settings = AppSettingsService(
        engine: engine,
        videoProcessing: video,
        store: AppSettingsStore(),
      );
      addTearDown(settings.dispose);
      settings.hardwareDecoding.value = true;
      final session = SettingsPanelSession()..navigate('video', true);
      addTearDown(session.dispose);
      final panel = SettingsPanel(
        visible: true,
        onClose: () {},
        session: session,
        services: SettingsServicesBundle(
          videoProcessing: video,
          settings: settings,
          hwdecCurrent: engine.hwdecCurrent,
          deinterlaceActive: engine.deinterlaceActive,
        ),
      );
      final zoom = ValueNotifier(1.0);
      addTearDown(zoom.dispose);
      await _mount(
        tester,
        MaterialApp(
          locale: locale,
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            brightness: Brightness.dark,
            fontFamily: Tokens.fontFamily,
          ),
          builder: (context, child) => ValueListenableBuilder<double>(
            valueListenable: zoom,
            builder: (context, scale, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            child: child,
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox.fromSize(size: _panelSize, child: panel),
            ),
          ),
        ),
      );

      final page = find.byType(VideoSettingsContent);
      expect(page, findsOneWidget);
      final context = tester.element(page);
      expect(Localizations.localeOf(context), locale);
      final l10n = AppLocalizations.of(context);
      Finder inside(Finder what) => find.descendant(of: page, matching: what);
      final panelRect = tester.getRect(find.byType(SettingsPanel));
      expect(panelRect.size, _panelSize);
      final scroll = inside(find.byType(Scrollable));
      final viewport = tester.getRect(scroll);
      final position = tester.state<ScrollableState>(scroll).position;
      expect(position.pixels, 0);
      expect(position.maxScrollExtent, isPositive);
      expect(inside(find.text('-100')), findsOneWidget);
      final saved = l10n.aspectModeUnverified(l10n.aspectRatioStretch);
      expect(inside(find.text(saved)), findsOneWidget);
      expect(inside(find.text(l10n.aspectFillUnverified)), findsOneWidget);
      final texts = inside(find.byType(Text));
      for (final element in texts.evaluate()) {
        final paragraph = element.findRenderObject()! as RenderParagraph;
        final box = paragraph.localToGlobal(Offset.zero) & paragraph.size;
        if (viewport.overlaps(box)) {
          _expectInside(box, panelRect, paragraph.text.toPlainText());
        }
      }

      Future<Rect> reveal(Finder target) async {
        final dy = tester.getTopLeft(target).dy - viewport.top;
        final offset = position.pixels + dy;
        position.jumpTo(offset.clamp(0, position.maxScrollExtent));
        await tester.pump(_frame);
        final box = tester.getRect(target);
        _expectInside(box, viewport, target.toString());
        return box;
      }

      // 实际硬解与回退到软解互斥，在同一个面板上先后验证两种布局。
      await reveal(inside(find.text(l10n.hwdecActual('d3d11va-copy'))));
      expect(inside(find.text(l10n.hwdecFallbackHint)), findsNothing);
      engine.hwdecCurrent.value = 'no';
      await tester.pump(_frame);
      for (final message in [
        l10n.deinterlaceMismatchHint,
        l10n.hardwareDecodingDesc,
        l10n.hwdecActual(l10n.hwdecSoftware),
        l10n.hwdecFallbackHint,
      ]) {
        await reveal(inside(find.text(message)));
      }

      final fields = inside(find.byType(GlassButton));
      expect(fields, findsNWidgets(4));
      final reset = inside(find.widgetWithText(TextButton, l10n.resetAll));
      for (final target in [for (var i = 0; i < 4; i++) fields.at(i), reset]) {
        final box = await reveal(target);
        expect(box.width, greaterThanOrEqualTo(24));
        expect(box.height, greaterThanOrEqualTo(24));
        expect(target.hitTestable(), findsOneWidget);
        // 单项按钮保持方形，防止尾部槽位挤占窄面板的标签宽度。
        if (target != reset) expect(box.width, closeTo(box.height, 0.5));
      }
      position.jumpTo(position.maxScrollExtent);
      await tester.pump(_frame);
      final note = inside(find.text(l10n.resetVideoNote));
      _expectInside(tester.getRect(note), viewport, l10n.resetVideoNote);
      _expectInside(tester.getRect(reset), viewport, l10n.resetAll);
      expect(tester.widget<Text>(note).style?.fontSize, Tokens.fontCaption);
      for (final scale in [1.0, 1.5]) {
        zoom.value = scale;
        for (final (mode, name) in [
          (AspectRatioMode.stretch, l10n.aspectRatioStretch),
          (AspectRatioMode.cropFill, l10n.aspectRatioCropFill),
        ]) {
          video.updateAspectRatio(mode);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          final label = inside(find.text(l10n.aspectModeUnverified(name)));
          await reveal(label);
          _expectFullLabel(tester, label, scale);
        }
      }
      expect(tester.takeException(), isNull);
    });
  }
}
