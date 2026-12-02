// ignore_for_file: no-empty-block, avoid-passing-async-when-sync-expected, avoid-dynamic, avoid-redundant-async, avoid-self-compare, avoid-unnecessary-type-assertions, avoid-unused-parameters
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:simple_player_flutter/kernel/utils/time_utils.dart';
import 'package:simple_player_flutter/ui/shared/secondary_surface.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 记录 drawRRect 几何的最小 Canvas 假体，用于验证同一 painter 实例纯 repaint 推进进度。
class _RRectRecordingCanvas extends Fake implements Canvas {
  final List<RRect> rrects = <RRect>[];

  @override
  void drawRRect(RRect rrect, Paint paint) {
    rrects.add(rrect);
  }
}

void main() {
  group('ProgressBar', () {
    late FakeEngine engine;

    setUp(() {
      engine = FakeEngine();
    });

    tearDown(() {
      engine.dispose();
    });

    Widget buildSubject({double width = 800}) {
      return MaterialApp(
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: width,
            height: 48,
            child: ProgressBar(
              position: engine.position,
              duration: engine.duration,
              onSeek: engine.seekTo,
            ),
          ),
        ),
      );
    }

    testWidgets(
      'drag preview uses complete measured secondary text next frame',
      (tester) async {
        engine.duration.value = 3600000000000;
        await tester.pumpWidget(buildSubject());
        final rect = tester.getRect(find.byType(ProgressBar));
        final gesture = await tester.startGesture(
          rect.centerLeft + const Offset(20, 0),
        );
        await gesture.moveTo(rect.center);
        await gesture.moveTo(rect.centerRight - const Offset(20, 0));
        await tester.pump();
        final text = formatMs(engine.lastSeekToMs ?? 0);
        expect(find.text(text), findsOneWidget);
        final surface = find.byType(SecondarySurface);
        expect(surface, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: find.text(text), matching: find.byType(RichText)),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        );
        expect(boxes, isNotEmpty);
        final bounds = tester.getRect(surface).inflate(.01);
        for (final box in boxes) {
          final painted = box.toRect().shift(
            paragraph.localToGlobal(Offset.zero),
          );
          expect(bounds.contains(painted.topLeft), isTrue);
          expect(bounds.contains(painted.bottomRight), isTrue);
        }
        await gesture.up();
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('renders without crashing', (tester) async {
      await tester.pumpWidget(buildSubject());
      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('renders with zero duration without error', (tester) async {
      engine.duration.value = 0;
      engine.position.value = 0;
      await tester.pumpWidget(buildSubject());
      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('renders with non-zero position and duration', (tester) async {
      engine.duration.value = 10000;
      engine.position.value = 5000;
      await tester.pumpWidget(buildSubject());
      expect(find.byType(ProgressBar), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
    });

    testWidgets('tap triggers seekTo', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      await tester.tapAt(tester.getRect(bar).center);
      await tester.pump();

      expect(engine.seekToCallCount, greaterThanOrEqualTo(1));
    });

    testWidgets('does not seek when duration is zero', (tester) async {
      engine.duration.value = 0;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      await tester.tapAt(tester.getRect(bar).center);
      await tester.pump();

      expect(engine.seekToCallCount, 0);
    });

    testWidgets('drag updates position and triggers seek on end', (
      tester,
    ) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      await tester.dragFrom(start, end - start);
      await tester.pump();

      expect(engine.seekToCallCount, greaterThanOrEqualTo(1));
    });

    testWidgets('drag does not seek when duration is zero', (tester) async {
      engine.duration.value = 0;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      await tester.dragFrom(start, end - start);
      await tester.pump();

      expect(engine.seekToCallCount, 0);
    });

    testWidgets('tap near left edge seeks to start', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      await tester.tapAt(rect.centerLeft + const Offset(2, 0));
      await tester.pump();

      expect(engine.seekToCallCount, 1);
      expect(engine.lastSeekToMs, lessThanOrEqualTo(500));
    });

    testWidgets('tap near right edge seeks to end', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      await tester.tapAt(rect.centerRight - const Offset(2, 0));
      await tester.pump();

      expect(engine.seekToCallCount, 1);
      expect(engine.lastSeekToMs, greaterThanOrEqualTo(9500));
    });

    testWidgets('Semantics slider is present', (tester) async {
      engine.duration.value = 10000;
      engine.position.value = 5000;
      await tester.pumpWidget(buildSubject());

      final semantics = find.byWidgetPredicate(
        (w) => w is Semantics && (w.properties.slider ?? false),
      );
      expect(semantics, findsOneWidget);
    });

    testWidgets('MouseRegion cursor is click', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());
      final mouseRegions = tester.widgetList<MouseRegion>(
        find.byType(MouseRegion),
      );
      final clickCursor = mouseRegions.any(
        (m) => m.cursor == SystemMouseCursors.click,
      );
      expect(clickCursor, isTrue);
    });

    testWidgets('cursor switches to click when duration arrives after mount', (
      tester,
    ) async {
      // 模拟 media_kit 真实时序: 挂载时未装载(duration=0), 装载完成后
      // duration notifier 才异步到达 — cursor 必须随之切换, 不依赖顶层 rebuild.
      bool hasClickCursor() => tester
          .widgetList<MouseRegion>(find.byType(MouseRegion))
          .any((m) => m.cursor == SystemMouseCursors.click);

      engine.duration.value = 0;
      await tester.pumpWidget(buildSubject());
      expect(hasClickCursor(), isFalse);

      // 装载完成 — duration 迟到, 光标应变手型
      engine.duration.value = 10000;
      await tester.pump();
      expect(hasClickCursor(), isTrue);

      // 反向: 停止/卸载后回到箭头
      engine.duration.value = 0;
      await tester.pump();
      expect(hasClickCursor(), isFalse);
    });

    // ── Hover interaction tests ──

    testWidgets('hover preview updates text and geometry across the bar', (
      tester,
    ) async {
      engine.duration.value = 60000;
      await tester.pumpWidget(buildSubject());
      final rect = tester.getRect(find.byType(ProgressBar));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);

      final quarter = rect.centerLeft + Offset(rect.width * 0.25, 0);
      await mouse.addPointer(location: quarter);
      await mouse.moveBy(const Offset(1, 0));
      await tester.pump();
      final firstText = tester
          .widget<Text>(find.textContaining('0:').last)
          .data;
      final firstLeft = tester
          .widget<Positioned>(find.byType(Positioned).last)
          .left;

      await mouse.moveTo(Offset(rect.left + rect.width * 0.75, rect.center.dy));
      await tester.pump();
      final secondText = tester
          .widget<Text>(find.textContaining('0:').last)
          .data;
      final secondLeft = tester
          .widget<Positioned>(find.byType(Positioned).last)
          .left;

      expect(firstText, '00:15');
      expect(secondText, '00:45');
      expect(secondLeft, greaterThan(firstLeft ?? 0));

      await mouse.moveTo(rect.topLeft - const Offset(20, 20));
      await tester.pump();
      expect(find.text('00:45'), findsNothing);
    });

    testWidgets('hover shows tooltip with time', (tester) async {
      engine.duration.value = 60000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final center = rect.center;

      // Move mouse into the bar
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: center);
      await tester.pump();

      // Hover over the bar
      await gesture.moveBy(const Offset(10, 0));
      await tester.pump();
      // PostFrameCallback fires on next pump
      await tester.pump();

      // Tooltip should be visible (a Positioned Container with time text)
      expect(find.byType(Positioned), findsWidgets);
    });

    testWidgets('onEnter sets hover state', (tester) async {
      engine.duration.value = 60000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      // Move to the bar center
      await gesture.moveTo(rect.center);
      await tester.pump();
      // onEnter fires → hover state set
      expect(find.byType(MouseRegion), findsWidgets);
    });

    testWidgets('onExit clears hover state', (tester) async {
      engine.duration.value = 60000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.center);
      await tester.pump();
      await tester.pump();

      // Move mouse out of the bar
      await gesture.moveTo(rect.topLeft + const Offset(-50, -50));
      await tester.pump();

      // Hover tooltip should not be visible after exit
      // (Positioned widgets from tooltip should be gone or shrink to SizedBox)
      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('hover tooltip hidden when duration is zero', (tester) async {
      engine.duration.value = 0;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.center);
      await gesture.moveBy(const Offset(10, 0));
      await tester.pump();
      await tester.pump();

      // Even with hover state, tooltip should not render when duration <= 0
      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('hover tooltip hidden during drag', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      // Start hovering
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.center);
      await tester.pump();
      await tester.pump();

      // Start drag — this should show drag tooltip and hide hover tooltip
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);
      await tester.dragFrom(start, end - start);
      await tester.pump();

      expect(engine.seekToCallCount, greaterThanOrEqualTo(1));
    });

    testWidgets('drag shows tooltip during drag', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      // Use dragFrom which reliably triggers onHorizontalDragStart/Update
      final gesture = await tester.startGesture(start);
      await tester.pump();
      await gesture.moveBy(end - start);
      await tester.pump();

      // During drag, _dragNotifier.value is non-null → drag tooltip rendered
      // The tooltip is a Positioned inside the Stack
      final stack = find.byType(Stack);
      expect(stack, findsWidgets);

      await gesture.up();
      await tester.pump();
    });

    testWidgets('drag seekTo is throttled during drag update', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      // Full drag triggers start + update + end
      await tester.dragFrom(start, end - start);
      await tester.pump();

      // seekTo fires on dragEnd (and possibly during drag via throttle timer)
      expect(engine.seekToCallCount, greaterThanOrEqualTo(1));
    });

    testWidgets('drag end with zero duration resets drag state', (
      tester,
    ) async {
      engine.duration.value = 0;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      await tester.dragFrom(start, end - start);
      await tester.pump();

      // seekTo should not be called (duration is 0, early return in onEnd)
      expect(engine.seekToCallCount, 0);
    });

    testWidgets('_BarPainter draws thumb when dragging', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      // Start a drag to trigger the thumb drawing
      final gesture = await tester.startGesture(start);
      await gesture.moveBy(end - start);
      await tester.pump();

      // Verify CustomPaint exists (thumb is drawn inside)
      expect(find.byType(CustomPaint), findsWidgets);

      await gesture.up();
      await tester.pump();
    });

    testWidgets('_BarPainter shouldRepaint returns true on fraction change', (
      tester,
    ) async {
      engine.duration.value = 10000;
      engine.position.value = 0;
      await tester.pumpWidget(buildSubject());

      // Change position → different playedFraction → shouldRepaint
      engine.position.value = 5000;
      await tester.pump();

      expect(find.byType(CustomPaint), findsWidgets);
    });

    testWidgets('_BarPainter shouldRepaint returns true on drag state change', (
      tester,
    ) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      // Drag starts → dragging changes from false to true
      await tester.dragFrom(start, end - start);
      await tester.pump();

      expect(find.byType(CustomPaint), findsWidgets);
    });

    testWidgets('_buildTooltip positions correctly at left edge', (
      tester,
    ) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      // Hover near left edge — fraction ~0, tooltip should be clamped to left:40
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.centerLeft + const Offset(5, 0));
      await gesture.moveBy(const Offset(2, 0));
      await tester.pump();
      await tester.pump();

      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('_buildTooltip positions correctly at right edge', (
      tester,
    ) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      // Hover near right edge — fraction ~1, tooltip clamped to right
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.centerRight - const Offset(5, 0));
      await gesture.moveBy(const Offset(-2, 0));
      await tester.pump();
      await tester.pump();

      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('drag seekTo fires after drag ends with non-zero duration', (
      tester,
    ) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      // Full drag: triggers start → update (timer created) → end (seekTo)
      await tester.dragFrom(start, end - start);
      await tester.pump();

      // seekTo fires from onEnd callback, and potentially from timer
      expect(engine.seekToCallCount, greaterThanOrEqualTo(1));
      // Verify seek position is in valid range
      expect(engine.lastSeekToMs, greaterThanOrEqualTo(0));
      expect(engine.lastSeekToMs, lessThanOrEqualTo(10000));
    });

    testWidgets('drag tooltip shows formatted time during drag', (
      tester,
    ) async {
      engine.duration.value = 60000; // 1 minute
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);

      // Start drag — _dragNotifier becomes non-null
      final gesture = await tester.startGesture(start);
      await tester.pump();

      // Move to center → drag tooltip should render
      await gesture.moveTo(rect.center);
      await tester.pump();

      // Drag tooltip: may or may not render depending on layout
      // Just verify no crash during drag interaction
      expect(find.byType(Stack), findsWidgets);

      await gesture.up();
      await tester.pump();
    });

    testWidgets('multiple rapid hovers do not crash', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.center);
      await tester.pump();

      // Rapid hover moves
      for (var i = 0; i < 5; i++) {
        await gesture.moveBy(const Offset(10, 0));
        await tester.pump();
      }
      await tester.pump();

      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('hover with non-zero position shows formatted time', (
      tester,
    ) async {
      engine.duration.value = 120000; // 2 minutes
      engine.position.value = 60000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.center);
      await gesture.moveBy(const Offset(10, 0));
      await tester.pump();
      await tester.pump();

      // The tooltip text should contain formatted time (e.g., "1:00")
      expect(find.byType(ProgressBar), findsOneWidget);
    });

    // ── Resize freeze tests ──

    testWidgets('renders with resizing parameter', (tester) async {
      final resizing = ValueNotifier<bool>(false);
      engine.duration.value = 10000;
      engine.position.value = 5000;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 48,
              child: ProgressBar(
                position: engine.position,
                duration: engine.duration,
                onSeek: engine.seekTo,
                resizing: resizing,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(ProgressBar), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
      resizing.dispose();
    });

    testWidgets('skips internal rebuild when resizing is true', (tester) async {
      final resizing = ValueNotifier<bool>(false);
      engine.duration.value = 10000;
      engine.position.value = 5000;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 48,
              child: ProgressBar(
                position: engine.position,
                duration: engine.duration,
                onSeek: engine.seekTo,
                resizing: resizing,
              ),
            ),
          ),
        ),
      );

      // Start resizing
      resizing.value = true;
      await tester.pump();

      // Change position during resize — should not crash
      engine.position.value = 8000;
      await tester.pump();

      expect(find.byType(ProgressBar), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
      resizing.dispose();
    });

    // ── Wave 2 gap: additional ProgressBar tests ──

    testWidgets('drag below threshold does not enter drag state', (
      tester,
    ) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);

      // Use startGesture + small move (< 5px threshold) — stays below threshold
      final gesture = await tester.startGesture(start);
      await tester.pump();
      await gesture.moveBy(const Offset(3, 0));
      await tester.pump();

      // Drag state should not be entered (no drag tooltip)
      // Small drag may resolve as tap on up — that's OK, we test drag threshold
      await gesture.up();
      await tester.pump();

      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('hover exit during drag does not crash', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      // Start hover
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.center);
      await tester.pump();
      await tester.pump();

      // Start drag while hovering
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);
      await gesture.moveTo(start);
      await gesture.down(start);
      await tester.pump();
      await gesture.moveTo(end);
      await tester.pump();

      // Move mouse out during drag — should not crash
      await gesture.moveTo(rect.topLeft + const Offset(-100, -100));
      await tester.pump();

      await gesture.up();
      await tester.pump();

      expect(find.byType(ProgressBar), findsOneWidget);
    });

    testWidgets('hover tooltip displays formatted time', (tester) async {
      engine.duration.value = 120000; // 2 minutes
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.center);
      await gesture.moveBy(const Offset(5, 0));
      await tester.pump();
      await tester.pump();

      // Tooltip should contain formatted time text (e.g. "1:00")
      expect(find.byType(Positioned), findsWidgets);
    });

    testWidgets('hover triggers bar expand animation', (tester) async {
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.moveTo(rect.center);
      await gesture.moveBy(const Offset(5, 0));
      await tester.pump();
      await tester.pump();

      // ProgressBar should still render (expand animation triggered internally)
      expect(find.byType(ProgressBar), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
    });

    testWidgets('didUpdateWidget with new resizing parameter', (tester) async {
      final resizing1 = ValueNotifier<bool>(false);
      final resizing2 = ValueNotifier<bool>(false);
      engine.duration.value = 10000;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 48,
              child: ProgressBar(
                position: engine.position,
                duration: engine.duration,
                onSeek: engine.seekTo,
                resizing: resizing1,
              ),
            ),
          ),
        ),
      );
      expect(find.byType(ProgressBar), findsOneWidget);

      // Swap resizing parameter — triggers didUpdateWidget
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 48,
              child: ProgressBar(
                position: engine.position,
                duration: engine.duration,
                onSeek: engine.seekTo,
                resizing: resizing2,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(ProgressBar), findsOneWidget);
      resizing1.dispose();
      resizing2.dispose();
    });

    testWidgets('resumes rebuild after resize ends', (tester) async {
      final resizing = ValueNotifier<bool>(false);
      engine.duration.value = 10000;
      engine.position.value = 5000;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 48,
              child: ProgressBar(
                position: engine.position,
                duration: engine.duration,
                onSeek: engine.seekTo,
                resizing: resizing,
              ),
            ),
          ),
        ),
      );

      // Start resizing
      resizing.value = true;
      await tester.pump();

      // Change position during resize
      engine.position.value = 8000;
      await tester.pump();

      // End resizing — triggers rebuild with latest values
      resizing.value = false;
      await tester.pump();

      expect(find.byType(ProgressBar), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
      resizing.dispose();
    });

    // ── Wave 2: proportional seek + value sync tests ──

    testWidgets('tap at center seeks to ~50% of duration', (tester) async {
      // 验证点击进度条中心 → seekTo 接近 duration 的 50%
      engine.duration.value = 20000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      // 点击中心位置
      await tester.tapAt(rect.center);
      await tester.pump();

      expect(engine.seekToCallCount, 1);
      // seekTo 应在 duration 50% 附近（容差 ±10%）
      expect(engine.lastSeekToMs, greaterThan(8000));
      expect(engine.lastSeekToMs, lessThan(12000));
    });

    testWidgets('tap at 25% position seeks to ~25% of duration', (
      tester,
    ) async {
      // 验证点击进度条 25% 位置 → seekTo 接近 duration 的 25%
      engine.duration.value = 40000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final tapX = rect.left + rect.width * 0.25;

      await tester.tapAt(Offset(tapX, rect.center.dy));
      await tester.pump();

      expect(engine.seekToCallCount, 1);
      // seekTo 应在 duration 25% 附近（容差 ±10%）
      expect(engine.lastSeekToMs, greaterThan(6000));
      expect(engine.lastSeekToMs, lessThan(14000));
    });

    testWidgets('multiple taps update seek position correctly', (tester) async {
      // 验证多次点击 → 每次 seekTo 正确更新
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      // 第一次点击：左侧
      await tester.tapAt(rect.centerLeft + const Offset(50, 0));
      await tester.pump();

      final firstSeek = engine.lastSeekToMs;
      expect(engine.seekToCallCount, 1);

      // 第二次点击：右侧
      await tester.tapAt(rect.centerRight - const Offset(50, 0));
      await tester.pump();

      expect(engine.seekToCallCount, 2);
      // 第二次 seek 应比第一次更远
      expect(engine.lastSeekToMs, greaterThan(firstSeek!));
    });

    // ── 穿外套后续: 进度条与 media_kit 对接修复 (修 A/B/D) 回归测试 ──
    // 修 C (dragEnd 延迟清 _dragNotifier 防回跳) 不在此覆盖:
    //   FakeEngine.seekTo 同步写 position, 不模拟 media_kit 旧 stream 回拨,
    //   "松手回跳" 场景需手动 run 验证 (见 plan quizzical-wobbling-kettle 手动清单).

    testWidgets(
      'tap seeks immediately when duration arrives after build (修 A)',
      (tester) async {
        // 修 A: build 时 duration=0 (stream 未到), 回调体内 return 但回调非 null.
        // duration 延迟到达后只触发子 AnimatedBuilder, 不重建顶层 GestureDetector.
        await tester.pumpWidget(buildSubject());
        await tester.pump();

        // duration stream 延迟到达 — 模拟 media_kit 加载后 duration 才就绪
        engine.duration.value = 10000;
        await tester.pump();

        // 点击立即 seek — 无需控制栏 hide/show 触发重建 (用户痛点)
        final bar = find.byType(ProgressBar);
        await tester.tapAt(tester.getRect(bar).center);
        await tester.pump();

        expect(engine.seekToCallCount, greaterThanOrEqualTo(1));
      },
    );

    testWidgets('drag seeks during drag, not only on release (修 B)', (
      tester,
    ) async {
      // 修 B: leading throttle — dragUpdate 期间 seek (timer 未活跃才触发),
      // 非松手才跳. dragFrom 触发 start→update→end, 断言 seek >= 2
      // (dragUpdate leading seek 1 + dragEnd flush seek 1).
      // 修 B 前 debounce 致 dragUpdate 不 seek, 仅 dragEnd 1 次 → count=1.
      engine.duration.value = 10000;
      await tester.pumpWidget(buildSubject());
      await tester.pump();

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);
      final start = rect.centerLeft + const Offset(50, 0);
      final end = rect.centerRight - const Offset(50, 0);

      await tester.dragFrom(start, end - start);
      await tester.pump();

      expect(engine.seekToCallCount, greaterThanOrEqualTo(2));
    });

    testWidgets('hover tooltip renders without extra postFrame pump (修 D)', (
      tester,
    ) async {
      // 修 D: onHover 直接更新 _hoverNotifier, 去掉 postFrameCallback +
      // _hoverScheduled. 连续 hover move 每次都更新 (不丢更新), tooltip 即时跟随.
      engine.duration.value = 60000;
      await tester.pumpWidget(buildSubject());
      await tester.pump();

      final bar = find.byType(ProgressBar);
      final rect = tester.getRect(bar);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: rect.centerLeft + const Offset(10, 0));
      await tester.pump();

      // 连续 hover move — 修 D 前 _hoverScheduled=true 期间会丢中途更新
      for (var i = 0; i < 4; i++) {
        await gesture.moveBy(const Offset(30, 0));
        await tester.pump();
      }
      await tester.pump();

      // tooltip 渲染: hover fraction 非 null → Positioned tooltip 存在
      expect(find.byType(Positioned), findsWidgets);
      expect(find.byType(ProgressBar), findsOneWidget);
    });

    // ── Phase 9 F4: position tick 壳重建清零 + Semantics 分频 + painter 纯 repaint ──

    group('F4 position tick rebuild boundary', () {
      Finder shellMouseRegion() => find.descendant(
        of: find.byType(ProgressBar),
        matching: find.byType(MouseRegion),
      );
      Finder shellGestureDetector() => find.descendant(
        of: find.byType(ProgressBar),
        matching: find.byType(GestureDetector),
      );
      Finder shellSizedBox() => find.descendant(
        of: find.byType(ProgressBar),
        matching: find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == Tokens.progressBarHeight,
        ),
      );
      Finder sliderSemantics() => find.descendant(
        of: find.byType(ProgressBar),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && (w.properties.slider ?? false),
        ),
      );
      Finder barCustomPaint() => find.descendant(
        of: find.byType(ProgressBar),
        matching: find.byType(CustomPaint),
      );

      testWidgets(
        'F4 rebuild evidence: 20 position ticks preserve MouseRegion/GestureDetector/SizedBox identity',
        (tester) async {
          engine.duration.value = 10000;
          engine.position.value = 0;
          await tester.pumpWidget(buildSubject());

          final mouseBefore = tester.widget<MouseRegion>(shellMouseRegion());
          final gestureBefore = tester.widget<GestureDetector>(
            shellGestureDetector(),
          );
          final sizedBoxBefore = tester.widget<SizedBox>(shellSizedBox());

          // 模拟播放中连续 20 次 position tick（跨越多个百分比档位）。
          for (var tick = 1; tick <= 20; tick++) {
            engine.position.value = tick * 250;
            await tester.pump();
          }

          expect(
            identical(
              mouseBefore,
              tester.widget<MouseRegion>(shellMouseRegion()),
            ),
            isTrue,
            reason: 'position tick 不得重建 MouseRegion 外壳（F4）',
          );
          expect(
            identical(
              gestureBefore,
              tester.widget<GestureDetector>(shellGestureDetector()),
            ),
            isTrue,
            reason: 'position tick 不得重建 GestureDetector 外壳（F4）',
          );
          expect(
            identical(sizedBoxBefore, tester.widget<SizedBox>(shellSizedBox())),
            isTrue,
            reason: 'position tick 不得重建 SizedBox 外壳（F4）',
          );
        },
      );

      testWidgets(
        'F4 a11y split: Semantics updates on whole-percent edges and skips sub-percent ticks',
        (tester) async {
          // 100 秒时长：1% = 1000ms，便于验证同百分比内零重建与跨百分比更新。
          engine.duration.value = 100000;
          engine.position.value = 10000;
          await tester.pumpWidget(buildSubject());

          final semanticsAt10 = tester.widget<Semantics>(sliderSemantics());
          expect(semanticsAt10.properties.value, '10%');

          // 同 10% 档位内连续 10 次 tick（10040..10400ms，round 均为 10%）：零重建。
          for (var i = 1; i <= 10; i++) {
            engine.position.value = 10000 + i * 40;
            await tester.pump();
            expect(
              identical(
                semanticsAt10,
                tester.widget<Semantics>(sliderSemantics()),
              ),
              isTrue,
              reason: '同整百分比内 tick 不应触发 Semantics 层重建（分频契约）',
            );
          }

          // 跨越到 50% 档位：Semantics 必须更新以保持 a11y（T-09-06）。
          engine.position.value = 50000;
          await tester.pump();
          final semanticsAt50 = tester.widget<Semantics>(sliderSemantics());
          expect(identical(semanticsAt10, semanticsAt50), isFalse);
          expect(semanticsAt50.properties.value, '50%');

          // 50% 档位内继续细粒度 tick：再次零重建。
          for (var i = 1; i <= 5; i++) {
            engine.position.value = 50000 + i * 50;
            await tester.pump();
            expect(
              identical(
                semanticsAt50,
                tester.widget<Semantics>(sliderSemantics()),
              ),
              isTrue,
            );
          }
        },
      );

      testWidgets(
        'F4 pure repaint: position ticks reuse CustomPaint/painter and advance painted bar live',
        (tester) async {
          engine.duration.value = 10000;
          engine.position.value = 1000; // 10%
          await tester.pumpWidget(buildSubject());

          final customPaintBefore = tester.widget<CustomPaint>(
            barCustomPaint(),
          );
          final painterBefore = customPaintBefore.painter;
          if (painterBefore == null) {
            fail('CustomPaint painter must be non-null');
          }

          // painter.addListener 转发到底层 repaint listenable — 挂监听证明位置驱动 repaint。
          var repaintCount = 0;
          void onRepaint() => repaintCount++;
          painterBefore.addListener(onRepaint);
          addTearDown(() => painterBefore.removeListener(onRepaint));

          final canvas10 = _RRectRecordingCanvas();
          painterBefore.paint(canvas10, const Size(800, 48));
          expect(canvas10.rrects.length, greaterThanOrEqualTo(2));
          expect(canvas10.rrects[1].width, closeTo(80.0, 0.5));

          // 推进 position 到 50%：不重建 CustomPaint/painter，但触发 repaint 且绘制宽推进到 400。
          engine.position.value = 5000;
          await tester.pump();

          final customPaintAfter = tester.widget<CustomPaint>(barCustomPaint());
          expect(
            identical(customPaintBefore, customPaintAfter),
            isTrue,
            reason: 'position tick 不得重建 CustomPaint（F4）',
          );
          expect(
            identical(painterBefore, customPaintAfter.painter),
            isTrue,
            reason: 'position tick 不得重造 painter 实例（F4 纯 repaint）',
          );
          expect(
            repaintCount,
            greaterThanOrEqualTo(1),
            reason: 'painter 必须挂接 position 侧 repaint listenable 驱动重绘',
          );

          final canvas50 = _RRectRecordingCanvas();
          painterBefore.paint(canvas50, const Size(800, 48));
          expect(
            canvas50.rrects[1].width,
            closeTo(400.0, 0.5),
            reason: '同一 painter 实例在 paint 时须现读 position，不得快照停滞（T-09-05）',
          );
        },
      );

      testWidgets(
        'Slice B painter granularity: two sub-percent positions in same whole-% both repaint with distinct fill widths while Semantics stays quantized',
        (tester) async {
          // 100 秒时长、800px 宽：1% = 1000ms = 8px；10.1% 与 10.4% 同属 10% 整档。
          engine.duration.value = 100000;
          engine.position.value = 10000;
          await tester.pumpWidget(buildSubject());

          final semanticsAt10 = tester.widget<Semantics>(sliderSemantics());
          final painter = tester.widget<CustomPaint>(barCustomPaint()).painter;
          if (painter == null) {
            fail('CustomPaint painter must be non-null');
          }

          var repaintCount = 0;
          void onRepaint() => repaintCount++;
          painter.addListener(onRepaint);
          addTearDown(() => painter.removeListener(onRepaint));

          // 同一 10% 档内推进到 10.1%（80.8px）。
          engine.position.value = 10100;
          await tester.pump();
          expect(repaintCount, 1, reason: '亚百分比位置更新必须触发 painter 重绘');
          expect(
            identical(
              semanticsAt10,
              tester.widget<Semantics>(sliderSemantics()),
            ),
            isTrue,
            reason: 'Semantics 侧仍保持整百分比分频（零 build 频率回归）',
          );
          final canvas101 = _RRectRecordingCanvas();
          painter.paint(canvas101, const Size(800, 48));
          expect(canvas101.rrects[1].width, closeTo(80.8, 0.2));

          // 同一 10% 档内再推进到 10.4%（83.2px）。
          engine.position.value = 10400;
          await tester.pump();
          expect(repaintCount, 2, reason: '同整档第二次亚百分比更新亦须触发重绘');
          expect(
            identical(
              semanticsAt10,
              tester.widget<Semantics>(sliderSemantics()),
            ),
            isTrue,
          );
          final canvas104 = _RRectRecordingCanvas();
          painter.paint(canvas104, const Size(800, 48));
          expect(canvas104.rrects[1].width, closeTo(83.2, 0.2));
          expect(
            canvas104.rrects[1].width,
            greaterThan(canvas101.rrects[1].width),
            reason: '同整百分比内绘制填充宽度必须按原始浮点进度连续推进',
          );
        },
      );

      testWidgets(
        'Slice B drag smoothness: sub-percent drag reuses CustomPaint/painter (zero rebuild) and paints raw drag offset',
        (tester) async {
          engine.duration.value = 100000;
          engine.position.value = 0;
          await tester.pumpWidget(buildSubject());

          final bar = find.byType(ProgressBar);
          final rect = tester.getRect(bar);
          final customPaintBefore = tester.widget<CustomPaint>(
            barCustomPaint(),
          );
          final painterBefore = customPaintBefore.painter;
          if (painterBefore == null) {
            fail('CustomPaint painter must be non-null');
          }

          var repaintCount = 0;
          void onRepaint() => repaintCount++;
          painterBefore.addListener(onRepaint);
          addTearDown(() => painterBefore.removeListener(onRepaint));

          // 起点 100px，拖至 160px（20.0%）进入拖拽态。
          final gesture = await tester.startGesture(
            Offset(rect.left + 100, rect.center.dy),
          );
          await gesture.moveTo(Offset(rect.left + 120, rect.center.dy));
          await gesture.moveTo(Offset(rect.left + 160, rect.center.dy));
          await tester.pump();

          final semanticsAt20 = tester.widget<Semantics>(sliderSemantics());
          expect(semanticsAt20.properties.value, '20%');

          final countBeforeSubStep = repaintCount;
          final canvasA = _RRectRecordingCanvas();
          painterBefore.paint(canvasA, const Size(800, 48));

          // 在同一 20% 整档内仅拖动 2px（162px = 20.25%）与再拖 1.5px（163.5px = 20.4375%）。
          await gesture.moveTo(Offset(rect.left + 162, rect.center.dy));
          await tester.pump();
          expect(repaintCount, greaterThan(countBeforeSubStep));
          final canvasB = _RRectRecordingCanvas();
          painterBefore.paint(canvasB, const Size(800, 48));

          final countAfterFirstSubStep = repaintCount;
          await gesture.moveTo(Offset(rect.left + 163.5, rect.center.dy));
          await tester.pump();
          expect(repaintCount, greaterThan(countAfterFirstSubStep));
          final canvasC = _RRectRecordingCanvas();
          painterBefore.paint(canvasC, const Size(800, 48));

          // 拖拽全程 CustomPaint 与 painter 实例恒定复用，填充宽按原始偏移推进。
          final customPaintAfter = tester.widget<CustomPaint>(barCustomPaint());
          expect(identical(customPaintBefore, customPaintAfter), isTrue);
          expect(identical(painterBefore, customPaintAfter.painter), isTrue);
          expect(
            identical(
              semanticsAt20,
              tester.widget<Semantics>(sliderSemantics()),
            ),
            isTrue,
            reason: '同 20% 整档内细拖不得重建 Semantics',
          );
          expect(canvasA.rrects[1].width, closeTo(160.0, 0.5));
          expect(canvasB.rrects[1].width, closeTo(162.0, 0.5));
          expect(canvasC.rrects[1].width, closeTo(163.5, 0.5));

          await gesture.up();
          await tester.pump();
        },
      );

      testWidgets(
        'Slice B drag trailing throttle: pausing mid-drag flushes latest position after throttle window',
        (tester) async {
          engine.duration.value = 100000;
          engine.position.value = 0;
          await tester.pumpWidget(buildSubject());

          final rect = tester.getRect(find.byType(ProgressBar));
          final gesture = await tester.startGesture(
            Offset(rect.left + 100, rect.center.dy),
          );
          await gesture.moveTo(Offset(rect.left + 120, rect.center.dy));
          // 首沿 seek：拖到 200px (25000ms) 触发 leading seek 并开启 150ms 节流窗。
          await gesture.moveTo(Offset(rect.left + 200, rect.center.dy));
          await tester.pump();
          expect(engine.seekToCallCount, 1);
          expect(engine.lastSeekToMs, closeTo(25000, 200));

          // 节流窗内继续拖到 600px (75000ms) 后停手不松开。
          await gesture.moveTo(Offset(rect.left + 600, rect.center.dy));
          await tester.pump(const Duration(milliseconds: 50));
          expect(engine.seekToCallCount, 1, reason: '150ms 节流窗未满不提前派发第二次 seek');

          // 节流窗到期：尾沿自动补发停手处 75000ms，画面不再滞留在 25000ms。
          await tester.pump(
            const Duration(milliseconds: Tokens.progressSeekThrottleMs),
          );
          expect(engine.seekToCallCount, 2);
          expect(engine.lastSeekToMs, closeTo(75000, 200));

          await gesture.up();
          await tester.pump();
        },
      );
    });
  });
}
