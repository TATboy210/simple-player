// 滑条行布局锁 — 应用随包字体（Noto Sans SC）× 生产最小面板 280×330。
//
// 测试字体下量不了窄宽布局：flutter_test 默认用 Ahem，每个字形（连空格）都
// 占 1 em，同一段文字比真实字体宽一倍以上。窄宽布局溢不溢出、放不放得下，
// 只有拿随包字体量才算数。
//
// 锁的是什么（改动 SettingSliderRow 的布局、断点、槽位或随包字体，任一项变红）：
// - 随包字体生效自检：字体确实改变了文本度量；加载悄悄失效时用明确的信息
//   报出，而不是让下面的几何断言在测试字体下莫名其妙地红。
// - 280×330 两行（视频页，带单项复位按钮）：名称、读数与复位按钮在上行
//   （读数右对齐到按钮左缘，读数与按钮都完整落在行内），整条滑条在下行，
//   宽度不小于 200 逻辑像素。
// - 400×330 单行（视频页，带单项复位按钮）：名称、滑条、读数与复位按钮仍在
//   同一行；滑条不小于 200（02-02 must_haves 的下限 —— 复位按钮 36 px 加槽位
//   间距 4 px 占位后实测约 210），读数紧贴按钮左缘，按钮完整落在行内。
// - 400×330 单行（裸行，不传 trailing）：沿用 02-02 的旧几何 —— 滑条不小于
//   240、读数贴 row.right − spSm —— 「无 trailing」配置继续被锁住
//   （只扩展、不替换）。
//
// 视频页经会话恢复进入（现状下只有这一条路），像素比 1，文字缩放 100%。
// 不接管 FlutterError.onError，也不 takeException：挂载当帧若有 RenderFlex
// 溢出，测试绑定会在用例结束时原样抛出。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel_session.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
import 'package:simple_player_flutter/ui/shared/glass_container.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';
import 'package:simple_player_flutter/ui/shared/setting_slider_row.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 随包字体文件 — 与 pubspec.yaml `fonts` 里 `Tokens.fontFamily` 同一个。
const _fontAsset = 'assets/fonts/NotoSansSC-Variable.ttf';

/// 把随包字体注册到 [Tokens.fontFamily]。只能在 setUpAll 里调用 — 在
/// testWidgets 体内加载会留下挂起的帧回调。
Future<void> _loadBundledFont() async {
  final data = ByteData.sublistView(File(_fontAsset).readAsBytesSync());
  final loader = FontLoader(Tokens.fontFamily)..addFont(Future.value(data));
  await loader.load();
}

/// 量样本文本在给定字体族下不换行的宽度。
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
Widget _fontApp({required Widget home}) => MaterialApp(
  localizationsDelegates: l10nDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: ThemeData(brightness: Brightness.dark, fontFamily: Tokens.fontFamily),
  builder: (context, child) =>
      MediaQuery.withNoTextScaling(child: child ?? const SizedBox.shrink()),
  home: Scaffold(body: Center(child: home)),
);

/// 按随包字体探针的装配挂上指定大小的面板（像素比 1）并进入视频页。
Future<void> _pumpVideoPage(WidgetTester tester, Size panelSize) async {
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
  // 现状下只有会话恢复能进视频页。
  final session = SettingsPanelSession()..navigate('video', true);
  addTearDown(session.dispose);
  await tester.pumpWidget(
    _fontApp(
      home: SizedBox.fromSize(
        size: panelSize,
        child: SettingsPanel(
          visible: true,
          onClose: () {},
          services: SettingsServicesBundle(
            videoProcessing: video,
            settings: prefs,
          ),
          session: session,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
  expect(
    find.byType(VideoSettingsContent),
    findsOneWidget,
    reason:
        'the video page did not open at ${panelSize.width}x${panelSize.height}',
  );
}

/// 一行滑条的实测矩形：行、名称、滑条、读数与（可选的）单项复位按钮。
typedef _RowRects = ({
  String name,
  Rect row,
  Rect label,
  Rect slider,
  Rect readout,
  Rect? button,
});

Finder _labelIn(Finder row) =>
    find.descendant(of: row, matching: find.byType(Text)).first;

Finder _sliderIn(Finder row) =>
    find.descendant(of: row, matching: find.byType(PlainSlider));

/// 读数 — 跟随显示值重建的那个文本。
Finder _readoutIn(Finder row) => find.descendant(
  of: find.descendant(
    of: row,
    matching: find.byType(ValueListenableBuilder<double>),
  ),
  matching: find.byType(Text),
);

/// 单项复位按钮 — 视频页每行的 trailing 槽位；裸行没有。
Finder _buttonIn(Finder row) =>
    find.descendant(of: row, matching: find.byType(GlassButton));

/// 每个 [SettingSliderRow] 的矩形，按行序排列。
List<_RowRects> _measureRows(WidgetTester tester) {
  final rows = find.byType(SettingSliderRow);
  final measured = <_RowRects>[];
  for (var index = 0; index < tester.widgetList(rows).length; index++) {
    final row = rows.at(index);
    final buttons = _buttonIn(row);
    measured.add((
      name: tester.widget<Text>(_labelIn(row)).data!,
      row: tester.getRect(row),
      label: tester.getRect(_labelIn(row)),
      slider: tester.getRect(_sliderIn(row)),
      readout: tester.getRect(_readoutIn(row)),
      button: buttons.evaluate().isEmpty ? null : tester.getRect(buttons.first),
    ));
  }
  return measured;
}

/// [target] 完整落在行矩形内（右、下边缘含在边界上，故先放大一个极小量）。
void _expectInsideRow(_RowRects r, Rect target, String what) {
  final row = r.row.inflate(0.01);
  expect(
    [target.topLeft, target.bottomRight].every(row.contains),
    isTrue,
    reason: '${r.name}: $what $target leaves the row ${r.row}',
  );
}

void main() {
  setUpAll(() async {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
    await _loadBundledFont();
  });

  group('SettingSliderRow', () {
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

    testWidgets('stacks the slider under the label and readout at 280×330', (
      tester,
    ) async {
      await _pumpVideoPage(tester, const Size(280, 330));
      expect(find.byType(SettingSliderRow), findsNWidgets(4));
      for (final r in _measureRows(tester)) {
        // 下行：整条滑条，宽度不小于 200 逻辑像素。
        expect(
          r.slider.width,
          greaterThanOrEqualTo(200),
          reason:
              '${r.name}: the slider does not get the whole second line '
              '(${r.slider.width.toStringAsFixed(1)} px)',
        );
        expect(
          r.slider.top,
          greaterThanOrEqualTo(r.label.bottom),
          reason: '${r.name}: the slider is not below the label line',
        );
        expect(
          r.slider.top,
          greaterThanOrEqualTo(r.readout.bottom),
          reason: '${r.name}: the slider is not below the readout',
        );
        expect(
          r.slider.left,
          moreOrLessEquals(r.row.left + Tokens.spSm, epsilon: 0.5),
          reason: '${r.name}: the slider does not start at the row content',
        );
        expect(
          r.slider.right,
          moreOrLessEquals(r.row.right - Tokens.spSm, epsilon: 0.5),
          reason: '${r.name}: the slider does not fill the row content',
        );
        // 上行：名称、读数与单项复位按钮同一行。
        expect(
          r.readout.center.dy,
          moreOrLessEquals(r.label.center.dy, epsilon: 0.5),
          reason: '${r.name}: the readout is not on the label line',
        );
        // 读数右对齐到按钮左缘：槽位占 4 px 间距（Tokens.spXs）加 36 px 的
        // GlassButton.iconOnly，行尾不再由读数独占。
        expect(r.button, isNotNull, reason: '${r.name}: 缺单项复位按钮');
        expect(
          r.readout.right,
          moreOrLessEquals(r.button!.left - Tokens.spXs, epsilon: 0.5),
          reason: '${r.name}: the readout is not right-aligned to the button',
        );
        _expectInsideRow(r, r.readout, 'readout');
        _expectInsideRow(r, r.button!, 'reset button');
      }
    });

    testWidgets('keeps label, slider and readout on one line at 400×330', (
      tester,
    ) async {
      await _pumpVideoPage(tester, const Size(400, 330));
      expect(find.byType(SettingSliderRow), findsNWidgets(4));
      for (final r in _measureRows(tester)) {
        // 复位按钮（36 px）加槽位间距（4 px）占位后，滑条仍不小于 02-02
        // must_haves 写下的 200 逻辑像素下限（实测约 210）。
        expect(
          r.slider.width,
          greaterThanOrEqualTo(200),
          reason:
              '${r.name}: the slider shrank '
              '(${r.slider.width.toStringAsFixed(1)} px)',
        );
        expect(
          r.label.right,
          lessThanOrEqualTo(r.slider.left),
          reason: '${r.name}: the label is not left of the slider',
        );
        expect(
          r.slider.right,
          lessThanOrEqualTo(r.readout.left),
          reason: '${r.name}: the readout is not right of the slider',
        );
        expect(
          r.label.center.dy,
          moreOrLessEquals(r.slider.center.dy, epsilon: 0.5),
          reason: '${r.name}: the label left the slider line',
        );
        expect(
          r.readout.center.dy,
          moreOrLessEquals(r.slider.center.dy, epsilon: 0.5),
          reason: '${r.name}: the readout left the slider line',
        );
        // 读数紧贴按钮左缘（槽位间距 Tokens.spXs），按钮完整落在行内。
        expect(r.button, isNotNull, reason: '${r.name}: 缺单项复位按钮');
        expect(
          r.readout.right,
          moreOrLessEquals(r.button!.left - Tokens.spXs, epsilon: 0.5),
          reason: '${r.name}: the readout is not next to the reset button',
        );
        _expectInsideRow(r, r.readout, 'readout');
        _expectInsideRow(r, r.button!, 'reset button');
      }
    });

    testWidgets(
      'keeps the 02-02 geometry for a row without a trailing slot at 400×330',
      (tester) async {
        // 裸行（不传 trailing）：槽位不占宽度，沿用 02-02 的旧阈值 ——
        // 单行滑条不小于 240、读数贴 row.right − spSm。
        final notifier = ValueNotifier<double>(0);
        addTearDown(notifier.dispose);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          _fontApp(
            home: SizedBox(
              // 视频页内容宽：面板 400 − 两侧 Tokens.spLg。
              width: 400 - 2 * Tokens.spLg,
              child: SettingSliderRow(label: '亮度', notifier: notifier),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(SettingSliderRow), findsOneWidget);
        final r = _measureRows(tester).single;
        expect(r.button, isNull, reason: '裸行不应带复位按钮');
        expect(
          r.slider.width,
          greaterThanOrEqualTo(240),
          reason:
              'the bare row slider shrank '
              '(${r.slider.width.toStringAsFixed(1)} px)',
        );
        expect(
          r.readout.right,
          moreOrLessEquals(r.row.right - Tokens.spSm, epsilon: 0.5),
          reason: 'the bare row readout is not right-aligned',
        );
        _expectInsideRow(r, r.readout, 'readout');
      },
    );
  });
}
