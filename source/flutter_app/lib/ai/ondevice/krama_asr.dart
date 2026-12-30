import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'combine_listeners.dart';
import 'sota_asr.dart';

/// Output of the Krama CTC encoder: one token id and its probability (0..1)
/// per time frame, plus the kept frames' log-probabilities (float [k, 4096],
/// only the frames whose blank log-probability is below -0.005) when the
/// model file provides them, and the token ids of the careful search when its
/// model files are installed.
typedef KramaModel = Future<
        ({List<int> ids, List<double> probs, HeardFrames? heard, List<int>? careful})>
    Function(Float32List samples);

/// Id 0 is the CTC blank; 1, 2 and 4095 are padding, unknown and end-of-text
/// markers. None of them is ever printed.
const Set<int> _kKramaSpecial = {0, 1, 2, 4095};

/// The Krama CTC blank id.
const int kKramaBlank = 0;

/// Above this the two listeners disagree too much and the clip is shown as
/// not understood instead of a made-up translation.
///
/// Measured on 177 clips of read Khmer from clean to very far away: blocks 91%
/// of clips with over 25% wrong letters, keeps 90% of those with under 15%.
const double kUnclearAbove = 0.43;

/// One run of equal neighbouring ids after CTC collapsing, with the highest
/// probability seen in the run.
class _Run {
  _Run(this.id, this.prob);

  final int id;
  double prob;
}

/// Second Khmer listener: runs the Krama encoder on mono 16 kHz float samples
/// in -1..1 and decodes CTC output, so the first listener (Sota) can be
/// checked against it.
class KramaAsr {
  KramaAsr(String tokensJson, this.model)
      : tokens = (jsonDecode(tokensJson) as List).cast<String>();

  final List<String> tokens;
  final KramaModel model;

  /// The vocabulary prepared for spelling, built from this listener's own
  /// vocabulary.
  late final SpellingTable spelling =
      SpellingTable(tokens, blank: kKramaBlank, special: _kKramaSpecial);

  /// Transcribes mono 16 kHz float samples in -1..1.
  Future<Hearing> transcribe(Float32List samples) async {
    final texts = <String>[];
    final parts = <HeardPart>[];
    var confSum = 0.0;
    var tokenCount = 0;
    for (final part in splitAtQuiet(samples)) {
      final out = await model(part);
      final runs = _collapse(out.ids, out.probs);
      final written = runs.where((r) => !_kKramaSpecial.contains(r.id)).toList();
      final sb = StringBuffer();
      var sum = 0.0;
      for (final r in written) {
        if (r.id < tokens.length) sb.write(tokens[r.id]);
        sum += r.prob;
        tokenCount++;
      }
      final text = sb.toString();
      parts.add(HeardPart(
        parts.length,
        text,
        written.isEmpty ? 1.0 : sum / written.length,
        out.heard,
        careful: out.careful
            ?.where((id) => !_kKramaSpecial.contains(id) && id < tokens.length)
            .map((id) => tokens[id])
            .join(),
      ));
      if (written.isEmpty) continue;
      texts.add(text);
      confSum += sum;
    }
    if (tokenCount == 0) return Hearing.nothing;
    return Hearing(texts.join(), confSum / tokenCount, parts: parts);
  }
}

/// CTC collapse: groups equal neighbouring ids, keeping the highest
/// probability of each run.
List<_Run> _collapse(List<int> ids, List<double> probs) {
  final n = math.min(ids.length, probs.length);
  final runs = <_Run>[];
  for (var i = 0; i < n; i++) {
    if (runs.isNotEmpty && runs.last.id == ids[i]) {
      if (probs[i] > runs.last.prob) runs.last.prob = probs[i];
    } else {
      runs.add(_Run(ids[i], probs[i]));
    }
  }
  return runs;
}

/// How much the two listeners disagree, 0..2: the letter distance between
/// their texts plus how unsure the second one is. Above [kUnclearAbove] the
/// clip is not understood.
double unclearScore(Hearing sota, Hearing krama) =>
    _letterDistance(sota.text, krama.text) + (1 - krama.confidence);

/// Characters ignored when comparing the two texts.
final RegExp _ignored = RegExp(r"""[\s\u200B\u17D4\u17D5?!.,'"()-]""");

/// Levenshtein distance over the texts' characters after removing whitespace
/// and punctuation, divided by the longer length (at least 1).
double _letterDistance(String a, String b) {
  final x = a.replaceAll(_ignored, '');
  final y = b.replaceAll(_ignored, '');
  final longer = math.max(x.length, y.length);
  if (longer == 0) return 0;
  return _levenshtein(x, y) / longer;
}

int _levenshtein(String a, String b) {
  var prev = List<int>.generate(b.length + 1, (i) => i);
  final curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      curr[j] = math.min(
        math.min(curr[j - 1] + 1, prev[j] + 1),
        prev[j - 1] + cost,
      );
    }
    prev = List<int>.of(curr);
  }
  return prev[b.length];
}