// 设置面板布局锁 — 应用随包字体（Noto Sans SC）× 生产最小面板 280×330。
//
// 测试字体下量不了窄宽布局：flutter_test 默认用 Ahem，每个字形（连空格）都
// 占 1 em，同一段文字比真实字体宽一倍以上（A 组实测 350 px 对 158 px）。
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
import 'package:simple_player_flutter/ui/dialogs/settings/audio_settings_content.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/general_settings_content.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
import 'package:simple_player_flutter/ui/shared/setting_slider_row.dart';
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

/// 分区名 → 该分区内容组件类型（「导航确实打开了每一页」的断言目标）。
Type _contentTypeOf(String section) => switch (section) {
  'general' => GeneralSettingsContent,
  'video' => VideoSettingsContent,
  'audio' => AudioSettingsContent,
  _ => AboutContent,
};

/// [inner] 是否完整落在 [outer] 内（留 0.5 px 容差）。
bool _inside(Rect inner, Rect outer) =>
    inner.left >= outer.left - 0.5 &&
    inner.right <= outer.right + 0.5 &&
    inner.top >= outer.top - 0.5 &&
    inner.bottom <= outer.bottom + 0.5;

/// 文本按自己的约束重排一遍后的尺寸 — 被裁切的部分就体现在这里：RenderParagraph
/// 的 size 被约束钳住（getRect 量不到），折行后真正需要的高度仍在 painter 里。
Size _naturalSize(RenderParagraph paragraph) {
  final constraints = paragraph.constraints;
  final painter = TextPainter(
    text: paragraph.text,
    textDirection: paragraph.textDirection,
    textAlign: paragraph.textAlign,
    textScaler: paragraph.textScaler,
  )..layout(minWidth: constraints.minWidth, maxWidth: constraints.maxWidth);
  final size = painter.size;
  painter.dispose();
  return size;
}

/// 数值未被裁切 — 面板里每个 SpinControl 的数值文本与每个滑条读数文本的
/// RenderParagraph 尺寸不超过父级裁切框，且落在所在行的矩形内（被 ClipRect
/// 裁掉的文本不产生溢出报告，只有几何断言看得见）。
void expectValuesNotClipped(WidgetTester tester, String stage) {
  final spins = find.byType(SpinControl);
  for (var i = 0; i < spins.evaluate().length; i++) {
    final spin = spins.at(i);
    final clip = find.descendant(of: spin, matching: find.byType(ClipRect));
    final clipRect = tester.getRect(clip.first);
    final texts = find.descendant(of: spin, matching: find.byType(Text));
    for (var j = 0; j < texts.evaluate().length; j++) {
      final text = texts.at(j);
      final natural = _naturalSize(tester.renderObject<RenderParagraph>(text));
      expect(
        natural.width,
        lessThanOrEqualTo(clipRect.width + 0.5),
        reason: '$stage: SpinControl 数值被裁切（宽 $natural > 裁切框 $clipRect）',
      );
      expect(
        natural.height,
        lessThanOrEqualTo(clipRect.height + 0.5),
        reason: '$stage: SpinControl 数值被裁切（高 $natural > 裁切框 $clipRect）',
      );
      expect(
        _inside(tester.getRect(text), clipRect),
        isTrue,
        reason: '$stage: SpinControl 数值不在裁切框 $clipRect 内',
      );
    }
  }
  final rows = find.byType(SettingSliderRow);
  for (var i = 0; i < rows.evaluate().length; i++) {
    final row = rows.at(i);
    final rowRect = tester.getRect(row);
    final readout = find.descendant(
      of: find.descendant(
        of: row,
        matching: find.byType(ValueListenableBuilder<double>),
      ),
      matching: find.byType(Text),
    );
    for (var j = 0; j < readout.evaluate().length; j++) {
      final text = readout.at(j);
      final natural = _naturalSize(tester.renderObject<RenderParagraph>(text));
      expect(
        natural.height,
        lessThanOrEqualTo(rowRect.height + 0.5),
        reason: '$stage: 滑条读数被裁切（高 $natural > 行 $rowRect）',
      );
      expect(
        _inside(tester.getRect(text), rowRect),
        isTrue,
        reason: '$stage: 滑条读数不在行 $rowRect 内',
      );
    }
  }
}

void main() {
  setUpAll(() async {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
    await _loadBundledFont();
  });

  group('A: bundled font self-check', () {
    test('lays out narrower with the bundled font than without', () {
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
      testWidgets('does not overflow in $language', (tester) async {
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

        /// 导航确实打开了目标页 + 页面里的数值没有被裁切（deferred-items 第 23 条）。
        void expectPage(String stage, String section) {
          expect(
            find.byType(_contentTypeOf(section)),
            findsOneWidget,
            reason: '$language at $stage: 导航没有打开 $section 页',
          );
          expectValuesNotClipped(tester, '$language at $stage');
        }

        // 默认分区是关于页 — 版本徽标必须完整落在面板矩形内。
        await step('L1-default', LogicalKeyboardKey.arrowRight);
        expectPage('L1-default', 'about');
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
        // 键盘按 sections 顺序移动（不按可用性过滤）：关于 → 音频 → 视频 →
        // 通用 → 通用（到顶即停）。
        await step('L0-default', LogicalKeyboardKey.arrowLeft);
        const walk = <String>['audio', 'video', 'general', 'general'];
        for (var up = 1; up <= 4; up++) {
          await step('L0-up$up', LogicalKeyboardKey.arrowUp);
          await step('L1-up$up', LogicalKeyboardKey.arrowRight);
          expectPage('L1-up$up', walk[up - 1]);
          await step('L0-up$up', LogicalKeyboardKey.arrowLeft);
        }
      });
    }
  });

  group('C: SpinControl at 100% text scale with the bundled font', () {
    for (final value in ['-1000 ms', '1500 ms', '0 ms']) {
      testWidgets('keeps "$value" on one line', (tester) async {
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
