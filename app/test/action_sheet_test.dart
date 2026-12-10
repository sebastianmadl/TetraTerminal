import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tetra_terminal/ui/adaptive.dart';

void main() {
  // The contact sheet: title plus five actions, Edit and Delete last.
  Future<String?> pick(WidgetTester t, Size screen, String label) async {
    t.view.physicalSize = screen;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    String? picked;
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async {
                picked = await showActions<String>(c, title: 'OE4SXM', message: 'ISSI 2320997', actions: const [
                  SheetAction('Call', 'call'),
                  SheetAction('Message', 'message'),
                  SheetAction('Add to favourites', 'favorite'),
                  SheetAction('Edit', 'edit'),
                  SheetAction('Delete', 'delete', destructive: true),
                ]);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull, reason: 'no overflow');
    await t.scrollUntilVisible(find.text(label), 50, scrollable: find.byType(Scrollable).last);
    await t.tap(find.text(label));
    await t.pumpAndSettle();
    return picked;
  }

  testWidgets('Edit and Delete can be reached on a small PoC screen', (t) async {
    expect(await pick(t, const Size(320, 480), 'Delete'), 'delete');
    expect(await pick(t, const Size(320, 480), 'Edit'), 'edit');
  });

  testWidgets('and on a phone', (t) async {
    expect(await pick(t, const Size(400, 800), 'Delete'), 'delete');
  });
}
