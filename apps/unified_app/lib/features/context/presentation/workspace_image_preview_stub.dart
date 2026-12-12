import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

final class WorkspaceImagePreview extends StatelessWidget {
  const WorkspaceImagePreview({
    required this.bytes,
    required this.isSvg,
    super.key,
  });

  final Uint8List bytes;
  final bool isSvg;

  @override
  Widget build(BuildContext context) => Center(
    child: Text(
      context.tr(
        'context.preview.imageUnavailable',
        'Native image previews are unavailable on this platform.',
      ),
    ),
  );
}
