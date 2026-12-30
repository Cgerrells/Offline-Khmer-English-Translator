import 'nllb_tokenizer.dart';
import 'translator.dart';

export 'translator.dart' show TranslationCancelled;

/// The two model calls, injected so this is testable without ONNX.
abstract class NllbModel {
  /// Runs the encoder and returns the decoder step function for this input.
  Future<NllbSession> start(List<int> inputIds);
}

abstract class NllbSession {
  /// Id with the highest score for the next position after [decoderIds].
  Future<int> nextToken(List<int> decoderIds);
  Future<void> close();
}

class NllbTranslator implements Translator {
  final NllbTokenizer _tokenizer;
  final NllbModel _model;

  NllbTranslator(this._tokenizer, this._model);

  /// Translates [khmer] to English. When [onPartial] is given it is called
  /// with the decoded text so far after each new token; when [isCancelled]
  /// returns true generation stops between two words, the session is closed
  /// as usual, and [TranslationCancelled] is thrown.
  @override
  Future<String> translate(
    String khmer, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  }) {
    if (khmer.replaceAll('\u200B', '').trim().isEmpty) return Future.value('');

    final ids = _tokenizer.encode(khmer);
    return _generate(ids, NllbTokenizer.englishId,
        onPartial: onPartial, isCancelled: isCancelled);
  }

  /// Translates [english] to Khmer, one sentence at a time. When [onPartial]
  /// is given it is called with the finished sentences joined by a space plus
  /// the part of the current sentence decoded so far; when [isCancelled]
  /// returns true generation stops between two sentences and
  /// [TranslationCancelled] is thrown.
  @override
  Future<String> translateToKhmer(
    String english, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  }) async {
    if (english.replaceAll('\u200B', '').trim().isEmpty) return '';

    // One sentence at a time: given several, the model often leaves some out.
    final khmer = <String>[];
    for (final sentence in splitSentences(english).expand(_splitAtCommas)) {
      if (isCancelled != null && isCancelled()) {
        throw const TranslationCancelled();
      }
      final done = khmer.where((text) => text.isNotEmpty).join(' ');
      final ids = _tokenizer.encode(sentence, sourceLangId: NllbTokenizer.englishId);
      khmer.add(await _generate(
        ids,
        NllbTokenizer.khmerId,
        onPartial: onPartial == null
            ? null
            : (soFar) => onPartial(done.isEmpty ? soFar : '$done $soFar'),
        isCancelled: isCancelled,
      ));
    }
    return khmer.where((text) => text.isNotEmpty).join(' ');
  }

  /// Speech recognition often joins sentences with commas ("Dinner is ready,
  /// please wash your hands"), and the model drops parts of those too. Splits
  /// where a new statement or question clearly starts, but keeps an opening such
  /// as "If it rains tomorrow," or "Yes," with what follows it.
  static List<String> _splitAtCommas(String sentence) {
    final parts = <String>[];
    var start = 0;
    for (final comma in _clauseStart.allMatches(sentence)) {
      final before = sentence.substring(start, comma.start).split(',').last.trim();
      if (before.split(RegExp(r'\s+')).length < 3 || _dependentOpening.hasMatch(before)) continue;
      parts.add(sentence.substring(start, comma.start));
      start = comma.end;
    }
    return parts..add(sentence.substring(start));
  }

  static final RegExp _clauseStart = RegExp(
      r',\s+(?=(?:I|you|he|she|we|they|it|please|'
      r'(?:where|what|when|how|why|who)\s+(?:do|does|did|is|are|can|will|should))\b)',
      caseSensitive: false);

  static final RegExp _dependentOpening = RegExp(
      r'^(?:and\s+|but\s+|so\s+)?(?:if|when|whenever|while|because|since|although|though|'
      r'unless|until|once|as|after|before|in|on|at|by|for|from|with|without|during|to)\b',
      caseSensitive: false);

  Future<String> _generate(
    List<int> ids,
    int targetLangId, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  }) async {
    final maxTokens =
        (2 * ids.length + 20).clamp(0, 200);

    final session = await _model.start(ids);
    final generated = <int>[];
    try {
      final decoderIds = <int>[NllbTokenizer.eosId, targetLangId];
      while (generated.length < maxTokens) {
        final token = await session.nextToken(decoderIds);
        generated.add(token);
        decoderIds.add(token);
        if (token == NllbTokenizer.eosId) break;

        // Report the words decoded so far, then stop when cancelled.
        if (onPartial != null) onPartial(_tokenizer.decode(generated));
        if (isCancelled != null && isCancelled()) {
          throw const TranslationCancelled();
        }

        // Loop detection: if the last 12 generated tokens are a block of 3
        // or 4 tokens repeated, the model is stuck; keep one copy and stop.
        if (generated.length >= 12) {
          final tail = generated.sublist(generated.length - 12);
          for (final blockLen in const [4, 3]) {
            final block = tail.sublist(0, blockLen);
            var repeats = true;
            for (var i = 0; i < 12; i++) {
              if (tail[i] != block[i % blockLen]) {
                repeats = false;
                break;
              }
            }
            if (repeats) {
              generated.removeRange(generated.length - 12, generated.length);
              generated.addAll(block);
              return _tokenizer.decode(generated);
            }
          }
        }
      }
    } finally {
      await session.close();
    }
    return _tokenizer.decode(generated);
  }
}