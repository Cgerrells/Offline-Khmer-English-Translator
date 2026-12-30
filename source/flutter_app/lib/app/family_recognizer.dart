import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../ai/translation_types.dart';
import '../ai/speaker_registry.dart';
import '../audio/wav.dart';
import '../storage/family_store.dart';
import 'spoken_answer.dart';
import 'translator_controller.dart' show TranslationService;

/// Where a speaker is in "who is this?" — see the remembered-family-voices design.
enum RecognitionState { unasked, identifying, guess, whoIsThis, dismissed, confirmed }

/// Whose next utterance counts as a spoken answer: nobody, only the user's own ("Me") voice
/// after a question asked aloud, or anyone after the user tapped 🎤.
enum AnswerMode { none, meOnly, anyVoice }

class _AnswerWindow {
  _AnswerWindow(this.mode, this.speakerId, this.opened, Duration length, this.forNameField)
      : deadline = opened.add(length);
  final AnswerMode mode;
  final String speakerId;

  /// Only speech that starts in [opened, deadline] can be the answer.
  final DateTime opened;
  final DateTime deadline;
  final String? forNameField;
  Timer? timer;
}

class _Entry {
  _Entry(this.seq);

  /// Creation order; "oldest first" for prompts.
  final int seq;
  RecognitionState state = RecognitionState.unasked;
  String? guess;

  /// Identify requests made for this speaker (retry attempts don't count).
  int attempts = 0;

  /// Reference length (samples) when the last attempt was made.
  int lastAttemptLength = 0;

  /// The state this speaker's prompt was in when it was last asked aloud.
  RecognitionState? askedAloudIn;
}

/// Decides when to ask the on-device service which saved relative a new voice is, and which prompt
/// the user sees. Never links a speaker to a person without the user's confirmation,
/// except a `high` match to a person already confirmed in this conversation (merged silently).
class FamilyRecognizer extends ChangeNotifier {
  FamilyRecognizer({
    required this.family,
    required this.speakers,
    required DateTime Function() clock,
  }) : _clock = clock; // ignore: prefer_initializing_formals

  final FamilyStore family;
  final SpeakerRegistry speakers;
  final DateTime Function() _clock;

  /// Set by the controller: merge silently (high-confidence match to a person confirmed in this conversation).
  void Function(String fromId, String intoId)? onSilentMerge;

  /// Set by the controller: say [text] aloud (hands-free confirmations), if the app may speak.
  void Function(String text)? onSpeak;

  /// Set by the controller: ask [question] aloud and call `onDone` once it has been spoken.
  /// Without it, questions go through [onSpeak].
  void Function(String question, VoidCallback onDone)? onAsk;

  static const _sampleRate = 16000;
  static const _minSamples = _sampleRate ~/ 2; // 0.5 s
  static const _retryGrowth = _sampleRate * 3 ~/ 2; // 1.5 s
  static const _writeBackMargin = _sampleRate * 3 ~/ 4; // 0.75 s
  static const _maxSentSamples = _sampleRate * 4; // middle 4 s
  static const _maxAttempts = 2; // first try + one retry

  final Map<String, _Entry> _entries = {};
  int _nextSeq = 0;

  /// Identity of the identify request in flight; cleared by [reset] so stale results are dropped.
  Object? _inflight;
  bool _disposed = false;

  // MARK: State

  String _resolve(String id) => speakers.speaker(id)?.id ?? id;

  /// [e]'s state, where a guess about a person who is no longer saved reads as "who is this?".
  RecognitionState _stateOf(_Entry e) =>
      e.state == RecognitionState.guess && (e.guess == null || family.person(e.guess!) == null)
          ? RecognitionState.whoIsThis
          : e.state;

  RecognitionState stateOf(String speakerId) {
    final e = _entries[_resolve(speakerId)];
    return e == null ? RecognitionState.unasked : _stateOf(e);
  }

  /// The person the on-device service guessed, while [stateOf] is [RecognitionState.guess].
  String? guessOf(String speakerId) {
    final e = _entries[_resolve(speakerId)];
    return e != null && _stateOf(e) == RecognitionState.guess ? e.guess : null;
  }

  /// Guess / who-is-this speakers still alive, oldest first.
  List<String> get awaiting {
    final live = <MapEntry<String, _Entry>>[
      for (final e in _entries.entries)
        if ((_stateOf(e.value) == RecognitionState.guess || _stateOf(e.value) == RecognitionState.whoIsThis) &&
            speakers.speaker(e.key)?.id == e.key)
          e,
    ]..sort((a, b) => a.value.seq.compareTo(b.value.seq));
    return [for (final e in live) e.key];
  }

  String? get activePrompt {
    final list = awaiting;
    return list.isEmpty ? null : list.first;
  }

  // MARK: Resolve hook

  /// Call after each [SpeakerRegistry.resolve]: queues new speakers and writes better samples back.
  void onResolved() {
    var changed = false;
    for (final id in speakers.createdInLastResolve) {
      if (_entries.containsKey(id)) continue;
      final e = _entries[id] = _Entry(_nextSeq++);
      final length = speakers.speaker(id)?.referenceSamples.length ?? 0;
      if (_candidateSamples().isEmpty) {
        // Nobody to match against: ask the user directly, without a request.
        e.state = RecognitionState.whoIsThis;
        e.lastAttemptLength = length;
      }
      changed = true;
    }

    final improved = speakers.improvedInLastResolve;
    if (improved != null) {
      final s = speakers.speaker(improved);
      final e = s == null ? null : _entries[s.id];
      final person = s?.personId == null ? null : family.person(s!.personId!);
      if (s != null &&
          e != null &&
          e.state == RecognitionState.confirmed &&
          person != null &&
          s.referenceSamples.length >= person.sample.length + _writeBackMargin) {
        _fireAndForget(family.updateSample(person.id, Int16List.fromList(s.referenceSamples)));
      }
    }

    if (changed) _notify();
  }

  // MARK: Identify

  /// Runs at most one identify request, if one is allowed. Call when the translation queue is idle.
  Future<void> pump(TranslationService service) async {
    if (_inflight != null) return;

    final people = family.people;
    if (people.isEmpty) return;

    String? pickId;
    _Entry? pick;
    for (final entry in _entries.entries) {
      final s = speakers.speaker(entry.key);
      if (s == null || s.id != entry.key) continue;
      final e = entry.value;
      final length = s.referenceSamples.length;
      if (length < _minSamples) continue;
      final eligible = switch (e.state) {
        RecognitionState.unasked => true,
        RecognitionState.whoIsThis =>
          e.attempts < _maxAttempts && length - e.lastAttemptLength >= _retryGrowth,
        _ => false,
      };
      if (eligible && (pick == null || e.seq < pick.seq)) {
        pickId = entry.key;
        pick = e;
      }
    }
    if (pickId == null || pick == null) return;
    final id = pickId;
    final entry = pick;
    final speaker = speakers.speaker(id)!;

    // Candidates: every saved person with at least 0.5 s of voice, P1…Pn in `people` order.
    final usable = _candidateSamples();
    if (usable.isEmpty) {
      // Nobody worth sending: ask the user directly, without a request.
      entry.state = RecognitionState.whoIsThis;
      entry.guess = null;
      entry.lastAttemptLength = speaker.referenceSamples.length;
      _notify();
      return;
    }
    final labelToPerson = <String, String>{};
    final candidates = <SpeakerReference>[];
    for (var i = 0; i < usable.length; i++) {
      final (p, sample) = usable[i];
      final label = 'P${i + 1}';
      labelToPerson[label] = p.id;
      candidates.add(SpeakerReference(label: label, wav: encodeWav(_middle(sample), sampleRate: _sampleRate)));
    }
    final unknownWav = encodeWav(_middle(speaker.referenceSamples), sampleRate: _sampleRate);

    final token = Object();
    _inflight = token;
    entry.state = RecognitionState.identifying;
    entry.guess = null;
    entry.attempts += 1;
    entry.lastAttemptLength = speaker.referenceSamples.length;
    _notify();

    IdentifyResult? result;
    try {
      result = await service.identify(unknownWav: unknownWav, candidates: candidates);
    } catch (e) {
      debugPrint('Identify failed: $e');
    }

    // Reset or a newer request replaced this one: nothing of ours is left to update.
    if (!identical(_inflight, token)) return;
    _inflight = null;
    // Gone, merged or no longer identifying: drop the answer.
    if (_entries[id] != entry || speakers.speaker(id)?.id != id) {
      if (_entries[id] == entry) _entries.remove(id);
      _notify();
      return;
    }
    if (entry.state != RecognitionState.identifying) return;

    final personId = result?.matchLabel == null ? null : labelToPerson[result!.matchLabel!];
    final person = personId == null ? null : family.person(personId);
    if (person == null) {
      entry.state = RecognitionState.whoIsThis;
      _notify();
      return;
    }

    final confirmedHere = speakers.speakerForPerson(person.id);
    if (result!.confidence == MatchConfidence.high &&
        confirmedHere != null &&
        confirmedHere != id &&
        onSilentMerge != null) {
      _entries.remove(id);
      onSilentMerge!(id, confirmedHere);
      _notify();
      return;
    }
    entry.state = RecognitionState.guess;
    entry.guess = person.id;
    _notify();
  }

  // MARK: User actions

  /// The user said "yes, that's them": link the speaker to the guessed person.
  void confirm(String speakerId) {
    final id = _resolve(speakerId);
    final e = _entries[id];
    if (e == null || e.state != RecognitionState.guess || e.guess == null) return;
    final person = family.person(e.guess!);
    if (person == null) {
      e.state = RecognitionState.whoIsThis;
      e.guess = null;
      _notify();
      return;
    }
    _linkTo(id, person);
  }

  /// The user chose [personId] from the sheet.
  void pick(String speakerId, String personId) {
    final person = family.person(personId);
    if (person == null) return;
    _linkTo(_resolve(speakerId), person);
  }

  /// "No, not them": ask who it is instead.
  void reject(String speakerId) {
    final e = _entries[_resolve(speakerId)];
    if (e == null || e.state != RecognitionState.guess) return;
    e.state = RecognitionState.whoIsThis;
    e.guess = null;
    e.attempts = _maxAttempts; // don't ask the on-device service for the same wrong answer again
    _notify();
  }

  void dismiss(String speakerId) {
    final e = _entries[_resolve(speakerId)];
    if (e == null || e.state == RecognitionState.dismissed) return;
    e.state = RecognitionState.dismissed;
    e.guess = null;
    _notify();
  }

  /// [speakerId] is being removed from the conversation: nothing more to ask about them.
  /// Saved people are not touched.
  void forgetSpeaker(String speakerId) {
    if (_window?.speakerId == speakerId) _close();
    if (_entries.remove(speakerId) != null) _notify();
  }

  /// [personId] is being deleted: any guess that it is them turns into "who is this?".
  void forgetPerson(String personId) {
    var changed = false;
    for (final e in _entries.values) {
      if (e.state == RecognitionState.guess && e.guess == personId) {
        e.state = RecognitionState.whoIsThis;
        e.guess = null;
        changed = true;
      }
    }
    if (changed) _notify();
  }

  /// Takes back a confirmation: unlink and ask who it is. Does nothing when [speakerId] was
  /// merged into another speaker (e.g. ✓ folded it into someone already confirmed): undoing
  /// would unlink that other speaker.
  void undo(String speakerId) {
    final id = speakers.speaker(speakerId)?.id;
    if (id == null || id != speakerId) return;
    final e = _entries[id];
    if (e == null || e.state != RecognitionState.confirmed) return;
    speakers.unlink(id);
    e.state = RecognitionState.whoIsThis;
    e.guess = null;
    e.attempts = _maxAttempts;
    _notify();
  }

  /// A voice shorter than 0.5 s (16 kHz) is too little to recognise later.
  static const minRememberSamples = 8000;

  /// Saves this speaker's voice as a new person called [name] and links them.
  Future<void> rememberAs(String speakerId, String name) async {
    final trimmed = name.trim();
    final id = speakers.speaker(speakerId)?.id;
    if (trimmed.isEmpty || id == null) return;
    final speaker = speakers.speaker(id)!;
    if (speaker.referenceSamples.length < minRememberSamples) return;
    final person = await family.add(
      name: trimmed,
      sample: Int16List.fromList(speaker.referenceSamples),
      voiceIndex: speaker.voiceIndex,
    );
    // The speaker may have been merged or cleared while saving.
    final current = speakers.speaker(id)?.id;
    if (current == null) return;
    _linkTo(current, person);
  }

  /// The speaker was linked to a saved person outside the recognizer (e.g. a manual merge):
  /// it counts as confirmed and any pending prompt for it goes away.
  void markLinked(String speakerId) {
    final id = speakers.speaker(speakerId)?.id;
    if (id == null) return;
    final e = _entries.putIfAbsent(id, () => _Entry(_nextSeq++));
    e.state = RecognitionState.confirmed;
    e.guess = null;
    _notify();
  }

  /// Clears the conversation: forgets prompts and drops any identify result still in flight.
  void reset() {
    _close();
    _entries.clear();
    _inflight = null;
    _nextSeq = 0;
    _notify();
  }

  // MARK: Spoken answers

  static const meAnswerWindow = Duration(seconds: 10);
  static const tapAnswerWindow = Duration(seconds: 8);

  _AnswerWindow? _window;
  final ValueNotifier<String?> _nameFieldAnswer = ValueNotifier(null);

  /// A name spoken for the speaker sheet's name field (from [listenForAnswer] with `forNameField`).
  ValueListenable<String?> get nameFieldAnswer => _nameFieldAnswer;

  void clearNameFieldAnswer() => _nameFieldAnswer.value = null;

  /// The open answer window's mode; [AnswerMode.none] once it expired or its prompt was answered.
  AnswerMode get answerMode => _liveWindow()?.mode ?? AnswerMode.none;

  /// The speaker the open answer window is about.
  String? get answerSpeakerId => _liveWindow()?.speakerId;

  /// The speaker an answer may still be about (prompt or name-field window), including a
  /// window past its deadline whose reply may still be on its way.
  String? get pendingAnswerSpeakerId => _promptWindow()?.speakerId;

  /// Whether [speakerId]'s current prompt has already been asked aloud (don't ask it again).
  bool hasAskedAloud(String speakerId) {
    final e = _entries[_resolve(speakerId)];
    return e != null && e.askedAloudIn != null && e.askedAloudIn == _stateOf(e);
  }

  /// [speakerId]'s current prompt is being asked aloud (so it isn't asked again); the answer
  /// window opens with [askedAloud] once the question has been spoken.
  void markAskedAloud(String speakerId) {
    final e = _entries[_resolve(speakerId)];
    if (e != null) e.askedAloudIn = _stateOf(e);
  }

  /// The prompt for [speakerId] was just asked aloud: the user's own voice may answer for 10 s.
  void askedAloud(String speakerId) {
    final id = _resolve(speakerId);
    final e = _entries[id];
    if (e != null) e.askedAloudIn = _stateOf(e);
    _open(_AnswerWindow(AnswerMode.meOnly, id, _clock(), meAnswerWindow, null));
  }

  /// The user tapped 🎤: the next utterance from anyone in the next 8 s answers [speakerId]'s
  /// prompt — or, with [forNameField], is a name for the sheet's field ([nameFieldAnswer]).
  void listenForAnswer(String speakerId, {String? forNameField}) {
    _open(_AnswerWindow(AnswerMode.anyVoice, _resolve(speakerId), _clock(), tapAnswerWindow, forNameField));
  }

  /// Closes the open answer window, so nothing more is taken as an answer. With [nameFieldOnly],
  /// only a name-field window, whichever speaker it was opened for (the sheet's speaker may have
  /// been merged meanwhile); otherwise, with [speakerId], only a window about that speaker.
  void cancelAnswerWindow({String? speakerId, bool nameFieldOnly = false}) {
    final w = _window;
    if (w == null) return;
    if (nameFieldOnly) {
      if (w.forNameField == null) return;
    } else if (speakerId != null && w.speakerId != _resolve(speakerId)) {
      return;
    }
    _close();
    _notify();
  }

  /// Offers a new utterance as the answer. True = it was the answer: keep it out of the
  /// transcript and don't narrate it. Call before adding each utterance.
  ///
  /// [spokenAt] is when the utterance started (default: now). Translations arrive late, so the
  /// window is judged by when the words were spoken: speech from before the window opened is
  /// never the answer, and speech from inside it still counts after the deadline has passed.
  bool consumeAnswer(String utteranceSpeakerId, String english, {DateTime? spokenAt}) {
    final w = _promptWindow();
    if (w == null) {
      _close();
      return false;
    }
    final at = spokenAt ?? _clock();
    if (at.isBefore(w.opened)) return false; // recorded before the question: keep waiting
    if (at.isAfter(w.deadline)) {
      // Speech from after the window: nothing recorded inside it is still on its way.
      _close();
      _notify();
      return false;
    }
    if (w.mode == AnswerMode.meOnly) {
      final me = speakers.meSpeakerId;
      if (me == null || _resolve(utteranceSpeakerId) != _resolve(me)) return false;
    }
    _close();
    final handsFree = w.mode == AnswerMode.meOnly;

    if (w.forNameField != null) {
      final name = parseName(english);
      if (name != null) _nameFieldAnswer.value = name;
      return true;
    }

    final id = w.speakerId;
    switch (stateOf(id)) {
      case RecognitionState.guess:
        final person = family.person(guessOf(id) ?? '');
        switch (parseYesNo(english)) {
          case SaidYes():
            confirm(id);
            if (handsFree && person != null) _say('Okay, ${person.name}');
          case SaidNo():
            reject(id);
            if (handsFree) _ask('Who is this?', id);
          case SaidName() || null:
            if (handsFree) _say(_notUnderstood);
        }
      case RecognitionState.whoIsThis:
        final name = parseName(english);
        if (name == null || parseYesNo(name) != null) {
          if (handsFree) _say(_notUnderstood);
          break;
        }
        _answerName(id, name, handsFree);
      default:
        break;
    }
    _notify();
    return true;
  }

  static const _notUnderstood = "Sorry, I didn't catch that";

  void _answerName(String speakerId, String name, bool handsFree) {
    final match = matchPerson(name, family.people);
    if (match != null) {
      pick(speakerId, match.id);
      if (handsFree) _say('Okay, ${match.name}');
      return;
    }
    final id = speakers.speaker(speakerId)?.id;
    if (id == null) return;
    speakers.rename(id, name);
    _fireAndForget(rememberAs(id, name).then((_) {
      if (_disposed) return;
      if (stateOf(id) == RecognitionState.confirmed) {
        if (handsFree) _say('Saved $name');
      } else {
        // Too little audio to remember the voice: keep the name for this conversation only.
        dismiss(id);
        if (handsFree) _say('Okay, $name');
      }
    }));
  }

  void _say(String text) => onSpeak?.call(text);

  /// Asks [speakerId]'s prompt aloud; the 10 s window restarts when the question has been spoken.
  void _ask(String question, String speakerId) {
    final ask = onAsk;
    if (ask == null) {
      _say(question);
      askedAloud(speakerId);
      return;
    }
    markAskedAloud(speakerId);
    final state = stateOf(speakerId);
    ask(question, () {
      if (!_disposed && stateOf(speakerId) == state) askedAloud(speakerId);
    });
  }

  /// Drops a window whose deadline has passed. Call when no speech recorded inside it can still
  /// arrive (translation queue drained and nobody speaking).
  void dropExpiredAnswerWindow() {
    final w = _window;
    if (w == null || !_clock().isAfter(w.deadline)) return;
    _close();
    _notify();
  }

  /// The window, open to new speech (before its deadline).
  _AnswerWindow? _liveWindow() {
    final w = _promptWindow();
    if (w == null || _clock().isAfter(w.deadline)) return null;
    return w;
  }

  /// The window while its prompt still wants an answer, deadline or not.
  _AnswerWindow? _promptWindow() {
    final w = _window;
    if (w == null) return null;
    if (w.forNameField != null) return w;
    final state = stateOf(w.speakerId);
    if (state != RecognitionState.guess && state != RecognitionState.whoIsThis) return null;
    return w;
  }

  void _open(_AnswerWindow w) {
    _window?.timer?.cancel();
    _window = w;
    // Real-time timer so the UI stops showing the window. It only closes the window to new
    // speech; the state stays until [dropExpiredAnswerWindow] or later speech, so a reply
    // spoken in time but still being translated is not lost.
    final wait = w.deadline.difference(_clock());
    w.timer = Timer(wait.isNegative ? Duration.zero : wait, () {
      if (identical(_window, w)) _notify();
    });
    _notify();
  }

  void _close() {
    _window?.timer?.cancel();
    _window = null;
  }

  // MARK: Private

  void _linkTo(String speakerId, SavedPerson person) {
    final id = speakers.speaker(speakerId)?.id;
    if (id == null) return;
    var finalId = id;
    final existing = speakers.speakerForPerson(person.id);
    if (existing != null && existing != id) {
      // Never two live speakers for one person: fold this one into the existing speaker.
      _entries.remove(id);
      if (onSilentMerge != null) {
        onSilentMerge!(id, existing);
      } else {
        speakers.merge(id, existing);
      }
      finalId = speakers.speaker(existing)?.id ?? existing;
      final target = speakers.speaker(finalId);
      if (target != null && target.personId != person.id) speakers.link(target.id, person);
    } else {
      speakers.link(id, person);
    }
    final e = _entries.putIfAbsent(finalId, () => _Entry(_nextSeq++));
    e.state = RecognitionState.confirmed;
    e.guess = null;
    _fireAndForget(family.touch(person.id, _clock()));
    _notify();
  }

  /// Saved people worth sending to identify, in `people` order, each with the sample to send:
  /// a person confirmed in this conversation is represented by their live speaker's sample
  /// when that one is longer. People with under 0.5 s of voice are left out.
  List<(SavedPerson, Int16List)> _candidateSamples() {
    final result = <(SavedPerson, Int16List)>[];
    for (final p in family.people) {
      var sample = p.sample;
      final liveId = speakers.speakerForPerson(p.id);
      final live = liveId == null ? null : speakers.speaker(liveId)?.referenceSamples;
      if (live != null && live.length > sample.length) sample = live;
      if (sample.length >= _minSamples) result.add((p, sample));
    }
    return result;
  }

  static Int16List _middle(Int16List samples) {
    if (samples.length <= _maxSentSamples) return samples;
    final offset = (samples.length - _maxSentSamples) ~/ 2;
    return Int16List.fromList(samples.sublist(offset, offset + _maxSentSamples));
  }

  void _fireAndForget(Future<void> f) {
    f.catchError((Object e) {
      debugPrint('Saving family voices failed: $e');
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _inflight = null;
    _close();
    _nameFieldAnswer.dispose();
    super.dispose();
  }
}
