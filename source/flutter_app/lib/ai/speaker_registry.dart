import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../audio/audio_chunk.dart';
import '../audio/wav.dart';
import '../storage/family_store.dart';
import 'translation_types.dart';

/// One voice heard in this session.
class Speaker {
  Speaker({
    required this.id,
    required this.name,
    required this.colorIndex,
    required this.voiceIndex,
    required this.referenceSamples,
    required this.lastHeard,
    this.personId,
  }) : originalVoiceIndex = voiceIndex;

  /// "S1", "S2", ... stable, never reused within a session.
  final String id;

  /// "Speaker 1" — the user may rename.
  String name;

  /// Index into a palette the UI owns (0..<8, wraps).
  final int colorIndex;

  /// Index the Narrator uses to give each speaker a different English voice.
  /// Changes when the speaker is linked to / unlinked from a saved person.
  int voiceIndex;

  /// The voice this speaker started with; restored by [SpeakerRegistry.unlink].
  final int originalVoiceIndex;

  /// The saved person this speaker is linked to, if any.
  String? personId;

  /// 16 kHz mono, 1.5–6 s, the best single-speaker sample we have.
  Int16List referenceSamples;

  DateTime lastHeard;

  @override
  String toString() => 'Speaker($id, "$name", ref ${referenceSamples.length} samples)';
}

typedef _Range = ({double start, double end});

/// Maps the on-device service's per-clip labels (S1.. / NEWn) to stable ids.
class SpeakerRegistry extends ChangeNotifier {
  SpeakerRegistry({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static const paletteSize = 8;

  /// Most references sent to the on-device service per request.
  static const referenceCap = 20;

  static const _sampleRate = 16000;

  /// Longest reference clip we keep / send.
  static const _maxReferenceSeconds = 6.0;

  /// Preferred minimum; shorter segments are widened around their center when possible.
  static const _minReferenceSeconds = 2.0;

  /// References shorter than this are not sent to the on-device service (too little to match on).
  static const _minUsableReferenceSeconds = 0.5;

  /// An existing reference is replaced only if the new one is at least this much longer.
  static const _improvementMargin = 0.75;

  final DateTime Function() _clock;
  final List<Speaker> _speakers = [];

  /// Next number for `S<n>`. Never decreases until reset().
  int _nextNumber = 1;

  /// Ids removed by merge → the id they were merged into (so in-flight labels still resolve).
  final Map<String, String> _aliases = {};

  /// Service labels ("NEW1", "NEW2"...) → registry ids, remembered across calls: the service
  /// repeats the same label for the same unknown voice on later clips. Cleared by [reset].
  final Map<String, String> _labelToId = {};

  List<Speaker> get speakers => List.unmodifiable(_speakers);

  /// The number the next new speaker will get (ids `S<n>`).
  int get nextNumber => _nextNumber;

  /// Puts speakers back from a saved conversation: each speaker whose id is
  /// not there yet is added (after Me, in the given order). The next number
  /// becomes the largest of the current one, [nextNumber], and one past the
  /// highest `S<n>` among the restored ids, so new voices never reuse an id.
  /// Empty referenceSamples are fine: such a speaker is simply not sent as a
  /// reference ([references] already skips them). Notifies listeners once.
  void restoreSpeakers(List<Speaker> saved, {required int nextNumber}) {
    var n = _nextNumber;
    if (nextNumber > n) n = nextNumber;
    for (final s in saved) {
      if (_indexOf(s.id) != null) continue;
      _speakers.add(s);
      if (s.id.startsWith('S')) {
        final parsed = int.tryParse(s.id.substring(1));
        if (parsed != null && parsed + 1 > n) n = parsed + 1;
      }
    }
    _nextNumber = n;
    notifyListeners();
  }

  List<String> _createdInLastResolve = const [];
  String? _improvedInLastResolve;

  /// Ids created by the last [resolve].
  List<String> get createdInLastResolve => _createdInLastResolve;

  /// Id whose reference grew in the last [resolve], if any.
  String? get improvedInLastResolve => _improvedInLastResolve;

  // MARK: - Lookup

  /// The speaker with [id], following merge aliases.
  Speaker? speaker(String id) {
    for (final s in _speakers) {
      if (s.id == id) return s;
    }
    final resolved = _existingId(id);
    if (resolved == null) return null;
    final i = _indexOf(resolved);
    return i == null ? null : _speakers[i];
  }

  /// The user's own voice speaker, from [seedMe].
  String? _meSpeakerId;
  String? get meSpeakerId => _meSpeakerId;

  /// Me's id: outside the `S1, S2, ...` numbering so family voices still start at "Speaker 1".
  static const meSpeakerLabel = 'S0';

  /// Adds the user's own voice as a speaker linked to [me] (name "Me"), or refreshes it.
  /// Cleared by [reset]: call again for each new conversation.
  void seedMe(SavedPerson me) {
    final existing = _indexOf(meSpeakerLabel);
    if (existing != null) {
      link(meSpeakerLabel, me);
      _speakers[existing].referenceSamples = me.sample;
      _meSpeakerId = meSpeakerLabel;
      return;
    }
    _speakers.insert(
      0,
      Speaker(
        id: meSpeakerLabel,
        name: me.name,
        colorIndex: paletteSize - 1,
        voiceIndex: me.voiceIndex,
        referenceSamples: me.sample,
        lastHeard: _clock(),
        personId: me.id,
      ),
    );
    _meSpeakerId = meSpeakerLabel;
    notifyListeners();
  }

  /// Me's reference (always, when usable), then up to [maxCount] others, most recently heard first.
  List<SpeakerReference> references(int maxCount) {
    final minSamples = (_minUsableReferenceSeconds * _sampleRate).toInt();
    final me = _meSpeakerId == null ? null : speaker(_meSpeakerId!);
    final indexed = <(int, Speaker)>[
      for (var i = 0; i < _speakers.length; i++)
        if (_speakers[i] != me && _speakers[i].referenceSamples.length >= minSamples) (i, _speakers[i]),
    ];
    indexed.sort((a, b) {
      final c = b.$2.lastHeard.compareTo(a.$2.lastHeard);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    SpeakerReference ref(Speaker s) =>
        SpeakerReference(label: s.id, wav: encodeWav(s.referenceSamples, sampleRate: _sampleRate));
    return [
      if (me != null && me.referenceSamples.length >= minSamples) ref(me),
      for (final (_, s) in indexed.take(maxCount < 0 ? 0 : maxCount)) ref(s),
    ];
  }

  // MARK: - Resolve

  /// Maps the on-device service's labels to registry ids. "NEWn" labels become new speakers whose reference
  /// is cut from the chunk using start/end (or the whole chunk if it has one segment).
  /// Unknown non-NEW labels are treated as new too. Also improves an existing speaker's
  /// reference when a single-speaker chunk gives a longer clean sample (cap 6 s).
  /// Returns one speaker id per input segment, same order.
  List<String> resolve(List<TranslatedSegment> segments, AudioChunk chunk) {
    _createdInLastResolve = const [];
    _improvedInLastResolve = null;
    if (segments.isEmpty) return const [];

    final labels = segments.map((s) => _normalize(s.speaker)).toList();
    final ranges = _estimatedRanges(segments, chunk.duration);
    final isSingleSpeaker = labels.toSet().length == 1;
    final now = _clock();

    final mapping = <String, String>{}; // on-device service label -> registry id (per chunk)
    final created = <String>[];
    final result = <String>[];

    for (final label in labels) {
      final mapped = mapping[label];
      if (mapped != null) {
        result.add(mapped);
        continue;
      }
      String id;
      final existing = _existingId(label);
      if (existing != null) {
        id = existing;
      } else {
        // The service repeats "NEWn" for the same unknown voice on later clips: reuse it.
        final remembered = _labelToId[label];
        final rememberedId = remembered == null ? null : _existingId(remembered);
        if (rememberedId != null) {
          id = rememberedId;
        } else {
          // "NEWn", or a label we don't know (hallucinated / stale) → new speaker.
          final clip = _referenceClip(label, segments, labels, ranges, chunk, isSingleSpeaker);
          id = _addSpeaker(clip, now);
          if (!created.contains(id)) created.add(id);
        }
      }
      _labelToId[label] = id;
      mapping[label] = id;
      result.add(id);
    }

    for (final id in result.toSet()) {
      final i = _indexOf(id);
      if (i != null) _speakers[i].lastHeard = now;
    }

    // Improve an existing speaker's reference from a longer single-speaker chunk.
    // Only when every segment in the chunk is that speaker's own clean audio.
    if (isSingleSpeaker &&
        !created.contains(result.first) &&
        segments.every((s) => s.cleanVoice)) {
      final i = _indexOf(result.first);
      if (i != null) {
        final candidate = _middle(chunk.samples, chunk.sampleRate, _maxReferenceSeconds);
        final rate = chunk.sampleRate < 1 ? 1 : chunk.sampleRate;
        final candidateSeconds = candidate.length / rate;
        final currentSeconds = _speakers[i].referenceSamples.length / _sampleRate;
        if (candidateSeconds >= _minReferenceSeconds &&
            candidateSeconds >= currentSeconds + _improvementMargin) {
          _speakers[i].referenceSamples = candidate;
          _improvedInLastResolve = _speakers[i].id;
        }
      }
    }

    _createdInLastResolve = List.unmodifiable(created);
    notifyListeners();
    return result;
  }

  /// The last [resolve]'s chunk was not really [id] (e.g. the user answering a question about
  /// them): puts back the given reference / lastHeard from before it, and forgets that the
  /// reference improved.
  void restore(String id, {Int16List? referenceSamples, DateTime? lastHeard}) {
    final i = _indexOf(id);
    if (i == null) return;
    if (referenceSamples != null) _speakers[i].referenceSamples = referenceSamples;
    if (lastHeard != null) _speakers[i].lastHeard = lastHeard;
    if (_improvedInLastResolve == id) _improvedInLastResolve = null;
    notifyListeners();
  }

  // MARK: - Editing

  void rename(String id, String name) {
    final i = _indexOf(id);
    if (i == null) return;
    final trimmed = name.trim();
    _speakers[i].name = trimmed.isEmpty ? _defaultName(id) : trimmed;
    notifyListeners();
  }

  /// Links [id] to a saved [person]: takes their name and voice, and their saved sample
  /// as the reference if it is longer than the current one.
  void link(String id, SavedPerson person) {
    final i = _indexOf(id);
    if (i == null) return;
    final s = _speakers[i];
    s.name = person.name;
    s.voiceIndex = person.voiceIndex;
    s.personId = person.id;
    if (person.sample.length > s.referenceSamples.length) s.referenceSamples = person.sample;
    notifyListeners();
  }

  /// Undoes [link]: default name, original voice, no person.
  void unlink(String id) {
    final i = _indexOf(id);
    if (i == null) return;
    final s = _speakers[i];
    s.name = _defaultName(s.id);
    s.voiceIndex = s.originalVoiceIndex;
    s.personId = null;
    notifyListeners();
  }

  /// The live speaker id linked to [personId], if any.
  String? speakerForPerson(String personId) {
    for (final s in _speakers) {
      if (s.personId == personId) return s.id;
    }
    return null;
  }

  /// Re-labels: everything said by [id] is now [into]; [id] is removed.
  void merge(String id, String into) {
    final resolvedTarget = _existingId(into);
    if (resolvedTarget == null || id == resolvedTarget) return;
    final sourceIndex = _indexOf(id);
    final targetIndex = _indexOf(resolvedTarget);
    if (sourceIndex == null || targetIndex == null) return;

    final source = _speakers[sourceIndex];
    final merged = _speakers[targetIndex];
    final minSamples = (_minReferenceSeconds * _sampleRate).toInt();
    if (merged.referenceSamples.length < minSamples &&
        source.referenceSamples.length > merged.referenceSamples.length) {
      merged.referenceSamples = source.referenceSamples;
    }
    if (source.lastHeard.isAfter(merged.lastHeard)) merged.lastHeard = source.lastHeard;

    merged.personId ??= source.personId;

    _speakers.removeAt(sourceIndex);

    _aliases[id] = resolvedTarget;
    for (final key in _aliases.keys.toList()) {
      if (_aliases[key] == id) _aliases[key] = resolvedTarget;
    }
    notifyListeners();
  }

  /// Whether [id] still has the name it was given automatically ("Speaker 3").
  bool hasDefaultName(String id) {
    final s = speaker(id);
    return s != null && s.name == _defaultName(s.id);
  }

  /// Takes [id] out of the conversation. The same voice heard again is a new speaker.
  void remove(String id) {
    final i = _indexOf(id);
    if (i == null) return;
    _speakers.removeAt(i);
    _aliases.removeWhere((_, into) => into == id);
    _labelToId.removeWhere((_, to) => _existingId(to) == null);
    if (_meSpeakerId == id) _meSpeakerId = null;
    _createdInLastResolve = [
      for (final c in _createdInLastResolve)
        if (c != id) c,
    ];
    if (_improvedInLastResolve == id) _improvedInLastResolve = null;
    notifyListeners();
  }

  void reset() {
    _speakers.clear();
    _aliases.clear();
    _labelToId.clear();
    _meSpeakerId = null;
    _createdInLastResolve = const [];
    _improvedInLastResolve = null;
    _nextNumber = 1;
    notifyListeners();
  }

  // MARK: - Private

  int? _indexOf(String id) {
    final i = _speakers.indexWhere((s) => s.id == id);
    return i < 0 ? null : i;
  }

  /// Follows merge aliases; null if the label is not a live speaker.
  String? _existingId(String label) {
    var current = _normalize(label);
    var hops = 0;
    while (hops < 16) {
      final next = _aliases[current];
      if (next == null) break;
      current = next;
      hops += 1;
    }
    return _indexOf(current) != null ? current : null;
  }

  String _addSpeaker(Int16List referenceSamples, DateTime heard) {
    final n = _nextNumber;
    _nextNumber += 1;
    final id = 'S$n';
    _speakers.add(Speaker(
      id: id,
      name: _defaultName(id),
      colorIndex: (n - 1) % paletteSize,
      voiceIndex: n - 1,
      referenceSamples: referenceSamples,
      lastHeard: heard,
    ));
    return id;
  }

  /// Picks the best clip for a new speaker from this chunk. Segments with [TranslatedSegment.cleanVoice]
  /// false may hold more than one voice, so they never contribute a sample: a speaker created
  /// from only unclean segments gets an empty reference (and can get one from a later clean clip).
  Int16List _referenceClip(
    String label,
    List<TranslatedSegment> segments,
    List<String> labels,
    List<_Range> ranges,
    AudioChunk chunk,
    bool singleSpeaker,
  ) {
    if (singleSpeaker) {
      // The whole chunk is this speaker's voice only when every segment is clean.
      if (segments.every((s) => s.cleanVoice)) {
        return _middle(chunk.samples, chunk.sampleRate, _maxReferenceSeconds);
      }
      return Int16List(0);
    }

    // Longest clean segment spoken by this label.
    _Range? best;
    for (var i = 0; i < labels.length && i < ranges.length; i++) {
      if (labels[i] != label) continue;
      if (!segments[i].cleanVoice) continue;
      final r = ranges[i];
      if (best == null || r.end - r.start > best.end - best.start) best = r;
    }
    if (best == null) return Int16List(0);

    final duration = chunk.duration;
    var start = best.start < 0 ? 0.0 : best.start;
    var end = _min(duration, best.end > start ? best.end : start);

    // Too short: widen symmetrically around the center (clamped to the chunk).
    final length = end - start;
    if (length < _minReferenceSeconds) {
      final target = _min(_minReferenceSeconds, duration);
      final center = (start + end) / 2;
      start = _max(0, center - target / 2);
      end = _min(duration, start + target);
      start = _max(0, end - target);
    }
    // Too long: keep the middle.
    if (end - start > _maxReferenceSeconds) {
      final center = (start + end) / 2;
      start = center - _maxReferenceSeconds / 2;
      end = center + _maxReferenceSeconds / 2;
    }
    if (!(end > start)) return Int16List(0);
    return chunk.slice(start, end);
  }

  /// Per-segment time ranges: the on-device service's start/end when plausible, otherwise the chunk is
  /// apportioned in order by text length.
  static List<_Range> _estimatedRanges(List<TranslatedSegment> segments, double duration) {
    final weights = segments.map((s) {
      final len = s.khmer.runes.length > s.english.runes.length
          ? s.khmer.runes.length
          : s.english.runes.length;
      return (len < 1 ? 1 : len).toDouble();
    }).toList();
    final total = weights.fold<double>(0, (a, b) => a + b);
    var cursor = 0.0;
    final result = <_Range>[];
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      final share = total > 0 ? duration * weights[i] / total : 0.0;
      var start = cursor;
      var end = _min(duration, cursor + share);
      cursor = end;
      final s = segment.start;
      final e = segment.end;
      if (s != null && e != null && e > s && s >= 0 && s < duration) {
        start = s;
        end = _min(e, duration);
      }
      result.add((start: start, end: end));
    }
    return result;
  }

  /// The middle [maxSeconds] of [samples] (or all of them if shorter).
  static Int16List _middle(Int16List samples, int sampleRate, double maxSeconds) {
    final maxCount = (maxSeconds * (sampleRate < 1 ? 1 : sampleRate)).toInt();
    if (samples.length <= maxCount || maxCount <= 0) return samples;
    final offset = (samples.length - maxCount) ~/ 2;
    return Int16List.fromList(samples.sublist(offset, offset + maxCount));
  }

  /// "s2" -> "S2", "new 1" -> "NEW1".
  static String _normalize(String label) =>
      label.toUpperCase().replaceAll(RegExp(r'''[\s_\-"']'''), '');

  static String _defaultName(String id) {
    final number = id.startsWith('S') ? id.substring(1) : id;
    return 'Speaker $number';
  }

  static double _min(double a, double b) => a < b ? a : b;
  static double _max(double a, double b) => a > b ? a : b;
}
