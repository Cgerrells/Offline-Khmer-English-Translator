import 'dart:convert';
import 'dart:typed_data';

import 'translator.dart';

/// The Hy-MT model call, injected so this is testable without the native
/// library. [run] feeds the translation to [onPiece] piece by piece; when
/// [onPiece] returns false it stops early without an error. It throws
/// [TranslationCancelled] when [isCancelled] reports cancellation, and a
/// [StateError] when the model fails.
abstract interface class HyMtModel {
  Future<void> run(
    String instruction,
    String text, {
    required bool Function(Uint8List piece) onPiece,
    bool Function()? isCancelled,
  });
}

/// Translates with the Hy-MT model through [HyMtModel].
class HyMtTranslator implements Translator {
  final HyMtModel _model;

  /// Our own trimmed Hy-MT was trained with a much shorter instruction than
  /// Tencent's, and only understands that one well.
  final bool shortInstruction;

  HyMtTranslator(this._model, {this.shortInstruction = false});

  /// Invisible characters, which were taken out of our model's practice text.
  static final RegExp _invisible = RegExp('[\u200B-\u200D\u2060\uFEFF]');

  static const String _shortToEnglish = 'Translate to English:\n\n';
  static const String _shortToKhmer = 'Translate to Khmer:\n\n';

  static const String _toEnglish =
      'Translate the following text into English. Note that you should '
      '**only output the translated result without any additional '
      'explanation**:\n\n';
  static const String _toKhmer =
      'Translate the following text into Khmer. Note that you should '
      '**only output the translated result without any additional '
      'explanation**:\n\n';

  @override
  Future<String> translate(
    String khmer, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  }) {
    if (khmer.replaceAll('\u200B', '').trim().isEmpty) return Future.value('');
    return _run(shortInstruction ? _shortToEnglish : _toEnglish, khmer, onPartial, isCancelled);
  }

  @override
  Future<String> translateToKhmer(
    String english, {
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  }) async {
    if (english.replaceAll('\u200B', '').trim().isEmpty) return '';

    // One sentence at a time: given several, the model often leaves some out.
    final khmer = <String>[];
    for (final sentence in splitSentences(english)) {
      if (isCancelled != null && isCancelled()) {
        throw const TranslationCancelled();
      }
      final done = khmer.where((text) => text.isNotEmpty).join(' ');
      khmer.add(await _run(
        shortInstruction ? _shortToKhmer : _toKhmer,
        sentence,
        onPartial == null
            ? null
            : (soFar) => onPartial(done.isEmpty ? soFar : '$done $soFar'),
        isCancelled,
      ));
    }
    return khmer.where((text) => text.isNotEmpty).join(' ');
  }

  Future<String> _run(
    String instruction,
    String text,
    void Function(String soFar)? onPartial,
    bool Function()? isCancelled,
  ) async {
    final pieces = <Uint8List>[];
    final bytes = <int>[];
    var lastPartial = '';

    await _model.run(
      instruction,
      shortInstruction ? text.replaceAll(_invisible, '') : text,
      onPiece: (piece) {
        pieces.add(piece);
        bytes.addAll(piece);

        // A stuck model: the last pieces are one block repeated. Keep a
        // single copy of the block and stop without an error.
        final stuck = _stuckTail(pieces);
        if (stuck != null) {
          // Keep everything before the repeats plus one copy of the block.
          final kept = pieces.sublist(0, stuck.keep);
          pieces
            ..clear()
            ..addAll(kept);
          bytes
            ..clear()
            ..addAll(kept.expand((part) => part));
          return false;
        }

        if (onPartial != null) {
          // Report only whole letters: an unfinished letter at the end is
          // cut off, and nothing is reported twice.
          final partial = _wholeLetters(bytes).trim();
          if (partial != lastPartial) {
            lastPartial = partial;
            onPartial(partial);
          }
        }
        return true;
      },
      isCancelled: isCancelled,
    );

    return _wholeLetters(bytes).trim();
  }

  /// Decodes [bytes], cutting an unfinished letter off the end.
  static String _wholeLetters(List<int> bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    var end = text.length;
    while (end > 0 && text.codeUnitAt(end - 1) == 0xFFFD) {
      end--;
    }
    return text.substring(0, end);
  }

  /// When the last pieces are one block of 1 to 8 pieces repeated at least
  /// 4 times and at least 16 pieces long together, the block's length and
  /// where a single copy ends; null otherwise.
  static ({int keep, int block})? _stuckTail(List<Uint8List> pieces) {
    final n = pieces.length;
    for (var block = 1; block <= 8 && block <= n; block++) {
      // Count how many times the last `block` pieces repeat going back.
      var count = 0;
      var end = n;
      while (end - block >= 0 && _sameBlock(pieces, end - block, n - block, block)) {
        count++;
        end -= block;
      }
      if (count >= 4 && count * block >= 16) {
        return (keep: end + block, block: block);
      }
    }
    return null;
  }

  static bool _sameBlock(
      List<Uint8List> pieces, int startA, int startB, int block) {
    for (var i = 0; i < block; i++) {
      if (!_sameBytes(pieces[startA + i], pieces[startB + i])) return false;
    }
    return true;
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}