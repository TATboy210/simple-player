import 'package:flutter/rendering.dart' show RenderBackdropFilter;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/shared/empty_state.dart';
import 'package:simple_player_flutter/ui/shared/glass_container.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// O2 BackdropFilter.grouped 在 GlassContainer / GlassButton / EmptyState
/// 路径上的分组、回退、降级与异 key 隔离契约。
void main() {
  RenderBackdropFilter backdropRenderObject(
    WidgetTester tester,
    Finder finder,
  ) => tester.renderObject<RenderBackdropFilter>(finder);

  group('GlassContainer O2 grouped 契约', () {
    testWidgets('用例④-a thin 组内查找：同 BackdropGroup 下多面共享非 null key', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackdropGroup(
              child: const Column(
                children: [
                  GlassContainer(
                    key: ValueKey('thin-a'),
                    tier: GlassTier.thin,
                    child: Text('a'),
                  ),
                  GlassContainer(
                    key: ValueKey('thin-b'),
                    tier: GlassTier.thin,
                    child: Text('b'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final roA = backdropRenderObject(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('thin-a')),
          matching: find.byType(BackdropFilter),
        ),
      );
      final roB = backdropRenderObject(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('thin-b')),
          matching: find.byType(BackdropFilter),
        ),
      );
      expect(roA.backdropKey, isNotNull);
      expect(roB.backdropKey, same(roA.backdropKey));
    });

    testWidgets('用例④-b 无组祖先回退：backdropKey 为 null 且零异常', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: GlassContainer(tier: GlassTier.thin, child: Text('solo')),
          ),
        ),
      );
      await tester.pump();

      final ro = backdropRenderObject(tester, find.byType(BackdropFilter));
      expect(ro.backdropKey, isNull);
    });

    testWidgets('用例④-c 降级分支零改动：blurEnabled=false 在组内仍跳过 BackdropFilter', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackdropGroup(
              child: const GlassContainer(
                tier: GlassTier.thin,
                blurEnabled: false,
                child: Text('degraded'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ClipRRect), findsOneWidget);
      expect(find.text('degraded'), findsOneWidget);
    });

    testWidgets('用例④-d GlassButton label 路径同治理；iconOnly 仍无 BackdropFilter', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackdropGroup(
              child: Column(
                children: [
                  GlassButton(
                    icon: Icons.folder_open,
                    label: 'Open',
                    onPressed: () {},
                  ),
                  GlassButton.iconOnly(
                    icon: Icons.play_arrow,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 仅 label 路径经 GlassContainer 渲染 BackdropFilter，并自动接入外层 BackdropGroup。
      expect(find.byType(BackdropFilter), findsOneWidget);
      final ro = backdropRenderObject(tester, find.byType(BackdropFilter));
      expect(ro.backdropKey, isNotNull);
    });

    testWidgets('用例④-e 双组异 key 隔离：normal 组与 thin 组各自独立 backdropKey', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                BackdropGroup(
                  child: const GlassContainer(
                    key: ValueKey('normal-card'),
                    tier: GlassTier.normal,
                    child: Text('normal'),
                  ),
                ),
                BackdropGroup(
                  child: const GlassContainer(
                    key: ValueKey('thin-card'),
                    tier: GlassTier.thin,
                    child: Text('thin'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final normalRo = backdropRenderObject(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('normal-card')),
          matching: find.byType(BackdropFilter),
        ),
      );
      final thinRo = backdropRenderObject(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('thin-card')),
          matching: find.byType(BackdropFilter),
        ),
      );
      expect(normalRo.backdropKey, isNotNull);
      expect(thinRo.backdropKey, isNotNull);
      expect(thinRo.backdropKey, isNot(same(normalRo.backdropKey)));
    });

    testWidgets(
      '用例④-f EmptyState thin 组独立隔离：dragHint(σ8) 有独立 key，openButton(σ11.5) 不共 key',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: l10nDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: EmptyState(onOpenFile: () {})),
          ),
        );
        await tester.pump();

        // openButton（GlassButton label 路径，默认 GlassTier.normal σ11.5）与
        // dragHint（GlassTier.thin σ8.0）在居中 Stack 交叉淡入淡出期重叠，
        // 严禁共享同一 BackdropKey（T-09-13 异 σ 红线 + W2 重叠停止规则）。
        final buttonBackdrop = find.descendant(
          of: find.byType(GlassButton),
          matching: find.byType(BackdropFilter),
        );
        final allBackdrops = find.descendant(
          of: find.byType(EmptyState),
          matching: find.byType(BackdropFilter),
        );
        expect(buttonBackdrop, findsOneWidget);
        expect(allBackdrops, findsNWidgets(2));

        final buttonRo = backdropRenderObject(tester, buttonBackdrop);
        expect(
          buttonRo.backdropKey,
          isNull,
          reason: 'openButton(σ11.5) 不入 thin 组',
        );

        final thinCandidates = allBackdrops
            .evaluate()
            .map((e) => e.renderObject)
            .whereType<RenderBackdropFilter>()
            .where((ro) => !identical(ro, buttonRo))
            .toList(growable: false);
        expect(thinCandidates, hasLength(1));
        expect(
          thinCandidates.single.backdropKey,
          isNotNull,
          reason: 'dragHint(σ8) 必须位于独立 thin BackdropGroup 内',
        );
      },
    );
  });
}
