// ignore_for_file: no-empty-block, avoid-passing-async-when-sync-expected, avoid-dynamic, avoid-redundant-async, avoid-self-compare, avoid-unnecessary-type-assertions, avoid-unused-parameters
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/drop_handler.dart';

import '../../helpers/fake_drop_event_source.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

void main() {
  group('DropHandler', () {
    // 事件驱动方式：desktop_drop 0.9 的 DropTarget 回调直泵已随依赖块移除，
    // 改经 [FakeDropEventSource] 注入面泵 enter/exit/dropped 三态事件
    // （nativeapi DropTarget 后端的事件管道语义；widget 测试零 FFI）。

    // DropHandler + 注入源的标准装配（每测试独立 fake，互不串扰）。
    Future<FakeDropEventSource> pumpHandler(
      WidgetTester tester, {
      void Function(List<String> paths)? onFilesDropped,
      void Function(bool hovering)? onHoverChanged,
      FakeDropEventSource? source,
    }) async {
      final src = source ?? FakeDropEventSource();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: onFilesDropped ?? (_) {},
              onHoverChanged: onHoverChanged,
              dropSource: src,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      return src;
    }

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

    testWidgets('null dropSource builds inert (zero FFI, no listening)', (
      tester,
    ) async {
      // 注入面契约：null = 惰性不监听（widget 测试默认路径）——构建成功且
      // 无任何事件可泵（无源即无回调入口）。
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
      expect(find.byType(DropHandler), findsOneWidget);
    });

    testWidgets('start on mount and stop on dispose (lifecycle pairing)', (
      tester,
    ) async {
      final source = FakeDropEventSource();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              dropSource: source,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      // 挂载即监听
      expect(source.startCount, 1);
      expect(source.isListening, isTrue);

      // 卸载解除监听（removeListener + dispose 成对语义由 fake 计数观察）
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.stopCount, 1);
      expect(source.isListening, isFalse);
    });

    testWidgets('source swap stops old and starts new (didUpdateWidget)', (
      tester,
    ) async {
      final oldSource = FakeDropEventSource();
      final newSource = FakeDropEventSource();
      await pumpHandler(tester, source: oldSource);
      expect(oldSource.startCount, 1);

      // 源 identity 替换 → 旧源停听、新源重启（DropHandler didUpdateWidget 契约）
      await pumpHandler(tester, source: newSource);
      expect(oldSource.stopCount, 1);
      expect(newSource.startCount, 1);
      expect(newSource.isListening, isTrue);
    });

    testWidgets('onFilesDropped is called with valid media paths', (
      tester,
    ) async {
      final dropped = <List<String>>[];
      final source = await pumpHandler(tester, onFilesDropped: dropped.add);

      // 适配器直透原始路径列表（nativeapi DropTargetDroppedEvent.filePaths），
      // 白名单过滤在 DropHandler 管道内完成
      source.emitDropped(['C:/videos/a.mp4']);
      await tester.pump();

      // PathValidator 通过 → onFilesDropped 收到路径
      expect(dropped, [
        ['C:/videos/a.mp4'],
      ]);
    });

    testWidgets('dropped filters unsupported extensions via PathValidator', (
      tester,
    ) async {
      final dropped = <List<String>>[];
      final source = await pumpHandler(tester, onFilesDropped: dropped.add);

      source.emitDropped(['C:/notes/readme.txt', 'C:/videos/b.mkv']);
      await tester.pump();

      // 白名单外 (.txt) 被过滤，白名单内 (.mkv) 保留
      expect(dropped, [
        ['C:/videos/b.mkv'],
      ]);
    });

    testWidgets('dropped filters non-whitelisted executable (.exe → S-W28)', (
      tester,
    ) async {
      // 0.9 时代 provider-backed item（localPath null）语义已下沉到适配器
      // 原生层（虚拟文件不出现在 filePaths）；管道层等价守卫 = 非白名单
      // 扩展名（S-W28 负路径的 .exe 例）不入播、无错误噪音
      final dropped = <List<String>>[];
      final source = await pumpHandler(tester, onFilesDropped: dropped.add);

      source.emitDropped(['C:/tools/installer.exe']);
      await tester.pump();

      expect(dropped, isEmpty);
    });

    testWidgets('dropped filters directory items through PathValidator', (
      tester,
    ) async {
      final dropped = <List<String>>[];
      final source = await pumpHandler(tester, onFilesDropped: dropped.add);

      // 目录条目路径透传，由 PathValidator 扩展名白名单裁决；
      // 无扩展名的文件夹路径与 desktop_drop 时代行为一致被拒
      source.emitDropped(['C:/videos']);
      await tester.pump();

      expect(dropped, isEmpty);
    });

    testWidgets('onHoverChanged callback is accepted', (tester) async {
      final hoverStates = <bool>[];
      await pumpHandler(tester, onHoverChanged: hoverStates.add);
      // onHoverChanged 非空时，overlay 由子组件处理
      // 验证 widget 正确构建无 crash
      expect(find.byType(DropHandler), findsOneWidget);
    });

    testWidgets('empty dropped event does not crash and does not callback', (
      tester,
    ) async {
      final dropped = <List<String>>[];
      final source = await pumpHandler(tester, onFilesDropped: dropped.add);

      // 无文件拖入（text-only drop 在适配器层表现为空 filePaths）不应有任何副作用
      source.emitDropped([]);
      await tester.pump();

      expect(dropped, isEmpty);
      expect(find.byType(DropHandler), findsOneWidget);
    });

    // ── 悬停态事件接线（enter/exit/dropped → hover 翻转）──

    testWidgets('enter event sets hovering state', (tester) async {
      final hoverStates = <bool>[];
      final source = await pumpHandler(tester, onHoverChanged: hoverStates.add);

      source.emitEnter();
      await tester.pump();

      // onHoverChanged(true) 应被调用
      expect(hoverStates, contains(true));
    });

    testWidgets('exit event clears hovering state', (tester) async {
      final hoverStates = <bool>[];
      final source = await pumpHandler(tester, onHoverChanged: hoverStates.add);

      // 先 enter 再 exit（拖离窗口）
      source.emitEnter();
      await tester.pump();
      source.emitExit();
      await tester.pump();

      // onHoverChanged 应收到 [true, false]
      expect(hoverStates, [true, false]);
    });

    testWidgets('dropped event clears hovering state', (tester) async {
      final hoverStates = <bool>[];
      final source = await pumpHandler(tester, onHoverChanged: hoverStates.add);

      // drop 也应清 hover（与 desktop_drop 时代一致：后端不保证先发 exit，
      // 管道内手动同步）
      source.emitEnter();
      await tester.pump();
      source.emitDropped([]);
      await tester.pump();

      expect(hoverStates, [true, false]);
    });

    // ── Overlay rendering branch ──

    testWidgets('overlay visible when _hovering=true and no onHoverChanged', (
      tester,
    ) async {
      // 覆盖 _hovering && widget.onHoverChanged == null 分支
      // overlay 内使用 AppLocalizations.of(context).dragHint，需要 l10n delegates
      final source = FakeDropEventSource();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              // onHoverChanged 为 null → overlay 由 DropHandler 自行显示
              dropSource: source,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );

      // 泵入 enter → _hovering = true
      source.emitEnter();
      await tester.pump();

      // _hovering=true 且 onHoverChanged=null → overlay 应显示
      // overlay 内包含 Icons.file_download_outlined 图标
      expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
    });

    testWidgets('overlay hidden when onHoverChanged is provided', (
      tester,
    ) async {
      // onHoverChanged 非空时，即使 _hovering=true 也不显示 overlay
      final source = FakeDropEventSource();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: DropHandler(
              onFilesDropped: (_) {},
              onHoverChanged: (_) {},
              dropSource: source,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );

      source.emitEnter();
      await tester.pump();

      // onHoverChanged 非空 → overlay 不应显示
      expect(find.byIcon(Icons.file_download_outlined), findsNothing);
    });
  });
}
