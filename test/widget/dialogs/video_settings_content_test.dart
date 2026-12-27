// 视频页按字段订阅锁 — 改亮度不重建其余行、换服务后行跟随新服务、读屏值
// 以带符号数值开头。
//
// 装配照 audio_settings_content_test.dart：SharedPreferences 桩、FakeEngine、
// VideoProcessingService、AppSettingsService、l10nDelegates；等待一律用定时
// pump，不 pumpAndSettle。
//
// 锁的是什么（把视频页改回整列订阅、去掉服务重绑或改掉读屏值时变红）：
// - B8 翻转：20 次亮度变化（每 50 ms 一次）时页面、四个滑条行、滑条、
//   步进器与开关 build 0 次，只有亮度自己的读数更新 20 次（HEAD 上整列
//   重建：滑条行 80；探针 B8 另记步进器 40 / 开关 20）。
// - 按字段：外部改旋转时只有旋转行的步进器重建 1 次。
// - B7 翻转：服务实例换成 B 后行跟随 B（HEAD 上读数停在旧值）。
// - B9 翻转：亮度滑条的读屏值以带符号数值开头，视觉读数不变（HEAD 上
//   读屏为区间百分比）。
//
// 改过视频状态的用例结束前把 AppSettingsService 的落盘防抖冲掉：测试绑定
// 在用例体之后立刻断言没有挂起的定时器，早于任何 tearDown。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';
import 'package:simple_player_flutter/ui/shared/setting_slider_row.dart';
import 'package:simple_player_flutter/ui/shared/spin_control.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 计重建次数的 widget 类型 — 照探针 B8。
const _countedTypes = <Type>{
  VideoSettingsContent,
  SettingSliderRow,
  PlainSlider,
  SpinControl,
  Switch,
};

/// 按 widget 类型与指定元素统计 rebuild 次数（计数法照 slider_churn_test）。
class _RebuildCounter {
  final _byType = <Type, int>{};
  final _byElement = <Element, int>{};
  void Function(Element element, bool builtOnce)? _previous;

  int of(Type type) => _byType[type] ?? 0;

  int ofElement(Element element) => _byElement[element] ?? 0;

  void start([Set<Element> elements = const <Element>{}]) {
    _previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      _previous?.call(element, builtOnce);
      final type = element.widget.runtimeType;
      if (_countedTypes.contains(type)) {
        _byType[type] = (_byType[type] ?? 0) + 1;
      }
      if (elements.contains(element)) {
        _byElement[element] = (_byElement[element] ?? 0) + 1;
      }
    };
  }

  void stop() {
    debugOnRebuildDirtyWidget = _previous;
  }
}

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

  /// 定时 pump 代替 pumpAndSettle。
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// 把视频状态的落盘防抖（500 ms）冲掉，用例结束时不留挂起的定时器。
  Future<void> drainVideoWrites(WidgetTester tester) =>
      tester.pump(const Duration(milliseconds: 600));

  /// 挂上视频页（生产内容区大小 400×330）；不传即用本用例的服务。
  Widget host({VideoProcessingService? service, AppSettingsService? prefs}) =>
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              height: 330,
              child: VideoSettingsContent(
                videoProcessing: service ?? videoProcessing,
                settings: prefs ?? settings,
              ),
            ),
          ),
        ),
      );

  final rows = find.byType(SettingSliderRow);

  /// 读数 — 滑条行里跟随显示值重建的那个文本。
  Finder readoutIn(Finder row) => find.descendant(
    of: find.descendant(
      of: row,
      matching: find.byType(ValueListenableBuilder<double>),
    ),
    matching: find.byType(Text),
  );

  String readoutOf(WidgetTester tester, Finder row) =>
      tester.widget<Text>(readoutIn(row)).data!;

  group('VideoSettingsContent', () {
    testWidgets(
      '20 brightness changes rebuild no row and update only the brightness readout',
      (tester) async {
        await tester.pumpWidget(host());
        await settle(tester);
        final counter = _RebuildCounter();
        final brightnessReadout = tester.element(readoutIn(rows.first));
        final contrastReadout = tester.element(readoutIn(rows.at(1)));
        counter.start({brightnessReadout, contrastReadout});
        try {
          // 每 50 ms 一次、共 20 次的服务状态变化（限频预览的写入节奏）。
          for (var i = 1; i <= 20; i++) {
            videoProcessing.updateBrightness(i / 20 * 0.5);
            await tester.pump(const Duration(milliseconds: 50));
          }
        } finally {
          counter.stop();
        }
        expect(
          counter.of(SettingSliderRow),
          0,
          reason:
              'the whole column still rebuilds on every change '
              '(${counter.of(SettingSliderRow)} slider row builds)',
        );
        expect(counter.of(VideoSettingsContent), 0);
        expect(counter.of(PlainSlider), 0);
        expect(counter.of(SpinControl), 0);
        expect(counter.of(Switch), 0);
        expect(counter.ofElement(contrastReadout), 0);
        expect(
          counter.ofElement(brightnessReadout),
          20,
          reason: 'the brightness readout did not follow every change',
        );
        expect(readoutOf(tester, rows.first), '50');
        await drainVideoWrites(tester);
      },
    );

    testWidgets('a rotation change rebuilds only the rotation spin control', (
      tester,
    ) async {
      await tester.pumpWidget(host());
      await settle(tester);
      final spins = find.byType(SpinControl);
      expect(spins, findsNWidgets(2));
      final counter = _RebuildCounter();
      final rotationSpin = tester.element(spins.first);
      final aspectSpin = tester.element(spins.last);
      counter.start({rotationSpin, aspectSpin});
      try {
        videoProcessing.updateRotation(90);
        await tester.pump();
      } finally {
        counter.stop();
      }
      expect(counter.ofElement(rotationSpin), 1);
      expect(counter.ofElement(aspectSpin), 0);
      expect(counter.of(SettingSliderRow), 0);
      expect(counter.of(Switch), 0);
      expect(counter.of(VideoSettingsContent), 0);
      expect(
        find.descendant(of: spins.first, matching: find.text('90°')),
        findsOneWidget,
        reason: 'the rotation spin control does not show the new value',
      );
      await drainVideoWrites(tester);
    });

    testWidgets('第 49 ms 关窗会在快照前提交最新步进，重新加载仍为末值', (tester) async {
      await settings.initialize();
      await tester.pumpWidget(host());
      await settle(tester);
      final slider = tester.widget<PlainSlider>(find.byType(PlainSlider).first);
      slider.onChanged!(.01);
      slider.onChanged!(.02);
      await tester.pump(const Duration(milliseconds: 49));
      expect(videoProcessing.state.value.brightness, .01);
      await settings.flushForExit();
      final reloaded = await AppSettingsStore().load();
      await drainVideoWrites(tester);
      expect(reloaded.video.brightness, .02);
    });

    testWidgets('换绑到亮度相同的新服务时废弃旧服务待发值', (tester) async {
      final otherEngine = FakeEngine();
      final other = VideoProcessingService(otherEngine);
      addTearDown(otherEngine.dispose);
      addTearDown(other.dispose);
      other.updateBrightness(.01);
      await tester.pumpWidget(host());
      await settle(tester);
      final slider = tester.widget<PlainSlider>(find.byType(PlainSlider).first);
      slider.onChanged!(.01);
      slider.onChanged!(.02);
      expect(videoProcessing.state.value.brightness, .01);
      await tester.pumpWidget(host(service: other));
      await tester.pump(const Duration(milliseconds: 60));
      expect(other.state.value.brightness, .01);
      expect(readoutOf(tester, rows.first), '1');
      expect(engine.setVideoEffectCallCount, 1);
      expect(otherEngine.setVideoEffectCallCount, 1);
      await drainVideoWrites(tester);
    });

    testWidgets(
      'rows follow the new service after the service instance is swapped',
      (tester) async {
        await tester.pumpWidget(host());
        await settle(tester);
        final engineB = FakeEngine();
        final videoB = VideoProcessingService(engineB);
        final settingsB = AppSettingsService(
          engine: engineB,
          videoProcessing: videoB,
          store: AppSettingsStore(),
        );
        addTearDown(settingsB.dispose);
        addTearDown(videoB.dispose);
        addTearDown(engineB.dispose);

        await tester.pumpWidget(host(service: videoB, prefs: settingsB));
        await settle(tester);

        videoB.updateBrightness(0.5);
        videoB.updateRotation(90);
        await tester.pump();
        expect(
          readoutOf(tester, rows.first),
          '50',
          reason: 'the brightness row still reads the old service',
        );
        expect(
          find.descendant(
            of: find.byType(SpinControl).first,
            matching: find.text('90°'),
          ),
          findsOneWidget,
          reason: 'the rotation row still reads the old service',
        );
        await drainVideoWrites(tester);
      },
    );

    testWidgets(
      'the brightness slider announces signed values while the readout stays unsigned',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(host());
        await settle(tester);
        final slider = find.descendant(
          of: rows.first,
          matching: find.byType(PlainSlider),
        );
        var data = tester.getSemantics(slider).getSemanticsData();

        videoProcessing.updateBrightness(0.37);
        await tester.pump();
        data = tester.getSemantics(slider).getSemanticsData();
        expect(data.label, '亮度');
        expect(data.value, '+37，高于中性');
        expect(data.increasedValue, '+38，高于中性');
        expect(data.decreasedValue, '+36，高于中性');
        expect(readoutOf(tester, rows.first), '37');

        // 同一百分比格内的变化：读屏值仍是该格的带符号数值与状态词，视觉读数不变。
        videoProcessing.updateBrightness(0.374);
        await tester.pump();
        data = tester.getSemantics(slider).getSemanticsData();
        expect(data.value, '+37，高于中性');
        expect(readoutOf(tester, rows.first), '37');

        videoProcessing.updateBrightness(0);
        await tester.pump();
        data = tester.getSemantics(slider).getSemanticsData();
        expect(data.value, '0，中性');
        expect(readoutOf(tester, rows.first), '0');

        videoProcessing.updateBrightness(-0.5);
        await tester.pump();
        data = tester.getSemantics(slider).getSemanticsData();
        expect(data.value, '-50，低于中性');
        expect(readoutOf(tester, rows.first), '-50');
        handle.dispose();
        await drainVideoWrites(tester);
      },
    );
  });
}
