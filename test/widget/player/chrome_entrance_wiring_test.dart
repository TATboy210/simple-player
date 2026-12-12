/// 控制栏入场包裹点的**生产接线**契约（01-07 毛玻璃修法的回归锁）。
///
/// `chrome_entrance_glass_test.dart` 只装配裸 `ControlBar`，锁的是控制栏**内部**的
/// 拓扑；本文件挂整棵 `PlayerVideoControls`，锁的是接线层 —— 入场开启时：
///
/// 1. 控制层里恰一个入场包装，且它在控制栏自己的 `GlassBlurLayer` 之内；
///    `ControlsBarLayer` 上方不得再出现入场不透明度层（否则「滤镜读回空的不透明度
///    层底」这一根因原样复现，而只装配裸 `ControlBar` 的用例全绿）；
/// 2. 入场只播一次：自动隐藏后再显现不得重播（入场包装位于保留子树的
///    `Visibility` 之内，这一性质承重，须有用例锁定）。
///
/// 不在本文件锁定：OSD 是否随外框淡入 —— 属已披露、待所有者裁决的行为。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/controls_bar_layer.dart';
import 'package:simple_player_flutter/ui/player/controls_bar_visibility.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/player/player_video_controls.dart';
import 'package:simple_player_flutter/ui/shared/glass_blur_layer.dart';
import 'package:simple_player_flutter/ui/shared/startup_entrance.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_player_controls.dart';
import '../../helpers/fake_video_controls.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 挂整棵控制层（不构造原生 Video），装配形态同
/// `player_video_controls_lifecycle_test.dart`。
Widget _controlsApp({
  required FakeVideoControlsPort video,
  required FakeEngine engine,
  required ValueListenable<String> title,
  required ValueListenable<bool> resizing,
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
        currentFileName: title,
        windowMode: windowMode,
        resizing: resizing,
      ),
    ),
  ),
);

/// 控制栏入场淡入 —— `ChromeEntranceFade` 之内那个由 `CurvedAnimation` 驱动的
/// `FadeTransition`（自动隐藏的淡入淡出在它之外，不会被误取）。
FadeTransition _entranceFade(WidgetTester tester) =>
    tester.widget<FadeTransition>(
      find.descendant(
        of: find.byType(ChromeEntranceFade, skipOffstage: false),
        matching: find.byWidgetPredicate(
          (Widget w) => w is FadeTransition && w.opacity is CurvedAnimation,
        ),
      ),
    );

void main() {
  group('PlayerVideoControls（入场开启态的生产接线）', () {
    late FakeVideoControlsPort video;
    late FakeEngine engine;
    late ValueNotifier<String> title;
    late ValueNotifier<bool> resizing;
    late ValueNotifier<WindowMode> windowMode;

    setUp(() {
      StartupEntrance.I.resetForTesting();
      video = FakeVideoControlsPort(player: FakePlayerControls());
      engine = FakeEngine();
      title = ValueNotifier<String>('a.mp4');
      resizing = ValueNotifier<bool>(false);
      windowMode = ValueNotifier<WindowMode>(WindowMode.windowed);
    });

    tearDown(() {
      StartupEntrance.I.resetForTesting();
      video.dispose();
      engine.dispose();
      title.dispose();
      resizing.dispose();
      windowMode.dispose();
    });

    testWidgets('控制层恰一个入场包装，位于控制栏玻璃之内，其上方没有入场层', (tester) async {
      // Arrange
      StartupEntrance.I.enableChromeFade();

      // Act
      await tester.pumpWidget(
        _controlsApp(
          video: video,
          engine: engine,
          title: title,
          resizing: resizing,
          windowMode: windowMode,
        ),
      );
      await tester.pump();

      // Assert —— 控制层里只有控制栏这一个入场包装。
      expect(find.byType(ControlsBarLayer), findsOneWidget);
      expect(find.byType(ChromeEntranceFade), findsOneWidget);

      // Assert —— 入场包装在控制栏自己的玻璃之内。
      expect(
        find.descendant(
          of: find.byType(GlassBlurLayer),
          matching: find.byType(ChromeEntranceFade),
        ),
        findsOneWidget,
      );

      // Assert —— 控制层自己的树里（PlayerVideoControls 之下），ControlsBarLayer
      // 上方不得有任何淡入层（入场包装或其它）：那会把 BackdropFilter.grouped
      // 重新包回不透明度层之内。宿主外壳（路由转场等）不在本契约范围内。
      expect(
        find.descendant(
          of: find.byType(PlayerVideoControls),
          matching: find.ancestor(
            of: find.byType(ControlsBarLayer),
            matching: find.byType(FadeTransition),
          ),
        ),
        findsNothing,
      );
    });

    testWidgets('入场只播一次：自动隐藏后再显现不重播', (tester) async {
      // Arrange —— 让入场（400 ms）走完。
      StartupEntrance.I.enableChromeFade();
      await tester.pumpWidget(
        _controlsApp(
          video: video,
          engine: engine,
          title: title,
          resizing: resizing,
          windowMode: windowMode,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      final entranceState = tester.state(
        find.byType(ChromeEntranceFade, skipOffstage: false),
      );
      expect(_entranceFade(tester).opacity.value, 1.0);

      // Act —— 走真实的自动隐藏（淡出完成后 `visible` 翻 false），再唤醒。
      final autoHide = tester
          .widget<ControlsBarVisibility>(find.byType(ControlsBarVisibility))
          .autoHide;
      autoHide.hide();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(autoHide.visible.value, isFalse);
      autoHide.onMouseMove(const Duration(seconds: 30));
      await tester.pump();

      // Assert —— 还是同一个入场 State（子树没有被重建），且没有从 0 重新淡入。
      expect(
        tester.state(find.byType(ChromeEntranceFade, skipOffstage: false)),
        same(entranceState),
      );
      expect(_entranceFade(tester).opacity.value, 1.0);
    });
  });
}
