import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import 'careful_search.dart';
import 'combine_listeners.dart';
import 'krama_asr.dart' show kKramaBlank;
import 'nllb_tokenizer.dart';
import 'nllb_translator.dart';
import 'sota_asr.dart';

/// Returns [flat] itself when it is already a [Float32List], and otherwise
/// converts it element by element.
Float32List _floats(List<dynamic> flat) => flat is Float32List
    ? flat
    : Float32List.fromList(flat.map((e) => (e as num).toDouble()).toList());

// The tablet has about 3.8 GB of RAM, so keep each session's memory small:
// no arena (it keeps growing and never gives memory back), weights allocated
// straight from the device allocator, and no pre-packed second copy of them.
final OrtSessionOptions _sessionOptions = OrtSessionOptions(
  intraOpNumThreads: 2, // the two fast cores: quicker than four threads
  useArena: false,
  sessionConfigs: const {
    'session.use_device_allocator_for_initializers': '1',
    'session.disable_prepacking': '1',
  },
);

// The translator writes one word per run, and without pre-packed weights every
// run packs them again: 90 ms a word on the tablet, 30 ms like this, with the same
// words. The packed copies take about 350 MB. Two threads, because the tablet
// has two fast cores and waits for the slow ones when given more.
final OrtSessionOptions _translatorOptions = OrtSessionOptions(
  intraOpNumThreads: 2,
  useArena: false,
  sessionConfigs: const {
    'session.use_device_allocator_for_initializers': '1',
  },
);

// The voice separator is small, so it can afford pre-packed weights. Timed on
// the tablet for 4 s of sound: 1.3 s like this, 1.6 s with the options above.
// Two threads are as fast as four here.
final OrtSessionOptions _separatorOptions = OrtSessionOptions(
  intraOpNumThreads: 2,
  useArena: false,
  sessionConfigs: const {
    'session.use_device_allocator_for_initializers': '1',
  },
);

/// ONNX Runtime adapter around the Sota CTC encoder.
///
/// Input `wav`: float32 [1, n]. Output `ctc_logp`: float32 [1, frames, 3402].
/// The `enc` output is not used and is disposed immediately.
class OnnxSotaEncoder {
  OnnxSotaEncoder._(this._session);

  final OrtSession _session;

  static Future<OnnxSotaEncoder> load(String encoderPath) async {
    final session =
        await OnnxRuntime().createSession(encoderPath, options: _sessionOptions);
    return OnnxSotaEncoder._(session);
  }

  Future<SotaFrames> call(Float32List samples) async {
    final input = await OrtValue.fromList(samples, [1, samples.length]);
    Map<String, OrtValue> outputs;
    try {
      outputs = await _session.run({'wav': input});
    } finally {
      await input.dispose();
    }

    final logp = outputs.remove('ctc_logp');
    final enc = outputs.remove('enc');
    try {
      if (logp == null) {
        throw StateError('encoder output "ctc_logp" missing');
      }
      try {
        final flat = await logp.asFlattenedList();
        final logProbs = _floats(flat);
        final frames = logp.shape.length >= 2 ? logp.shape[logp.shape.length - 2] : 1;
        final vocabSize = logp.shape.isNotEmpty ? logp.shape.last : logProbs.length;
        return SotaFrames(logProbs, frames, vocabSize);
      } finally {
        await logp.dispose();
      }
    } finally {
      if (enc != null) await enc.dispose();
    }
  }

  Future<void> close() => _session.close();
}

/// ONNX Runtime adapter around the Krama CTC encoder, the second Khmer
/// listener.
///
/// Input `wav`: float32 [1, n]. Outputs `ids`: int64 [1, t] and `probs`:
/// float32 [1, t], one token id and its probability per time frame; and
/// optionally `logp`: float32 [k, 4096], the log-probabilities of the kept
/// frames (only the frames whose blank log-probability is below -0.005). Old
/// model files without `logp` give a null [heard]. A `hidden` output
/// (float32 [1, t, 512]) feeds the careful search when that is installed.
class OnnxKramaModel {
  OnnxKramaModel._(this._session, this._careful);

  final OrtSession _session;
  final _KramaCareful? _careful;

  /// [careful] are the two model files of the careful search. Without them, or
  /// when they fail to load, the listener writes only its quick text.
  static Future<OnnxKramaModel> load(
    String encoderPath, {
    ({String start, String step})? careful,
  }) async {
    final session =
        await OnnxRuntime().createSession(encoderPath, options: _sessionOptions);
    _KramaCareful? search;
    if (careful != null && session.outputNames.contains('hidden')) {
      try {
        search = await _KramaCareful.load(careful.start, careful.step);
      } catch (e) {
        debugPrint('Careful search failed to load: $e');
      }
    }
    return OnnxKramaModel._(session, search);
  }

  Future<({List<int> ids, List<double> probs, HeardFrames? heard, List<int>? careful})>
      call(Float32List samples) async {
    final input = await OrtValue.fromList(samples, [1, samples.length]);
    Map<String, OrtValue> outputs;
    try {
      outputs = await _session.run({'wav': input});
    } finally {
      await input.dispose();
    }

    final idsValue = outputs.remove('ids');
    final probsValue = outputs.remove('probs');
    final logpValue = outputs.remove('logp');
    final hiddenValue = outputs.remove('hidden');
    if (idsValue == null || probsValue == null) {
      await hiddenValue?.dispose();
      await idsValue?.dispose();
      await probsValue?.dispose();
      await logpValue?.dispose();
      throw StateError('encoder outputs "ids" or "probs" missing');
    }
    try {
      final ids = (await idsValue.asFlattenedList()).map((e) => (e as num).toInt()).toList();
      final probs =
          (await probsValue.asFlattenedList()).map((e) => (e as num).toDouble()).toList();
      HeardFrames? heard;
      if (logpValue != null) {
        try {
          final flat = await logpValue.asFlattenedList();
          final logProbs = _floats(flat);
          final vocabSize = logpValue.shape.isNotEmpty
              ? logpValue.shape.last
              : logProbs.length;
          final frames = vocabSize == 0
              ? 0
              : logProbs.length ~/ vocabSize;
          heard = HeardFrames.keep(logProbs, frames, vocabSize, kKramaBlank);
        } finally {
          await logpValue.dispose();
        }
      }
      List<int>? careful;
      final search = _careful;
      if (search != null && hiddenValue != null && heard != null) {
        try {
          careful = await search.write(heard, hiddenValue);
        } catch (e) {
          debugPrint('Careful search failed: $e'); // the quick text still counts
        }
      }
      return (ids: ids, probs: probs, heard: heard, careful: careful);
    } finally {
      await idsValue.dispose();
      await probsValue.dispose();
      await hiddenValue?.dispose();
    }
  }

  Future<void> close() async {
    await _session.close();
    await _careful?.close();
  }
}

// One word at a time is too little work to share: one thread is as fast as two on
// the phone, and leaves the other cores to the voice model running beside it.
final OrtSessionOptions _carefulOptions = OrtSessionOptions(
  intraOpNumThreads: 1,
  useArena: false,
  sessionConfigs: const {
    'session.use_device_allocator_for_initializers': '1',
  },
);

/// The two small models behind Krama's careful search.
///
/// Start: `hidden` in; `cross` (the clip, prepared once) and an empty `past`
/// out. Step: `at` int64 [2] (last word, position), `past` and `cross` in;
/// `present` (the next step's `past`) and `next` float32 [17] out: the scores of
/// the 8 most likely next words, their ids, and the score of ending here.
class _KramaCareful {
  _KramaCareful(this._start, this._step);

  final OrtSession _start;
  final OrtSession _step;

  static Future<_KramaCareful> load(String startPath, String stepPath) async {
    final runtime = OnnxRuntime();
    final start = await runtime.createSession(startPath, options: _carefulOptions);
    try {
      return _KramaCareful(
          start, await runtime.createSession(stepPath, options: _carefulOptions));
    } catch (_) {
      await start.close();
      rethrow;
    }
  }

  Future<List<int>> write(HeardFrames heard, OrtValue hidden) async {
    final prepared = await _start.run({'hidden': hidden});
    final cross = prepared['cross']!;
    var past = prepared['past']!;
    try {
      return await carefulSearch(heard, (last, position) async {
        final at = await OrtValue.fromList(Int64List.fromList([last, position]), [2]);
        final Map<String, OrtValue> out;
        try {
          out = await _step.run({'at': at, 'past': past, 'cross': cross});
        } finally {
          at.dispose().ignore();
        }
        past.dispose().ignore();
        past = out['present']!;
        final next = out['next']!;
        final numbers = _floats(await next.asFlattenedList());
        next.dispose().ignore();
        return (
          values: numbers.sublist(0, 8),
          ids: [for (final id in numbers.sublist(8, 16)) id.toInt()],
          end: numbers[16],
        );
      });
    } finally {
      await past.dispose();
      await cross.dispose();
    }
  }

  Future<void> close() async {
    await _start.close();
    await _step.close();
  }
}

/// ONNX Runtime adapter around the pyannote segmentation model that works
/// out who talks when.
///
/// Input `x`: float32 [1, 1, 160000]. One output, whatever its name: flat
/// float32 log-probabilities, frames x 7.
class OnnxWhoTalks {
  OnnxWhoTalks._(this._session);

  final OrtSession _session;

  static Future<OnnxWhoTalks> load(String modelPath) async {
    final session =
        await OnnxRuntime().createSession(modelPath, options: _sessionOptions);
    return OnnxWhoTalks._(session);
  }

  Future<Float32List> call(Float32List window) async {
    final input = await OrtValue.fromList(window, [1, 1, window.length]);
    Map<String, OrtValue> outputs;
    try {
      outputs = await _session.run({'x': input});
    } finally {
      await input.dispose();
    }

    // One output whatever its name: use the first one.
    final first = outputs.values.first;
    try {
      final flat = await first.asFlattenedList();
      return _floats(flat);
    } finally {
      await first.dispose();
    }
  }

  Future<void> close() => _session.close();
}

/// ONNX Runtime adapter around the band-split voice separation model.
///
/// Input `mixture`: float32 [1, n]. Output `voices`: float32 [1, 2, n];
/// returns the two voices, each as long as the input.
class OnnxVoiceSeparator {
  OnnxVoiceSeparator._(this._session);

  final OrtSession _session;

  static Future<OnnxVoiceSeparator> load(String modelPath) async {
    final session = await OnnxRuntime()
        .createSession(modelPath, options: _separatorOptions);
    return OnnxVoiceSeparator._(session);
  }

  Future<List<Float32List>> call(Float32List mixture) async {
    final input = await OrtValue.fromList(mixture, [1, mixture.length]);
    Map<String, OrtValue> outputs;
    try {
      outputs = await _session.run({'mixture': input});
    } finally {
      await input.dispose();
    }

    final voices = outputs.remove('voices');
    try {
      if (voices == null) {
        throw StateError('separator output "voices" missing');
      }
      final flat = await voices.asFlattenedList();
      final values = _floats(flat);
      final n = mixture.length;
      if (values.length < 2 * n) {
        throw StateError('separator output too short: ${values.length} < ${2 * n}');
      }
      return [
        Float32List.sublistView(values, 0, n),
        Float32List.sublistView(values, n, 2 * n),
      ];
    } finally {
      await voices?.dispose();
    }
  }

  Future<void> close() => _session.close();
}

/// ONNX Runtime adapter for NLLB: runs the encoder once per [start] and the
/// decoder once per generated token.
///
/// Encoder inputs `input_ids`, `attention_mask`: int64 [1, len]; output
/// `last_hidden_state`. The decoder keeps what it has already read, so each step
/// only feeds the newest token: `past_self` and `past_cross` (float32
/// [24, 16, n, 64]) take the previous step's `present_self` and the first step's
/// `present_cross`, handed back without copying into Dart. `to_khmer` picks the
/// word list to choose from (Khmer or English pieces instead of all 256,000).
/// Output `next_ids`: int64 [1], the next token.
class OnnxNllbModel implements NllbModel {
  OnnxNllbModel._(this._encoder, this._decoder);

  final OrtSession _encoder;
  final OrtSession _decoder;

  static Future<OnnxNllbModel> load({
    required String encoderPath,
    required String decoderPath,
  }) async {
    final runtime = OnnxRuntime();
    final encoder =
        await runtime.createSession(encoderPath, options: _translatorOptions);
    OrtSession? decoder;
    try {
      decoder =
          await runtime.createSession(decoderPath, options: _translatorOptions);
    } catch (_) {
      await encoder.close();
      rethrow;
    }
    return OnnxNllbModel._(encoder, decoder);
  }

  @override
  Future<NllbSession> start(List<int> inputIds) async {
    final len = inputIds.length;
    final idsValue =
        await OrtValue.fromList(Int64List.fromList(inputIds), [1, len]);
    final mask = Int64List(len);
    mask.setAll(0, List<int>.filled(len, 1));
    final maskValue = await OrtValue.fromList(mask, [1, len]);
    Map<String, OrtValue> outputs;
    try {
      outputs = await _encoder.run({
        'input_ids': idsValue,
        'attention_mask': maskValue,
      });
    } catch (_) {
      await maskValue.dispose();
      rethrow;
    } finally {
      await idsValue.dispose();
    }

    // The mask is still needed by the decoder; the session disposes it.
    final hidden = outputs.remove('last_hidden_state');
    if (hidden == null) {
      await maskValue.dispose();
      throw StateError('encoder output "last_hidden_state" missing');
    }
    return _OnnxNllbSession(_decoder, hidden, maskValue);
  }

  Future<void> close() async {
    await _encoder.close();
    await _decoder.close();
  }
}

class _OnnxNllbSession implements NllbSession {
  _OnnxNllbSession(this._decoder, this._hidden, this._mask);

  final OrtSession _decoder;
  final OrtValue _hidden;
  final OrtValue _mask;
  OrtValue? _pastSelf;
  OrtValue? _pastCross;
  OrtValue? _toKhmer;
  int _fed = 0;

  @override
  Future<int> nextToken(List<int> decoderIds) async {
    final first = _fed == 0;
    if (first) {
      final empty = Float32List(24 * 16 * 64); // ignored by the first step
      _pastSelf = await OrtValue.fromList(empty, [24, 16, 1, 64]);
      _pastCross = await OrtValue.fromList(empty, [24, 16, 1, 64]);
      _toKhmer = await OrtValue.fromList([decoderIds[1] == NllbTokenizer.khmerId], [1]);
    }
    final fresh = decoderIds.sublist(_fed);
    final ids = await OrtValue.fromList(Int64List.fromList(fresh), [1, fresh.length]);
    final useCache = await OrtValue.fromList([!first], [1]);
    final Map<String, OrtValue> outputs;
    try {
      outputs = await _decoder.run({
        'input_ids': ids,
        'encoder_hidden_states': _hidden,
        'encoder_attention_mask': _mask,
        'use_cache_branch': useCache,
        'to_khmer': _toKhmer!,
        'past_self': _pastSelf!,
        'past_cross': _pastCross!,
      });
    } finally {
      await ids.dispose();
      await useCache.dispose();
    }
    _fed = decoderIds.length;

    await _pastSelf!.dispose();
    _pastSelf = outputs['present_self'];
    if (first) {
      await _pastCross!.dispose();
      _pastCross = outputs['present_cross'];
    } else {
      await outputs['present_cross']?.dispose();
    }
    final next = outputs['next_ids']!;
    try {
      return ((await next.asFlattenedList()).single as num).toInt();
    } finally {
      await next.dispose();
    }
  }

  @override
  Future<void> close() async {
    for (final value in [_hidden, _mask, _pastSelf, _pastCross, _toKhmer]) {
      await value?.dispose();
    }
  }
}
