import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/chat/engine_llm_provider.dart';
import 'package:unified_app/features/chat/presentation/engine_chat_panel.dart';

EngineLlmProvider _provider() {
  final EngineRepository repository = EngineRepository(
    rest: RestEngineClient(
      baseUri: Uri.parse('http://peer/api/v1/'),
      token: '',
    ),
    socket: PeerEngineSocket(linkProvider: () async => throw StateError('x')),
  );
  return EngineLlmProvider(repository: repository);
}

Widget _app() => MaterialApp(
  home: Scaffold(
    body: EngineChatPanel(provider: _provider(), isComposerEnabled: true),
  ),
);

Finder _field() => find.widgetWithText(TextField, 'Ask anything…');

/// Drives the platform's content-insertion path (what a rich paste / IME image
/// insert does) into the focused text field with the given bytes.
Future<void> _insertImage(
  WidgetTester tester, {
  required String mimeType,
  required List<int> bytes,
}) async {
  await tester.tap(_field());
  await tester.pump();
  final ByteData? message = const JSONMessageCodec().encodeMessage(
    <String, dynamic>{
      'args': <dynamic>[
        -1,
        'TextInputAction.commitContent',
        <String, dynamic>{
          'mimeType': mimeType,
          'data': bytes,
          'uri': 'content://pasted/image',
        },
      ],
      'method': 'TextInputClient.performAction',
    },
  );
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/textinput',
    message,
    (_) {},
  );
  await tester.pump();
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues(<String, String>{}));

  testWidgets('pasting an image adds it as an attachment chip', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_app());

    // A tiny 1x1 PNG stand-in; the composer only needs some non-empty bytes.
    final List<int> png = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    await _insertImage(tester, mimeType: 'image/png', bytes: png);
    // The store attempt reaches out to the (unreachable) engine and falls back
    // to an inline attachment; let that settle.
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    // A chip for the pasted image is shown in the composer.
    expect(find.textContaining('pasted-image-'), findsOneWidget);
  });
}
