import 'package:flutter/material.dart';

// Why the editors need this file
//
// Flutter sizes a scrollbar's track from the scroll position's
// viewportDimension, not from the box the Scrollbar widget covers. A text
// field's contentPadding sits outside its scroll viewport, so a field with
// 16 px of padding at the top and bottom has a viewport 32 px shorter than
// the editor, and any scrollbar driven by it, the field's own or one wrapped
// around it, stops short of the window's bottom edge.
//
// The padding must be the real one: at VisualDensity.compact (the form
// theme's) a field's padding is 8 px smaller than its contentPadding, so the
// editors give their fields standard density.

/// A scroll controller for a text field whose vertical padding should count
/// as part of the scrolling content.
///
/// Its position reports a viewport [padding] taller than the field's real
/// one. To a scrollbar that is the editor's whole height, with the content
/// and its padding scrolling inside it (the scroll range is the same either
/// way), so the track runs from the editor's top to its bottom edge.
final class PaddedViewportScrollController extends ScrollController {
  PaddedViewportScrollController({
    required this.padding,
    super.initialScrollOffset,
  });

  /// The field's top plus bottom padding.
  final double padding;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _PaddedViewportPosition(
    padding: padding,
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

final class _PaddedViewportPosition extends ScrollPositionWithSingleContext {
  _PaddedViewportPosition({
    required this.padding,
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  final double padding;

  @override
  double get viewportDimension => super.viewportDimension + padding;
}

/// The scroll behaviour inside an editor: no built-in scrollbars at all.
///
/// EditableText turns scrollbars on for every multiline field, but the
/// behaviour it wraps still asks this one to build the bar, and this one
/// builds none, so the editor's own full-height Scrollbar is the only one.
final class NoScrollbarBehavior extends MaterialScrollBehavior {
  const NoScrollbarBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}
