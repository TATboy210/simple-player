// ignore_for_file: no-empty-block, avoid-passing-async-when-sync-expected, avoid-dynamic, avoid-redundant-async, avoid-self-compare, avoid-unnecessary-type-assertions, avoid-unused-parameters
import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/drop_handler.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

void main() {
  group('DropHandler', () {
    // desktop_drop 0.9 的 FFI 存根传输层由 test/flutter_test_config.dart
    // 全局注入（DropTarget 挂载走 DynamicLibrary.open，测试环境无原生库）

    // desktop_drop 0.9 类型化 API 的构造辅助：hover 阶段用 [DragDetails]
    // （DropItemPreview 预览），drop 阶段用 [DropDetails]（真实 [DropItem]）。
    // DragDetails 构造器非 const，用工厂辅助
    DragDetails dragDetails() => DragDetails(
      items: const [],
      localPosition: Offset.zero,
      globalPosition: Offset.zero,
    );

    DropDetails dropDetails(List<DropItem> items) => DropDetails(
      items: items,
      localPosition: Offset.zero,
      globalPosition: Offset.zero,
      operation: DropOperation.copy,
    );

    DropTarget dropTargetOf(WidgetTester tester) =>
        tester.widget<DropTarget>(find.byType(DropTarget));

    testWidgets('renders child widget', (tester) async {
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
      expect(find.text('drop zone'), findsOneWidget);
    });

    testWidgets('onFilesDropped is called with valid media paths', (
      tester,
    ) async {
      final dropped = <List<String>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: dropped.add,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      // desktop_drop 0.9 允许在 handler 层直接模拟：DropFileItem.fromPath
      // 与 Windows 原生适配层构造常规文件条目走的是同一条路（localPath 非空）
      await dropTargetOf(tester)
          .onDrop(dropDetails([DropFileItem.fromPath('C:/videos/a.mp4')]));
      await tester.pump();

      // PathValidator 通过 → onFilesDropped 收到路径
      expect(dropped, [
        ['C:/videos/a.mp4'],
      ]);
    });

    testWidgets('onDrop filters unsupported extensions via PathValidator', (
      tester,
    ) async {
      final dropped = <List<String>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: dropped.add,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await dropTargetOf(tester).onDrop(
        dropDetails([
          DropFileItem.fromPath('C:/notes/readme.txt'),
          DropFileItem.fromPath('C:/videos/b.mkv'),
        ]),
      );
      await tester.pump();

      // 白名单外 (.txt) 被过滤，白名单内 (.mkv) 保留
      expect(dropped, [
        ['C:/videos/b.mkv'],
      ]);
    });

    testWidgets('onDrop ignores provider-backed items without localPath', (
      tester,
    ) async {
      final dropped = <List<String>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: dropped.add,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      // provider/虚拟文件：file 有引用但 localPath 为 null（0.9 起语义），
      // 本地播放器无法播放，应被丢弃
      await dropTargetOf(tester).onDrop(
        dropDetails([
          DropFileItem(
            file: XFile.fileSystem(path: 'C:/videos/a.mp4'),
            name: 'a.mp4',
            mimeType: 'video/mp4',
          ),
        ]),
      );
      await tester.pump();

      expect(dropped, isEmpty);
    });

    testWidgets('onDrop filters directory items through PathValidator', (
      tester,
    ) async {
      final dropped = <List<String>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: dropped.add,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      // 目录条目透传 localPath，由 PathValidator 扩展名白名单裁决；
      // 无扩展名的文件夹路径按 0.8.x 行为同样被拒
      await dropTargetOf(tester).onDrop(
        dropDetails([
          DropDirectoryItem(
            directory: XDirectory.fileSystem(path: 'C:/videos'),
            name: 'videos',
            localPath: 'C:/videos',
          ),
        ]),
      );
      await tester.pump();

      expect(dropped, isEmpty);
    });

    testWidgets('onHoverChanged callback is accepted', (tester) async {
      final hoverStates = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              onHoverChanged: hoverStates.add,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      // onHoverChanged 非空时，overlay 由子组件处理
      // 验证 widget 正确构建无 crash
      expect(find.byType(DropHandler), findsOneWidget);
    });

    testWidgets('without onHoverChanged shows overlay on hover', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              // 不提供 onHoverChanged — overlay 由 DropHandler 自行显示
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      // 无 onHoverChanged 时，hovering 状态下会显示 overlay Container
      // 但 desktop_drop 的平台回调在测试中不可用，只验证构建正确
      expect(find.byType(DropHandler), findsOneWidget);
    });

    testWidgets('empty onFilesDropped does not crash', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      // 无文件拖入时不应有任何副作用
      expect(find.byType(DropHandler), findsOneWidget);
    });

    // ── DropTarget callback wiring ──

    testWidgets('DropTarget onEnter sets hovering state', (tester) async {
      final hoverStates = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              onHoverChanged: hoverStates.add,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );

      // 找到 DropTarget 并触发 onEnter 回调
      dropTargetOf(tester).onEnter?.call(dragDetails());
      await tester.pump();

      // onHoverChanged(true) 应被调用
      expect(hoverStates, contains(true));
    });

    testWidgets('DropTarget onLeave clears hovering state', (tester) async {
      final hoverStates = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              onHoverChanged: hoverStates.add,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );

      // 先 enter 再 leave（onLeave 无参数）
      dropTargetOf(tester).onEnter?.call(dragDetails());
      await tester.pump();
      dropTargetOf(tester).onLeave?.call();
      await tester.pump();

      // onHoverChanged 应收到 [true, false]
      expect(hoverStates, [true, false]);
    });

    testWidgets('DropTarget onDrop clears hovering state', (tester) async {
      final hoverStates = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              onHoverChanged: hoverStates.add,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );

      // drop 也应清 hover（0.9 起插件只清自身 hover，本地状态手动同步）
      dropTargetOf(tester).onEnter?.call(dragDetails());
      await tester.pump();
      await dropTargetOf(tester).onDrop(dropDetails([]));
      await tester.pump();

      expect(hoverStates, [true, false]);
    });

    testWidgets(
      'DropTarget onDrop with empty items does not call onFilesDropped',
      (tester) async {
        final dropped = <List<String>>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DropHandler(
                onFilesDropped: dropped.add,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        );

        // 模拟拖入空条目列表
        await dropTargetOf(tester).onDrop(dropDetails([]));
        await tester.pump();

        // 空条目列表 → onFilesDropped 不应被调用
        expect(dropped, isEmpty);
      },
    );

    // ── Overlay rendering branch ──

    testWidgets('overlay visible when _hovering=true and no onHoverChanged', (
      tester,
    ) async {
      // 覆盖 _hovering && widget.onHoverChanged == null 分支
      // overlay 内使用 AppLocalizations.of(context).dragHint，需要 l10n delegates
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              // onHoverChanged 为 null → overlay 由 DropHandler 自行显示
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );

      // 触发 onEnter → _hovering = true
      dropTargetOf(tester).onEnter?.call(dragDetails());
      await tester.pump();

      // _hovering=true 且 onHoverChanged=null → overlay 应显示
      // overlay 内包含 Icons.file_download_outlined 图标
      expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
    });

    testWidgets('overlay hidden when onHoverChanged is provided', (
      tester,
    ) async {
      // onHoverChanged 非空时，即使 _hovering=true 也不显示 overlay
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              onHoverChanged: (_) {},
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );

      dropTargetOf(tester).onEnter?.call(dragDetails());
      await tester.pump();

      // onHoverChanged 非空 → overlay 不应显示
      expect(find.byIcon(Icons.file_download_outlined), findsNothing);
    });
  });
}
