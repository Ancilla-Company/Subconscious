import 'package:flutter/material.dart';

/// Reads the system accessibility settings that kit widgets honour.
///
/// Colour and theme variants for high contrast live in the theme tokens; this
/// only reports the flags and derives motion, weight and size from them.
abstract final class AppA11y {
  /// Smallest touch target on iOS (the Human Interface Guidelines ask 44).
  static const double iosMinTarget = 44;

  /// Smallest touch target on Android (Material asks 48).
  static const double androidMinTarget = 48;

  /// The user asked the system to remove or reduce animation.
  static bool reduceMotion(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// The user asked the system for higher-contrast colours.
  static bool highContrast(BuildContext context) =>
      MediaQuery.maybeHighContrastOf(context) ?? false;

  /// The user asked the system for bold text.
  static bool boldText(BuildContext context) =>
      MediaQuery.maybeBoldTextOf(context) ?? false;

  /// [duration], or [Duration.zero] when the user wants reduced motion.
  static Duration motion(BuildContext context, Duration duration) =>
      reduceMotion(context) ? Duration.zero : duration;

  /// [weight], raised to bold when the system asks for bold text.
  static FontWeight weight(BuildContext context, FontWeight weight) =>
      boldText(context) && weight.value < FontWeight.w700.value
      ? FontWeight.w700
      : weight;

  /// [height] grown by the current text scale, so a fixed-height row does not
  /// clip larger text. Never smaller than [height].
  static double scaledHeight(BuildContext context, double height) {
    final double scaled = MediaQuery.textScalerOf(context).scale(height);
    return scaled > height ? scaled : height;
  }

  /// [minTouchTarget] when given, else 48 on Android, 44 on iOS and null (the
  /// control's own size) on desktop and web platforms.
  static double? touchTarget(BuildContext context, double? minTouchTarget) =>
      minTouchTarget ??
      switch (Theme.of(context).platform) {
        TargetPlatform.android || TargetPlatform.fuchsia => androidMinTarget,
        TargetPlatform.iOS => iosMinTarget,
        _ => null,
      };
}
