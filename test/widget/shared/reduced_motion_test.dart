import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/ui/shared/glass_widgets.dart';
import 'package:simple_player_flutter/ui/shared/spin_control.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

Widget _host(Widget child, {bool reduce = true}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduce),
    child: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  testWidgets('Reduced motion replaces the spin value on the first frame', (
    tester,
  ) async {
    var index = 0;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, update) => SpinControl(
            options: const ['First', 'Second'],
            currentIndex: index,
            onChanged: (value) => update(() => index = value),
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pump();
    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SpinControl),
        matching: find.byType(SlideTransition),
      ),
      findsNothing,
    );
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pump();
    expect(find.text('Second'), findsNothing);
    expect(find.text('First'), findsOneWidget);
  });

  for (final iconOnly in [true, false]) {
    testWidgets(
      'Glass button stays at 1x with focus and hover (iconOnly=$iconOnly)',
      (tester) async {
        final node = FocusNode();
        addTearDown(node.dispose);
        var taps = 0;
        final button = iconOnly
            ? GlassButton.iconOnly(
                icon: Icons.play_arrow,
                focusNode: node,
                onPressed: () => taps++,
              )
            : GlassButton(
                icon: Icons.play_arrow,
                label: 'Play',
                focusNode: node,
                onPressed: () => taps++,
              );
        Finder inside(Type type) => find.descendant(
          of: find.byType(GlassButton),
          matching: find.byType(type),
        );
        double scale() =>
            tester.widget<ScaleTransition>(inside(ScaleTransition)).scale.value;
        await tester.pumpWidget(_host(button, reduce: false));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer();
        final center = tester.getCenter(find.byType(GlassButton));
        await mouse.moveTo(center);
        await tester.pumpAndSettle();
        expect(scale(), greaterThan(1));
        await tester.pumpWidget(_host(button));
        expect(scale(), 1);
        await mouse.moveTo(Offset.zero);
        await mouse.moveTo(center);
        await tester.pumpAndSettle();
        expect(scale(), 1);
        expect(
          tester.widget<InkWell>(inside(InkWell)).hoverColor,
          Tokens.bgHover,
        );
        await mouse.down(center);
        await tester.pump(kPressTimeout + const Duration(milliseconds: 1));
        expect(scale(), 1);
        await mouse.up();
        await tester.pumpAndSettle();
        expect(taps, 1);
        node.requestFocus();
        await tester.pumpAndSettle();
        final outlines = tester
            .widgetList<DecoratedBox>(inside(DecoratedBox))
            .where((box) => box.position == DecorationPosition.foreground);
        expect(
          outlines.any(
            (box) =>
                (box.decoration as BoxDecoration).border?.top.color ==
                Tokens.controlBarBorderWhite,
          ),
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        expect(taps, 2);
        await mouse.removePointer();
      },
    );
  }
}
