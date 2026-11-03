/// A file kept with a message. The bytes stay on the engine; fetch them with
/// `RestEngineClient.downloadMedia(id)`.
final class MessageAttachment {
  const MessageAttachment({
    required this.id,
    required this.name,
    required this.mediaType,
    required this.kind,
    required this.size,
    this.durationMs,
    this.transcript,
  });

  final String id;
  final String name;
  final String mediaType;

  /// `text`, `document`, `image`, `audio` or `video`.
  final String kind;
  final int size;
  final int? durationMs;

  /// What was said, when the engine turned audio into text.
  final String? transcript;

  Duration? get duration =>
      durationMs == null ? null : Duration(milliseconds: durationMs!);

  factory MessageAttachment.fromJson(Map<String, dynamic> json) =>
      MessageAttachment(
        id: json['id'] as String,
        name: json['name'] as String,
        mediaType: (json['mediaType'] as String?) ?? 'application/octet-stream',
        kind: (json['kind'] as String?) ?? 'document',
        size: (json['size'] as num?)?.toInt() ?? 0,
        durationMs: (json['durationMs'] as num?)?.toInt(),
        transcript: json['transcript'] as String?,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'mediaType': mediaType,
    'kind': kind,
    'size': size,
    if (durationMs != null) 'durationMs': durationMs,
    if (transcript != null) 'transcript': transcript,
  };

  static List<MessageAttachment> listFromJson(Object? value) => value is List
      ? <MessageAttachment>[
          for (final Object? item in value)
            if (item is Map<String, dynamic>) MessageAttachment.fromJson(item),
        ]
      : const <MessageAttachment>[];
}

/// How much of each kind of file the engine accepts. The engine is the one
/// source of these numbers; the defaults only apply until it has answered.
final class MediaLimits {
  const MediaLimits({
    this.maxAttachments = 5,
    this.kinds = const <String, int>{
      'text': 10 * _mb,
      'document': 20 * _mb,
      'image': 20 * _mb,
      'audio': 25 * _mb,
      'video': 100 * _mb,
    },
  });

  static const int _mb = 1024 * 1024;

  /// The most inline (base64) bytes the engine takes in one message, used when
  /// the engine cannot be asked to store a file.
  static const int inlineFileBytes = 2 * _mb;

  final int maxAttachments;
  final Map<String, int> kinds;

  int limitForKind(String kind) => kinds[kind] ?? kinds['document'] ?? 20 * _mb;

  /// The kind of a media type, the way the engine decides it.
  static String kindOf(String mediaType) {
    final String base = mediaType.split(';').first.trim().toLowerCase();
    if (base.startsWith('image/')) return 'image';
    if (base.startsWith('audio/')) return 'audio';
    if (base.startsWith('video/')) return 'video';
    if (base.startsWith('text/') ||
        base == 'application/json' ||
        base == 'application/xml' ||
        base == 'application/yaml' ||
        base == 'application/toml') {
      return 'text';
    }
    return 'document';
  }

  int limitFor(String mediaType) => limitForKind(kindOf(mediaType));

  factory MediaLimits.fromJson(Map<String, dynamic> json) {
    final Object? raw = json['kinds'];
    return MediaLimits(
      maxAttachments: (json['maxAttachments'] as num?)?.toInt() ?? 5,
      kinds: raw is Map
          ? <String, int>{
              for (final MapEntry<dynamic, dynamic> entry in raw.entries)
                if (entry.key is String && entry.value is num)
                  entry.key as String: (entry.value as num).toInt(),
            }
          : const MediaLimits().kinds,
    );
  }
}

/// A size such as `2.5 MB`, for messages shown to the user.
String formatByteSize(int bytes) {
  const int kb = 1024;
  const int mb = kb * 1024;
  if (bytes >= mb) {
    final double value = bytes / mb;
    return '${value >= 10 ? value.round() : value.toStringAsFixed(1)} MB';
  }
  if (bytes >= kb) return '${(bytes / kb).round()} KB';
  return '$bytes B';
}

/// A length such as `0:07` or `1:02:03`.
String formatClockDuration(Duration value) {
  final int seconds = value.inSeconds;
  final int hours = seconds ~/ 3600;
  final int minutes = (seconds % 3600) ~/ 60;
  final String secs = (seconds % 60).toString().padLeft(2, '0');
  return hours > 0
      ? '$hours:${minutes.toString().padLeft(2, '0')}:$secs'
      : '$minutes:$secs';
}
