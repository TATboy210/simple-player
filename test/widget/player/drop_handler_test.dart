// ignore_for_file: no-empty-block, avoid-passing-async-when-sync-expected, avoid-dynamic, avoid-redundant-async, avoid-self-compare, avoid-unnecessary-type-assertions, avoid-unused-parameters
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:simple_player_flutter/features/player/drop_target_adapters.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/drop_handler.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// DropHandler widget 测试 — 12-nativeapi-capabilities 12-03 D-04 退役后形态：
/// nativeapi 单后端，事件注入经 [dropBindSessionOverride] seam + forTest 会话
/// [NativeapiDropTargetSession.forTest]（borrowed(0) 零 native）+ handleEvent
/// 直注 const na.DropTarget*Event。
///
/// 迁移映射（12-03 Task 2，改写非删除）：回退后端时代经 DropTarget widget
/// 回调直调驱动的 14 条既有测试逐条映射为 seam 注入等价测试——
/// - DropFileItem.fromPath → na.DropTargetDroppedEvent.filePaths（OLE CF_HDROP
///   恒真实文件系统路径）
/// - provider/虚拟文件条目（file 有引用但 localPath null）在 nativeapi 无对应
///   语义 → 等价断言取 text payload 分流（filePaths 空 + text 非空不触发播放）
/// - acceptedKinds 枚举分流（file/directory 才接受）→ nativeapi seam 只投递
///   filePaths，text payload 天然不入播放链路
/// - 回退后端时代 handler 层 PathValidator 过滤自 12-01 起移入适配器
///   filterValidPaths（单一校验门）——注入经真实适配器会话，过滤行为等价在位
void main() {
  // ── const 事件构造辅助（windowId/position 不消费，任意定值） ──

  na.DropTargetEnteredEvent entered() => const na.DropTargetEnteredEvent(
    windowId: 7,
    position: na.Point(x: 1, y: 2),
  );

  na.DropTargetMovedEvent moved() => const na.DropTargetMovedEvent(
    windowId: 7,
    position: na.Point(x: 3, y: 4),
  );

  na.DropTargetExitedEvent exited() => const na.DropTargetExitedEvent(
    windowId: 7,
    position: na.Point(x: 5, y: 6),
  );

  na.DropTargetDroppedEvent dropped(List<String> filePaths) =>
      na.DropTargetDroppedEvent(
        windowId: 7,
        position: const na.Point(x: 7, y: 8),
        filePaths: filePaths,
        text: null,
      );

  group('DropHandler（nativeapi 单后端 — seam 注入）', () {
    late NativeapiDropTargetSession? session;

    // 绑定会话注入：initState 经 seam 拿到 forTest 会话（真实回调接线原样），
    // 测试持会话引用直注事件驱动。
    setUp(() {
      session = null;
      dropBindSessionOverride =
          ({
            required void Function(bool hovering) onHoverChanged,
            required void Function(List<String> paths) onFilesDropped,
          }) {
            final s = NativeapiDropTargetSession.forTest(
              onHoverChanged: onHoverChanged,
              onFilesDropped: onFilesDropped,
            );
            session = s;
            return s;
          };
    });

    tearDown(() {
      // 幂等（unmount 时 State.dispose 已释放过的会话重复 dispose 是 no-op）
      session?.dispose();
      session = null;
      dropBindSessionOverride = null;
    });

    Future<void> pumpHandler(
      WidgetTester tester, {
      void Function(List<String> paths)? onDropped,
      void Function(bool hovering)? onHover,
      Widget child = const SizedBox.expand(),
      bool withL10n = false,
    }) async {
      final home = Scaffold(
        body: DropHandler(
          onFilesDropped: onDropped ?? (_) {},
          onHoverChanged: onHover,
          child: child,
        ),
      );
      await tester.pumpWidget(
        withL10n
            ? MaterialApp(
                localizationsDelegates: l10nDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: home,
              )
            : MaterialApp(home: home),
      );
    }

    testWidgets('renders child widget', (tester) async {
      await pumpHandler(tester, child: const Text('drop zone'));

      // 会话经 seam 绑定成功（nativeapi 单后端挂载即绑定）
      expect(session, isNotNull);
      expect(find.text('drop zone'), findsOneWidget);
    });

    testWidgets('onFilesDropped is called with valid media paths', (
      tester,
    ) async {
      final droppedCalls = <List<String>>[];
      await pumpHandler(tester, onDropped: droppedCalls.add);

      // na.DropTargetDroppedEvent.filePaths ↔ 旧 DropFileItem.fromPath 等价
      // （OLE CF_HDROP 恒真实文件系统路径）
      session!.handleEvent(dropped(['C:/videos/a.mp4']));
      await tester.pump();

      // PathValidator（适配器内单一校验门）通过 → onFilesDropped 收到路径
      expect(droppedCalls, [
        ['C:/videos/a.mp4'],
      ]);
    });

    testWidgets('drop filters unsupported extensions via PathValidator', (
      tester,
    ) async {
      final droppedCalls = <List<String>>[];
      await pumpHandler(tester, onDropped: droppedCalls.add);

      session!.handleEvent(dropped(['C:/notes/readme.txt', 'C:/videos/b.mkv']));
      await tester.pump();

      // 白名单外 (.txt) 被过滤，白名单内 (.mkv) 保留——过滤在适配器
      // filterValidPaths 完成（12-01 起 handler 不重复过滤），行为等价在位
      expect(droppedCalls, [
        ['C:/videos/b.mkv'],
      ]);
    });

    testWidgets(
      'text-kind payload without filePaths does not trigger playback',
      (tester) async {
        final droppedCalls = <List<String>>[];
        await pumpHandler(tester, onDropped: droppedCalls.add);

        // 映射注记：旧「provider/虚拟文件条目（无 localPath）不触发」在
        // nativeapi 无对应语义（OLE CF_HDROP 恒真实路径）——等价断言取
        // string payload 分流：text 非空 + filePaths 空 = 字符串拖放不入
        // 播放链路（旧 acceptedKinds {file, directory} 分流的 seam 等价）
        session!.handleEvent(
          const na.DropTargetDroppedEvent(
            windowId: 7,
            position: na.Point(x: 7, y: 8),
            filePaths: [],
            text: 'file list text',
          ),
        );
        await tester.pump();

        expect(droppedCalls, isEmpty);
      },
    );

    testWidgets('drop filters directory items through PathValidator', (
      tester,
    ) async {
      final droppedCalls = <List<String>>[];
      await pumpHandler(tester, onDropped: droppedCalls.add);

      // 目录条目（无扩展名文件夹路径）按 0.8.x 以来行为同样被拒——
      // nativeapi OLE 目录拖放同样以路径形态到达，白名单裁决等价
      session!.handleEvent(dropped(['C:/videos']));
      await tester.pump();

      expect(droppedCalls, isEmpty);
    });

    testWidgets('onHoverChanged callback is accepted', (tester) async {
      final hoverStates = <bool>[];
      await pumpHandler(tester, onHover: hoverStates.add);

      // onHoverChanged 非空时，overlay 由子组件处理；验证挂载与接线无 crash
      expect(find.byType(DropHandler), findsOneWidget);
      // 真实 hover 事件驱动一轮（seam 注入）
      session!.handleEvent(entered());
      await tester.pump();
      expect(hoverStates, [true]);
    });

    testWidgets('without onHoverChanged shows overlay on hover', (
      tester,
    ) async {
      // 不提供 onHoverChanged — overlay 自行显示；overlay 内 dragHint 走
      // AppLocalizations（与退役前同款依赖），需 delegates
      await pumpHandler(tester, withL10n: true);

      // 无 onHoverChanged 时，hovering 状态下显示 overlay 图标
      session!.handleEvent(entered());
      await tester.pump();
      expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
    });

    testWidgets('empty onFilesDropped does not crash', (tester) async {
      await pumpHandler(tester, onDropped: (_) {});

      // 无文件拖入时不应有任何副作用
      expect(find.byType(DropHandler), findsOneWidget);
    });

    // ── hover 事件接线（ Entered/Moved/Exited/Dropped） ──

    testWidgets('Entered sets hovering state', (tester) async {
      final hoverStates = <bool>[];
      await pumpHandler(tester, onHover: hoverStates.add);

      session!.handleEvent(entered());
      await tester.pump();

      expect(hoverStates, [true]);
    });

    testWidgets('Exited clears hovering state', (tester) async {
      final hoverStates = <bool>[];
      await pumpHandler(tester, onHover: hoverStates.add);

      session!.handleEvent(entered());
      await tester.pump();
      session!.handleEvent(exited());
      await tester.pump();

      expect(hoverStates, [true, false]);
    });

    testWidgets('Dropped clears hovering state', (tester) async {
      final hoverStates = <bool>[];
      await pumpHandler(tester, onHover: hoverStates.add);

      // drop 即离场：hover 复位（旧回退路径同语义——适配器 _setHovering(false)）
      session!.handleEvent(entered());
      await tester.pump();
      session!.handleEvent(dropped([]));
      await tester.pump();

      expect(hoverStates, [true, false]);
    });

    testWidgets('Dropped with empty items does not call onFilesDropped', (
      tester,
    ) async {
      final droppedCalls = <List<String>>[];
      await pumpHandler(tester, onDropped: droppedCalls.add);

      // 空条目列表 → 非空子集门 → onFilesDropped 不应被调用
      session!.handleEvent(dropped([]));
      await tester.pump();

      expect(droppedCalls, isEmpty);
    });

    testWidgets('Moved re-entry does not re-emit hover callback (幂等门)', (
      tester,
    ) async {
      final hoverStates = <bool>[];
      await pumpHandler(tester, onHover: hoverStates.add);

      // Entered → true；Moved 重入已 hover → 幂等门吞掉重复回调（防抖；
      // 上游 16ms 节流管事件频率层，本门管回调语义层——widget 级行为锁）
      session!.handleEvent(entered());
      session!.handleEvent(moved());
      session!.handleEvent(moved());
      await tester.pump();

      expect(hoverStates, [true]);
    });

    // ── Overlay rendering branch ──

    testWidgets('overlay visible when hovering and no onHoverChanged', (
      tester,
    ) async {
      // overlay 内使用 AppLocalizations.of(context).dragHint，需要 l10n delegates
      await pumpHandler(tester, child: const SizedBox.expand(), withL10n: true);

      session!.handleEvent(entered());
      await tester.pump();

      // _hovering=true 且 onHoverChanged=null → overlay 图标 + dragHint 文案
      expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
      expect(
        find.text(
          AppLocalizations.of(tester.element(find.byType(DropHandler)))
              .dragHint,
        ),
        findsOneWidget,
      );
    });

    testWidgets('overlay hidden when onHoverChanged is provided', (
      tester,
    ) async {
      await pumpHandler(tester, onHover: (_) {});

      session!.handleEvent(entered());
      await tester.pump();

      // onHoverChanged 非空 → overlay 不应显示
      expect(find.byIcon(Icons.file_download_outlined), findsNothing);
    });

    testWidgets('Exited hides overlay (hover 视觉复归)', (tester) async {
      await pumpHandler(tester, withL10n: true);

      session!.handleEvent(entered());
      await tester.pump();
      expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);

      session!.handleEvent(exited());
      await tester.pump();
      expect(find.byIcon(Icons.file_download_outlined), findsNothing);
    });

    testWidgets('parent rebuild keeps drop routing on current callback', (
      tester,
    ) async {
      // State 转发读 widget 现值的行为锁：父 rebuild 换闭包后事件路由到新回调
      final callsA = <List<String>>[];
      final callsB = <List<String>>[];
      late StateSetter setStateOf;
      var useB = false;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            setStateOf = setState;
            return MaterialApp(
              home: Scaffold(
                body: DropHandler(
                  onFilesDropped: useB ? callsB.add : callsA.add,
                  child: const SizedBox.expand(),
                ),
              ),
            );
          },
        ),
      );
      setStateOf(() => useB = true);
      await tester.pump();

      session!.handleEvent(dropped(['C:/videos/a.mp4']));
      await tester.pump();

      expect(callsA, isEmpty);
      expect(callsB, [
        ['C:/videos/a.mp4'],
      ]);
    });

    testWidgets('dispose on unmount is clean (幂等释放不崩溃)', (tester) async {
      await pumpHandler(tester, child: const Text('drop zone'));
      expect(session, isNotNull);

      // unmount → State.dispose → session.dispose；tearDown 再 dispose 是 no-op
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox())),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  // ── 绑定 seam 与失败容纳（nativeapi 单后端） ──

  group('绑定 seam 优先级与失败容纳', () {
    tearDown(() {
      dropBindSessionOverride = null;
    });

    testWidgets('dropBindSessionOverride 优先于真实 bind 链', (tester) async {
      // seam 在位 → initState 消费注入（invoked 标记 = 直接证据；无 HWND 主机
      // 上若误触真实定位链，绑定失败会话为 null，事件无法路由）
      var invoked = false;
      dropBindSessionOverride =
          ({
            required void Function(bool hovering) onHoverChanged,
            required void Function(List<String> paths) onFilesDropped,
          }) {
            invoked = true;
            return NativeapiDropTargetSession.forTest(
              onHoverChanged: onHoverChanged,
              onFilesDropped: onFilesDropped,
            );
          };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              child: const Text('drop zone'),
            ),
          ),
        ),
      );
      expect(invoked, isTrue);
      expect(find.text('drop zone'), findsOneWidget);
    });

    testWidgets('bind failure (no HWND host) is contained without crash', (
      tester,
    ) async {
      // seam 缺席 → 真实定位链 → 测试主机无 runner 窗口绑定失败 → initState
      // 就地容纳（debugPrint 存证）→ 拖放不可用但子树照常渲染、零异常逸出
      // （退役前此路径降级回退后端；单后端后为纯容纳形态——W3 红线「不崩溃」
      // 行为锁延续）
      dropBindSessionOverride = null;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              child: const Text('drop zone'),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('drop zone'), findsOneWidget);
    });
  });
}
