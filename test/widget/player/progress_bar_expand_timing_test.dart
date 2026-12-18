import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 记录 drawRRect 几何的最小 Canvas 假体：`rrects[0]` 是轨道矩形，
/// 它的高度就是 painter 现读的展开高度（画笔参数不被读取）。
class _RRectRecordingCanvas extends Fake implements Canvas {
  final List<RRect> rrects = <RRect>[];

  @override
  void drawRRect(RRect rrect, Paint _) {
    rrects.add(rrect);
  }
}

/// 展开高度与时序回归锁 —— 「不加边沿信号」这一设计的护栏。
///
/// 悬停边沿对条形像素的全部作用都经高度展开动画传导：进入时边沿写入点
/// 起播，动画逐帧驱动绘制合并源，轨道从 [Tokens.progressBarThickness]
/// 长到 [Tokens.progressBarThicknessDrag]；离开时回落。绘制合并源一旦
/// 失去这条链，展开就不再逐帧重绘；进入不再起播、或时长被改动，
/// 这里的时序断言会各自变红。
void main() {
  testWidgets('展开高度与时序护栏：悬停进入后轨道按令牌时长从起始厚度展开到拖拽厚度并逐帧重绘，离开后回落', (tester) async {
    final engine = FakeEngine();
    addTearDown(engine.dispose);

    engine.duration.value = 60000;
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
            ),
          ),
        ),
      ),
    );

    final bar = find.byType(ProgressBar);
    final rect = tester.getRect(bar);
    final customPaint = tester.widget<CustomPaint>(
      find.descendant(of: bar, matching: find.byType(CustomPaint)),
    );
    final painter = customPaint.painter;
    if (painter == null) {
      fail('CustomPaint painter must be non-null');
    }

    // painter.addListener 转发到底层 repaint 信号源：数展开动画带来的重绘。
    var repaintCount = 0;
    void onRepaint() => repaintCount++;
    painter.addListener(onRepaint);
    addTearDown(() => painter.removeListener(onRepaint));

    double trackHeight() {
      final canvas = _RRectRecordingCanvas();
      painter.paint(canvas, rect.size);
      return canvas.rrects[0].height;
    }

    final expandDuration = const Duration(
      milliseconds: Tokens.progressExpandDurationMs,
    );
    // 后半程取「整程减去前半程」而不是再取一次整除的半程：
    // 令牌时长为奇数时两次整除相加会少一毫秒，收尾帧就落不到整程。
    final firstHalf = const Duration(
      milliseconds: Tokens.progressExpandDurationMs ~/ 2,
    );
    final secondHalf = expandDuration - firstHalf;

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(
      location: rect.centerLeft + Offset(rect.width * 0.25, 0),
    );
    await mouse.moveBy(const Offset(1, 0));

    // 进入后的第一帧：展开动画刚起播（首拍 elapsed 为 0），轨道仍是起始厚度。
    await tester.pump();
    expect(
      trackHeight(),
      closeTo(Tokens.progressBarThickness, 0.01),
      reason: '悬停进入后的第一帧，轨道高须等于起始厚度',
    );
    // 进入与随后的悬停事件本身就会通知绘制合并源：进入后的第一帧之后才记基线，
    // 只数展开动画带来的那一段。
    final repaintBaseline = repaintCount;

    // 展开中途：严格大于起始厚度（进入确实起播了），且小于拖拽厚度（尚未收尾）。
    await tester.pump(firstHalf);
    final midHeight = trackHeight();
    expect(
      midHeight,
      greaterThan(Tokens.progressBarThickness),
      reason: '展开中途轨道高须严格大于起始厚度',
    );
    expect(
      midHeight,
      lessThan(Tokens.progressBarThicknessDrag),
      reason: '展开中途轨道高须小于拖拽厚度',
    );

    // 整程：等于拖拽厚度。容差收到 0.01，时长被拉长时这一刻读不到收尾值。
    await tester.pump(secondHalf);
    final endHeight = trackHeight();
    expect(
      endHeight,
      closeTo(Tokens.progressBarThicknessDrag, 0.01),
      reason: 'Tokens.progressExpandDurationMs 之后轨道高须等于拖拽厚度',
    );

    // 展开期间逐帧重绘：从进入后的第一帧之后到收尾值那一帧为止，
    // 绘制合并源须经高度动画逐拍发出重绘信号（半程一拍、收尾一拍）。
    expect(
      repaintCount - repaintBaseline,
      greaterThanOrEqualTo(2),
      reason: '展开期间须经高度展开动画逐帧重绘',
    );

    // 离开并沉降：回到起始厚度（离开后的第一拍仍是首拍，再推进整程才收尾）。
    await mouse.moveTo(Offset(rect.center.dx, rect.bottom + 100));
    await tester.pump();
    await tester.pump(expandDuration);
    expect(
      trackHeight(),
      closeTo(Tokens.progressBarThickness, 0.01),
      reason: '离开并沉降 Tokens.progressExpandDurationMs 后轨道高须回到起始厚度',
    );
    // 回落到位后动画还要等到时间严格超过时长才停；再推进一段让 ticker 收尾。
    await tester.pump(firstHalf);
    await mouse.removePointer();
  });
}
