import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/engine/media_state.dart';
import 'package:simple_player_flutter/kernel/utils/time_utils.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/player/player_video_controls.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_video_controls.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 测试自持的计数 position 源：FakeEngine 的 position 是裸 ValueNotifier，读不到
/// 监听器数；这里按挂摘的调用次数计数，用来断言悬停会话前后监听器数守恒。
class _TrackingIntNotifier extends ChangeNotifier
    implements ValueListenable<int> {
  _TrackingIntNotifier(this._value);

  int _value;
  int listenerCount = 0;

  @override
  int get value => _value;

  set value(int nextValue) {
    if (_value == nextValue) return;
    _value = nextValue;
    notifyListeners();
  }

  @override
  void addListener(VoidCallback listener) {
    listenerCount += 1;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listenerCount -= 1;
    super.removeListener(listener);
  }
}

/// 气泡在 overlay 里的定位 widget（find.byType(Positioned).last；进度条自己的
/// Positioned.fill 排在它前面）。
Finder _bubblePositioned() => find.byType(Positioned).last;

/// 气泡的水平偏移 —— 「跟手」的行为面观测量；取不到水平偏移说明拿到的不是气泡。
double _bubbleLeft(WidgetTester tester) {
  final left = tester.widget<Positioned>(_bubblePositioned()).left;
  if (left == null) {
    fail('the bubble must be positioned by a horizontal offset');
  }
  return left;
}

/// 只计数并转给 parent 的 Zone 规格：数出一段同步代码里创建的 Timer。
///
/// 转给 parent 才能让 FakeAsync 照常创建与触发 Timer；这里只旁路计数。
ZoneSpecification _countingTimers(VoidCallback onCount) => ZoneSpecification(
  createTimer: (self, parent, zone, duration, void Function() f) {
    onCount();
    return parent.createTimer(zone, duration, f);
  },
  createPeriodicTimer: (self, parent, zone, period, void Function(Timer) f) {
    onCount();
    return parent.createPeriodicTimer(zone, period, f);
  },
);

/// 视频中心风暴的外壳：生产 [PlayerVideoControls] 加项目 fake，1280 × 720，
/// 控制栏初值可见（同 progress_bar_data_chain_diagnosis_test 的 _controlsShell）。
Widget _stormShell({
  required FakeEngine engine,
  required FakeVideoControlsPort video,
  required ValueListenable<WindowMode> windowMode,
}) => MaterialApp(
  localizationsDelegates: l10nDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: SizedBox(
      width: 1280,
      height: 720,
      child: PlayerVideoControls(
        video: video,
        engine: engine,
        actions: const PlayerActions(),
        currentFileName: ValueNotifier<String>('storm.mp4'),
        windowMode: windowMode,
      ),
    ),
  ),
);

/// 进度条悬停高频开销回归锁。
///
/// 字面口径（SC-1）：同 x 悬停零通知，x 变化的悬停只走气泡链。能走行为面的
/// 观测量（气泡实例身份、气泡位置、painter 重绘信号、position 源监听器数）走
/// 行为面；只有字面口径要求的悬停通知数与重绘信号监听器数才经只读测试缝读取。
///
/// 另有视频中心悬停风暴回归锁（SC-2，用例 5）：Timer 创建数只有 Zone 拦截能
/// 数到——测试体跑在 FakeAsync 的 zone 里，悬停事件的派发同步发生在调用方
/// zone，所以在用例体内把派发段包进 [runZoned] 即可逐个计数。放法不能是
/// 「包住 testWidgets 的注册调用」：测试体由 test runner 从引擎所在 zone 分叉
/// 运行，注册时的分叉不是它的祖先，数不到（02-07 Task 1 可行性验证实测：
/// 包注册调用 = 0，用例体内 = 1）。
void main() {
  group('ProgressBar hover churn', () {
    late FakeEngine engine;

    setUp(() {
      engine = FakeEngine();
    });

    tearDown(() {
      engine.dispose();
    });

    Widget buildSubject({double width = 800, ValueListenable<int>? position}) {
      return MaterialApp(
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: width,
            height: 48,
            child: ProgressBar(
              position: position ?? engine.position,
              duration: engine.duration,
              onSeek: engine.seekTo,
            ),
          ),
        ),
      );
    }

    testWidgets('用例 1：同 x 悬停风暴零通知 —— 200 个 x 相同的悬停事件之后悬停通知数增量为 0，气泡不重建', (
      tester,
    ) async {
      engine.duration.value = 60000;
      await tester.pumpWidget(buildSubject());
      final rect = tester.getRect(find.byType(ProgressBar));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);

      // 落点：条宽四分之一处的竖向中线上。
      final point = rect.centerLeft + Offset(rect.width * 0.25, 0);
      await mouse.addPointer(location: point);
      await mouse.moveTo(point);

      // 进入并沉降：展开与淡入动画走完整程再推几帧。动画到位后还要等到时间
      // 严格超过时长才停，所以整程推两次、再补一帧。
      final settle = const Duration(
        milliseconds: Tokens.progressExpandDurationMs,
      );
      await tester.pump();
      await tester.pump(settle);
      await tester.pump(settle);
      await tester.pump();

      // 沉降之后记基线：悬停通知数与气泡的 Positioned 实例。
      final countBefore = hoverNotificationCountForTesting;
      final bubbleBefore = tester.widget<Positioned>(
        find.byType(Positioned).last,
      );

      // 同步派发 200 个 x 相同的悬停事件（帧间不推进）：100 个落在同一点，
      // 100 个只在命中区内纵向抖动 1 到 8 逻辑像素，x 保持不变。
      const samePointEvents = 100;
      const verticalJitterEvents = 100;
      const maxJitterPx = 8;
      for (var i = 0; i < samePointEvents; i++) {
        await mouse.moveTo(point);
      }
      for (var i = 0; i < verticalJitterEvents; i++) {
        await mouse.moveTo(Offset(point.dx, point.dy + 1 + i % maxJitterPx));
      }
      await tester.pump();

      expect(
        hoverNotificationCountForTesting - countBefore,
        0,
        reason: '同 x 悬停事件不得产生任何悬停通知',
      );
      expect(
        identical(
          bubbleBefore,
          tester.widget<Positioned>(find.byType(Positioned).last),
        ),
        isTrue,
        reason: '同 x 悬停事件不得重建气泡',
      );
      await mouse.removePointer();
    });

    testWidgets(
      '用例 2：x 变化的悬停让绘制链静默 —— 展开沉降后 200 个 x 各不相同的悬停事件，重绘信号数为 0；position tick 仍驱动重绘',
      (tester) async {
        engine.duration.value = 60000;
        await tester.pumpWidget(buildSubject());
        final rect = tester.getRect(find.byType(ProgressBar));
        final customPaint = tester.widget<CustomPaint>(
          find.descendant(
            of: find.byType(ProgressBar),
            matching: find.byType(CustomPaint),
          ),
        );
        final painter = customPaint.painter;
        if (painter == null) {
          fail('CustomPaint painter must be non-null');
        }

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        final start = rect.centerLeft + Offset(rect.width * 0.25, 0);
        await mouse.addPointer(location: start);
        await mouse.moveTo(start);

        // 进入并沉降：展开与淡入动画走完整程再推几帧（动画到位后还要等到时间
        // 严格超过时长才停，所以整程推两次、再补一帧），之后绘制链上不再有动画 tick。
        final settle = const Duration(
          milliseconds: Tokens.progressExpandDurationMs,
        );
        await tester.pump();
        await tester.pump(settle);
        await tester.pump(settle);
        await tester.pump();

        // 沉降之后才挂计数监听：只数悬停事件带来的重绘信号。
        // painter.addListener 转发到底层 repaint 信号源。
        var repaintCount = 0;
        void onRepaint() => repaintCount++;
        painter.addListener(onRepaint);
        addTearDown(() => painter.removeListener(onRepaint));
        final bubbleLeftBefore = _bubbleLeft(tester);

        // 200 个 x 各不相同的悬停事件：从条宽 25% 处起每步右移 1 逻辑像素，
        // 每个事件推进一帧。
        const sweepingEvents = 200;
        for (var i = 1; i <= sweepingEvents; i++) {
          await mouse.moveTo(Offset(start.dx + i, start.dy));
          await tester.pump();
        }

        // 行为面交叉验证：扫动期间气泡确实跟着指针右移（悬停事件真实送达、x 确实
        // 在变），所以下面的零不是「事件没送到」。
        expect(
          _bubbleLeft(tester),
          greaterThan(bubbleLeftBefore),
          reason: '扫动期间气泡必须跟着指针右移（悬停事件确实送达）',
        );
        expect(repaintCount, 0, reason: 'x 变化的悬停事件不得让绘制链重绘');

        // 正向对照：推进一次 position，重绘信号数必须增加，证明监听是通的。
        final repaintAfterSweep = repaintCount;
        engine.position.value = 1000;
        await tester.pump();
        expect(
          repaintCount - repaintAfterSweep,
          greaterThan(0),
          reason: 'position tick 必须仍驱动重绘（否则上面的零可能只是监听没接上）',
        );
        await mouse.removePointer();
      },
    );

    testWidgets(
      '用例 3：监听器守恒 —— 一次完整悬停会话（进入、同 x 风暴、扫动、离开、沉降）前后，重绘信号与 position 源的监听器数不变且为 1',
      (tester) async {
        final position = _TrackingIntNotifier(0);
        addTearDown(position.dispose);
        engine.duration.value = 60000;
        await tester.pumpWidget(buildSubject(position: position));
        final rect = tester.getRect(find.byType(ProgressBar));
        final customPaint = tester.widget<CustomPaint>(
          find.descendant(
            of: find.byType(ProgressBar),
            matching: find.byType(CustomPaint),
          ),
        );
        final painter = customPaint.painter;
        if (painter == null) {
          fail('CustomPaint painter must be non-null');
        }

        // 重绘信号的监听器数只能经只读测试缝读取（CustomPainter 不暴露 repaint）。
        int repaintListenerCount() {
          final count = repaintListenerCountForTesting(painter);
          if (count == null) {
            fail('the bar painter must expose its repaint listener count');
          }
          return count;
        }

        // 会话之前：重绘信号上只有 RenderCustomPaint 的常驻监听，position 源上
        // 只有进度条的 position tick 监听。
        final repaintBefore = repaintListenerCount();
        final positionBefore = position.listenerCount;

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        final point = rect.centerLeft + Offset(rect.width * 0.25, 0);
        final settle = const Duration(
          milliseconds: Tokens.progressExpandDurationMs,
        );

        // 进入并沉降。
        await mouse.addPointer(location: point);
        await mouse.moveTo(point);
        await tester.pump();
        await tester.pump(settle);
        await tester.pump(settle);
        await tester.pump();

        // 同 x 风暴：200 个 x 相同的悬停事件。
        const sameXEvents = 200;
        for (var i = 0; i < sameXEvents; i++) {
          await mouse.moveTo(point);
        }
        await tester.pump();

        // 扫动：200 步，每步右移 1 逻辑像素并推进一帧。
        const sweepingSteps = 200;
        for (var i = 1; i <= sweepingSteps; i++) {
          await mouse.moveTo(Offset(point.dx + i, point.dy));
          await tester.pump();
        }

        // 离开并沉降。
        await mouse.moveTo(Offset(rect.center.dx, rect.bottom + 100));
        await tester.pump();
        await tester.pump(settle);
        await tester.pump(settle);
        await tester.pump();
        await mouse.removePointer();

        // 会话之后：两个数都不变，且都仍是常驻的那 1 个。
        final repaintAfter = repaintListenerCount();
        final positionAfter = position.listenerCount;
        expect(repaintAfter, repaintBefore, reason: '悬停会话前后重绘信号的监听器数必须守恒');
        expect(repaintAfter, 1, reason: '重绘信号上的常驻监听器恰为 1 个（RenderCustomPaint）');
        expect(
          positionAfter,
          positionBefore,
          reason: '悬停会话前后 position 源的监听器数必须守恒',
        );
        expect(
          positionAfter,
          1,
          reason: 'position 源上的常驻监听器恰为 1 个（进度条的 position tick 监听）',
        );
      },
    );

    testWidgets('用例 4：气泡逐帧跟手 —— 整百分比与文字都不变的亚像素扫动里，每个落点气泡 left 严格右移、文字全程不变', (
      tester,
    ) async {
      // 一分钟的媒体、条宽 800 逻辑像素：从条宽 50% 处起每步右移条宽的
      // 0.0004（即 0.32 逻辑像素），12 个落点的整百分比都是 50、文字都是 00:30。
      const durationMs = 60000;
      const stepFraction = 0.0004;
      const landings = 11;
      engine.duration.value = durationMs;
      await tester.pumpWidget(buildSubject());
      final rect = tester.getRect(find.byType(ProgressBar));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);

      // 落点 k 的横坐标：rect.left + rect.width * (0.5 + 0.0004 * k)。
      Offset landing(int k) => Offset(
        rect.left + rect.width * (0.5 + stepFraction * k),
        rect.center.dy,
      );

      final bubbleText = find.descendant(
        of: _bubblePositioned(),
        matching: find.byType(Text),
      );

      // addPointer 只派发 PointerAddedEvent、不带悬停事件：先落在条宽 25% 处，
      // 随后移动到落点 0 的这一次才是本次会话的第一件悬停事件。
      await mouse.addPointer(
        location: rect.centerLeft + Offset(rect.width * 0.25, 0),
      );
      await mouse.moveTo(landing(0));
      await tester.pump();
      final settle = const Duration(
        milliseconds: Tokens.progressExpandDurationMs,
      );
      await tester.pump(settle);
      await tester.pump(settle);
      await tester.pump();

      // 落点 0：记基线。
      var previousLeft = _bubbleLeft(tester);
      expect(find.text('00:30'), findsOneWidget, reason: '落点 0 的气泡文字是 00:30');

      // 扫动：落点 1 到 11。文字不变而指针在动，气泡仍必须逐帧跟手。
      for (var k = 1; k <= landings; k++) {
        await mouse.moveTo(landing(k));
        await tester.pump();
        final left = _bubbleLeft(tester);
        expect(
          left,
          greaterThan(previousLeft),
          reason: '第 $k 次右移后气泡 left 须严格大于上一个落点（文字没变也要跟手）',
        );
        expect(
          find.text('00:30'),
          findsOneWidget,
          reason: '第 $k 次右移后气泡文字仍是 00:30',
        );
        previousLeft = left;
      }

      // 末次文字等于 formatMs(末点比例 × 时长)。
      final expectedFinalText = formatMs(
        ((0.5 + stepFraction * landings) * durationMs).round(),
      );
      expect(
        tester.widget<Text>(bubbleText).data,
        expectedFinalText,
        reason: '末次气泡文字等于末点比例对应的时刻',
      );
      expect(find.text(expectedFinalText), findsOneWidget);
      await mouse.removePointer();
    });
  });

  // 视频中心悬停风暴回归锁（SC-2）：只走生产外壳的公开行为。落点取视频中心，
  // 位于控制栏矩形之外，所以这一段风暴既不该排帧，也不该创建定时器。
  group('Video-center hover storm (production shell)', () {
    late FakeEngine engine;

    setUp(() {
      engine = FakeEngine()..state.value = MediaState.playing;
    });

    tearDown(() {
      engine.dispose();
    });

    testWidgets(
      '用例 5：视频中心悬停风暴零排帧零定时器 —— 控制栏可见时，向视频中心同步派发 200 次悬停事件，段内 Timer 创建数为 0，pump 前后均无待处理帧',
      (tester) async {
        final video = FakeVideoControlsPort();
        final windowMode = ValueNotifier<WindowMode>(WindowMode.windowed);
        addTearDown(video.dispose);
        addTearDown(windowMode.dispose);
        await tester.pumpWidget(
          _stormShell(engine: engine, video: video, windowMode: windowMode),
        );
        await tester.pump();

        // 落点：视频中心。它距底 360，远在控制栏矩形（距底 16 到 126）之外。
        final center = tester.getCenter(find.byType(PlayerVideoControls));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: center);
        await tester.pump();

        // 场景前提：控制栏可见（淡出完成后会关闭 hit test），外壳已沉降。
        expect(
          find.byType(ProgressBar).hitTestable(),
          findsOneWidget,
          reason: '风暴之前控制栏必须可见',
        );
        expect(
          tester.binding.hasScheduledFrame,
          isFalse,
          reason: '风暴之前外壳必须已沉降',
        );

        // 风暴：200 次悬停事件在同一个同步段内派发完（帧间不推进）。派发段包在
        // 计数 zone 里：悬停事件的派发同步发生在调用方 zone，段内创建的每个
        // Timer 都会被数到；推进一帧的 pump 留在段外，只数风暴本身。
        var timerCreations = 0;
        const stormEvents = 200;
        await runZoned(() async {
          for (var i = 0; i < stormEvents; i++) {
            await mouse.moveTo(center);
          }
        }, zoneSpecification: _countingTimers(() => timerCreations++));
        expect(timerCreations, 0, reason: '落在视频中心的悬停事件不得创建定时器');
        // pump 会消费已排的单帧，须先确认悬停本身没有请求这一帧。
        expect(
          tester.binding.hasScheduledFrame,
          isFalse,
          reason: '落在视频中心的悬停事件不得排帧',
        );
        await tester.pump();
        expect(
          tester.binding.hasScheduledFrame,
          isFalse,
          reason: '推进一帧后也不应遗留待处理帧',
        );
        await mouse.removePointer();
      },
    );
  });
}
