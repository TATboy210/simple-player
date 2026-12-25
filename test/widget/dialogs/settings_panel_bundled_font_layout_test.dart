// 设置面板布局锁 — 应用随包字体（Noto Sans SC）× 生产最小面板 280×330。
//
// 测试字体下量不了窄宽布局：flutter_test 默认用 Ahem，每个字形（连空格）都
// 占 1 em，同一段文字比真实字体宽一倍以上（样本文本 356.3 px 对 164.6 px）。
// 测试字体下的溢出是 Ahem 的假象，不是用户看到的面板；窄宽布局溢不溢出，
// 只有拿随包字体量才算数。
//
// 锁的是什么（改动面板布局、文案或字体，任一项变红）：
// - A 随包字体生效自检：字体确实改变了文本度量；加载悄悄失效时在这里用明确
//   的信息报出，而不是让 B / C 在测试字体下莫名其妙地红。
// - B 生产最小面板布局锁：每种语言各走一遍键盘导航，每一步都没有 RenderFlex
//   溢出，关于页的版本徽标落在面板矩形内。
// - C 延迟数值不折行：SpinControl 最宽的几个取值在 100% 文字缩放下恰好一行。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/about_content.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/shared/spin_control.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 随包字体文件 — 与 pubspec.yaml `fonts` 里 `Tokens.fontFamily` 同一个。
const _fontAsset = 'assets/fonts/NotoSansSC-Variable.ttf';

/// 把随包字体注册到 [Tokens.fontFamily]。只能在 setUpAll 里调用 — 在
/// testWidgets 体内加载会留下挂起的帧回调（报「An animation is still running
/// even after the widget tree was disposed」）。
Future<void> _loadBundledFont() async {
  final data = ByteData.sublistView(File(_fontAsset).readAsBytesSync());
  final loader = FontLoader(Tokens.fontFamily)..addFont(Future.value(data));
  await loader.load();
}

/// 量样本文本（拉丁字母、空格、数字、点号）在给定字体族下不换行的宽度。
double _measureSample(String? fontFamily) {
  final painter = TextPainter(
    text: TextSpan(
      text: 'Settings Settings v0.0.14',
      style: TextStyle(fontFamily: fontFamily, fontSize: Tokens.fontBody),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// 与 lib/app.dart 一致的应用壳：深色主题 + 随包字体，文字缩放固定 100%。
Widget _fontApp({Locale? locale, required Widget home}) => MaterialApp(
  locale: locale,
  localizationsDelegates: l10nDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: ThemeData(brightness: Brightness.dark, fontFamily: Tokens.fontFamily),
  builder: (context, child) =>
      MediaQuery.withNoTextScaling(child: child ?? const SizedBox.shrink()),
  home: Scaffold(body: Center(child: home)),
);

/// 在收集器装着的状态下跑 [body]，返回期间的 RenderFlex 溢出报告（像素数 +
/// 出事文件行号）；其余错误当场交回原处理器，不会被吞掉。返回前必先卸下
/// 收集器：flutter_test 要求 expect() 时 FlutterError.onError 已还原，否则
/// 失败路径会和框架的处理器纠缠，用例挂到超时而不是报出原因。
Future<List<String>> _collectDuring(Future<void> Function() body) async {
  final overflows = <String>[];
  final onError = FlutterError.onError;
  FlutterError.onError = (details) {
    final text = details.toString();
    final pixels = RegExp(r'overflowed by [0-9.]+ pixels').firstMatch(text);
    if (pixels == null) {
      onError?.call(details);
    } else {
      final source = RegExp(r'lib[\\/]ui[\\/]\S+?\.dart:\d+').firstMatch(text);
      overflows.add('${pixels.group(0)} @ ${source?.group(0)}');
    }
  };
  try {
    await body();
  } finally {
    FlutterError.onError = onError;
  }
  return overflows;
}

/// 按真实字体探针的装配挂上生产最小面板（像素比 1）。
Future<void> _pumpPanel(WidgetTester tester, Locale locale) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final engine = FakeEngine();
  final video = VideoProcessingService(engine);
  final prefs = AppSettingsService(
    engine: engine,
    videoProcessing: video,
    store: AppSettingsStore(),
  );
  // 最坏的数值宽度：五位字符带符号（-1000 ms / 1500 ms）。
  prefs
    ..setAudioDelayMs(1500)
    ..setSubtitleDelayMs(-1000);
  addTearDown(prefs.dispose);
  addTearDown(video.dispose);
  addTearDown(engine.dispose);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetDevicePixelRatio);
  final panel = SettingsPanel(
    visible: true,
    onClose: () => fail('the walk never presses the close button'),
    services: SettingsServicesBundle(videoProcessing: video, settings: prefs),
  );
  await tester.pumpWidget(
    _fontApp(
      locale: locale,
      home: SizedBox.fromSize(size: const Size(280, 330), child: panel),
    ),
  );
}

/// 数数值文本的行数 — RenderParagraph 不公开行度量，用同文本 / 样式 / 约束的
/// [TextPainter] 再排一遍来数。
int _lineCount(RenderParagraph paragraph) {
  final constraints = paragraph.constraints;
  final painter = TextPainter(
    text: paragraph.text,
    textDirection: paragraph.textDirection,
    textAlign: paragraph.textAlign,
    textScaler: paragraph.textScaler,
  )..layout(minWidth: constraints.minWidth, maxWidth: constraints.maxWidth);
  final lines = painter.computeLineMetrics();
  painter.dispose();
  return lines.length;
}

void main() {
  setUpAll(() async {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
    await _loadBundledFont();
  });

  group('A: bundled font self-check', () {
    test('should lay out narrower with the bundled font than without', () {
      final testFont = _measureSample(null);
      final bundled = _measureSample(Tokens.fontFamily);
      expect(
        bundled / testFont,
        lessThan(0.75),
        reason:
            'bundled font not in effect: $bundled px with the family, '
            '$testFont px without; check $_fontAsset',
      );
    });
  });

  group('B: SettingsPanel at 280×330 with the bundled font', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final language = locale.toLanguageTag();
      testWidgets('should not overflow in $language', (tester) async {
        final mounted = await _collectDuring(() => _pumpPanel(tester, locale));
        expect(mounted, isEmpty, reason: '$language at mount: $mounted');

        // 每一步：装上收集器 → 按键 → 等动画走完 → 卸下收集器，然后才断言。
        Future<void> step(String stage, LogicalKeyboardKey? key) async {
          final found = await _collectDuring(() async {
            if (key != null) await tester.sendKeyEvent(key);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            await tester.pump(const Duration(milliseconds: 400));
          });
          expect(found, isEmpty, reason: '$language at $stage: $found');
        }

        // 默认分区是关于页 — 版本徽标必须完整落在面板矩形内。
        await step('L1-default', LogicalKeyboardKey.arrowRight);
        final badge = find.text('v$kAppVersion');
        expect(badge, findsOneWidget, reason: 'the about page is not open');
        final badgeRect = tester.getRect(badge);
        final panel = tester.getRect(find.byType(SettingsPanel)).inflate(0.01);
        expect(
          [badgeRect.topLeft, badgeRect.bottomRight].every(panel.contains),
          isTrue,
          reason: 'version badge $badgeRect leaves the panel $panel',
        );
        // 回分区层，再逐个 ↑ 上一个分区重复；到顶后 ↑ 是空操作。
        await step('L0-default', LogicalKeyboardKey.arrowLeft);
        for (var up = 1; up <= 4; up++) {
          await step('L0-up$up', LogicalKeyboardKey.arrowUp);
          await step('L1-up$up', LogicalKeyboardKey.arrowRight);
          await step('L0-up$up', LogicalKeyboardKey.arrowLeft);
        }
      });
    }
  });

  group('C: SpinControl at 100% text scale with the bundled font', () {
    for (final value in ['-1000 ms', '1500 ms', '0 ms']) {
      testWidgets('should keep "$value" on one line', (tester) async {
        final spin = SpinControl(
          options: [value],
          currentIndex: 0,
          onChanged: (_) => fail('nothing changes the value'),
        );
        await tester.pumpWidget(_fontApp(home: spin));
        final paragraph = tester.renderObject<RenderParagraph>(
          find.byKey(ValueKey<String>(value)),
        );
        expect(_lineCount(paragraph), 1, reason: '"$value" is not on one line');
      });
    }
  });
}
