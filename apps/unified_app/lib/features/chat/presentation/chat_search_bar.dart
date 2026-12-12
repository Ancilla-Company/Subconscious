import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// A find-in-thread bar that floats over the top of the conversation. It
/// searches the thread's whole stored history (not only what is loaded) and
/// steps through the matches with previous/next buttons: [onNavigate] is told
/// which message to show, and the chat scrolls to it.
///
/// Matches are numbered newest first ("1 of 14" is the newest): the first\r\n/// result opens at the newest match and "Next" goes back in time.
final class ChatSearchBar extends StatefulWidget {
  const ChatSearchBar({
    required this.search,
    required this.onNavigate,
    required this.onClose,
    this.onCleared,
    this.minTouchTarget,
    super.key,
  });

  /// Runs the search against the engine; newest match first.
  final Future<List<ChatMessage>> Function(String text) search;

  /// Called with the match to show (also for the first result of a search).
  final ValueChanged<ChatMessage> onNavigate;
  final VoidCallback onClose;

  /// Called when the query is emptied, so the chat can drop its highlight.
  final VoidCallback? onCleared;
  final double? minTouchTarget;

  @override
  State<ChatSearchBar> createState() => _ChatSearchBarState();
}

final class _ChatSearchBarState extends State<ChatSearchBar> {
  final TextEditingController _query = TextEditingController();
  Timer? _debounce;
  int _version = 0;
  String _searched = '';
  List<ChatMessage> _hits = const <ChatMessage>[];

  /// Index into [_hits] (newest first) of the match being shown.
  int _index = 0;
  bool _loading = false;
  Object? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    final String text = value.trim();
    if (text.isEmpty) {
      _version++;
      setState(() {
        _hits = const <ChatMessage>[];
        _searched = '';
        _loading = false;
        _error = null;
      });
      widget.onCleared?.call();
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () => _run(text));
  }

  Future<void> _run(String text) async {
    final int version = ++_version;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<ChatMessage> hits = await widget.search(text);
      if (!mounted || version != _version) return;
      setState(() {
        _hits = hits;
        _searched = text;
        _index = 0;
        _loading = false;
      });
      if (hits.isNotEmpty) widget.onNavigate(hits.first);
    } on Object catch (error) {
      if (!mounted || version != _version) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _go(int index) {
    if (_hits.isEmpty) return;
    final int next = index.clamp(0, _hits.length - 1);
    setState(() => _index = next);
    widget.onNavigate(_hits[next]);
  }

  /// Matches are listed newest first: next goes back in time.
  void _next() => _go(_index + 1);
  void _previous() => _go(_index - 1);

  String _status(BuildContext context) {
    if (_error != null) {
      return context.tr('chat.search.error', "Couldn't search");
    }
    if (_loading) return context.tr('chat.search.searching', 'Searching…');
    if (_searched.isEmpty) return '';
    if (_hits.isEmpty) return context.tr('chat.search.noResults', 'No results');
    return context.tr(
      'chat.search.position',
      '{n} of {total}',
      args: <String, Object?>{'n': _index + 1, 'total': _hits.length},
    );
  }

  /// Enter: a changed query searches now; otherwise on to the next match.
  void _enter() {
    final String text = _query.text.trim();
    if (text.isEmpty) return;
    if (text != _searched) {
      _debounce?.cancel();
      unawaited(_run(text));
    } else {
      _next();
    }
  }

  @override
  Widget build(BuildContext context) {
    final String status = _status(context);
    return AppFloatingSearchBar(
    controller: _query,
    hintText: context.tr('chat.search.hint', 'Search this thread'),
    autofocus: true,
    onChanged: _onChanged,
    onNext: _enter,
    onPrevious: _previous,
    onClose: widget.onClose,
    status: status,
    statusIsError: _error != null,
    statusSemanticLabel: status.isEmpty
        ? null
        : context.tr(
            'chat.search.statusSemantic',
            'Search: {status}',
            args: <String, Object?>{'status': status},
          ),
    canStep: _hits.isNotEmpty,
    previousTooltip: context.tr(
      'chat.search.previous',
      'Previous match (newer, Shift+Enter)',
    ),
    nextTooltip: context.tr('chat.search.next', 'Next match (older, Enter)'),
    closeTooltip: context.tr('chat.search.close', 'Close search (Esc)'),
    minTouchTarget: widget.minTouchTarget,
    );
  }
}

