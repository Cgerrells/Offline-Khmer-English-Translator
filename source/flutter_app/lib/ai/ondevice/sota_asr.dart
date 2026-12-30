import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'combine_listeners.dart';

/// Output of the Sota CTC encoder: log-probabilities of shape [frames, vocabSize].
class SotaFrames {
  SotaFrames(this.logProbs, this.frames, this.vocabSize);

  /// Row-major log-probabilities, `frames * vocabSize` values.
  final Float32List logProbs;

  /// Number of time frames.
  final int frames;

  /// Vocabulary size (number of columns per frame).
  final int vocabSize;
}

/// Runs the Sota encoder on mono 16 kHz float samples in -1..1.
typedef SotaEncoder = Future<SotaFrames> Function(Float32List samples);

/// CTC blank token id; ids below [kSotaNSpecial] are special and never printed.
const int kSotaBlank = 4;
const int kSotaNSpecial = 5;

/// Splits [samples] (mono 16 kHz floats) into pieces of at most 15 s, cut at
/// the quietest 0.1 s window between 8 s and 15 s. Port of `split` from
/// `sota_infer.py`. Trailing audio of 0.1 s or less is dropped.
List<Float32List> splitAtQuiet(Float32List samples) {
  const sr = 16000;
  const W = sr ~/ 10; // 0.1 s window
  final parts = <Float32List>[];
  var s = 0;
  while (samples.length - s > 15 * sr) {
    // Candidate cut points: window starts from s + 8 s up to s + 15 s - W,
    // stepping by W / 2.
    var bestStart = s + 8 * sr;
    var bestEnergy = double.infinity;
    for (var a = s + 8 * sr; a < s + 15 * sr - W; a += W ~/ 2) {
      var e = 0.0;
      for (var i = a; i < a + W; i++) {
        final v = samples[i];
        e += v * v;
      }
      if (e < bestEnergy) {
        bestEnergy = e;
        bestStart = a;
      }
    }
    final cut = bestStart + W ~/ 2;
    parts.add(Float32List.sublistView(samples, s, cut));
    s = cut;
  }
  if (samples.length - s > sr ~/ 10) {
    parts.add(Float32List.sublistView(samples, s));
  }
  return parts;
}

/// CTC greedy decoding: argmax per frame, collapse repeats separated by blank.
/// Port of `greedy` from `sota_infer.py`.
List<int> ctcGreedy(SotaFrames f) {
  final out = <int>[];
  var prev = -1;
  for (var t = 0; t < f.frames; t++) {
    final row = t * f.vocabSize;
    var best = 0;
    var bestVal = f.logProbs[row];
    for (var v = 1; v < f.vocabSize; v++) {
      final val = f.logProbs[row + v];
      if (val > bestVal) {
        bestVal = val;
        best = v;
      }
    }
    if (best != prev && best != kSotaBlank) {
      out.add(best);
    }
    prev = best;
  }
  return out;
}

/// How sure the model is of the tokens it wrote, 0..1: the mean over the tokens of
/// each one's highest probability. 1 when it wrote nothing.
double ctcConfidence(SotaFrames f) {
  var sum = 0.0;
  var tokens = 0;
  var prev = kSotaBlank;
  var peak = 0.0;
  for (var t = 0; t <= f.frames; t++) {
    var best = kSotaBlank;
    var p = 0.0;
    if (t < f.frames) {
      final row = t * f.vocabSize;
      best = 0;
      for (var v = 1; v < f.vocabSize; v++) {
        if (f.logProbs[row + v] > f.logProbs[row + best]) best = v;
      }
      p = math.exp(math.min(0.0, f.logProbs[row + best]));
    }
    if (best != prev) {
      if (prev != kSotaBlank) {
        sum += peak;
        tokens++;
      }
      peak = 0;
    }
    peak = math.max(peak, p);
    prev = best;
  }
  return tokens == 0 ? 1 : sum / tokens;
}

/// Joins vocabulary tokens for [ids], skipping special ids (< 5).
/// Port of `decode` from `sota_infer.py`.
String sotaDecode(List<String> vocab, List<int> ids) {
  final sb = StringBuffer();
  for (final i in ids) {
    if (kSotaNSpecial <= i && i < vocab.length) {
      sb.write(vocab[i]);
    }
  }
  return sb.toString();
}

/// One piece of a long clip as one listener heard it: the text it wrote, how
/// sure it is, and the frames behind the text (null when the model gave
/// none). [index] is the piece's number in the clip, so the two listeners'
/// parts can be matched.
class HeardPart {
  const HeardPart(this.index, this.text, this.confidence, this.frames, {this.careful});

  final int index;
  final String text;
  final double confidence;
  final HeardFrames? frames;

  /// The text of a slower, more careful search, when the listener has one.
  final String? careful;
}

/// What the Khmer model made of a clip.
class Hearing {
  const Hearing(this.text, this.confidence, {this.parts = const []});

  static const nothing = Hearing('', 1);

  final String text;

  /// See [ctcConfidence].
  final double confidence;

  /// One entry per piece of the clip, in order; empty when the caller did
  /// not fill them.
  final List<HeardPart> parts;

  static final RegExp _letter = RegExp(r'\p{L}|\p{N}', unicode: true);
  static final RegExp _khmer = RegExp(r'[\u1780-\u17ff]');
  static final RegExp _latin = RegExp(r'[A-Za-z]');

  /// Text made up from noise. Measured: noise gave at most 0.31; of 100 clips of real
  /// Khmer, down to one second, 99 gave over 0.47.
  bool get isNoise => text.isNotEmpty && (confidence < 0.4 || !_letter.hasMatch(text));

  /// So sure it is Khmer that the language detector need not be asked. On 510 clips
  /// this took wrong languages from 29 to 11.
  bool get isSurelyKhmer {
    final khmer = _khmer.allMatches(text).length;
    return khmer > 0 && khmer >= _latin.allMatches(text).length && confidence >= 0.65;
  }

  /// True when the model wrote only English letters: at least one A-Z letter
  /// and no Khmer letter.
  bool get isLatin =>
      _latin.hasMatch(text) && !_khmer.hasMatch(text);
}

/// End-to-end Sota ASR: splits long audio, runs the injected [encoder] on each
/// piece and greedily decodes CTC output. The greedy path of `run` from
/// `sota_infer.py` (no beam search, no resampling).
class SotaAsr {
  SotaAsr(String tokensJson, this.encoder)
      : vocab = (jsonDecode(tokensJson) as List).cast<String>();

  final List<String> vocab;
  final SotaEncoder encoder;

  /// The vocabulary prepared for spelling, built from this listener's own
  /// vocabulary.
  late final SpellingTable spelling = SpellingTable(vocab,
      blank: kSotaBlank, special: const {0, 1, 2, 3, 4});

  /// Transcribes mono 16 kHz float samples in -1..1.
  Future<Hearing> transcribe(Float32List samples) async {
    final parts = <HeardPart>[];
    for (final part in splitAtQuiet(samples)) {
      final frames = await encoder(part);
      final text = sotaDecode(vocab, ctcGreedy(frames));
      final confidence = ctcConfidence(frames);
      parts.add(HeardPart(parts.length, text, confidence,
          HeardFrames.keep(frames.logProbs, frames.frames, frames.vocabSize, kSotaBlank)));
    }
    final heard = parts.where((p) => p.text.isNotEmpty).toList();
    if (heard.isEmpty) return Hearing.nothing;
    // Long clip: leave out parts that are only noise.
    final speech = heard.where((p) => !Hearing(p.text, p.confidence).isNoise).toList();
    if (heard.length == 1 || speech.isEmpty) {
      return Hearing(heard.first.text, heard.first.confidence, parts: parts);
    }
    return Hearing(
      speech.map((p) => p.text).join(),
      speech.map((p) => p.confidence).reduce((a, b) => a + b) / speech.length,
      parts: parts,
    );
  }
}

/// Decodes 16-bit PCM mono/stereo WAV bytes to mono floats in -1..1.
///
/// Walks the RIFF chunks (does not assume a 44-byte header). Throws
/// [FormatException] for non-WAV data, non-16-bit PCM or a sample rate other
/// than 16000 Hz.
Float32List wavToSamples(Uint8List wav) {
  if (wav.length < 12) {
    throw const FormatException('not a WAV file: too short');
  }
  final bd = ByteData.sublistView(wav);
  String tag(int o) => String.fromCharCodes(wav, o, o + 4);
  if (tag(0) != 'RIFF' || tag(8) != 'WAVE') {
    throw const FormatException('not a RIFF/WAVE file');
  }

  int? audioFormat;
  int? channels;
  int? sampleRate;
  int? bitsPerSample;
  Uint8List? data;

  var o = 12;
  while (o + 8 <= wav.length) {
    final id = tag(o);
    final size = bd.getUint32(o + 4, Endian.little);
    final body = o + 8;
    if (body + size > wav.length) {
      throw const FormatException('truncated WAV chunk');
    }
    switch (id) {
      case 'fmt ':
        if (size < 16) {
          throw const FormatException('fmt chunk too small');
        }
        audioFormat = bd.getUint16(body, Endian.little);
        channels = bd.getUint16(body + 2, Endian.little);
        sampleRate = bd.getUint32(body + 4, Endian.little);
        bitsPerSample = bd.getUint16(body + 14, Endian.little);
      case 'data':
        data = Uint8List.sublistView(wav, body, body + size);
    }
    // Chunks are word-aligned; odd sizes are padded with one byte.
    o = body + size + (size & 1);
  }

  if (audioFormat == null || data == null) {
    throw const FormatException('WAV missing fmt or data chunk');
  }
  if (audioFormat != 1) {
    throw FormatException('unsupported WAV format $audioFormat (only 16-bit PCM)');
  }
  if (bitsPerSample != 16) {
    throw FormatException('unsupported bits per sample $bitsPerSample (only 16-bit)');
  }
  if (sampleRate != 16000) {
    throw FormatException('unsupported sample rate $sampleRate (only 16000 Hz)');
  }
  if (channels != 1 && channels != 2) {
    throw FormatException('unsupported channel count $channels');
  }

  final frameCount = data.length ~/ (2 * channels!);
  final out = Float32List(frameCount);
  final dbd = ByteData.sublistView(data);
  for (var i = 0; i < frameCount; i++) {
    final l = dbd.getInt16(i * 2 * channels, Endian.little) / 32768.0;
    if (channels == 2) {
      final r = dbd.getInt16(i * 2 * channels + 2, Endian.little) / 32768.0;
      out[i] = (l + r) / 2;
    } else {
      out[i] = l;
    }
  }
  return out;
}