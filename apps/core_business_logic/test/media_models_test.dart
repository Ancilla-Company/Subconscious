import 'dart:convert';
import 'dart:typed_data';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('MediaLimits', () {
    test('kinds match the engine', () {
      expect(MediaLimits.kindOf('image/png'), 'image');
      expect(MediaLimits.kindOf('audio/webm;codecs=opus'), 'audio');
      expect(MediaLimits.kindOf('VIDEO/MP4'), 'video');
      expect(MediaLimits.kindOf('text/markdown'), 'text');
      expect(MediaLimits.kindOf('application/json'), 'text');
      expect(MediaLimits.kindOf('application/pdf'), 'document');
      expect(MediaLimits.kindOf('application/octet-stream'), 'document');
    });

    test('defaults are the engine numbers and the JSON overrides them', () {
      const MediaLimits defaults = MediaLimits();
      expect(defaults.limitFor('audio/wav'), 25 * 1024 * 1024);
      expect(defaults.limitFor('video/mp4'), 100 * 1024 * 1024);
      expect(defaults.maxAttachments, 5);
      final MediaLimits served = MediaLimits.fromJson(<String, dynamic>{
        'maxAttachments': 3,
        'kinds': <String, dynamic>{'audio': 1000, 'bad': 'x'},
      });
      expect(served.maxAttachments, 3);
      expect(served.limitFor('audio/wav'), 1000);
      // A kind the engine did not list falls back to the document limit.
      expect(served.limitForKind('video'), served.limitForKind('document'));
    });

    test('a malformed answer keeps the defaults', () {
      expect(
        MediaLimits.fromJson(<String, dynamic>{'kinds': 'nope'}).kinds,
        const MediaLimits().kinds,
      );
    });
  });

  group('formatting', () {
    test('sizes', () {
      expect(formatByteSize(12), '12 B');
      expect(formatByteSize(2048), '2 KB');
      expect(formatByteSize(1536 * 1024), '1.5 MB');
      expect(formatByteSize(25 * 1024 * 1024), '25 MB');
    });

    test('durations', () {
      expect(formatClockDuration(const Duration(seconds: 7)), '0:07');
      expect(formatClockDuration(const Duration(seconds: 62)), '1:02');
      expect(formatClockDuration(const Duration(seconds: 3723)), '1:02:03');
    });
  });

  group('attachments on the wire', () {
    test('a message carries its attachments and writes them back', () {
      final ChatMessage message = ChatMessage.fromJson(<String, dynamic>{
        'uuid': 'm',
        'threadUuid': 't',
        'role': 'user',
        'content': 'hi',
        'attachments': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'a',
            'name': 'note.wav',
            'mediaType': 'audio/wav',
            'kind': 'audio',
            'size': 9,
            'durationMs': 1500,
            'transcript': 'hello',
          },
        ],
      });
      final MessageAttachment item = message.attachments.single;
      expect(item.duration, const Duration(milliseconds: 1500));
      expect(item.transcript, 'hello');
      expect(
        ChatMessage.fromJson(message.toJson()).attachments.single.name,
        'note.wav',
      );
    });

    test('older messages without attachments still read', () {
      final ChatMessage message = ChatMessage.fromJson(<String, dynamic>{
        'uuid': 'm',
        'threadUuid': 't',
        'role': 'assistant',
        'content': 'hi',
      });
      expect(message.attachments, isEmpty);
      expect(message.toJson().containsKey('attachments'), isFalse);
    });

    test('an assistant message carries per-turn telemetry and writes it back', () {
      final ChatMessage message = ChatMessage.fromJson(<String, dynamic>{
        'uuid': 'm',
        'threadUuid': 't',
        'role': 'assistant',
        'content': 'hi',
        'elapsedMs': 1500,
        'inputTokens': 10,
        'outputTokens': 20,
        'totalTokens': 30,
      });
      expect(message.elapsed, const Duration(milliseconds: 1500));
      expect(message.totalTokens, 30);
      expect(message.inputTokens, 10);
      expect(message.outputTokens, 20);
      final Map<String, dynamic> json = message.toJson();
      expect(json['elapsedMs'], 1500);
      expect(json['totalTokens'], 30);
    });

    test('older messages without telemetry read as null and omit the keys', () {
      final ChatMessage message = ChatMessage.fromJson(<String, dynamic>{
        'uuid': 'm',
        'threadUuid': 't',
        'role': 'assistant',
        'content': 'hi',
      });
      expect(message.elapsed, isNull);
      expect(message.totalTokens, isNull);
      expect(message.toJson().containsKey('elapsedMs'), isFalse);
      expect(message.toJson().containsKey('totalTokens'), isFalse);
    });

    test(
      'an inline attachment sends its bytes; an uploaded one only its id',
      () {
        final ChatAttachment inline = ChatAttachment(
          id: 'a',
          name: 'x.txt',
          mediaType: 'text/plain',
          bytes: Uint8List.fromList(<int>[104, 105]),
        );
        expect(inline.toJson(), <String, dynamic>{
          'id': 'a',
          'name': 'x.txt',
          'media_type': 'text/plain',
          'data': base64Encode(<int>[104, 105]),
        });
        expect(inline.size, 2);
        expect(inline.isUploaded, isFalse);
        const ChatAttachment stored = ChatAttachment.uploaded(
          id: 'b',
          name: 'n.wav',
          mediaType: 'audio/wav',
          mediaId: 'media-1',
          sizeBytes: 90000,
        );
        expect(stored.toJson(), <String, dynamic>{
          'id': 'b',
          'media_id': 'media-1',
        });
        expect(stored.size, 90000);
        expect(stored.kind, 'audio');
      },
    );
  });

  group('media routes', () {
    http.Request? last;

    RestEngineClient client(
      Object body, {
      int status = 200,
      Uint8List? bytes,
      Map<String, String> headers = const <String, String>{},
    }) => RestEngineClient(
      baseUri: Uri.parse('http://127.0.0.1:1/api/v1/'),
      token: 'tok',
      client: MockClient((http.Request request) async {
        last = request;
        if (bytes != null) {
          return http.Response.bytes(bytes, status, headers: headers);
        }
        return http.Response(
          status == 204 ? '' : jsonEncode(body),
          status,
          headers: <String, String>{'content-type': 'application/json'},
        );
      }),
    );

    test(
      'upload posts the raw bytes with the name, type and duration',
      () async {
        final MessageAttachment stored =
            await client(<String, dynamic>{
              'id': 'media-1',
              'name': 'my note.wav',
              'mediaType': 'audio/wav',
              'kind': 'audio',
              'size': 3,
              'durationMs': 2000,
            }, status: 201).uploadMedia(
              name: 'my note.wav',
              mediaType: 'audio/wav',
              bytes: Uint8List.fromList(<int>[1, 2, 3]),
              duration: const Duration(seconds: 2),
            );
        expect(last!.method, 'POST');
        expect(last!.url.path, '/api/v1/media');
        expect(last!.url.queryParameters['name'], 'my note.wav');
        expect(last!.url.queryParameters['durationMs'], '2000');
        expect(last!.headers['Content-Type'], 'audio/wav');
        expect(last!.headers['Authorization'], 'Bearer tok');
        expect(last!.bodyBytes, <int>[1, 2, 3]);
        expect(stored.id, 'media-1');
        expect(stored.duration, const Duration(seconds: 2));
      },
    );

    test(
      'an upload the engine refuses throws with the engine message',
      () async {
        final RestEngineClient refusing = client(<String, dynamic>{
          'error': 'Audio files are limited to 25 MB.',
        }, status: 413);
        expect(
          () => refusing.uploadMedia(
            name: 'a',
            mediaType: 'audio/wav',
            bytes: Uint8List(1),
          ),
          throwsA(predicate((Object e) => e.toString().contains('25 MB'))),
        );
      },
    );

    test('limits are read from the engine', () async {
      final MediaLimits limits = await client(<String, dynamic>{
        'maxAttachments': 4,
        'kinds': <String, dynamic>{'audio': 5},
      }).mediaLimits();
      expect(last!.url.path, '/api/v1/media/limits');
      expect(limits.maxAttachments, 4);
      expect(limits.limitFor('audio/wav'), 5);
    });

    test(
      'deleting escapes the id and download returns bytes and type',
      () async {
        await client(<String, dynamic>{}, status: 204).deleteMedia('a/b');
        expect(last!.method, 'DELETE');
        expect(last!.url.pathSegments.last, 'a/b');
        final SpeechAudio file = await client(
          <String, dynamic>{},
          bytes: Uint8List.fromList(<int>[9, 8]),
          headers: <String, String>{'content-type': 'audio/wav'},
        ).downloadMedia('media-1');
        expect(last!.url.path, '/api/v1/media/media-1');
        expect(file.bytes, <int>[9, 8]);
        expect(file.mediaType, 'audio/wav');
      },
    );
  });
}
