import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'voice_io.dart';
import 'wav.dart';

/// The short sounds that say dictation started or stopped.
///
/// Start rises (a low note, then a higher one); stop falls (the same two
/// notes the other way round), so the two are alike but easy to tell apart.
abstract interface class Earcons {
  /// Plays the start sound and completes when it has played, so the
  /// microphone can open after it and the sound is not in the recording.
  Future<void> started();

  /// Plays the stop sound; it is not waited for.
  Future<void> stopped();
}

/// No sounds (the default, and in tests).
final class SilentEarcons implements Earcons {
  const SilentEarcons();

  @override
  Future<void> started() async {}

  @override
  Future<void> stopped() async {}
}

/// The two tones, generated here (no sound files), played on [playerFactory]'s
/// player. A sound that cannot be played is skipped: it never stops dictation.
final class ToneEarcons implements Earcons {
  ToneEarcons({ClipPlayer Function()? playerFactory})
    : _playerFactory = playerFactory ?? AudioPlayersClipPlayer.new;

  final ClipPlayer Function() _playerFactory;
  ClipPlayer? _player; // made on first use

  static const int sampleRate = 24000;
  static const double low = 660; // E5
  static const double high = 988; // B5

  /// The longest the start sound may hold up the microphone.
  static const Duration startWait = Duration(milliseconds: 400);

  static final Uint8List startClip = tones(<double>[low, high]);
  static final Uint8List stopClip = tones(<double>[high, low]);

  @override
  Future<void> started() => _play(startClip, wait: true);

  @override
  Future<void> stopped() => _play(stopClip, wait: false);

  Future<void> _play(Uint8List clip, {required bool wait}) async {
    try {
      final ClipPlayer player = _player ??= _playerFactory();
      await player.stop();
      final Future<void> playing = player.play(clip, 'audio/wav');
      if (wait) {
        await playing.timeout(startWait, onTimeout: () {});
      } else {
        unawaited(playing.catchError((Object _) {}));
      }
    } on Object {
      // No sound this time; dictation carries on.
    }
  }

  /// A WAV clip of [notes], each 70 ms with a soft start and end, 15 ms apart.
  static Uint8List tones(
    List<double> notes, {
    Duration note = const Duration(milliseconds: 70),
    Duration gap = const Duration(milliseconds: 15),
    double volume = 0.22,
  }) {
    final int noteSamples = sampleRate * note.inMicroseconds ~/ 1000000;
    final int gapSamples = sampleRate * gap.inMicroseconds ~/ 1000000;
    final int attack = sampleRate * 5 ~/ 1000;
    final int release = sampleRate * 30 ~/ 1000;
    final int total = notes.length * noteSamples + (notes.length - 1) * gapSamples;
    final ByteData pcm = ByteData(total * 2);
    int index = 0;
    for (int n = 0; n < notes.length; n++) {
      for (int i = 0; i < noteSamples; i++) {
        final double envelope = math.min(
          1,
          math.min(i / attack, (noteSamples - i) / release),
        );
        final double value =
            math.sin(2 * math.pi * notes[n] * i / sampleRate) * volume * envelope;
        pcm.setInt16(index++ * 2, (value * 32767).round(), Endian.little);
      }
      if (n < notes.length - 1) index += gapSamples; // silence
    }
    return pcm16ToWav(pcm.buffer.asUint8List(), sampleRate: sampleRate);
  }
}
