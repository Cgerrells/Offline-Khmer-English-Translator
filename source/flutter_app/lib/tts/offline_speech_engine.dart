import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart';

import '../ai/ondevice/isolate_worker.dart';
import '../ai/ondevice/model_store.dart';
import 'khmer_voice.dart';
import 'speech_engine.dart';
import 'speech_text.dart';

/// Turns text into sound, slice by slice: mono samples in [-1, 1].
abstract class SpeechSynthesizer {
  Stream<SpeechSlice> synthesize(String text, {required bool khmer, required double speed});
}

/// Plays sound through the tablet speaker or earbuds, slices joined without a gap.
/// Completes true when all of it has been heard, false when it was stopped or failed.
/// [offHeadphones]: stay silent rather than be heard in connected headphones.
abstract class SpeechPlayer {
  Future<bool> play(Stream<Float32List> slices, int sampleRate,
      {required bool onTabletSpeaker, required bool offHeadphones});
  Future<void> stop();
}

/// [SpeechEngine] with voices from the model store, played through the
/// 'khmer_translator/speech' channel (MainActivity.kt).
///
/// The next part is synthesized while one plays, so sentences run together. The last
/// few parts are kept, so playing a card again starts at once. Without the English
/// voice, Latin parts are skipped.
class OfflineSpeechEngine implements SpeechEngine {
  OfflineSpeechEngine({
    this._store,
    this._synthesizer,
    this._player,
  });

  final Future<OnDeviceModelStore> Function()? _store;
  final SpeechSynthesizer? _synthesizer;
  final SpeechPlayer? _player;

  /// False until [load] finds voices; stays false on non-Android platforms.
  bool _loaded = false;
  SpeechSynthesizer? _synth;
  SpeechPlayer? _playerImpl;
  bool _hasKhmer = false;
  bool _hasEnglish = false;

  /// Bumped by [stop]; a running [speak] notices and drops the rest.
  int _generation = 0;

  @override
  bool canSpeak({required bool khmer}) =>
      _loaded && (khmer ? _hasKhmer : _hasEnglish);

  /// Finds the voice files and starts the isolate. Safe to call twice; never
  /// throws: without voice files [canSpeak] stays false.
  @override
  Future<void> load() async {
    if (_loaded) return;
    try {
      if (!kIsWeb && defaultTargetPlatform != TargetPlatform.android) {
        return; // no native speech channel here
      }
      final store = await (_store?.call() ?? OnDeviceModelStore.forApp());
      final hasKhmer = store.hasKhmerVoice;
      final hasEnglish = store.hasEnglishVoice;
      if (!hasKhmer && !hasEnglish) return;
      final synth = _synthesizer ?? await _loadSynthesizer(store, hasKhmer, hasEnglish);
      _synth = synth;
      _playerImpl = _player ?? ChannelSpeechPlayer();
      _hasKhmer = hasKhmer;
      _hasEnglish = hasEnglish;
      _loaded = true;
    } catch (e) {
      debugPrint('OfflineSpeechEngine: load failed: $e');
    }
  }

  Future<SpeechSynthesizer> _loadSynthesizer(
    OnDeviceModelStore store,
    bool hasKhmer,
    bool hasEnglish,
  ) async {
    final khmer = hasKhmer
        ? await KhmerVoice.load(
            planPath: store.khmerVoicePlan,
            soundPath: store.khmerVoiceSound,
            tokensPath: store.khmerVoiceTokens,
          )
        : null;
    final english = hasEnglish
        ? await IsolateWorker.start(
            _setupEnglish,
            (store.englishVoiceModel, store.englishVoiceTokens, store.englishVoiceData),
          )
        : null;
    return _DeviceSynthesizer(khmer, english);
  }

  /// Speaks [text] and completes when it has been heard, or was stopped.
  /// [speed] is a multiplier: 1 is normal, 2 twice as fast. [onTabletSpeaker]
  /// forces the built-in speaker; otherwise the sound goes to earbuds when
  /// they are connected.
  @override
  Future<void> speak(
    String text, {
    required bool khmer,
    required double speed,
    required bool onTabletSpeaker,
  }) async {
    if (!_loaded) return;
    final generation = ++_generation;
    final synth = _synth;
    final player = _playerImpl;
    if (synth == null || player == null) return;
    final parts = [
      for (final part in speechParts(text, khmer: khmer))
        if (part.khmer ? _hasKhmer : _hasEnglish) part,
    ];
    final clips = [for (final part in parts) _clipFor(part, speed)];
    _current = clips;
    for (var i = 0; i < clips.length; i++) {
      final clip = clips[i]..start(synth);
      // One at a time: two would only slow each other down.
      if (i + 1 < clips.length) {
        unawaited(clip.done.then((_) {
          if (generation == _generation) clips[i + 1].start(synth);
        }));
      }
      await clip.canStart;
      if (generation != _generation) return; // stopped meanwhile
      if (clip.slices.isEmpty) continue; // failed part: keep going
      try {
        // Khmer is for the others in the room, never for the person with headphones.
        await player.play(clip.listen(), clip.sampleRate,
            onTabletSpeaker: onTabletSpeaker, offHeadphones: khmer);
      } catch (e) {
        debugPrint('OfflineSpeechEngine: play failed: $e');
      }
      if (generation != _generation) return;
    }
  }

  List<_Clip> _current = const [];
  final Map<String, _Clip> _recent = {};
  static const int _recentClips = 12;

  /// The kept clip for this part, or a new one.
  _Clip _clipFor(SpeechPart part, double speed) {
    final key = '${part.khmer}|$speed|${part.text}';
    var clip = _recent.remove(key);
    if (clip == null || clip.broken) clip = _Clip(part, speed);
    _recent[key] = clip; // newest last
    while (_recent.length > _recentClips) {
      _recent.remove(_recent.keys.first);
    }
    return clip;
  }

  /// Stops the sound at once and drops the rest of the current text. A new
  /// [speak] afterwards works.
  @override
  Future<void> stop() async {
    _generation++;
    for (final clip in _current) {
      clip.cancel();
    }
    _current = const [];
    try {
      await _playerImpl?.stop();
    } catch (e) {
      debugPrint('OfflineSpeechEngine: stop failed: $e');
    }
  }

  /// Runs in the worker isolate: loads the English voice.
  static WorkerHandler _setupEnglish(Object args) {
    initBindings();
    final (model, tokens, data) = args as (String, String, String);
    final tts = OfflineTts(OfflineTtsConfig(
      model: OfflineTtsModelConfig(
        vits: OfflineTtsVitsModelConfig(model: model, tokens: tokens, dataDir: data),
        numThreads: 4,
        debug: false,
      ),
    ));
    return (op, samples) {
      // op is JSON: {"text": ..., "speed": double}
      final request = jsonDecode(op) as Map<String, dynamic>;
      final audio = tts.generate(
        text: request['text'] as String,
        speed: (request['speed'] as num).toDouble(),
      );
      return (audio.samples, audio.sampleRate);
    };
  }
}

/// The sound of one part while it is being made, and afterwards.
class _Clip {
  _Clip(this.part, this.speed);

  final SpeechPart part;
  final double speed;
  final List<Float32List> slices = [];
  int sampleRate = 0;

  /// Failed or cancelled: must be made again.
  bool broken = false;

  final Completer<void> _canStart = Completer<void>();
  final Completer<void> _done = Completer<void>();
  final StreamController<void> _changes = StreamController<void>.broadcast(sync: true);
  StreamSubscription<SpeechSlice>? _making;

  /// Enough is ready to play it without gaps, or no more is coming.
  Future<void> get canStart => _canStart.future;

  /// No more is coming.
  Future<void> get done => _done.future;

  void start(SpeechSynthesizer synth) {
    if (_making != null || _done.isCompleted) return;
    _making = synth.synthesize(part.text, khmer: part.khmer, speed: speed).listen(
      (slice) {
        slices.add(slice.samples);
        sampleRate = slice.sampleRate;
        if (slice.canStart && !_canStart.isCompleted) _canStart.complete();
        _changes.add(null);
      },
      onError: (Object e) {
        debugPrint('OfflineSpeechEngine: synthesize failed: $e');
        broken = true;
      },
      onDone: _finish,
    );
  }

  /// Stops making it; a finished clip stays as it is.
  void cancel() {
    if (_done.isCompleted) return;
    broken = true;
    unawaited(_making?.cancel());
    _finish();
  }

  void _finish() {
    if (_done.isCompleted) return;
    _done.complete();
    if (!_canStart.isCompleted) _canStart.complete();
    _changes.close();
  }

  /// All slices from the first one on, including those still to be made.
  Stream<Float32List> listen() async* {
    for (var i = 0;;) {
      while (i < slices.length) {
        yield slices[i++];
      }
      if (_done.isCompleted) return;
      await Future.any([_changes.stream.first.catchError((Object _) {}), done]);
    }
  }
}

/// Khmer through [KhmerVoice], English through a worker isolate.
class _DeviceSynthesizer implements SpeechSynthesizer {
  _DeviceSynthesizer(this._khmer, this._english);

  final KhmerVoice? _khmer;
  final IsolateWorker? _english;

  @override
  Stream<SpeechSlice> synthesize(String text, {required bool khmer, required double speed}) {
    return khmer ? _khmer!.speak(text, speed) : _speakEnglish(text, speed);
  }

  Stream<SpeechSlice> _speakEnglish(String text, double speed) async* {
    final op = jsonEncode({'text': text, 'speed': speed});
    final (samples, sampleRate) =
        await _english!.request(op, Float32List(0)) as (Float32List, int);
    if (samples.isNotEmpty) yield (samples: samples, sampleRate: sampleRate, canStart: true);
  }
}

/// [SpeechPlayer] that sends 16-bit PCM to MainActivity.kt's
/// 'khmer_translator/speech' channel.
class ChannelSpeechPlayer implements SpeechPlayer {
  static const MethodChannel _channel = MethodChannel('khmer_translator/speech');

  @override
  Future<bool> play(Stream<Float32List> slices, int sampleRate,
      {required bool onTabletSpeaker, required bool offHeadphones}) async {
    try {
      final id = await _channel.invokeMethod<int>('start', {
        'sampleRate': sampleRate,
        'speaker': onTabletSpeaker,
        'offHeadphones': offHeadphones,
      });
      await for (final slice in slices) {
        await _channel.invokeMethod<void>('write', {'id': id, 'pcm': _pcm16(slice)});
      }
      return await _channel.invokeMethod<bool>('finish', {'id': id}) ?? false;
    } on PlatformException catch (e) {
      debugPrint('ChannelSpeechPlayer: play failed: ${e.message}');
      return false;
    }
  }

  static Uint8List _pcm16(Float32List samples) {
    final pcm = ByteData(samples.length * 2);
    for (var i = 0; i < samples.length; i++) {
      pcm.setInt16(i * 2, (samples[i].clamp(-1.0, 1.0) * 32767).round(), Endian.little);
    }
    return pcm.buffer.asUint8List();
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on PlatformException catch (e) {
      debugPrint('ChannelSpeechPlayer: stop failed: ${e.message}');
    }
  }
}
