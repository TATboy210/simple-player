import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';
import 'package:simple_player_flutter/ui/window/custom_title_bar.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_mode.dart';

import '../../helpers/fake_native_window.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;
import '../../helpers/window_service_test_kit.dart';

Widget _wrapWithApp(Widget child, {double width = 800}) {
  return MaterialApp(
    localizationsDelegates: l10nDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SizedBox(width: width, height: Tokens.titleBarHeight, child: child),
    ),
  );
}

void main() {
  late WindowService windowService;
  late FakeNativeWindow native;

  setUp(() async {
    native = FakeNativeWindow();
    windowService = makeTestWindowService(nativeWindow: native);
    // 陷阱 R2/R5 绑定前提（INVENTORY §3.3）：真实现未绑定窗口时手势命令
    // （startDragging/minimize/close/setMode）静默 no-op——init() 即绑定
    // FakeNativeWindow（几何恢复走 mock persistence，零真实 FFI）。
    await windowService.init();
  });

  tearDown(() {
    windowService.dispose();
  });

  /// 标题文本左侧空白处 — 位于拖动区内、避开右侧按钮组。
  Offset titlePoint(WidgetTester tester) {
    final minimize = tester.getCenter(
      find.byKey(const ValueKey('titlebar-minimize')),
    );
    return Offset(minimize.dx - 200, minimize.dy);
  }

  group('CustomTitleBar drag area interaction', () {
    testWidgets('pan on title area triggers startDragging', (tester) async {
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pump();

      await tester.dragFrom(titlePoint(tester), const Offset(30, 5));
      // 等待 tooltip/double-tap 检测定时器结束，避免 pending timer 断言。
      await tester.pumpAndSettle();

      // startDraggingCallCount 计数面 → FakeNativeWindow.calls 等价承接
      // （真实现转发 _native.startDragging——window_service.dart:287-290）。
      expect(native.calls, containsOnce('startDragging'));
    });

    testWidgets('double tap delegates to the system title bar action', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pump();

      final point = titlePoint(tester);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(point);
      await tester.pumpAndSettle();

      // 最大化/还原的切换由系统执行 — 标题栏不再自行调用 setMode，
      // 模式经原生 maximize/restore 事件回流到 mode。
      // titleBarDoubleClickCallCount 计数面 → calls 等价承接。
      expect(native.calls, containsOnce('titleBarDoubleClick'));
      // lastModeValue isNull 计数面 → 状态等价承接：未提交任何 setMode 意图
      // ——mode notifier 仍为初始 windowed，且无 maximize/unmaximize 命令。
      expect(windowService.mode.value, WindowMode.windowed);
      expect(native.calls, isNot(contains('maximize')));
      expect(native.calls, isNot(contains('unmaximize')));
      // 裸点击（无位移）不过 pan slop，不触发拖动。
      expect(native.calls, isNot(contains('startDragging')));
    });

    testWidgets('two slow taps on title area are not a double click', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pump();

      final point = titlePoint(tester);
      // 直接构造带显式时间戳的事件（tapAt 的 timeStamp 不随 pump 推进，
      // 无法表达 500ms 间隔）。
      Future<void> tapAtWithStamp(Duration stamp) async {
        tester.binding.handlePointerEvent(
          PointerDownEvent(position: point, timeStamp: stamp),
        );
        tester.binding.handlePointerEvent(
          PointerUpEvent(position: point, timeStamp: stamp),
        );
        await tester.pump();
      }

      await tapAtWithStamp(Duration.zero);
      await tapAtWithStamp(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      // 计数面 0 → calls 无对应项承接。
      expect(native.calls, isNot(contains('titleBarDoubleClick')));
      expect(native.calls, isNot(contains('startDragging')));
    });

    testWidgets('clicking close button does not trigger drag', (tester) async {
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('titlebar-close')));
      await tester.pump();

      // 陷阱 R1（INVENTORY §3.3）：真 close 走完整关窗序列 hide→drain→
      // persistNow→监听器→dispose→exit——装配已 stub exitOnClose（绝不触真
      // dart:io exit）、落盘走 mock persistence。closeCallCount 计数面 →
      // closeOperation 观察位等待 + hide 恰一次承接。
      await windowService.closeOperation;
      expect(native.calls, containsOnce('hide'));
      expect(native.calls, isNot(contains('startDragging')));
    });

    testWidgets('clicking minimize button does not trigger drag', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('titlebar-minimize')));
      await tester.pump();

      // minimizeCallCount 计数面 → 状态位等价承接（真实现转发 _native.minimize，
      // FakeNativeWindow 同步翻 minimized——INVENTORY §2.1 #3）。
      expect(native.minimized, isTrue);
      expect(native.calls, containsOnce('minimize'));
      expect(native.calls, isNot(contains('startDragging')));
    });

    testWidgets('maximize button toggles between maximized and windowed', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('titlebar-maximize-toggle')));
      await tester.pump();
      // lastModeValue 计数面 → mode notifier 意图值状态断言（契约 4：意图
      // 立即提交）+ 原生命令状态位承接。
      expect(windowService.mode.value, WindowMode.maximized);
      expect(native.maximized, isTrue);

      await tester.tap(find.byKey(const ValueKey('titlebar-maximize-toggle')));
      await tester.pump();
      expect(windowService.mode.value, WindowMode.windowed);
      expect(native.maximized, isFalse);
    });

    testWidgets('pan on close button does not start window drag', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pump();

      await tester.dragFrom(
        tester.getCenter(find.byKey(const ValueKey('titlebar-close'))),
        const Offset(40, 5),
      );
      await tester.pump();

      // 按钮区不持有 pan 手势 — 拖动不应触发 startDragging（计数面 0 →
      // calls 无对应项承接）。
      expect(native.calls, isNot(contains('startDragging')));
    });

    testWidgets('fullscreen hides title bar interaction', (tester) async {
      // 陷阱 R4（INVENTORY §3.3）：直写 mode notifier 绕过 ModeController
      // 意图态——仅测 UI 反应路径，非服务状态机（真实现 mode 同为 public
      // final ValueNotifier，直写机械可行）。
      windowService.mode.value = WindowMode.fullscreen;
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pumpAndSettle();

      // 全屏 Offstage 收起整条标题栏: 按钮不在命中树中 (仍挂载, 保持
      // identity), 在原按钮位置点击也触达不到它。
      expect(find.byKey(const ValueKey('titlebar-close')), findsNothing);
      expect(
        find.byKey(const ValueKey('titlebar-close'), skipOffstage: false),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(790, 16));
      await tester.pump();

      // closeCallCount==0 计数面 → closeOperation 观察位 + hide 零调用承接
      // （标题栏收起后按钮不可达，关窗序列从未启动）。
      expect(windowService.closeOperation, isNull);
      expect(native.calls, isNot(contains('hide')));
    });

    testWidgets('drag area spans the full title bar height', (tester) async {
      await tester.pumpWidget(
        _wrapWithApp(CustomTitleBar(windowService: windowService)),
      );
      await tester.pump();

      // 回归: 命中区曾只有标题文字高 (约 17px), 上下空白拖不动/双击无效。
      final area = tester.getRect(
        find.byKey(const ValueKey('titlebar-drag-area')),
      );
      expect(area.top, 0);
      expect(area.height, Tokens.titleBarHeight);
      // 按钮组不在拖动区内 — 按钮仍由 Flutter 命中。
      final minimize = tester.getRect(
        find.byKey(const ValueKey('titlebar-minimize')),
      );
      expect(area.right, lessThanOrEqualTo(minimize.left));

      // 贴近顶边 (y=2) 的空白处双击同样生效。
      final point = Offset(area.left + 40, 2);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      // titleBarDoubleClickCallCount 计数面 → calls 等价承接。
      expect(native.calls, containsOnce('titleBarDoubleClick'));
    });

    testWidgets('fullscreen collapses the title bar slot', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                CustomTitleBar(windowService: windowService),
                const Expanded(child: SizedBox(key: ValueKey('content'))),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('content'))).dy,
        Tokens.titleBarHeight,
      );

      // 陷阱 R4：直写 mode notifier 绕过 ModeController 意图态——仅测 UI
      // 布局反应路径，非服务状态机。
      windowService.mode.value = WindowMode.fullscreen;
      await tester.pumpAndSettle();

      // 回归: 全屏只透明化会留一条 32px 空带 (用户所见「全屏仍有标题栏」)。
      expect(tester.getTopLeft(find.byKey(const ValueKey('content'))).dy, 0);

      windowService.mode.value = WindowMode.windowed;
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('content'))).dy,
        Tokens.titleBarHeight,
      );
    });

    testWidgets(
      'windowed↔maximized 翻转 _TitleBarAnimatedShell identity 保持，fullscreen 翻转重建（F2 锚）',
      (tester) async {
        await tester.pumpWidget(
          _wrapWithApp(CustomTitleBar(windowService: windowService)),
        );
        await tester.pump();

        final shellFinder = find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_TitleBarAnimatedShell',
        );
        final shellWindowed = tester.widget(shellFinder);
        expect(find.byIcon(Icons.crop_square), findsOneWidget);

        // windowed → maximized：派生 isFullscreen 未变，shell 不得重建；
        // 内部最大化按钮窄 VLB 仍按 mode 切换图标（T-09-03）。
        await windowService.setMode(WindowMode.maximized);
        await tester.pump();

        expect(
          identical(shellWindowed, tester.widget(shellFinder)),
          isTrue,
          reason: 'windowed→maximized 不应重建 _TitleBarAnimatedShell（F2）',
        );
        expect(find.byIcon(Icons.filter_none), findsOneWidget);

        // maximized → windowed：shell 仍保持同一实例，图标切回 crop_square。
        await windowService.setMode(WindowMode.windowed);
        await tester.pump();

        expect(
          identical(shellWindowed, tester.widget(shellFinder)),
          isTrue,
          reason: 'maximized→windowed 不应重建 _TitleBarAnimatedShell（F2）',
        );
        expect(find.byIcon(Icons.crop_square), findsOneWidget);

        // windowed → fullscreen：全屏边沿必须重建 _TitleBarAnimatedShell 并收起。
        await windowService.setMode(WindowMode.fullscreen);
        await tester.pump();

        final shellFullscreen = tester.widget(shellFinder);
        expect(
          identical(shellWindowed, shellFullscreen),
          isFalse,
          reason: '进入全屏必须重建 _TitleBarAnimatedShell 以触发收起',
        );
        expect(find.byKey(const ValueKey('titlebar-close')), findsNothing);

        // fullscreen → windowed：退出全屏必须重建 _TitleBarAnimatedShell 并恢复显示。
        await windowService.setMode(WindowMode.windowed);
        await tester.pumpAndSettle();

        expect(
          identical(shellFullscreen, tester.widget(shellFinder)),
          isFalse,
          reason: '退出全屏必须重建 _TitleBarAnimatedShell 以恢复标题栏',
        );
        expect(find.byKey(const ValueKey('titlebar-close')), findsOneWidget);
      },
    );
  });
}
