import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import '../tokens/app_radii.dart';
import 'app_banner.dart';
import 'app_dialog.dart';
import 'app_icon_button.dart';

/// What one line of an [AppDiffView] is.
enum AppDiffLineKind {
  /// Unchanged, shown for context around a change.
  context,

  /// Only in the new text.
  added,

  /// Only in the old text.
  removed,

  /// The `@@ -a,b +c,d @@` header that starts a block of changes.
  hunk,
}

/// One line of a diff with its numbers in the old and the new text (null on
/// the side the line is not in).
final class AppDiffLine {
  const AppDiffLine({
    required this.kind,
    required this.text,
    this.oldNumber,
    this.newNumber,
  });

  final AppDiffLineKind kind;
  final String text;
  final int? oldNumber;
  final int? newNumber;
}

final RegExp _hunkHeader = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');

/// The lines of a unified diff (`@@` hunks of ` `, `-` and `+` lines), each
/// numbered. File headers (`---`, `+++`) and `\ No newline` markers are
/// skipped.
List<AppDiffLine> parseUnifiedDiff(String diff) {
  final List<AppDiffLine> lines = <AppDiffLine>[];
  int oldLine = 1;
  int newLine = 1;
  for (final String line in const LineSplitter().convert(diff)) {
    if (line.startsWith('@@')) {
      final RegExpMatch? match = _hunkHeader.firstMatch(line);
      if (match != null) {
        // An empty side is written as "-0,0"; its first line is still 1.
        oldLine = int.parse(match.group(1)!).clamp(1, 1 << 31);
        newLine = int.parse(match.group(2)!).clamp(1, 1 << 31);
      }
      lines.add(AppDiffLine(kind: AppDiffLineKind.hunk, text: line));
    } else if (line.startsWith('+++ ') || line.startsWith('--- ')) {
      continue;
    } else if (line.startsWith('+')) {
      lines.add(
        AppDiffLine(
          kind: AppDiffLineKind.added,
          text: line.substring(1),
          newNumber: newLine++,
        ),
      );
    } else if (line.startsWith('-')) {
      lines.add(
        AppDiffLine(
          kind: AppDiffLineKind.removed,
          text: line.substring(1),
          oldNumber: oldLine++,
        ),
      );
    } else if (line.startsWith(r'\')) {
      continue;
    } else {
      lines.add(
        AppDiffLine(
          kind: AppDiffLineKind.context,
          text: line.isEmpty ? line : line.substring(1),
          oldNumber: oldLine++,
          newNumber: newLine++,
        ),
      );
    }
  }
  return lines;
}

/// A read-only unified diff: a header with a [title], a [subtitle] and a
/// close button, then every line with its old and new line numbers, a `+` or
/// `−` marker and a tint (added lines `primaryContainer`, removed lines
/// `errorContainer`), so it follows the light, dark and custom themes.
///
/// Screen readers hear each line as "Added line 12: …", "Removed line 9: …"
/// or "Unchanged line 3: …". With focus, the arrow keys, Page Up/Down, Home
/// and End scroll it. [truncated] shows a notice that the diff was cut short.
final class AppDiffView extends StatefulWidget {
  const AppDiffView({
    required this.lines,
    required this.title,
    this.subtitle,
    this.truncated = false,
    this.onClose,
    this.closeTooltip,
    this.autofocus = false,
    super.key,
  });

  final List<AppDiffLine> lines;
  final String title;
  final String? subtitle;
  final bool truncated;

  /// Shows a close button in the header; Escape calls it too.
  final VoidCallback? onClose;

  /// The close button's tooltip; defaults to "Close changes".
  final String? closeTooltip;
  final bool autofocus;

  @override
  State<AppDiffView> createState() => _AppDiffViewState();
}

final class _AppDiffViewState extends State<AppDiffView> {
  static const double _lineHeight = 20;
  final ScrollController _scroll = ScrollController();
  final FocusNode _focus = FocusNode(debugLabel: 'AppDiffView');

  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _scrollBy(double delta) {
    if (!_scroll.hasClients) return;
    final ScrollPosition position = _scroll.position;
    _scroll.jumpTo(
      (position.pixels + delta).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  /// The list is built lazily, so its length is an estimate until the end
  /// is laid out: jump again after each frame until the end stays put.
  void _scrollToEnd([int tries = 8]) {
    if (!_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    if (tries == 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (_scroll.position.pixels < _scroll.position.maxScrollExtent) {
        _scrollToEnd(tries - 1);
      }
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final double page = _scroll.hasClients
        ? _scroll.position.viewportDimension * 0.9
        : 400;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _scrollBy(_lineHeight * 2);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _scrollBy(-_lineHeight * 2);
    } else if (key == LogicalKeyboardKey.pageDown) {
      _scrollBy(page);
    } else if (key == LogicalKeyboardKey.pageUp) {
      _scrollBy(-page);
    } else if (key == LogicalKeyboardKey.home) {
      _scrollBy(double.negativeInfinity);
    } else if (key == LogicalKeyboardKey.end) {
      _scrollToEnd();
    } else if (key == LogicalKeyboardKey.escape && widget.onClose != null) {
      widget.onClose!();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String _lineLabel(BuildContext context, AppDiffLine line) {
    final Map<String, Object?> args = <String, Object?>{
      'n': line.newNumber ?? line.oldNumber ?? '',
      'text': line.text.isEmpty
          ? context.tr('kit.diff.blank', 'blank')
          : line.text,
    };
    return switch (line.kind) {
      AppDiffLineKind.added => context.tr(
        'kit.diff.added',
        'Added line {n}: {text}',
        args: args,
      ),
      AppDiffLineKind.removed => context.tr(
        'kit.diff.removed',
        'Removed line {n}: {text}',
        args: args,
      ),
      AppDiffLineKind.context => context.tr(
        'kit.diff.unchanged',
        'Unchanged line {n}: {text}',
        args: args,
      ),
      AppDiffLineKind.hunk => context.tr(
        'kit.diff.hunk',
        'Changes from line {n}',
        args: <String, Object?>{'n': _hunkStart(line.text)},
      ),
    };
  }

  static String _hunkStart(String header) =>
      _hunkHeader.firstMatch(header)?.group(2) ?? '';

  Widget _row(BuildContext context, AppDiffLine line) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final TextStyle base = (theme.textTheme.bodySmall ?? const TextStyle())
        .copyWith(fontFamily: 'monospace', height: 1.45);
    final (Color? background, Color foreground, String marker) =
        switch (line.kind) {
          AppDiffLineKind.added => (
            colors.primaryContainer,
            colors.onPrimaryContainer,
            '+',
          ),
          AppDiffLineKind.removed => (
            colors.errorContainer,
            colors.onErrorContainer,
            '−',
          ),
          AppDiffLineKind.hunk => (
            colors.surfaceContainerHigh,
            colors.onSurfaceVariant,
            '',
          ),
          AppDiffLineKind.context => (null, colors.onSurface, ''),
        };
    final TextStyle numberStyle = base.copyWith(
      color: line.kind == AppDiffLineKind.context
          ? colors.onSurfaceVariant
          : foreground,
    );
    Widget number(int? value) => SizedBox(
      width: 44,
      child: Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Text(
          value?.toString() ?? '',
          textAlign: TextAlign.right,
          style: numberStyle,
        ),
      ),
    );
    final Widget content = line.kind == AppDiffLineKind.hunk
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Text(
              line.text,
              style: base.copyWith(color: foreground),
            ),
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              number(line.oldNumber),
              number(line.newNumber),
              SizedBox(
                width: 16,
                child: Text(
                  marker,
                  style: base.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Expanded(
                child: Text(line.text, style: base.copyWith(color: foreground)),
              ),
            ],
          );
    return Semantics(
      label: _lineLabel(context, line),
      excludeSemantics: true,
      child: ColoredBox(
        color: background ?? Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _lineHeight),
          child: content,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final List<AppDiffLine> lines = widget.lines;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Semantics(
                  header: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      if (widget.subtitle != null)
                        Text(
                          widget.subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (widget.onClose != null)
                AppIconButton(
                  icon: Icons.close,
                  tooltip:
                      widget.closeTooltip ??
                      context.tr('kit.diff.close', 'Close changes'),
                  onPressed: widget.onClose,
                ),
            ],
          ),
        ),
        if (widget.truncated)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: AppBanner(
              message: context.tr(
                'kit.diff.truncated',
                'This change is too large to show in full. Only the first '
                    'part is shown.',
              ),
            ),
          ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: ListenableBuilder(
              listenable: _focus,
              builder: (BuildContext context, Widget? child) => DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLowest,
                  // A visible focus ring while the keys scroll the list.
                  border: Border.all(
                    color: _focus.hasFocus
                        ? colors.primary
                        : colors.outlineVariant,
                  ),
                  borderRadius: AppRadii.standard,
                ),
                child: child,
              ),
              child: Listener(
                onPointerDown: (_) => _focus.requestFocus(),
                child: ClipRRect(
                borderRadius: AppRadii.standard,
                child: Focus(
                  focusNode: _focus,
                  autofocus: widget.autofocus,
                  onKeyEvent: _onKey,
                  child: Semantics(
                    container: true,
                    label: context.tr('kit.diff.list', 'Changes'),
                    child: lines.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                context.tr(
                                  'kit.diff.empty',
                                  'No lines changed.',
                                ),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          )
                        : Scrollbar(
                            controller: _scroll,
                            child: ListView.builder(
                              controller: _scroll,
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              itemCount: lines.length,
                              itemBuilder: (BuildContext context, int index) =>
                                  _row(context, lines[index]),
                            ),
                          ),
                  ),
                ),
              ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Shows an [AppDiffView] in a large dialog under [AppFormTheme], for a diff
/// that has no editor to appear in (a deleted file, a file outside the
/// workspace). The close button and Escape dismiss it.
Future<void> showAppDiffDialog({
  required BuildContext context,
  required List<AppDiffLine> lines,
  required String title,
  String? subtitle,
  bool truncated = false,
}) => showAppDialog<void>(
  context: context,
  builder: (BuildContext context) {
    final Size screen = MediaQuery.sizeOf(context);
    return Dialog(
      shape: const RoundedRectangleBorder(borderRadius: AppRadii.standard),
      child: SizedBox(
        width: (screen.width - 48).clamp(280, 900),
        height: (screen.height - 96).clamp(240, 720),
        child: AppDiffView(
          lines: lines,
          title: title,
          subtitle: subtitle,
          truncated: truncated,
          autofocus: true,
          onClose: () => Navigator.of(context).pop(),
        ),
      ),
    );
  },
);
