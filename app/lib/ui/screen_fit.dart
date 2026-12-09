import 'package:flutter/widgets.dart';

/// Keeps the app usable on narrow screens such as PoC radios (Hytera P60,
/// PDC680): the system font size is followed, but only up to a limit that
/// depends on the screen width, so labels and rows do not spill over.
class ScreenFit {
  /// Below this width (logical pixels) the font scale is limited.
  static const narrowWidth = 360.0;

  /// Largest font scale used on a narrow screen.
  static const narrowMaxScale = 1.1;

  /// The largest font scale for a screen [width]; null = no limit.
  static double? maxTextScale(double width) => width < narrowWidth ? narrowMaxScale : null;

  /// `MaterialApp.builder`: applies [maxTextScale] to every route, dialogs
  /// and sheets included.
  static Widget builder(BuildContext context, Widget? child) {
    final max = maxTextScale(MediaQuery.sizeOf(context).width);
    final c = child ?? const SizedBox.shrink();
    return max == null ? c : MediaQuery.withClampedTextScaling(maxScaleFactor: max, child: c);
  }
}
