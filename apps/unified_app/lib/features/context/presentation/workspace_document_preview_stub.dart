import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

final class WorkspaceDocumentPreview extends StatelessWidget {
  const WorkspaceDocumentPreview({
    required this.bytes,
    required this.kind,
    super.key,
  });

  final Uint8List bytes;
  final String kind;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        context.tr(
          'context.preview.unavailable',
          'PDF and DOCX previews are unavailable on this platform.',
        ),
        textAlign: TextAlign.center,
      ),
    ),
  );
}
