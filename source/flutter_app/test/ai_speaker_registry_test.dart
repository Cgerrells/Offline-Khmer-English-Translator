import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/speaker_registry.dart';
import 'package:khmer_translator/ai/translation_types.dart';
import 'package:khmer_translator/audio/audio_chunk.dart';
import 'package:khmer_translator/storage/family_store.dart';

AudioChunk _chunk(double seconds) {
  final n = (seconds * 16000).round();
  return AudioChunk(
    samples: Int16List.fromList(List<int>.generate(n, (i) => i % 30000)),
    startedAt: DateTime(2026),
  );
}

TranslatedSegment _seg(String speaker, {double? start, double? end, String text = 'hello', bool clean = true}) =>
    TranslatedSegment(speaker: speaker, start: start, end: end, khmer: text, english: text, cleanVoice: clean);

void main() {
  test('NEW labels become S1, S2 and are reused within a chunk', () {
    final r = SpeakerRegistry();
    final ids = r.resolve([
      _seg('NEW1', start: 0, end: 2),
      _seg('NEW2', start: 2, end: 4),
      _seg('new 1', start: 4, end: 5),
    ], _chunk(5));
    expect(ids, ['S1', 'S2', 'S1']);
    expect(r.speakers.map((s) => s.id), ['S1', 'S2']);
    expect(r.speaker('S1')!.name, 'Speaker 1');
    expect(r.speaker('S2')!.colorIndex, 1);
    expect(r.speaker('S2')!.voiceIndex, 1);
    // NEW1's longest segment is 0-2 s -> 2 s reference.
    expect(r.speaker('S1')!.referenceSamples.length, 32000);
  });

  test('existing labels are reused; unknown labels become new speakers', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1')], _chunk(2));
    expect(r.resolve([_seg('s1')], _chunk(1)), ['S1']);
    expect(r.resolve([_seg('S9')], _chunk(1)), ['S2']);
    expect(r.resolve([_seg('NEW2')], _chunk(1)), ['S3']);
    expect(r.resolve([_seg('NEW1')], _chunk(1)), ['S1']); // remembered across calls
    expect(r.resolve(const [], _chunk(1)), isEmpty);
  });

  test('a repeated NEW label is the same speaker across calls; reset forgets it', () {
    final r = SpeakerRegistry();
    expect(r.resolve([_seg('NEW1')], _chunk(2)), ['S1']);
    expect(r.resolve([_seg('NEW1')], _chunk(2)), ['S1']);
    expect(r.speakers.map((s) => s.id), ['S1']);

    r.reset();
    expect(r.resolve([_seg('NEW1')], _chunk(1)), ['S1']);
    expect(r.speakers, hasLength(1)); // still one: the reset one
    expect(r.speaker('S1')!.colorIndex, 0);
  });

  test('unclean segments never contribute a voice sample', () {
    // Created from only unclean segments: empty reference.
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1', clean: false)], _chunk(3));
    expect(r.speaker('S1')!.referenceSamples, isEmpty);
    // A later clean clip of the same voice gives it a reference (a 2 s segment is widened
    // symmetrically around its center, so it fills the whole 2 s chunk).
    expect(r.resolve([_seg('NEW1')], _chunk(2)), ['S1']);
    expect(r.speaker('S1')!.referenceSamples.length, 2 * 16000);

    // A clean segment does not improve a reference when any segment in the chunk is unclean.
    final r2 = SpeakerRegistry();
    r2.resolve([_seg('NEW1')], _chunk(1.0));
    expect(r2.speaker('S1')!.referenceSamples.length, 16000);
    r2.resolve([_seg('S1'), _seg('S1', clean: false)], _chunk(9));
    expect(r2.speaker('S1')!.referenceSamples.length, 16000);
    expect(r2.improvedInLastResolve, isNull);
    r2.resolve([_seg('S1')], _chunk(9)); // all clean: improves
    expect(r2.speaker('S1')!.referenceSamples.length, 6 * 16000);

    // Multi-segment chunk: only this label's own clean segments are used.
    final r3 = SpeakerRegistry();
    r3.resolve([_seg('NEW1', start: 0, end: 3), _seg('NEW2', start: 3, end: 4)], _chunk(4));
    expect(r3.speaker('S1')!.referenceSamples.length, 3 * 16000); // its own segment, not the whole chunk
    expect(r3.speaker('S2')!.referenceSamples.length, 2 * 16000); // its own 1 s segment, widened to 2 s
  });

  test('reference trimmed to <= 6 s and improved from longer single-speaker chunks', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1')], _chunk(10));
    expect(r.speaker('S1')!.referenceSamples.length, 6 * 16000);

    final r2 = SpeakerRegistry();
    r2.resolve([_seg('NEW1')], _chunk(1.0));
    expect(r2.speaker('S1')!.referenceSamples.length, 16000);
    r2.resolve([_seg('S1')], _chunk(1.5)); // not >= 2 s: kept
    expect(r2.speaker('S1')!.referenceSamples.length, 16000);
    r2.resolve([_seg('S1')], _chunk(9)); // longer: replaced, capped at 6 s
    expect(r2.speaker('S1')!.referenceSamples.length, 6 * 16000);

    // Multi-speaker: long segment trimmed to its middle 6 s, short one widened to 2 s.
    final r3 = SpeakerRegistry();
    r3.resolve([_seg('NEW1', start: 0, end: 9), _seg('NEW2', start: 9, end: 9.5)], _chunk(12));
    expect(r3.speaker('S1')!.referenceSamples.length, 6 * 16000);
    expect(r3.speaker('S2')!.referenceSamples.length, 2 * 16000);
  });

  test('references: usable only, most recent first, maxCount', () {
    var now = DateTime(2026, 1, 1);
    final r = SpeakerRegistry(clock: () => now);
    r.resolve([_seg('NEW1')], _chunk(2));
    now = now.add(const Duration(seconds: 1));
    r.resolve([_seg('NEW2')], _chunk(0.3)); // S2, too short to send
    now = now.add(const Duration(seconds: 1));
    r.resolve([_seg('NEW3')], _chunk(3)); // S3
    final refs = r.references(5);
    expect(refs.map((e) => e.label), ['S3', 'S1']);
    expect(String.fromCharCodes(refs.first.wav.sublist(0, 4)), 'RIFF');
    expect(r.references(1).map((e) => e.label), ['S3']);
    expect(r.references(0), isEmpty);
  });

  test('merge aliases resolve, chain, and keep the better reference', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1')], _chunk(1)); // S1: 1 s ref
    r.resolve([_seg('NEW2')], _chunk(4)); // S2: 4 s
    r.resolve([_seg('NEW3')], _chunk(2)); // S3
    var notified = 0;
    r.addListener(() => notified++);

    r.merge('S2', 'S1');
    expect(notified, 1);
    expect(r.speakers.map((s) => s.id), ['S1', 'S3']);
    expect(r.speaker('S2')!.id, 'S1');
    expect(r.speaker('S1')!.referenceSamples.length, 4 * 16000); // short target took source's ref
    expect(r.resolve([_seg('S2')], _chunk(1)), ['S1']);

    r.merge('S1', 'S3');
    expect(r.speaker('S2')!.id, 'S3'); // alias chain re-pointed
    expect(r.speaker('S1')!.id, 'S3');
    r.merge('S3', 'S3'); // no-op
    r.merge('S3', 'S99'); // no-op
    expect(r.speakers.map((s) => s.id), ['S3']);
    // New ids are never reused.
    expect(r.resolve([_seg('NEW4')], _chunk(1)), ['S4']);
  });

  test('rename trims and falls back to default', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1')], _chunk(1));
    r.rename('S1', '  Dara ');
    expect(r.speaker('S1')!.name, 'Dara');
    r.rename('S1', '   ');
    expect(r.speaker('S1')!.name, 'Speaker 1');
  });

  SavedPerson person({String id = 'p1', String name = 'Grandma', int voice = 5, int seconds = 3}) =>
      SavedPerson(
        id: id,
        name: name,
        voiceIndex: voice,
        lastHeard: DateTime(2026),
        sample: Int16List(seconds * 16000),
      );

  test('link takes name and voice, keeps colour', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1')], _chunk(2));
    var notified = 0;
    r.addListener(() => notified++);
    r.link('S1', person());
    final s = r.speaker('S1')!;
    expect(s.name, 'Grandma');
    expect(s.voiceIndex, 5);
    expect(s.personId, 'p1');
    expect(s.colorIndex, 0);
    expect(s.originalVoiceIndex, 0);
    expect(notified, 1);
  });

  test('link uses saved sample only if longer', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1')], _chunk(2));
    r.link('S1', person(seconds: 4));
    expect(r.speaker('S1')!.referenceSamples.length, 4 * 16000);

    final r2 = SpeakerRegistry();
    r2.resolve([_seg('NEW1')], _chunk(5));
    r2.link('S1', person(seconds: 3));
    expect(r2.speaker('S1')!.referenceSamples.length, 5 * 16000);
  });

  test('unlink restores default name and voice', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1'), _seg('NEW2')], _chunk(4));
    r.link('S2', person());
    r.unlink('S2');
    final s = r.speaker('S2')!;
    expect(s.name, 'Speaker 2');
    expect(s.voiceIndex, 1);
    expect(s.personId, isNull);
  });

  test('resolve reports created and improved ids', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1')], _chunk(1));
    expect(r.createdInLastResolve, ['S1']);
    expect(r.improvedInLastResolve, isNull);
    r.resolve([_seg('S1')], _chunk(4));
    expect(r.createdInLastResolve, isEmpty);
    expect(r.improvedInLastResolve, 'S1');
    r.resolve([_seg('S1')], _chunk(4)); // no longer an improvement
    expect(r.improvedInLastResolve, isNull);
  });

  test('merge carries personId to target', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1'), _seg('NEW2'), _seg('NEW3')], _chunk(6));
    r.link('S2', person());
    r.merge('S2', 'S1'); // source linked, target not
    expect(r.speaker('S1')!.personId, 'p1');

    r.link('S3', person(id: 'p2'));
    r.merge('S3', 'S1'); // target keeps its own
    expect(r.speaker('S1')!.personId, 'p1');
  });

  test('speakerForPerson finds linked speaker and follows merges', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1'), _seg('NEW2')], _chunk(4));
    expect(r.speakerForPerson('p1'), isNull);
    r.link('S2', person());
    expect(r.speakerForPerson('p1'), 'S2');
    r.merge('S2', 'S1');
    expect(r.speakerForPerson('p1'), 'S1');
    expect(r.speakerForPerson('nope'), isNull);
  });

  test('reset restarts numbering and clears aliases', () {
    final r = SpeakerRegistry();
    r.resolve([_seg('NEW1'), _seg('NEW2')], _chunk(4));
    r.merge('S2', 'S1');
    r.reset();
    expect(r.speakers, isEmpty);
    expect(r.speaker('S2'), isNull);
    expect(r.resolve([_seg('NEW1')], _chunk(1)), ['S1']);
    expect(r.speaker('S1')!.colorIndex, 0);
  });

  test('Me reference always first and outside the cap', () {
    var now = DateTime(2026, 1, 1);
    final r = SpeakerRegistry(clock: () => now);
    final me = SavedPerson(
      id: FamilyStore.meId,
      name: 'Me',
      voiceIndex: 3,
      lastHeard: DateTime(2020),
      sample: Int16List(3 * 16000),
    );
    r.seedMe(me);
    expect(r.meSpeakerId, 'S0');
    final s0 = r.speaker('S0')!;
    expect(s0.name, 'Me');
    expect(s0.personId, FamilyStore.meId);
    expect(r.speakerForPerson(FamilyStore.meId), 'S0');

    for (var i = 0; i < 5; i++) {
      now = now.add(const Duration(seconds: 1));
      r.resolve([_seg('NEW${i + 1}')], _chunk(2));
    }
    // Numbering is not used up by Me.
    expect(r.speakers.map((s) => s.id), ['S0', 'S1', 'S2', 'S3', 'S4', 'S5']);
    final refs = r.references(SpeakerRegistry.referenceCap);
    expect(refs.map((e) => e.label), ['S0', 'S5', 'S4', 'S3', 'S2', 'S1']);
    expect(refs, hasLength(6)); // Me plus the cap of 5 others
    expect(r.resolve([_seg('s0')], _chunk(1)), ['S0']);

    r.reset();
    expect(r.meSpeakerId, isNull);
    expect(r.speakers, isEmpty);
  });

  Speaker restored(String id, {Int16List? samples}) => Speaker(
        id: id,
        name: 'Speaker ${id.substring(1)}',
        colorIndex: 0,
        voiceIndex: 0,
        referenceSamples: samples ?? Int16List(2 * 16000),
        lastHeard: DateTime(2026),
      );

  test('restoreSpeakers puts speakers back and finds them by id', () {
    final r = SpeakerRegistry();
    var notified = 0;
    r.addListener(() => notified++);
    r.restoreSpeakers([restored('S1'), restored('S2'), restored('S3')], nextNumber: 1);
    expect(notified, 1); // once
    expect(r.speaker('S1'), isNotNull);
    expect(r.speaker('S2')!.name, 'Speaker 2');
    expect(r.speaker('S3'), isNotNull);
    expect(r.nextNumber, 4);

    // Restoring again does not duplicate; existing ids are kept.
    r.restoreSpeakers([restored('S2'), restored('S4')], nextNumber: 2);
    expect(r.speakers.map((s) => s.id), ['S1', 'S2', 'S3', 'S4']);
    expect(r.nextNumber, 5);
  });

  test('a new voice after restoring S1..S3 becomes S4 "Speaker 4"', () {
    final r = SpeakerRegistry();
    r.restoreSpeakers([restored('S1'), restored('S2'), restored('S3')], nextNumber: 1);
    expect(r.resolve([_seg('NEW1')], _chunk(2)), ['S4']);
    expect(r.speaker('S4')!.name, 'Speaker 4');
  });

  test('restored speakers are kept after Me and without sound give no reference', () {
    final r = SpeakerRegistry();
    r.seedMe(SavedPerson(
      id: FamilyStore.meId,
      name: 'Me',
      voiceIndex: 3,
      lastHeard: DateTime(2020),
      sample: Int16List(3 * 16000),
    ));
    r.restoreSpeakers([restored('S1', samples: Int16List(0)), restored('S2')], nextNumber: 1);
    expect(r.speakers.map((s) => s.id), ['S0', 'S1', 'S2']); // after Me, in order
    final refs = r.references(5);
    expect(refs.map((e) => e.label), ['S0', 'S2']); // S1 has no sound: not a reference
  });
}
