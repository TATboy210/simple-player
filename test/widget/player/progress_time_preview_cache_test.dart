import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 外壳照 test/ui/player/secondary_surfaces_layout_test.dart：保留原生路由与
/// 真实渲染几何，缩放可变。
Widget _app(
  Widget child, {
  Locale locale = const Locale('en'),
  double scale = 2,
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: l10nDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child ?? const SizedBox.shrink(),
  ),
  home: Scaffold(body: child),
);

/// 固定条（同 test/ui/player/secondary_surfaces_layout_test.dart 的气泡用例）：
/// Center 里 SizedBox(180 × 24) 包 ProgressBar。onSeek 记进列表，悬停会话
/// 不该产生 seek。
Widget _fixedBar(
  ValueListenable<int> position,
  ValueListenable<int> duration,
  List<int> seeks,
) => Center(
  child: SizedBox(
    width: 180,
    height: 24,
    child: ProgressBar(
      position: position,
      duration: duration,
      onSeek: seeks.add,
    ),
  ),
);

/// 一次已进入并沉降的悬停会话。
typedef _HoverSession = ({TestGesture mouse, Rect bar, List<int> seeks});

/// 气泡在 overlay 里的定位 widget（find.byType(Positioned).last；进度条自己的
/// Positioned.fill 排在它前面）。
Finder _bubblePositioned() => find.byType(Positioned).last;

/// 气泡的水平偏移与宽度 —— 行为面观测量；取不到说明拿到的不是气泡。
({double left, double width}) _bubbleBox(WidgetTester tester) {
  final positioned = tester.widget<Positioned>(_bubblePositioned());
  final left = positioned.left;
  final width = positioned.width;
  if (left == null || width == null) {
    fail('the bubble must be positioned by a horizontal offset and sized');
  }
  return (left: left, width: width);
}

/// 进入悬停会话：addPointer 只派发 PointerAddedEvent、不带悬停事件——先落在
/// 条宽 25% 处，随后落到 [entryFraction] 的这一次移动才是本次会话的第一件
/// 悬停事件。之后以正时长推进两帧让展开与淡入沉降（零时长 pump 不能让动画
/// 收尾），回到调用处再取基线。
Future<_HoverSession> _enterHover(
  WidgetTester tester, {
  required int durationMs,
  required double entryFraction,
}) async {
  final position = ValueNotifier<int>(0);
  final duration = ValueNotifier<int>(durationMs);
  final seeks = <int>[];
  addTearDown(position.dispose);
  addTearDown(duration.dispose);
  await tester.pumpWidget(_app(_fixedBar(position, duration, seeks)));
  final bar = tester.getRect(find.byType(ProgressBar));
  expect(bar.size, const Size(180, 24), reason: '取数依据按条宽 180 逻辑像素成立');
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(
    location: Offset(bar.left + bar.width * 0.25, bar.center.dy),
  );
  await mouse.moveTo(
    Offset(bar.left + bar.width * entryFraction, bar.center.dy),
  );
  await tester.pump();
  final settle = const Duration(milliseconds: Tokens.progressExpandDurationMs);
  await tester.pump(settle);
  await tester.pump(settle);
  await tester.pump();
  return (mouse: mouse, bar: bar, seeks: seeks);
}

/// 结束会话并卸载，不留挂起的定时器。
Future<void> _leave(WidgetTester tester, TestGesture mouse) async {
  await mouse.removePointer();
  await tester.pumpWidget(const SizedBox.shrink());
}

/// 预览文字测量缓存的回归锁（字面口径 SC-1：文本不变的扫动零排版，文字
/// 变化时排版次数等于文字变化次数）。
///
/// 能走行为面的观测量（气泡位置、气泡宽度、气泡文字）走行为面；只有字面
/// 口径要求的测量未命中数才经只读测试缝读取，且一律读差值。取数依据：
/// formatMs 是截断（ms ~/ 1000，lib/kernel/utils/time_utils.dart:9），气泡
/// 文字来自 formatMs((fraction * widget.duration.value).round())。
void main() {
  group('ProgressTimePreview measurement cache', () {
    testWidgets(
      '用例 1：文本不变的亚像素扫动零排版且仍逐帧跟手 —— 沉降后 200 步每步右移 0.001 逻辑像素，测量未命中数增量为 0，气泡 left 每步严格递增',
      (tester) async {
        // 时长 60000 毫秒、条宽 180 逻辑像素：每像素约 333 毫秒，200 步共
        // 0.2 像素、约 67 毫秒。起点取条宽的 50.5% 处（30300 毫秒），离前后
        // 两个秒边界都不少于 300 毫秒，所以全程恒为 00:30 —— 排版输入
        // （文字、样式、缩放、方向、限宽）从头到尾没有变，变的只有锚点。
        const durationMs = 60000;
        const origin = 0.505;
        const stepPx = 0.001;
        const steps = 200;
        final (:mouse, :bar, :seeks) = await _enterHover(
          tester,
          durationMs: durationMs,
          entryFraction: origin,
        );

        // 落点 k 的横坐标：条宽 50.5% 处起每步右移 0.001 逻辑像素。
        double landingX(int k) => bar.left + bar.width * origin + stepPx * k;

        // 起点落点 0：缓存已预热、动画已沉降，记基线。
        final missesBefore = previewMeasureMissCountForTesting;
        final leftAtStart = _bubbleBox(tester).left;
        expect(find.text('00:30'), findsOneWidget, reason: '起点的气泡文字是 00:30');

        // 扫动：落点 1 到 200，每步推进一帧。
        final lefts = <double>[];
        for (var k = 1; k <= steps; k++) {
          await mouse.moveTo(Offset(landingX(k), bar.center.dy));
          await tester.pump();
          lefts.add(_bubbleBox(tester).left);
        }

        expect(find.text('00:30'), findsOneWidget, reason: '终点的气泡文字是 00:30');
        expect(
          previewMeasureMissCountForTesting - missesBefore,
          0,
          reason: '排版输入全程不变：200 步扫动期间零排版',
        );
        var previousLeft = leftAtStart;
        for (var k = 0; k < lefts.length; k++) {
          expect(
            lefts[k],
            greaterThan(previousLeft),
            reason: '第 ${k + 1} 步右移后气泡 left 须严格大于上一步（文字没变也要跟手）',
          );
          previousLeft = lefts[k];
        }
        expect(seeks, isEmpty, reason: '悬停会话不产生 seek');
        await _leave(tester, mouse);
      },
    );

    testWidgets('用例 2：文字变化时重新测量 —— 未命中数增量等于文字变化次数 4，回到出现过的文字时气泡宽度与首次一致', (
      tester,
    ) async {
      // 时长 7200000 毫秒、条宽 180 逻辑像素：每像素 40000 毫秒，1 秒只有
      // 0.025 像素；10%、50%、90% 三处分别落在 720000、3600000、6480000
      // 毫秒的整秒上（12:00、1:00:00、1:48:00），微动 0.001 像素即 40
      // 毫秒，文字不变。flutter_test 的默认字体每个字形宽高等于字号，
      // 12:00 是 5 个字形、1:00:00 是 7 个字形，所以后者的气泡更宽。
      const durationMs = 7200000;
      const nudge = Offset(0.001, 0);
      final (:mouse, :bar, :seeks) = await _enterHover(
        tester,
        durationMs: durationMs,
        entryFraction: 0.1,
      );

      Offset at(double fraction) =>
          Offset(bar.left + bar.width * fraction, bar.center.dy);

      // 起点落点 10%：缓存已预热、动画已沉降，记基线。
      final missesBefore = previewMeasureMissCountForTesting;
      expect(find.text('12:00'), findsOneWidget, reason: '起点的气泡文字是 12:00');
      final widthOfNoonFirst = _bubbleBox(tester).width;

      // 50%：1:00:00。
      await mouse.moveTo(at(0.5));
      await tester.pump();
      expect(find.text('1:00:00'), findsOneWidget);
      final widthOfHourFirst = _bubbleBox(tester).width;

      // 同文字微动。
      await mouse.moveTo(at(0.5) + nudge);
      await tester.pump();
      expect(find.text('1:00:00'), findsOneWidget, reason: '微动后文字不变');

      // 90%：1:48:00。
      await mouse.moveTo(at(0.9));
      await tester.pump();
      expect(find.text('1:48:00'), findsOneWidget);

      // 同文字微动。
      await mouse.moveTo(at(0.9) + nudge);
      await tester.pump();
      expect(find.text('1:48:00'), findsOneWidget, reason: '微动后文字不变');

      // 10%：12:00 —— 单条缓存回到出现过的文字要重新测量，宽高与首次一致。
      await mouse.moveTo(at(0.1));
      await tester.pump();
      expect(find.text('12:00'), findsOneWidget);
      final widthOfNoonAgain = _bubbleBox(tester).width;

      // 50%：1:00:00。
      await mouse.moveTo(at(0.5));
      await tester.pump();
      expect(find.text('1:00:00'), findsOneWidget);
      final widthOfHourAgain = _bubbleBox(tester).width;

      // 宽度在前：缓存若返回过期尺寸，气泡宽度就不再随文字变化。
      expect(
        widthOfHourFirst,
        greaterThan(widthOfNoonFirst),
        reason: '1:00:00 的气泡比 12:00 的宽',
      );
      expect(
        widthOfNoonAgain,
        widthOfNoonFirst,
        reason: '回到 12:00 时重新测得的宽度与首次一致',
      );
      expect(
        widthOfHourAgain,
        widthOfHourFirst,
        reason: '回到 1:00:00 时重新测得的宽度与首次一致',
      );
      expect(
        previewMeasureMissCountForTesting - missesBefore,
        4,
        reason: '文字每变化一次恰好重新测量一次；两处同文字微动不排版',
      );
      expect(seeks, isEmpty, reason: '悬停会话不产生 seek');
      await _leave(tester, mouse);
    });
  });
}
