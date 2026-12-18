import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 进度条悬停高频开销回归锁。
///
/// 字面口径（SC-1）：同 x 悬停零通知。能走行为面的观测量（气泡实例身份）走
/// 行为面；只有字面口径要求的悬停通知数才经只读测试缝读取。
void main() {
  group('ProgressBar hover churn', () {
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
  });
}
