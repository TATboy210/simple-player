// ignore_for_file: no-empty-block
/// AudioSettingsContent 面件测试 (v0.0.14 SET-04)。
///
/// 经真实 SettingsPanel 注入服务包挂载音频分区（取得生产的行焦点接线），
/// 覆盖延迟复位：指针点击、键盘到达与激活、读屏语义、窄面板布局，以及
/// 与既有 ↑↓/Enter/←→ 行导航的共存。引擎用 FakeEngine。
library;

import 'dart:ui' show Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show SemanticsAction, SemanticsData, SemanticsNode;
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
import 'package:simple_player_flutter/ui/shared/glass_container.dart';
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

  /// 定时 pump 代替 pumpAndSettle — 窄宽下 L0 摘要跑马灯持续动画，永不稳定。
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// 把面板放进 [width] 宽的槽位（生产中由 PanelWorkspaceLayout 给出）并进入
  /// 音频分区；[enter] 为 false 时停在 L0 标签层。
  Future<void> pumpAudio(
    WidgetTester tester, {
    double width = 400,
    String locale = 'zh',
    bool enter = true,
  }) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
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
    if (!enter) return;
    // 默认选中关于 → ↑ 到音频 → → 进 L1（进入即聚焦首行）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
  }

  /// 复位按钮 — 按项目名 tooltip 精确定位（两个按钮图标相同）。
  Finder resetButton(String tooltip) =>
      find.byWidgetPredicate((w) => w is GlassButton && w.tooltip == tooltip);

  /// 只挂载音频内容，宽度取面板内容区（面板宽 − 两侧 1 px 描边）。
  ///
  /// 不套整块面板：测试字体 Ahem 下每个拉丁字形都是方格，273/280 宽的
  /// 西语顶栏与西/法语通用页本来就会横向溢出，L0 标签层在 200% 字体下也会
  /// 纵向溢出（均为既有情况，与延迟行无关，已记入延期项）；本装配只验证
  /// 延迟行自身。[rowsFocusNode] 注入后 ↑↓ 行导航可用。
  Future<void> pumpContent(
    WidgetTester tester, {
    required double width,
    String locale = 'zh',
    double height = 330,
    double textScale = 1,
    FocusNode? rowsFocusNode,
  }) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width - 2,
                  height: height,
                  child: AudioSettingsContent(
                    settings: settings,
                    rowsFocusNode: rowsFocusNode,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('音频与字幕延迟各有一个带项目名的复位按钮，点击只把该延迟写回 0', (tester) async {
    settings.setAudioDelayMs(120);
    settings.setSubtitleDelayMs(1500);
    await pumpAudio(tester);

    final resetAudio = resetButton('重置音频延迟');
    final resetSubtitle = resetButton('重置字幕延迟');
    expect(resetAudio, findsOneWidget);
    expect(resetSubtitle, findsOneWidget);

    await tester.tap(resetSubtitle);
    await settle(tester);
    expect(settings.subtitleDelayMs, 0, reason: '字幕延迟复位为 0');
    expect(engine.subtitleDelay, 0, reason: '引擎同步为 0');
    expect(settings.audioDelayMs, 120, reason: '字幕延迟的复位不改音频延迟');
    expect(find.text('0 ms'), findsOneWidget);
    expect(find.text('120 ms'), findsOneWidget);

    await tester.tap(resetAudio);
    await settle(tester);
    expect(settings.audioDelayMs, 0, reason: '音频延迟复位为 0');
    expect(engine.audioDelay, 0);
    expect(find.text('0 ms'), findsNWidgets(2));
  });

  testWidgets('已经是 0 ms 时点复位不重复写入', (tester) async {
    await pumpAudio(tester);
    var revisions = 0;
    settings.delayRevision.addListener(() => revisions++);

    await tester.tap(resetButton('重置音频延迟'));
    await settle(tester);
    await tester.tap(resetButton('重置字幕延迟'));
    await settle(tester);

    expect(revisions, 0, reason: '已是 0 时不得再次下发引擎与落盘');
    expect(settings.audioDelayMs, 0);
    expect(settings.subtitleDelayMs, 0);
  });

  group('键盘', () {
    String? primaryLabel() => FocusManager.instance.primaryFocus?.debugLabel;

    testWidgets('Tab 到复位按钮后 Enter 只复位该行，焦点留在按钮上；行导航保持原样', (tester) async {
      settings.setAudioDelayMs(120);
      settings.setSubtitleDelayMs(700);
      await pumpAudio(tester);

      // 既有行导航：Enter 交焦行值控件，→ 步进。
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(primaryLabel(), 'audio-delay-row-value');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
      expect(settings.audioDelayMs, 170);
      expect(settings.subtitleDelayMs, 700);

      // Tab：行值控件 → 步进器内部与两个箭头 → 复位按钮（每行多一个停靠点）。
      for (var i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await settle(tester);
      }
      expect(primaryLabel(), 'audio-delay-row-reset');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(settings.audioDelayMs, 0, reason: 'Enter 激活聚焦的复位按钮');
      expect(settings.subtitleDelayMs, 700, reason: '只复位焦点所在的行');
      expect(primaryLabel(), 'audio-delay-row-reset', reason: '复位后焦点不移走');

      // ↑ 自复位按钮冒泡回行级并换到字幕延迟行；Enter 交焦、← 步进照旧。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
      expect(primaryLabel(), 'SettingsPanelAudioRows');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(primaryLabel(), 'subtitle-delay-row-value');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle(tester);
      expect(settings.subtitleDelayMs, 650);
    });
  });

  group('读屏语义', () {
    /// 音频内容语义树里 label 与 value 同时匹配的节点个数（null 表示不限）。
    int count(WidgetTester tester, {String? label, String? value}) {
      final root = tester.getSemantics(find.byType(AudioSettingsContent));
      var found = 0;
      void visit(SemanticsNode node) {
        final data = node.getSemanticsData();
        if ((label == null || data.label == label) &&
            (value == null || data.value == value)) {
          found++;
        }
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      visit(root);
      return found;
    }

    /// 同上，但要求恰好一个节点并返回它的语义数据。
    SemanticsData nodeWith(
      WidgetTester tester, {
      String? label,
      String? value,
    }) {
      final found = count(tester, label: label, value: value);
      expect(found, 1, reason: 'label=$label value=$value 应恰有一个节点');
      final root = tester.getSemantics(find.byType(AudioSettingsContent));
      SemanticsNode? hit;
      void visit(SemanticsNode node) {
        final data = node.getSemanticsData();
        if ((label == null || data.label == label) &&
            (value == null || data.value == value)) {
          hit = node;
        }
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      visit(root);
      return hit!.getSemanticsData();
    }

    testWidgets('数值朗读带符号与本语言单位，复位按钮报告项目名与当前值', (tester) async {
      final semantics = tester.ensureSemantics();
      settings.setAudioDelayMs(450);
      settings.setSubtitleDelayMs(-50);
      await pumpAudio(tester);

      // 数值节点：正数带 +、负数带 −，单位随语言；作为实时区域播报变化。
      final audioValue = nodeWith(tester, label: '', value: '+450 毫秒');
      expect(audioValue.label, isEmpty, reason: '不重复朗读显示文本「450 ms」');
      expect(audioValue.flagsCollection.isLiveRegion, isTrue);
      final subtitleValue = nodeWith(tester, label: '', value: '-50 毫秒');
      expect(subtitleValue.flagsCollection.isLiveRegion, isTrue);
      expect(count(tester, label: '450 ms'), 0, reason: '视觉显示文本不再单独成为读屏节点');

      // 复位按钮：项目名 + 当前值，恒为可用按钮。
      final resetAudio = nodeWith(tester, label: '重置音频延迟');
      expect(resetAudio.value, '+450 毫秒');
      expect(resetAudio.flagsCollection.isButton, isTrue);
      expect(resetAudio.flagsCollection.isEnabled, Tristate.isTrue);
      expect(resetAudio.hasAction(SemanticsAction.tap), isTrue);
      final resetSubtitle = nodeWith(tester, label: '重置字幕延迟');
      expect(resetSubtitle.value, '-50 毫秒');

      // 复位后当前值随之更新为 0（不带符号）。
      await tester.tap(resetButton('重置音频延迟'));
      await settle(tester);
      expect(nodeWith(tester, label: '重置音频延迟').value, '0 毫秒');
      expect(
        nodeWith(tester, label: '', value: '0 毫秒').flagsCollection.isLiveRegion,
        isTrue,
      );
      expect(count(tester, value: '+450 毫秒'), 0);
      expect(count(tester, value: '-50 毫秒'), 2, reason: '字幕延迟不受影响');
      semantics.dispose();
    });

    testWidgets('英文下单位随语言朗读', (tester) async {
      final semantics = tester.ensureSemantics();
      settings.setAudioDelayMs(450);
      await pumpAudio(tester, locale: 'en');

      expect(
        nodeWith(tester, label: '', value: '+450 milliseconds').value,
        '+450 milliseconds',
      );
      expect(
        nodeWith(tester, label: 'Reset audio delay').value,
        '+450 milliseconds',
      );
      expect(
        nodeWith(tester, label: 'Reset subtitle delay').value,
        '0 milliseconds',
      );
      semantics.dispose();
    });
  });

  group('最小窗口下的两行式延迟行', () {
    /// 名为 [tooltip] 的复位按钮是否完整落在音频内容的滚动视口内。
    bool fullyVisible(WidgetTester tester, String tooltip) {
      final viewport = tester.getRect(
        find.descendant(
          of: find.byType(AudioSettingsContent),
          matching: find.byType(SingleChildScrollView),
        ),
      );
      final button = tester.getRect(resetButton(tooltip));
      return button.top >= viewport.top - 0.5 &&
          button.left >= viewport.left - 0.5 &&
          button.bottom <= viewport.bottom + 0.5 &&
          button.right <= viewport.right + 0.5;
    }

    testWidgets('面板 280×330 默认字体：两行延迟无需滚动即完整可见', (tester) async {
      settings.setAudioDelayMs(120);
      settings.setSubtitleDelayMs(700);
      // 生产中窗口最小（854×480）时中列面板恰为 280×330。
      await pumpAudio(tester, width: 280);

      // 生产最小窗口、默认字体：两行式布局恰好放得下，无需滚动。
      expect(tester.takeException(), isNull);
      expect(fullyVisible(tester, '重置音频延迟'), isTrue);
      expect(fullyVisible(tester, '重置字幕延迟'), isTrue);
    });

    testWidgets('面板 280×330、字体 200%：↓ 把字幕延迟行滚入视口，↑ 回首行', (tester) async {
      settings.setAudioDelayMs(120);
      settings.setSubtitleDelayMs(700);
      // 最小窗口下音频内容区的实际高度是 162；字体放大后两行高于它。
      final rows = FocusNode(debugLabel: 'rows');
      addTearDown(rows.dispose);
      await pumpContent(
        tester,
        width: 280,
        height: 162,
        textScale: 2,
        rowsFocusNode: rows,
      );
      rows.requestFocus();
      await settle(tester);

      // 前提：进入时第二行被裁在视口之外。
      expect(tester.takeException(), isNull);
      expect(fullyVisible(tester, '重置音频延迟'), isTrue);
      expect(fullyVisible(tester, '重置字幕延迟'), isFalse);

      // 行导航只换高亮、不换焦点节点，框架不会自动滚动 — 必须自己滚入视口。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(fullyVisible(tester, '重置字幕延迟'), isTrue, reason: '↓ 后字幕延迟行应完整可见');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
      expect(fullyVisible(tester, '重置音频延迟'), isTrue, reason: '↑ 后音频延迟行应完整可见');
    });
  });

  group('窄面板布局', () {
    // 生产中窗口最小（854×480）时中列面板宽 280；273 为既有注释引用的
    // 三等分窄宽。400/415 为常用窗口下的面板宽度。
    const widths = [273.0, 280.0, 360.0, 400.0, 415.0];
    const locales = ['zh', 'en', 'es', 'fr', 'ja', 'ko', 'ms', 'vi'];

    /// 单行文字高度 — 标签为 12 px 字号（行高 17），两行即 34。
    const twoLabelLines = 34.0;

    for (final width in widths) {
      for (final locale in locales) {
        testWidgets('宽 $width · $locale — 两行延迟的标签、步进器与复位都完整可见', (tester) async {
          settings.setAudioDelayMs(120);
          settings.setSubtitleDelayMs(-1500);
          await pumpContent(tester, width: width, locale: locale);
          final l10n = AppLocalizations.of(
            tester.element(find.byType(AudioSettingsContent)),
          );
          final content = tester.getRect(find.byType(AudioSettingsContent));

          expect(tester.takeException(), isNull, reason: '不得有布局溢出');

          for (final label in [l10n.audioDelay, l10n.subtitleDelay]) {
            final labelHeight = tester.getSize(find.text(label)).height;
            expect(
              labelHeight,
              lessThanOrEqualTo(twoLabelLines),
              reason: '「$label」被挤成逐字换行（高 $labelHeight）',
            );
          }
          final audio = find.byType(AudioSettingsContent);
          for (final control in [
            ...find
                .descendant(of: audio, matching: find.byType(SpinControl))
                .evaluate(),
            ...find
                .descendant(of: audio, matching: find.byType(GlassButton))
                .evaluate(),
          ]) {
            final rect = tester.getRect(find.byWidget(control.widget));
            expect(
              content.contains(rect.topLeft) &&
                  content.contains(rect.bottomRight),
              isTrue,
              reason: '${control.widget.runtimeType} 越出内容区：$rect',
            );
            expect(
              find.byWidget(control.widget).hitTestable(),
              findsOneWidget,
              reason: '${control.widget.runtimeType} 必须可点击',
            );
          }
          // 复位在步进器右侧或下方，二者不重叠。
          final spin = tester.getRect(find.byType(SpinControl).first);
          final reset = tester.getRect(resetButton(l10n.audioDelayReset));
          expect(
            reset.left >= spin.right || reset.top >= spin.bottom,
            isTrue,
            reason: '复位按钮与步进器重叠：spin=$spin reset=$reset',
          );
        });
      }
    }

    testWidgets('常用宽度下标签保持单行，复位与步进器同行', (tester) async {
      // Ahem 测试字体下每个字形都是 12 px 方块，与 CJK 的真实宽度一致。
      await pumpAudio(tester, width: 400, locale: 'zh');
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AudioSettingsContent)),
      );

      for (final label in [l10n.audioDelay, l10n.subtitleDelay]) {
        expect(tester.getSize(find.text(label)).height, 17);
      }
      final spin = tester.getRect(find.byType(SpinControl).first);
      final reset = tester.getRect(resetButton(l10n.audioDelayReset));
      expect(reset.center.dy, closeTo(spin.center.dy, 0.5));
      expect(reset.left, greaterThanOrEqualTo(spin.right));
    });
  });
}
