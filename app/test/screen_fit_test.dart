import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tetra_terminal/ui/screen_fit.dart';

void main() {
  test('the font scale is limited only on narrow screens', () {
    expect([ScreenFit.maxTextScale(320), ScreenFit.maxTextScale(359), ScreenFit.maxTextScale(360), ScreenFit.maxTextScale(430)], [1.1, 1.1, null, null]);
  });

  Future<double> scaleSeen(WidgetTester t, double width, double system) async {
    t.view.physicalSize = Size(width, 600);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = system;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    late double seen;
    await t.pumpWidget(MaterialApp(
      builder: ScreenFit.builder,
      home: Builder(builder: (c) {
        seen = MediaQuery.textScalerOf(c).scale(10) / 10;
        return const SizedBox();
      }),
    ));
    return seen;
  }

  testWidgets('a large system font is cut to 1.1 on a PoC radio, kept on a phone', (t) async {
    expect(await scaleSeen(t, 320, 1.3), closeTo(1.1, 1e-9), reason: 'PDC680-like screen');
    expect(await scaleSeen(t, 320, 0.9), closeTo(0.9, 1e-9), reason: 'smaller fonts stay');
    expect(await scaleSeen(t, 400, 1.3), closeTo(1.3, 1e-9), reason: 'phone: system setting wins');
  });
}
