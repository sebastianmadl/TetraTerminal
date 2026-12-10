import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tetra_terminal/screens/talkgroups_screen.dart';

void main() {
  // P60-like screen: 360 x 640, status bar 24, tab bar ends the room at 570.
  final d = GroupMenuLayout(below: 250, minTop: 32, bottom: 570, gutter: 16);
  const screen = Size(360, 640);

  test('the menu may use the whole room from the top down to the tab bar', () {
    final c = d.getConstraintsForChild(BoxConstraints.loose(screen));
    expect(c.maxHeight, 538);
    expect(c.maxWidth, 328);
  });

  test('a short menu stays under the status card', () {
    expect(d.getPositionForChild(screen, const Size(328, 200)), const Offset(16, 250));
  });

  test('a long menu moves up just as far as it needs to', () {
    expect(d.getPositionForChild(screen, const Size(328, 420)), const Offset(16, 150));
  });

  test('a menu taller than the room starts at the top and ends at the tab bar', () {
    expect(d.getPositionForChild(screen, const Size(328, 538)), const Offset(16, 32));
  });
}
