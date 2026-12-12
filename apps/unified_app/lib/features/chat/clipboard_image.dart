import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// An image read from the system clipboard, ready to attach.
typedef ClipboardImageData = ({Uint8List bytes, String mediaType});

/// Reads an image from the system clipboard, or null when there is none.
typedef ClipboardImageReader = Future<ClipboardImageData?> Function();

const MethodChannel _clipboardChannel = MethodChannel(
  'company.ancilla.subconscious/clipboard',
);

/// Whether [readClipboardImage] can see clipboard images on this platform.
///
/// Flutter's own clipboard API is text-only, so desktop image paste needs the
/// native runner. Mobile keyboards deliver pasted images through the text
/// field's content-insertion hook instead.
bool get clipboardImagesSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

/// Reads a screenshot or copied image from the clipboard through the Windows
/// runner (`windows/runner/clipboard_image.cpp`).
///
/// Returns null when the platform is unsupported, the clipboard holds text
/// (a normal text paste should win), or there is no image. A DIB-only image
/// arrives as BMP and is re-encoded as PNG, which models accept and which is
/// far smaller.
Future<ClipboardImageData?> readClipboardImage() async {
  if (!clipboardImagesSupported) return null;
  final Map<Object?, Object?>? result;
  try {
    result = await _clipboardChannel.invokeMapMethod<Object?, Object?>(
      'readImage',
    );
  } on MissingPluginException {
    // An older runner without the channel: behave as "no image".
    return null;
  }
  if (result == null) return null;
  final Object? bytes = result['bytes'];
  final Object? mediaType = result['mediaType'];
  if (bytes is! Uint8List || bytes.isEmpty || mediaType is! String) {
    return null;
  }
  if (mediaType == 'image/bmp') {
    final Uint8List? png = await _encodePng(bytes);
    if (png != null) return (bytes: png, mediaType: 'image/png');
  }
  return (bytes: bytes, mediaType: mediaType);
}

Future<Uint8List?> _encodePng(Uint8List encoded) async {
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(encoded);
    image = (await codec.getNextFrame()).image;
    final ByteData? data = await image.toByteData(
      format: ui.ImageByteFormat.png,
    );
    return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } on Object catch (error) {
    debugPrint('Could not convert the pasted bitmap to PNG: $error');
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}
