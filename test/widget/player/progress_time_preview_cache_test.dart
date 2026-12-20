import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';
import 'package:simple_player_flutter/ui/shared/secondary_surface.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 外壳照 test/ui/player/secondary_surfaces_layout_test.dart：保留原生路由与
/// 真实渲染几何，缩放可变；另带文字方向与继承行高，供环境变化用例（用例 3 到
/// 6）换参数后重新 pumpWidget —— 树形不变，各 State 保持同一实例。
///
/// 缩放与文字方向包在 MaterialApp 的 builder 里，位于根 Overlay 之上，对气泡
/// 的测量与绘制同时生效。继承行高必须包在 Scaffold 的 body 里：Scaffold 经
/// Material 给 body 设了主题的 bodyMedium（Material.build 里的
/// AnimatedDefaultTextStyle），放在 builder 里会被它顶掉，气泡的上下文读不到。
/// 三个参数都取自运行期变量，不构成 const 候选。
Widget _app(
  Widget child, {
  Locale locale = const Locale('en'),
  double scale = 2,
  TextDirection direction = TextDirection.ltr,
  double lineHeight = 1,
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: l10nDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: Directionality(
      textDirection: direction,
      child: child ?? const SizedBox.shrink(),
    ),
  ),
  home: Scaffold(
    body: DefaultTextStyle(
      style: TextStyle(height: lineHeight),
      child: child,
    ),
  ),
);

/// 固定条（同 test/ui/player/secondary_surfaces_layout_test.dart 的气泡用例）：
/// SizedBox(180 × 24) 包 ProgressBar，默认居中。onSeek 记进列表，悬停会话不该
/// 产生 seek。
///
/// [pinned] 为真时条固定在窗口左上（偏移见 [_pinnedLeft] / [_pinnedTop]）：用例
/// 4 要在同一次悬停会话内把逻辑窗口宽从 854 改到 400，居中的条会随窗口中心
/// 平移 227 逻辑像素（超过条宽 180），指针出条、气泡卸载、宿主 State 连同缓存
/// 一起销毁；固定偏移的条在两种窗宽下位置相同，指针仍在条内。
Widget _fixedBar(
  ValueListenable<int> position,
  ValueListenable<int> duration,
  List<int> seeks, {
  bool pinned = false,
}) {
  final bar = SizedBox(
    width: 180,
    height: 24,
    child: ProgressBar(
      position: position,
      duration: duration,
      onSeek: seeks.add,
    ),
  );
  if (!pinned) return Center(child: bar);
  return Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.only(left: _pinnedLeft, top: _pinnedTop),
      child: bar,
    ),
  );
}

/// 固定条在窗口里的左上偏移（仅用例 4 的 pinned 形态用）：条占 100–280 ×
/// 200–224；指针落在条宽 50% 处（x = 190）时 ×1 的气泡宽 136、left = 122，
/// 在 854 与 400 两种逻辑窗口宽下都完整落在窗口内。
const _pinnedLeft = 100.0;
const _pinnedTop = 200.0;

/// 环境变化用例（用例 3 到 6）的时长：指针落在条宽 50% 处时气泡文字是
/// [_longText] —— formatMs 是截断，1800000000000 ~/ 1000 ~/ 3600 = 500000。
const _longMs = 3600000000000;
const _longText = '500000:00:00';

/// 一次已进入并沉降的悬停会话。
typedef _HoverSession = ({TestGesture mouse, Rect bar, List<int> seeks});

/// 进度条的数据源（位置与时长）。环境变化用例（用例 3 到 6）要重新 pumpWidget
/// 同一棵树，必须由用例自己持有同一对 notifier、再交给 [_enterHover]；dispose
/// 在 [_sources] 里登记。
typedef _Sources = ({ValueNotifier<int> position, ValueNotifier<int> duration});

/// 新建一对数据源（位置从 0 起）并登记 dispose。
_Sources _sources(int durationMs) {
  final position = ValueNotifier<int>(0);
  final duration = ValueNotifier<int>(durationMs);
  addTearDown(position.dispose);
  addTearDown(duration.dispose);
  return (position: position, duration: duration);
}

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
/// 收尾），回到调用处再取基线。数据源不传时就地新建；环境变化用例传入自持的
/// [sources]，之后用同一对 notifier 重新 pumpWidget。
Future<_HoverSession> _enterHover(
  WidgetTester tester, {
  required int durationMs,
  required double entryFraction,
  double scale = 2,
  bool pinned = false,
  _Sources? sources,
}) async {
  final (:position, :duration) = sources ?? _sources(durationMs);
  final seeks = <int>[];
  await tester.pumpWidget(
    _app(_fixedBar(position, duration, seeks, pinned: pinned), scale: scale),
  );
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

/// 环境变化用例的重新 pump：同一对数据源、同一种条、同一形态的树，只换外壳参数
/// （缩放、文字方向、继承行高）。指针不动、会话不中断。
Future<void> _repump(
  WidgetTester tester, {
  required _Sources sources,
  required List<int> seeks,
  double scale = 2,
  TextDirection direction = TextDirection.ltr,
  double lineHeight = 1,
  bool pinned = false,
}) async {
  await tester.pumpWidget(
    _app(
      _fixedBar(sources.position, sources.duration, seeks, pinned: pinned),
      scale: scale,
      direction: direction,
      lineHeight: lineHeight,
    ),
  );
  // 第二帧收掉布局变化后排的帧后回调；缓存已命中，不会再产生测量。
  await tester.pump();
}

/// 结束会话并卸载，不留挂起的定时器。
Future<void> _leave(WidgetTester tester, TestGesture mouse) async {
  await mouse.removePointer();
  await tester.pumpWidget(const SizedBox.shrink());
}

/// 环境变化用例的逻辑窗口：854 × 480（同
/// test/ui/player/secondary_surfaces_layout_test.dart:365-368）。两个 reset 都
/// 登记 tearDown —— 用例 4 会在同一用例内二次赋值窗口宽。
void _window854(WidgetTester tester) {
  tester.view.physicalSize = const Size(854, 480);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// 气泡宿主的 State。私有类型的 State 点不到名字，取 ProgressBar 之下那个
/// OverlayPortal 的 State —— 气泡的 OverlayPortal 与宿主同生命周期。环境变化
/// 前后取到同一实例，证明气泡没有卸载重建：缓存随 State 销毁，重建后的「恰好
/// 测量一次」与失效后的「恰好重新测量一次」在计数上无法区分。
State<OverlayPortal> _portalState(WidgetTester tester) => tester.state(
  find.descendant(
    of: find.byType(ProgressBar),
    matching: find.byType(OverlayPortal),
  ),
);

/// 气泡盒（SecondarySurface 的全局矩形）—— 行为面观测量。
Rect _bubbleRect(WidgetTester tester) =>
    tester.getRect(find.byType(SecondarySurface));

/// 逐字形盒守卫（照 test/ui/player/secondary_surfaces_layout_test.dart:35-55）：
/// 气泡盒必须包住全部字形的绘制盒，而不只是保留了文字串；对照气泡自己的
/// SecondarySurface 矩形。
void _glyphsInsideBubble(WidgetTester tester, String text) {
  final bubble = _bubbleRect(tester);
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: find.text(text), matching: find.byType(RichText)),
  );
  expect(paragraph.didExceedMaxLines, isFalse);
  expect(paragraph.maxLines, isNull);
  expect(paragraph.overflow, isNot(TextOverflow.ellipsis));
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(
      baseOffset: 0,
      extentOffset: paragraph.text.toPlainText().length,
    ),
  );
  expect(boxes, isNotEmpty);
  for (final box in boxes) {
    final rect = box.toRect().shift(paragraph.localToGlobal(Offset.zero));
    expect(bubble.inflate(0.01).contains(rect.topLeft), isTrue);
    expect(bubble.inflate(0.01).contains(rect.bottomRight), isTrue);
  }
}

/// 气泡跟随可见滑块的上沿，不能因点击区域高度不同而漂移。
void _hoversAboveBar(WidgetTester tester) {
  final thumbTop = tester.getCenter(find.byType(ProgressBar)).dy - 6;
  expect(
    _bubbleRect(tester).bottom,
    moreOrLessEquals(thumbTop - Tokens.spXs, epsilon: 0.5),
    reason: '气泡下沿与 12px 滑块上沿相距 Tokens.spXs',
  );
}

/// 预览文字测量缓存的回归锁。用例 1、用例 2 钉字面口径 SC-1（文本不变的扫动
/// 零排版，文字变化时排版次数等于文字变化次数）；用例 3 到 6 是缓存失效回归
/// 锁：同一次悬停会话内文字缩放、窗口宽、继承行高、文字方向变化后恰好重新
/// 测量一次，且不返回过期尺寸。
///
/// 能走行为面的观测量（气泡位置、气泡宽高、气泡文字、字形盒）走行为面；只有
/// 字面口径与设计不变量要求的测量未命中数才经只读测试缝读取，且一律读差值。
/// 取数依据：formatMs 是截断（ms ~/ 1000，lib/kernel/utils/time_utils.dart:9），
/// 气泡文字来自 formatMs((fraction * widget.duration.value).round())。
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

    testWidgets(
      '用例 3：文字缩放变化后重新测量 —— 同一次悬停会话内 textScaler 从 ×1 换到 ×2，气泡随之变宽、字形盒守卫成立、下沿不动，测量未命中数增量为 1',
      (tester) async {
        // 行为锁：缩放对像素有可见影响 —— 文字变大，气泡必须跟着变宽；缓存若
        // 不随 textScaler 失效，气泡沿用窄尺寸、字形溢出气泡盒、下沿下移。断言
        // 走公开可观测的气泡几何与字形盒，只有「恰好重新测量一次」经只读测试缝
        // 读取。取数：flutter_test 的默认字体每个字形宽高等于字号，
        // Tokens.fontOverline = 10，[_longText] 是 12 个字形 —— ×1 时文字宽 120、
        // 气泡宽 136，×2 时 240 与 256。
        _window854(tester);
        final sources = _sources(_longMs);
        final session = await _enterHover(
          tester,
          durationMs: _longMs,
          entryFraction: 0.5,
          scale: 1,
          sources: sources,
        );
        final portalBefore = _portalState(tester);
        final narrow = _bubbleRect(tester);
        final missesBefore = previewMeasureMissCountForTesting;

        await _repump(tester, sources: sources, seeks: session.seeks, scale: 2);

        final wide = _bubbleRect(tester);
        expect(
          _portalState(tester),
          same(portalBefore),
          reason: '缩放经重新 pumpWidget 换入，气泡宿主的 State 是同一个实例',
        );
        expect(
          wide.width,
          greaterThan(narrow.width),
          reason: '文字缩放 ×2 后气泡随之变宽（缓存不得沿用 ×1 的窄尺寸）',
        );
        expect(find.text(_longText), findsOneWidget);
        _glyphsInsideBubble(tester, _longText);
        _hoversAboveBar(tester);
        expect(
          previewMeasureMissCountForTesting - missesBefore,
          1,
          reason: 'textScaler 变化后恰好重新测量一次',
        );
        expect(session.seeks, isEmpty, reason: '悬停会话不产生 seek');
        await _leave(tester, session.mouse);
      },
    );

    testWidgets(
      '用例 4：窗口宽变化后重新测量 —— 同一次悬停会话内逻辑窗口宽 854 → 400 → 854，气泡矩形与变化前完全一致、始终完整落在窗口内，两次的测量未命中数增量各为 1',
      (tester) async {
        // 设计不变量锁（不是行为锁）：时间字符串只含数字与冒号，限宽对像素没有
        // 可见影响 —— 窗口放宽窄后气泡矩形完全不变是预期。这条锁只经只读测试缝
        // 断言「恰好重新测量一次」，锁住缓存 key 含限宽这一设计不变量（审计
        // Step 4 的要求），不耦合缓存的内部结构。
        // 条固定在窗口左上（见 _fixedBar）：窗口放宽窄时条宽不变、指针仍在条内。
        _window854(tester);
        final sources = _sources(_longMs);
        final session = await _enterHover(
          tester,
          durationMs: _longMs,
          entryFraction: 0.5,
          scale: 1,
          pinned: true,
          sources: sources,
        );
        final portalBefore = _portalState(tester);
        final before = _bubbleRect(tester);
        final missesBefore = previewMeasureMissCountForTesting;

        // 放窄到 400：overlay 随新尺寸重排，新的限宽进入缓存 key。
        tester.view.physicalSize = const Size(400, 480);
        await tester.pump();
        await tester.pump();
        final narrowed = _bubbleRect(tester);
        final windowWidth =
            tester.view.physicalSize.width / tester.view.devicePixelRatio;
        expect(
          _portalState(tester),
          same(portalBefore),
          reason: '窗口放宽窄不中断悬停会话，气泡宿主的 State 是同一个实例',
        );
        expect(narrowed.left, greaterThanOrEqualTo(0));
        expect(narrowed.right, lessThanOrEqualTo(windowWidth));
        expect(find.text(_longText), findsOneWidget);
        _glyphsInsideBubble(tester, _longText);
        expect(
          previewMeasureMissCountForTesting - missesBefore,
          1,
          reason: '限宽变化后恰好重新测量一次',
        );

        // 放宽回 854：气泡矩形与变化前完全一致。
        tester.view.physicalSize = const Size(854, 480);
        await tester.pump();
        await tester.pump();
        expect(_portalState(tester), same(portalBefore));
        expect(_bubbleRect(tester), before, reason: '窗口放回 854 后气泡矩形与变化前完全一致');
        _glyphsInsideBubble(tester, _longText);
        expect(
          previewMeasureMissCountForTesting - missesBefore,
          2,
          reason: '两次窗口宽变化各重新测量一次',
        );
        expect(session.seeks, isEmpty, reason: '悬停会话不产生 seek');
        await _leave(tester, session.mouse);
      },
    );

    testWidgets(
      '用例 5：继承行高变化后重新测量 —— 同一次悬停会话内继承行高从 1.0 换到 2.0，气泡变高、字形盒守卫成立、下沿不动，测量未命中数增量为 1',
      (tester) async {
        // 行为锁：继承行高直接改变文字高。缓存若不随合并样式失效，_layout 拿
        // 偏小的文字高定 top，而气泡的实际高度跟着文字走 —— 下沿会压到条顶
        // 以下。取数：×1 时字高 10；行高 1.0 → 文字高 10、气泡高 18，行高 2.0
        // → 文字高 20、气泡高 28。
        _window854(tester);
        final sources = _sources(_longMs);
        final session = await _enterHover(
          tester,
          durationMs: _longMs,
          entryFraction: 0.5,
          scale: 1,
          sources: sources,
        );
        final portalBefore = _portalState(tester);
        final flat = _bubbleRect(tester);
        final missesBefore = previewMeasureMissCountForTesting;

        await _repump(
          tester,
          sources: sources,
          seeks: session.seeks,
          scale: 1,
          lineHeight: 2,
        );

        final tall = _bubbleRect(tester);
        expect(
          _portalState(tester),
          same(portalBefore),
          reason: '继承行高经重新 pumpWidget 换入，气泡宿主的 State 是同一个实例',
        );
        expect(tall.height, greaterThan(flat.height), reason: '继承行高 2.0 后气泡变高');
        expect(find.text(_longText), findsOneWidget);
        _glyphsInsideBubble(tester, _longText);
        _hoversAboveBar(tester);
        expect(
          previewMeasureMissCountForTesting - missesBefore,
          1,
          reason: '合并样式变化后恰好重新测量一次',
        );
        expect(session.seeks, isEmpty, reason: '悬停会话不产生 seek');
        await _leave(tester, session.mouse);
      },
    );

    testWidgets(
      '用例 6：文字方向变化后重新测量 —— 同一次悬停会话内 Directionality 从 ltr 换到 rtl，气泡的宽高不变、字形盒守卫成立，测量未命中数增量为 1',
      (tester) async {
        // 设计不变量锁（不是行为锁）：时间字符串只含数字与冒号，文字方向对像素
        // 没有可见影响 —— 气泡宽高不变是预期。这条锁只经只读测试缝断言「恰好
        // 重新测量一次」，锁住缓存 key 含 textDirection（TextPainter 的必需
        // 输入），不耦合缓存的内部结构。
        _window854(tester);
        final sources = _sources(_longMs);
        final session = await _enterHover(
          tester,
          durationMs: _longMs,
          entryFraction: 0.5,
          scale: 1,
          sources: sources,
        );
        final portalBefore = _portalState(tester);
        final ltr = _bubbleRect(tester);
        final missesBefore = previewMeasureMissCountForTesting;

        await _repump(
          tester,
          sources: sources,
          seeks: session.seeks,
          scale: 1,
          direction: TextDirection.rtl,
        );

        final rtl = _bubbleRect(tester);
        expect(
          _portalState(tester),
          same(portalBefore),
          reason: '文字方向经重新 pumpWidget 换入，气泡宿主的 State 是同一个实例',
        );
        expect(rtl.size, ltr.size, reason: '文字方向对像素没有可见影响：气泡宽高不变');
        expect(find.text(_longText), findsOneWidget);
        _glyphsInsideBubble(tester, _longText);
        expect(
          previewMeasureMissCountForTesting - missesBefore,
          1,
          reason: 'textDirection 变化后恰好重新测量一次',
        );
        expect(session.seeks, isEmpty, reason: '悬停会话不产生 seek');
        await _leave(tester, session.mouse);
      },
    );
  });
}
