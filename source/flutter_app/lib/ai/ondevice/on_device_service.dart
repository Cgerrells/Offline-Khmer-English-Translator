import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show debugPrint, ValueNotifier, ValueListenable, listEquals;

import '../../app/translator_controller.dart';
import '../translation_types.dart';
import 'combine_listeners.dart';
import 'early_work.dart';
import 'english_listener.dart';
import 'fix_helper.dart';
import 'language_lock.dart';
import 'english_words.dart';
import 'krama_asr.dart';
import 'overlap_splitter.dart';
import 'sota_asr.dart';
import 'speaker_matcher.dart';
import 'translator.dart';
import 'voice_detector.dart';
import 'voice_splitter.dart';

/// The on-device models behind [OnDeviceTranslationService].
class OnDeviceEngine {
  OnDeviceEngine({
    required this.asr,
    required this.translator,
    required this.matcher,
    this.english,
    this.voice,
    this.secondEar,
    this.overlap,
    this.labelEmbedder,
    this.englishWords,
  });

  final SotaAsr asr;
  final Translator translator;
  final SpeakerMatcher matcher;

  /// Optional: detects English pieces of a clip and transcribes them in
  /// English, so they can be translated to Khmer instead of run through the
  /// Khmer ASR. Null when the Whisper models are not installed.
  final EnglishListener? english;

  /// Optional: tells voice from household noise, so noise makes no line and
  /// no new speaker. Null when the Silero VAD model is not installed.
  final VoiceDetector? voice;

  /// Optional: a second Khmer listener that checks the first one. When the
  /// two disagree too much the clip is shown as not understood instead of a
  /// made-up translation. Null when the Krama model is not installed.
  final KramaAsr? secondEar;

  /// Optional: when two people talk in one clip, listens to each person's
  /// own track instead of the mixed clip. Null when the overlap models are
  /// not installed; one speaker's clip is handled as before.
  final OverlapSplitter? overlap;

  /// Optional: a second copy of the voice model on the tablet's slow cores. It
  /// works out who spoke while the listeners run, without slowing them down.
  /// Null: the matcher's own voice model does it.
  final VoiceEmbedder? labelEmbedder;

  /// Optional: checks English transcripts against the word list, so English
  /// full of made-up words is shown as unclear instead of translated. Null:
  /// no check.
  final EnglishWords? englishWords;
}

/// Loads the on-device models. Called at most once per successful load; a
/// failing loader is retried on the next call.
typedef EngineLoader = Future<OnDeviceEngine> Function();

/// Translates entirely on the device: Sota ASR transcribes
/// the clip, NLLB translates it to English, and a voice-embedding matcher
/// attributes the clip to a known reference or a remembered unknown voice.
///
/// Speaker labels:
/// reference labels ("S1", "S2", ...) when the voice matches a reference,
/// otherwise "NEW1", "NEW2", ... in order of first appearance; the same new
/// voice keeps its label. Clips shorter than 0.5 s cannot be matched by voice,
/// so they reuse the previous chunk's label when there is one.
class OnDeviceTranslationService
    implements TranslationService, EarlyTranslator, FixHelper, LanguageLock {
  OnDeviceTranslationService(this._loader, {this.fixFor});

  final EngineLoader _loader;

  SpokenLanguage? _only;

  @override
  set onlyLanguage(SpokenLanguage? value) => _only = value;

  /// The remembered translation of a sentence, or null when nothing was
  /// remembered. A fix that is not null is used instead of the translator.
  final FixLookup? fixFor;

  OnDeviceEngine? _engine;
  Future<OnDeviceEngine>? _loading;

  /// Unknown voices already heard in this conversation, in order of first
  /// appearance. "NEWn" labels are assigned by position.
  final List<_KnownVoice> _unknownVoices = [];

  /// Label of the previous chunk, reused when the current clip is too short
  /// to match by voice.
  String? _previousLabel;

  /// The models run one clip at a time. Finished sentences go first, in order;
  /// work on a sentence that may still go on fills the time between them.
  final Queue<Future<void> Function()> _translations = Queue();
  final Queue<_EarlyJob> _earlyJobs = Queue();
  bool _working = false;
  bool _translating = false;

  /// The translation so far of the clip being worked on, in English or Khmer:
  /// '' at the start of each clip and after each translate or cancel.
  final ValueNotifier<String> _partialEnglish = ValueNotifier<String>('');

  @override
  ValueListenable<String> get partialEnglish => _partialEnglish;

  /// Prepared clips that no `translate` has asked for yet, oldest first. A
  /// sentence can wait here while the ones before it are translated.
  final List<_EarlyJob> _jobs = [];
  static const int _maxJobs = 8;

  /// Starts loading the models now, so the first translation doesn't wait for
  /// them. A failure is reported by the first translation, which retries.
  Future<void> warmUp() async {
    try {
      await _ensureEngine();
    } catch (_) {}
  }

  /// The engine, loading it on first use. A failed load is retried next call.
  Future<OnDeviceEngine> _ensureEngine() async {
    final engine = _engine;
    if (engine != null) return engine;
    var loading = _loading;
    if (loading == null) {
      loading = _loader();
      _loading = loading;
      try {
        _engine = await loading;
      } finally {
        if (_loading == loading) _loading = null;
      }
    }
    return loading;
  }

  @override
  Future<List<TranslatedSegment>> translate({
    required Uint8List chunkWav,
    required double chunkDuration,
    required List<SpeakerReference> references,
    required List<String> recentContext,
  }) {
    final only = _only;
    final at = _jobs.indexWhere((j) => j.only == only && listEquals(j.wav, chunkWav));
    final job = at < 0 ? null : _jobs.removeAt(at); // nothing can cancel it now
    final done = Completer<List<TranslatedSegment>>();
    _translations.add(() async {
      // Not started yet: this call does the work itself.
      if (job != null && job.result == null) job.cancelled = true;
      _translating = true;
      try {
        done.complete(await _translate(
          chunkWav: chunkWav,
          chunkDuration: chunkDuration,
          references: references,
          only: only,
          job: job,
        ));
      } catch (e, st) {
        done.completeError(e, st);
      } finally {
        _translating = false;
      }
    });
    unawaited(_work());
    return done.future;
  }

  @override
  void prepare(Uint8List chunkWav) {
    final job = _EarlyJob(chunkWav, _only);
    _jobs.add(job);
    if (_jobs.length > _maxJobs) _jobs.removeAt(0).cancelled = true;
    _earlyJobs.add(job);
    unawaited(_work());
  }

  /// Only the newest clip can turn out to be half a sentence; the ones before
  /// it are finished and keep their work.
  @override
  void cancelPrepared() {
    if (_jobs.isEmpty) return;
    _jobs.removeLast().cancelled = true;
    if (!_translating) _partialEnglish.value = '';
  }

  Future<void> _work() async {
    if (_working) return;
    _working = true;
    await null; // let the caller finish first
    while (_translations.isNotEmpty || _earlyJobs.isNotEmpty) {
      if (_translations.isNotEmpty) {
        await _translations.removeFirst()();
      } else {
        final job = _earlyJobs.removeFirst();
        if (!job.cancelled) await _prepare(job);
      }
    }
    _working = false;
  }

  /// Runs the listening and translating of [job]'s clip ahead of time and
  /// remembers the per-piece results for the next `translate` of the same
  /// bytes. Never throws; a cancelled or failed prepare simply remembers
  /// nothing, so `translate` runs the steps again.
  Future<void> _prepare(_EarlyJob job) async {
    _partialEnglish.value = '';
    try {
      final engine = await _ensureEngine();
      if (job.cancelled) return;
      final samples = wavToSamples(job.wav);
      if (job.cancelled) return;

      // Temporary: how long each step takes (times only, never words).
      final watch = Stopwatch()..start();
      final marks = <String>[];
      void mark(String step) {
        marks.add('$step ${watch.elapsedMilliseconds}');
        watch.reset();
      }

      // Household noise makes no line: a clip without voice is dropped before
      // the splitter runs.
      if (!_hasVoice(engine, samples)) {
        if (!job.cancelled && !job.failed) {
          job.result = _PreparedClip(job.wav, const [], false);
        }
        return;
      }
      mark('voice');

      // Split the clip where the voice changes; each piece gets its own label.
      final ears = _EarlyEars(engine, samples, job.only, () => job.cancelled);
      final pieces = await _splitPieces(engine, samples, ears);
      mark('split');
      if (job.cancelled) return;

      final results = <_PieceResult>[];
      for (final piece in pieces) {
        if (job.cancelled) return;
        final pieceSamples = piece.samples ??
            Float32List.sublistView(samples, piece.start, piece.end);

        // When the clip was split into pieces, a piece without voice is noise
        // between the voices: skip it.
        if (pieces.length > 1 && !_hasVoice(engine, pieceSamples)) continue;

        // The voice embedding starts alongside the listening, so the translate
        // does not wait for it. A failure leaves it null and the translate
        // computes it as before; the error is turned into null here so no
        // unhandled async error is possible, even when the job is cancelled or
        // the piece gives no result.
        final embedding = pieceSamples.length < 8000
            ? Future<Float32List?>.value(null)
            : (engine.labelEmbedder ?? engine.matcher.embedder)
                .embed(pieceSamples)
                .then<Float32List?>((v) => v)
                .catchError((_) => null);

        final result = await _listenAndTranslatePiece(
          engine: engine,
          piece: piece,
          pieceSamples: pieceSamples,
          only: job.only,
          job: job,
          mark: mark,
          ears: pieces.length == 1 ? ears : null,
        );
        final voiceEmbedding = await embedding;
        if (job.cancelled || job.failed) return;
        if (result != null) {
          result.embedding = voiceEmbedding;
          results.add(result);
        }
      }

      if (!job.cancelled && !job.failed) {
        mark('embed');
        if (job.cancelled) return;
        job.result = _PreparedClip(job.wav, results, true);
      }
      debugPrint('KT-TIME prepare ${marks.join(' | ')}');
    } catch (_) {
      // Errors are not remembered: translate simply does the steps again.
      job.failed = true;
    } finally {
      if (job.result == null) _partialEnglish.value = '';
    }
  }

  Future<List<TranslatedSegment>> _translate({
    required Uint8List chunkWav,
    required double chunkDuration,
    required List<SpeakerReference> references,
    SpokenLanguage? only,
    _EarlyJob? job,
  }) async {
    _partialEnglish.value = '';
    try {
      final engine = await _ensureEngine();
      final samples = wavToSamples(chunkWav);
      // Temporary: how long each step takes (times only, never words).
      final watch = Stopwatch()..start();
      final marks = <String>['clip ${chunkDuration.toStringAsFixed(1)}s'];
      void mark(String step) {
        marks.add('$step ${watch.elapsedMilliseconds}');
        watch.reset();
      }

      // The remembered results of the taken prepare, when it finished.
      final prepared = job?.result;
      final early = prepared != null && listEquals(prepared.wav, chunkWav);

      List<_PieceResult> results;
      if (early) {
        if (!prepared.hasVoice) {
          debugPrint('KT-TIME clip ${chunkDuration.toStringAsFixed(1)}s has no voice | early');
          return [];
        }
        results = prepared.results;
      } else {
        // Household noise makes no line: a clip without voice is dropped before
        // the splitter runs.
        if (!_hasVoice(engine, samples)) {
          debugPrint('KT-TIME clip ${chunkDuration.toStringAsFixed(1)}s has no voice');
          return [];
        }
        mark('voice');

        // Split the clip where the voice changes; each piece gets its own label.
        final ears = _EarlyEars(engine, samples, only, () => false);
        final pieces = await _splitPieces(engine, samples, ears);
        mark('split');

        results = [];
        for (final piece in pieces) {
          final pieceSamples = piece.samples ??
              Float32List.sublistView(samples, piece.start, piece.end);

          // When the clip was split into pieces, a piece without voice is noise
          // between the voices: skip it.
          if (pieces.length > 1 && !_hasVoice(engine, pieceSamples)) continue;

          final result = await _listenAndTranslatePiece(
            engine: engine,
            piece: piece,
            pieceSamples: pieceSamples,
            only: only,
            job: null, // a translate is never cancelled
            mark: mark,
            ears: pieces.length == 1 ? ears : null,
          );
          if (result != null) results.add(result);
        }
        mark('listen+translate');
      }

      // Labels and segments, made as today from the finished results.
      final segments = <TranslatedSegment>[];
      for (final r in results) {
        final pieceSamples = r.piece.samples ??
            Float32List.sublistView(samples, r.piece.start, r.piece.end);
        if (r.englishPiece) {
          final label = await _labelFor(
            engine: engine,
            pieceSamples: pieceSamples,
            references: references,
            clean: r.piece.clean,
            embedding: r.embedding,
          );
          _previousLabel = label;
          segments.add(TranslatedSegment(
            speaker: label,
            start: r.piece.start / 16000.0,
            end: r.piece.end / 16000.0,
            khmer: r.khmerTranslation!,
            english: r.englishText!,
            cleanVoice: r.piece.clean,
            fromEnglish: true,
          ));
          continue;
        }
        if (r.untranslated) {
          final label = await _labelForFailedPiece(
            engine: engine,
            pieceSamples: pieceSamples,
            references: references,
            embedding: r.embedding,
          );
          segments.add(TranslatedSegment(
            speaker: label,
            start: r.piece.start / 16000.0,
            end: r.piece.end / 16000.0,
            khmer: '',
            english: '',
            cleanVoice: false,
          ));
          continue;
        }
        // Speaker label from this piece's own samples.
        final label = await _labelFor(
          engine: engine,
          pieceSamples: pieceSamples,
          references: references,
          clean: r.piece.clean,
          embedding: r.embedding,
        );
        _previousLabel = label;
        segments.add(TranslatedSegment(
          speaker: label,
          start: r.piece.start / 16000.0,
          end: r.piece.end / 16000.0,
          khmer: r.khmer,
          english: r.english,
          cleanVoice: r.piece.clean,
        ));
      }

      mark('rest');
      debugPrint('KT-TIME ${marks.join(' | ')}${early ? ' | early' : ''}');
      return segments;
    } finally {
      _partialEnglish.value = '';
    }
  }

  /// Splits [samples] into pieces, each holding one voice.
  ///
  /// When the engine has an overlap splitter and the clip holds two people,
  /// each person's track is trimmed and split on its own; every piece carries
  /// its own sound ([VoicePiece.samples]) and its position in the clip. With
  /// one person (also when the two tracks sound like the same person, or when
  /// the overlap models fail) the clip is split as before.
  ///
  /// With one person [ears] start on the whole clip while the voice is compared.
  /// Not sooner: the overlap models and the listeners share one queue, so the
  /// short overlap check would wait for the listeners.
  Future<List<VoicePiece>> _splitPieces(
      OnDeviceEngine engine, Float32List samples, _EarlyEars ears) async {
    final overlap = engine.overlap;
    if (overlap != null) {
      List<Float32List>? tracks;
      try {
        tracks = await overlap.tracks(samples);
      } catch (_) {
        tracks = null; // the overlap models failed: split the clip as before
      }
      if (tracks != null && tracks.length == 2) {
        final splitter = VoiceSplitter(engine.matcher.embedder);
        if (await splitter.soundAlike(
            _alone(samples, tracks[0], tracks[1]), _alone(samples, tracks[1], tracks[0]))) {
          tracks = null; // one person, taken for two
        }
      }
      if (tracks != null && tracks.length == 2) {
        final pieces = <VoicePiece>[];
        for (final track in tracks) {
          final trimmed = OverlapSplitter.trim(track);
          final parts =
              await VoiceSplitter(engine.matcher.embedder).split(trimmed.samples);
          for (final part in parts) {
            final start = trimmed.start + part.start;
            final end = trimmed.start + part.end;
            if (end - start < 1600) continue; // too short to be worth a piece
            // Tracks are silent where the other person talks alone, so both
            // have sound only where the voices were separated: such a piece
            // is not good enough to learn a voice from.
            var separated = false;
            for (var t = start; t < end && !separated; t++) {
              separated = tracks[0][t] != 0 && tracks[1][t] != 0;
            }
            pieces.add(VoicePiece(
              start,
              end,
              part.clean && !separated,
              samples: Float32List.sublistView(trimmed.samples, part.start, part.end),
            ));
          }
        }
        if (pieces.isNotEmpty) {
          pieces.sort((a, b) => a.start.compareTo(b.start));
          return pieces;
        }
      }
    }
    ears.start();
    return VoiceSplitter(engine.matcher.embedder).split(samples);
  }

  /// The sound of [samples] where only the person of [track] talks and the
  /// person of [other] is silent.
  static Float32List _alone(Float32List samples, Float32List track, Float32List other) {
    final n = math.min(samples.length, math.min(track.length, other.length));
    final out = Float32List(n);
    var length = 0;
    for (var t = 0; t < n; t++) {
      if (track[t] != 0 && other[t] == 0) out[length++] = samples[t];
    }
    return Float32List.sublistView(out, 0, length);
  }

  /// Listens to one piece, checks it and translates it: the Khmer listener,
  /// the English check and transcript, the second listener and the
  /// translation, following the same decisions for [prepare] and [translate].
  ///
  /// Returns null when the piece makes no result (noise, only English
  /// letters, or an empty answer). Never throws: a listener that fails is
  /// treated as before, so a `translate` can simply run the piece again.
  ///
  /// With a [job] (a prepare), every failing listener marks the job failed so
  /// the whole prepare is forgotten, and after each listener call the piece
  /// stops when the job was cancelled or failed. With a null job (a
  /// translate) nothing is cancelled and failures are treated as before.
  ///
  /// [only] is the language the speaker chose. The other one is used only when the
  /// models clearly hear it; no words in the chosen one makes the piece unclear.
  ///
  /// [ears] already began listening to the clip; they are used when the piece is
  /// the whole clip.
  Future<_PieceResult?> _listenAndTranslatePiece({
    required OnDeviceEngine engine,
    required VoicePiece piece,
    required Float32List pieceSamples,
    SpokenLanguage? only,
    _EarlyJob? job,
    void Function(String step)? mark,
    _EarlyEars? ears,
  }) async {
    if (ears != null && !ears.heardAllOf(pieceSamples)) ears = null;
    bool stopped() => job != null && (job.cancelled || job.failed);
    final pieceLength = piece.end - piece.start;

    // The Khmer model listens to every piece: it also tells how sure it is.
    Hearing heard;
    var asrFailed = false;
    try {
      heard = await (ears?.first ?? engine.asr.transcribe(pieceSamples));
    } catch (_) {
      if (job != null) job.failed = true;
      heard = Hearing.nothing;
      asrFailed = true;
    }
    mark?.call('first ear');
    if (stopped()) return null;

    // English piece: transcribe in English and translate to Khmer. Any
    // failure (or an empty transcript) falls through to the Khmer path.
    final englishListener = engine.english;
    var soundOnly = false; // English model heard music or noise, no words
    final tryEnglish = switch (only) {
      SpokenLanguage.khmer => heard.isLatin,
      SpokenLanguage.english => true,
      null => !heard.isSurelyKhmer,
    };
    if (englishListener != null && tryEnglish) {
      var isEnglish = false;
      String? englishText;
      try {
        // The language detector decides, unless the Khmer model already
        // wrote only English letters.
        isEnglish = heard.isLatin ||
            (only == SpokenLanguage.english && !heard.isSurelyKhmer) ||
            await englishListener.isEnglish(pieceSamples);
        mark?.call('language');
        if (isEnglish) {
          final text = (await englishListener.transcribe(pieceSamples)).trim();
          mark?.call('english ear');
          soundOnly = text.isNotEmpty && !_hasWords(text);
          if (text.isNotEmpty && !soundOnly) englishText = text;
        }
      } catch (_) {
        if (job != null) job.failed = true;
        englishText = null;
      }
      if (stopped()) return null;
      if (englishText != null) {
        if (_isEnglishNoise(englishText, heard)) return null;
        final words = engine.englishWords;
        if (words != null && words.hasTooManyMadeUp(englishText)) {
          // The listener invented words: show the piece as unclear.
          return _PieceResult.untranslated(piece: piece);
        }
        String khmerTranslation;
        String? fix;
        try {
          fix = fixFor?.call(englishText, fromEnglish: true);
        } catch (_) {
          fix = null; // the fix lookup failed: translate as normal
        }
        if (fix != null) {
          khmerTranslation = fix;
          _partialEnglish.value = fix;
        } else {
          try {
            khmerTranslation = await engine.translator.translateToKhmer(
              englishText,
              onPartial: (soFar) {
                if (stopped()) return;
                _partialEnglish.value = soFar;
              },
              isCancelled: job == null ? null : () => job.cancelled || job.failed,
            );
          } on TranslationCancelled {
            return null;
          } catch (_) {
            if (job != null) job.failed = true;
            khmerTranslation = '';
          }
        }
        mark?.call('translated');
        if (stopped()) return null;
        return _PieceResult.english(
          piece: piece,
          englishText: englishText,
          khmerTranslation: khmerTranslation,
        );
      }
      // English was chosen but no English words came out: Khmer would be made up.
      if (only == SpokenLanguage.english && isEnglish && !soundOnly) {
        return heard.isNoise ? null : _PieceResult.untranslated(piece: piece);
      }
    }

    if (!soundOnly && heard.isNoise) return null; // a line for it would be made up

    // The Khmer model wrote only English letters: no Khmer was heard.
    if (!soundOnly && heard.isLatin) return null;

    final khmerText = soundOnly ? '' : heard.text.trim();
    var khmer = khmerText;

    if (khmer.isNotEmpty && engine.secondEar != null) {
      // The second listener checks the first: when they disagree too much
      // the clip is not understood, so no translation is made up.
      Hearing? second;
      try {
        second = await ears?.second ?? await engine.secondEar!.transcribe(pieceSamples);
      } catch (_) {
        if (job != null) job.failed = true;
        second = null; // the check failed: carry on as before
      }
      mark?.call('second ear');
      if (stopped()) return null;
      if (second != null) {
        if (unclearScore(heard, second) > kUnclearAbove) {
          return _PieceResult.untranslated(piece: piece);
        }
        // Merge the two listeners' texts piece by piece when both have
        // frames for the same pieces; otherwise show the text of the surer
        // listener (Sota wins a tie).
        String? combined;
        try {
          combined = _combinePiece(
            heard,
            second,
            engine.asr.spelling,
            engine.secondEar!.spelling,
          );
        } catch (_) {
          combined = null; // combining failed: carry on as before
        }
        debugPrint('KT-TIME heard ${combined == null ? 'by one' : combined == cleanText(heard.text) ? 'as first' : combined == cleanText(second.text) ? 'as second' : 'combined'}');
        if (stopped()) return null;
        if (combined != null) {
          khmer = combined;
        } else if (second.confidence > heard.confidence) {
          khmer = second.text.trim();
        }
      }
    }

    if (khmer.isEmpty) {
      // The English model heard only sound descriptions: no card.
      if (soundOnly) return null;
      // No speech: keep the clip visible when the ASR itself failed, so a
      // failure stays visible; a normal empty answer makes no card.
      if (!asrFailed) return null;
      if (pieceLength < 16000) return null; // too short to be worth a segment
      return _PieceResult.untranslated(piece: piece);
    }

    // Translation; a failure keeps the Khmer with empty English.
    String english;
    String? fix;
    try {
      fix = fixFor?.call(khmer, fromEnglish: false);
    } catch (_) {
      fix = null; // the fix lookup failed: translate as normal
    }
    if (fix != null) {
      english = fix;
      _partialEnglish.value = fix;
    } else {
      try {
        english = await engine.translator.translate(
          khmer,
          onPartial: (soFar) {
            if (stopped()) return;
            _partialEnglish.value = soFar;
          },
          isCancelled: job == null ? null : () => job.cancelled || job.failed,
        );
      } on TranslationCancelled {
        return null;
      } catch (_) {
        if (job != null) job.failed = true;
        english = '';
      }
    }
    mark?.call('translated');
    if (stopped()) return null;

    return _PieceResult.translated(piece: piece, khmer: khmer, english: english);
  }

  /// Label for a piece whose ASR came back empty: a matching reference label,
  /// else the previous label, else "NEW1". No new unknown voice is remembered.
  Future<String> _labelForFailedPiece({
    required OnDeviceEngine engine,
    required Float32List pieceSamples,
    required List<SpeakerReference> references,
    Float32List? embedding,
  }) async {
    if (pieceSamples.length >= 8000) {
      final voiceEmbedding =
          embedding ?? await engine.matcher.embedder.embed(pieceSamples);
      final match = await engine.matcher.identify(
        unknownWav: Uint8List(0),
        candidates: references,
        unknownEmbedding: voiceEmbedding,
      );
      if (match.matchLabel != null) return match.matchLabel!;
    }
    return _previousLabel ?? 'NEW1';
  }

  /// The speaker label for this piece: a matching reference label, the label
  /// of a previously heard unknown voice, or a new "NEWn" label. The piece is
  /// embedded once and reused for both the reference match and the unknown
  /// voice comparison.
  ///
  /// The thresholds are tuned on simulated conversations of known Khmer and
  /// English speakers: a short clip scores lower even for the same person, so
  /// pieces under 2 s use a lower threshold.
  ///
  /// [clean] is false when the piece may hold a voice change; such a piece is
  /// never added to an unknown voice's running average.
  Future<String> _labelFor({
    required OnDeviceEngine engine,
    required Float32List pieceSamples,
    required List<SpeakerReference> references,
    required bool clean,
    Float32List? embedding,
  }) async {
    // Pieces under 0.5 s cannot be matched by voice: reuse the last label.
    if (pieceSamples.length < 8000) {
      return _previousLabel ?? 'NEW1';
    }

    const matchThreshold = 0.50;
    const shortMatchThreshold = 0.40;
    const shortMatchSamples = 32000; // 2 s at 16 kHz
    final threshold =
        pieceSamples.length < shortMatchSamples ? shortMatchThreshold : matchThreshold;

    final voiceEmbedding =
        embedding ?? await engine.matcher.embedder.embed(pieceSamples);

    // Best reference match, if any.
    final best = await engine.matcher.bestMatch(voiceEmbedding, references);
    final refLabel = best?.label;
    final refScore = best?.score ?? 0.0;

    // Best unknown voice heard earlier in this conversation. Its score is the
    // larger of the similarity with its first embedding and with its running
    // average, so a voice that drifts still matches.
    var unknownIndex = -1;
    var unknownScore = 0.0;
    for (var i = 0; i < _unknownVoices.length; i++) {
      final voice = _unknownVoices[i];
      final score = math.max(
        cosineSimilarity(voiceEmbedding, voice.first),
        cosineSimilarity(voiceEmbedding, voice.average),
      );
      if (score > unknownScore) {
        unknownScore = score;
        unknownIndex = i;
      }
    }

    // A confident clean piece joins that voice's running average, even when a
    // reference scores higher.
    if (unknownIndex >= 0 && unknownScore >= matchThreshold && clean) {
      _unknownVoices[unknownIndex]
          .add(voiceEmbedding, pieceSamples.length / 16000.0);
    }

    // The higher score wins; on a tie the reference label wins.
    if (unknownScore > refScore && unknownIndex >= 0) {
      if (unknownScore >= threshold) return 'NEW${unknownIndex + 1}';
    } else if (refLabel != null && refScore >= threshold) {
      return refLabel;
    }

    // A clearly different voice: remember it with the next NEW label.
    final voice = _KnownVoice(voiceEmbedding);
    if (clean) voice.add(voiceEmbedding, pieceSamples.length / 16000.0);
    _unknownVoices.add(voice);
    return 'NEW${_unknownVoices.length}';
  }

  @override
  Future<IdentifyResult> identify({
    required Uint8List unknownWav,
    required List<SpeakerReference> candidates,
  }) async {
    final engine = await _ensureEngine();
    return engine.matcher.identify(
      unknownWav: unknownWav,
      candidates: candidates,
    );
  }

  /// Listens to one clip for the Fix screen: the whole clip is one piece, so
  /// no line and no speaker comes from it. Joins the same queue as
  /// `translate`, so the models never run at the same time.
  @override
  Future<HeardOnce?> listenOnce(Uint8List wav) {
    final done = Completer<HeardOnce?>();
    _translations.add(() async {
      _translating = true;
      try {
        done.complete(await _listenOnce(wav));
      } catch (e, st) {
        done.completeError(e, st);
      } finally {
        _translating = false;
        _partialEnglish.value = '';
      }
    });
    unawaited(_work());
    return done.future;
  }

  /// The whole clip as one piece: no labels, no matcher, no embedder, and no
  /// speaker state changes. Null when nothing clear was heard.
  Future<HeardOnce?> _listenOnce(Uint8List wav) async {
    final engine = await _ensureEngine();
    final samples = wavToSamples(wav);
    if (!_hasVoice(engine, samples)) return null;
    final result = await _listenAndTranslatePiece(
      engine: engine,
      piece: VoicePiece(0, samples.length, false),
      pieceSamples: samples,
      job: null,
    );
    if (result == null || result.untranslated) return null;
    if (result.englishPiece) {
      return HeardOnce(
        said: result.englishText!,
        meaning: result.khmerTranslation!,
        fromEnglish: true,
      );
    }
    return HeardOnce(
      said: result.khmer,
      meaning: result.english,
      fromEnglish: false,
    );
  }

  /// Translates [text] alone for the Fix screen: the remembered fix when
  /// there is one, else the translator. Joins the same queue as `translate`.
  @override
  Future<String> translateText(String text, {required bool fromEnglish}) {
    final done = Completer<String>();
    _translations.add(() async {
      _translating = true;
      try {
        String? fix;
        try {
          fix = fixFor?.call(text, fromEnglish: fromEnglish);
        } catch (_) {
          fix = null; // the fix lookup failed: translate as normal
        }
        if (fix != null) {
          done.complete(fix);
        } else {
          final engine = await _ensureEngine();
          done.complete(
            fromEnglish
                ? await engine.translator.translateToKhmer(text)
                : await engine.translator.translate(text),
          );
        }
      } catch (e, st) {
        done.completeError(e, st);
      } finally {
        _translating = false;
        _partialEnglish.value = '';
      }
    });
    unawaited(_work());
    return done.future;
  }
}

/// The early work on one clip.
class _EarlyJob {
  _EarlyJob(this.wav, this.only);

  /// The language it was handed over with.
  final SpokenLanguage? only;

  /// The WAV bytes of the clip being prepared.
  final Uint8List wav;

  /// Set by [OnDeviceTranslationService.cancelPrepared] or by a newer
  /// prepare: the steps stop at their next boundary and nothing is remembered.
  bool cancelled = false;

  /// Set when a listener or the translator throws during the prepare, so the
  /// whole prepare is forgotten and `translate` runs the steps again.
  bool failed = false;

  /// The finished per-piece results, set when the prepare finishes without
  /// being cancelled or failed.
  _PreparedClip? result;
}

/// Both Khmer listeners at work on a whole clip while the voices in it are still
/// being told apart. Most clips hold one voice, and then nothing is left to wait
/// for; otherwise the pieces are listened to on their own and this is not used.
class _EarlyEars {
  _EarlyEars(this._engine, this._samples, this._only, this._cancelled);

  final OnDeviceEngine _engine;
  final Float32List _samples;
  final SpokenLanguage? _only;
  final bool Function() _cancelled;

  /// What the first listener hears; null when it was not started.
  Future<Hearing>? first;

  /// What the second listener hears; null, or a null answer, when it was not
  /// asked because the first one is not sure to have heard Khmer.
  Future<Hearing?>? second;

  void start() {
    final heard = first = _engine.asr.transcribe(_samples);
    final next = second = heard.then((h) async {
      final ear = _engine.secondEar;
      if (ear == null || _cancelled()) return null;
      if (_only == SpokenLanguage.english || !h.isSurelyKhmer) return null;
      if (h.isNoise || h.text.trim().isEmpty) return null;
      return ear.transcribe(_samples);
    });
    // Nobody may ever wait for these: a failure must not go unhandled.
    heard.ignore();
    next.ignore();
  }

  bool heardAllOf(Float32List piece) =>
      piece.length == _samples.length &&
      piece.buffer == _samples.buffer &&
      piece.offsetInBytes == _samples.offsetInBytes;
}

/// The finished per-piece results of one prepared clip.
class _PreparedClip {
  const _PreparedClip(this.wav, this.results, this.hasVoice);

  /// The WAV bytes the results were made from.
  final Uint8List wav;

  /// The per-piece results, in piece order.
  final List<_PieceResult> results;

  /// False when the clip had no voice, so the translate makes no segments.
  final bool hasVoice;
}

/// The finished listen-check-translate result of one piece, without any
/// speaker label: made by both `prepare` and `translate`.
class _PieceResult {
  _PieceResult.translated({
    required this.piece,
    required this.khmer,
    required this.english,
  })  : englishPiece = false,
        untranslated = false,
        englishText = null,
        khmerTranslation = null;

  _PieceResult.english({
    required this.piece,
    required this.englishText,
    required this.khmerTranslation,
  })  : englishPiece = true,
        untranslated = false,
        khmer = '',
        english = '';

  _PieceResult.untranslated({required this.piece})
      : englishPiece = false,
        untranslated = true,
        khmer = '',
        english = '',
        englishText = null,
        khmerTranslation = null;

  final VoicePiece piece;

  /// True when the piece was English speech: [englishText] is the
  /// transcription and [khmerTranslation] the translation into Khmer.
  final bool englishPiece;

  /// True when the piece is shown as not understood: empty Khmer and English.
  final bool untranslated;

  /// The Khmer text to translate ("" when untranslated).
  final String khmer;

  /// The English translation ("" when untranslated or the translation failed).
  final String english;

  /// The English transcription of an English piece.
  final String? englishText;

  /// The Khmer translation of an English piece.
  final String? khmerTranslation;

  /// The voice embedding of the piece, computed early by `prepare` when
  /// possible; null when it was not computed or the embedding failed.
  Float32List? embedding;
}

/// False when [text] is only sound descriptions such as "[Music]" or "(laughs)",
/// which Whisper writes when it hears no words.
bool _hasWords(String text) =>
    text.replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)|\*[^*]*\*'), '').contains(RegExp(r'[A-Za-z0-9]'));

/// Whether [samples] hold a voice. True when no detector is installed or it
/// throws, so a broken detector never drops speech.
bool _hasVoice(OnDeviceEngine engine, Float32List samples) {
  final voice = engine.voice;
  if (voice == null) return true;
  try {
    return voice.hasVoice(samples);
  } catch (_) {
    return true;
  }
}

/// Whether [text] is what the English model writes for hums and knocks: only lone
/// letters ("M") or hums ("Mhm"), or one or two words where the Khmer model was very
/// unsure of any speech. Real "Yes" and "No" in a noisy room measured from 0.28 up.
bool _isEnglishNoise(String text, Hearing heard) {
  final words = RegExp(r"[A-Za-z0-9']+").allMatches(text).map((m) => m[0]!).toList();
  final filler = RegExp(r'^([a-z]|m+h*m+|h+m+|u+[hm]+)$', caseSensitive: false);
  return words.every(filler.hasMatch) || (words.length <= 2 && heard.confidence < 0.25);
}

/// Merges the two listeners' texts of one piece, piece by piece, when both
/// have frames for the same pieces. Returns null when the pieces cannot be
/// matched, so the caller falls back to the surer listener's text.
///
/// When there is more than one piece, a Sota piece that is only noise is left
/// out, the same way [SotaAsr.transcribe] leaves noise out.
String? _combinePiece(
  Hearing sota,
  Hearing krama,
  SpellingTable sotaTable,
  SpellingTable kramaTable,
) {
  final sp = sota.parts;
  final kp = krama.parts;
  if (sp.isEmpty || kp.isEmpty || sp.length != kp.length) return null;
  final sb = StringBuffer();
  for (var i = 0; i < sp.length; i++) {
    final p = sp[i];
    final q = kp[i];
    if (p.frames == null || q.frames == null) return null;
    // With more than one piece, a Sota piece that is only noise is left out.
    if (sp.length > 1 && Hearing(p.text, p.confidence).isNoise) continue;
    sb.write(combineHeard(
      sota: p.text,
      krama: q.careful ?? q.text,
      sotaFrames: p.frames!,
      kramaFrames: q.frames!,
      sotaTable: sotaTable,
      kramaTable: kramaTable,
    ));
  }
  // Every piece was noise: nothing to combine.
  return sb.isEmpty ? null : sb.toString();
}

/// An unknown voice heard earlier, kept so the same voice keeps its NEW label.
///
/// Holds the first embedding and a duration-weighted running sum of the
/// embeddings of the pieces confidently attributed to this voice, so a voice
/// that drifts over a conversation still matches its own average.
class _KnownVoice {
  _KnownVoice(this.first);

  /// The first embedding heard for this voice.
  final Float32List first;

  /// Running sum of unit-length embeddings times their duration in seconds,
  /// capped so no single piece dominates.
  Float32List _sum = Float32List(0);

  /// Total duration in seconds of the pieces added to [_sum].
  double _seconds = 0;

  /// The running average embedding, or the first embedding when nothing has
  /// been added yet.
  Float32List get average {
    if (_seconds <= 0) return first;
    final out = Float32List(_sum.length);
    for (var i = 0; i < out.length; i++) {
      out[i] = _sum[i] / _seconds;
    }
    return out;
  }

  /// Adds [embedding] (any length) weighted by its [seconds] duration.
  /// Empty or zero embeddings are skipped.
  void add(Float32List embedding, double seconds) {
    if (embedding.isEmpty || seconds <= 0) return;
    var norm = 0.0;
    for (final v in embedding) {
      norm += v * v;
    }
    if (norm == 0) return;
    final weight = math.min(seconds, 3.0);
    final scale = weight / math.sqrt(norm);
    if (_sum.length != embedding.length) {
      _sum = Float32List(embedding.length);
    }
    for (var i = 0; i < _sum.length; i++) {
      _sum[i] += embedding[i] * scale;
    }
    _seconds += weight;
  }
}
