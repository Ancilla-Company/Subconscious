import 'package:flutter/widgets.dart';

/// What floats over the top of an editor, below its toolbar: notices (a file
/// that changed on disk, a failed save) and the find bar. They hover over the
/// text instead of pushing it down, 8 px under the toolbar, 8 px apart.
///
/// Put it in a [Stack] over the editor. It is as tall as its contents, so the
/// rest of the editor stays clickable.
final class EditorOverlay extends StatelessWidget {
  const EditorOverlay({this.notices = const <Widget>[], this.find, super.key});

  /// Notices, each already followed by its 8 px gap.
  final List<Widget> notices;

  /// The find bar, kept to the right.
  final Widget? find;

  @override
  Widget build(BuildContext context) {
    // Always positioned, so that an empty overlay does not make the Stack it
    // sits in as small as itself.
    if (notices.isEmpty && find == null) {
      return const Positioned(top: 0, left: 0, child: SizedBox.shrink());
    }
    return Positioned(
      top: 8,
      left: 12,
      right: 12,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ...notices,
          if (find != null)
            Align(
              alignment: Alignment.centerRight,
              // 20 px from the editor's right edge, clear of its scrollbar.
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: find,
              ),
            ),
        ],
      ),
    );
  }
}
