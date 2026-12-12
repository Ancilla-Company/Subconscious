import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import 'app_form_theme.dart';
import 'app_form_widgets.dart';

/// A private form for an API key, token or password (with a username for basic authentication).
///
/// The fields are masked and opt out of suggestions, auto-correct and autofill. The widget does not
/// log, copy or keep the value anywhere but its own text controllers, which are cleared on
/// [resetKey] changes and on dispose; [onSubmit] hands the value to the caller, which must send it
/// straight to the engine and never into a chat message.
final class AppCredentialForm extends StatefulWidget {
  const AppCredentialForm({
    required this.secretLabel,
    required this.onSubmit,
    this.needsUsername = false,
    this.usernameLabel,
    this.isBusy = false,
    this.error,
    this.onCancel,
    this.submitLabel,
    this.cancelLabel,
    this.resetKey,
    this.helperText,
    super.key,
  });

  /// What the secret is called, for example `API key`.
  final String secretLabel;
  final bool needsUsername;
  /// Null uses the translated "Username".
  final String? usernameLabel;

  /// Receives the typed value (and the username when [needsUsername]).
  final void Function(String secret, String? username) onSubmit;

  /// Disables the fields and the buttons while the value is being saved.
  final bool isBusy;

  /// Why the last attempt failed; shown under the fields. The typed text is kept for a retry.
  final Object? error;

  /// When set, a cancel button is shown.
  final VoidCallback? onCancel;
  /// Button texts; null uses the translated "Save" and "Cancel".
  final String? submitLabel;
  final String? cancelLabel;

  /// Changing this clears the fields (a different request or connection).
  final Object? resetKey;
  final String? helperText;

  @override
  State<AppCredentialForm> createState() => _AppCredentialFormState();
}

final class _AppCredentialFormState extends State<AppCredentialForm> {
  final TextEditingController _secret = TextEditingController();
  final TextEditingController _username = TextEditingController();

  @override
  void initState() {
    super.initState();
    _secret.addListener(_changed);
    _username.addListener(_changed);
  }

  @override
  void didUpdateWidget(AppCredentialForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetKey != widget.resetKey) {
      _secret.clear();
      _username.clear();
    }
  }

  @override
  void dispose() {
    _secret.removeListener(_changed);
    _username.removeListener(_changed);
    _secret.dispose();
    _username.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  bool get _canSubmit =>
      !widget.isBusy &&
      _secret.text.trim().isNotEmpty &&
      (!widget.needsUsername || _username.text.trim().isNotEmpty);

  void _submit() {
    if (!_canSubmit) return;
    widget.onSubmit(
      _secret.text.trim(),
      widget.needsUsername ? _username.text.trim() : null,
    );
  }

  @override
  Widget build(BuildContext context) => AppFormTheme(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (widget.needsUsername) ...<Widget>[
          AppTextField(
            key: const ValueKey<String>('credential-username'),
            label: widget.usernameLabel ?? context.tr('kit.username', 'Username'),
            controller: _username,
            enabled: !widget.isBusy,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 8),
        ],
        AppTextField(
          key: const ValueKey<String>('credential-secret'),
          label: widget.secretLabel,
          controller: _secret,
          enabled: !widget.isBusy,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          helperText: widget.helperText,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
        ),
        if (widget.error case final Object error) ...<Widget>[
          const SizedBox(height: 6),
          AppFormError(error: error),
        ],
        const SizedBox(height: 8),
        AppButtonRow(
          children: <Widget>[
            if (widget.onCancel != null)
              TextButton(
                key: const ValueKey<String>('credential-cancel'),
                onPressed: widget.isBusy ? null : widget.onCancel,
                child: Text(widget.cancelLabel ?? context.tr('kit.cancel', 'Cancel')),
              ),
            FilledButton(
              key: const ValueKey<String>('credential-submit'),
              onPressed: _canSubmit ? _submit : null,
              child: Text(
                widget.isBusy
                    ? context.tr('kit.saving', 'Saving…')
                    : widget.submitLabel ?? context.tr('kit.save', 'Save'),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
