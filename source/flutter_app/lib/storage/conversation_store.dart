import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// A speaker from a saved conversation. Voice sounds are NEVER stored: only
/// the voice index the narrator uses, so a restored speaker sounds like the
/// saved one but carries no audio.
class SavedSpeaker {
  const SavedSpeaker({
    required this.id,
    required this.name,
    required this.colorIndex,
    required this.voiceIndex,
    this.personId,
    required this.lastHeard,
  });

  final String id;
  final String name;
  final int colorIndex;
  final int voiceIndex;
  final String? personId;
  final DateTime lastHeard;
}

/// One line of the conversation.
class SavedLine {
  const SavedLine({
    required this.speakerId,
    required this.khmer,
    required this.english,
    required this.time,
    this.fromEnglish = false,
    this.recording,
    this.fixed = false,
  });

  final String speakerId;
  final String khmer;
  final String english;
  final DateTime time;

  /// True when the user spoke English (the Khmer text is the translation).
  final bool fromEnglish;

  /// The WAV file name of the line's sound clip, when one was recorded.
  final String? recording;

  /// True when a person corrected the line, or a remembered fix was used for it.
  final bool fixed;
}

/// A whole conversation: who spoke, what was said, and the speaker numbering.
class SavedConversation {
  const SavedConversation({
    required this.speakers,
    required this.lines,
    required this.nextSpeakerNumber,
  });

  final List<SavedSpeaker> speakers;
  final List<SavedLine> lines;
  final int nextSpeakerNumber;

  /// True when nothing was said (no lines), even if speakers are remembered.
  bool get isEmpty => lines.isEmpty;

  Map<String, Object?> toJson() => {
        'version': 1,
        'nextSpeakerNumber': nextSpeakerNumber,
        'speakers': [
          for (final s in speakers)
            {
              'id': s.id,
              'name': s.name,
              'colorIndex': s.colorIndex,
              'voiceIndex': s.voiceIndex,
              'personId': s.personId,
              'lastHeard': s.lastHeard.toUtc().toIso8601String(),
            },
        ],
        'lines': [
          for (final l in lines)
            {
              'speakerId': l.speakerId,
              'khmer': l.khmer,
              'english': l.english,
              'time': l.time.toUtc().toIso8601String(),
              'fromEnglish': l.fromEnglish,
              if (l.recording != null) 'recording': l.recording,
              if (l.fixed) 'fixed': true,
            },
        ],
      };

  /// Parses the file's JSON. Returns null when the whole file is unusable
  /// (not an object, wrong version, wrong types). A single broken speaker or
  /// line is skipped and the rest kept; a line whose speaker is missing is
  /// skipped too. Times are stored as ISO-8601 UTC and read back as local.
  static SavedConversation? fromJson(Object? json) {
    try {
      if (json is! Map) return null;
      if (json['version'] != 1) return null;
      final nextSpeakerNumber = json['nextSpeakerNumber'];
      if (nextSpeakerNumber is! int) return null;
      final speakersJson = json['speakers'];
      final linesJson = json['lines'];
      if (speakersJson is! List || linesJson is! List) return null;

      final speakers = <SavedSpeaker>[];
      for (final item in speakersJson) {
        final s = _speakerFromJson(item);
        if (s != null) speakers.add(s);
      }
      final ids = speakers.map((s) => s.id).toSet();
      final lines = <SavedLine>[];
      for (final item in linesJson) {
        final l = _lineFromJson(item);
        if (l != null && ids.contains(l.speakerId)) lines.add(l);
      }
      return SavedConversation(
        speakers: speakers,
        lines: lines,
        nextSpeakerNumber: nextSpeakerNumber,
      );
    } catch (e) {
      debugPrint('ConversationStore: bad conversation ($e)');
      return null;
    }
  }

  static SavedSpeaker? _speakerFromJson(Object? item) {
    try {
      if (item is! Map) return null;
      final id = item['id'];
      final name = item['name'];
      final colorIndex = item['colorIndex'];
      final voiceIndex = item['voiceIndex'];
      final personId = item['personId'];
      final lastHeard = item['lastHeard'];
      if (id is! String || name is! String) return null;
      if (colorIndex is! int || voiceIndex is! int) return null;
      if (personId != null && personId is! String) return null;
      if (lastHeard is! String) return null;
      return SavedSpeaker(
        id: id,
        name: name,
        colorIndex: colorIndex,
        voiceIndex: voiceIndex,
        personId: personId,
        lastHeard: DateTime.parse(lastHeard).toLocal(),
      );
    } catch (e) {
      debugPrint('ConversationStore: skipping bad speaker ($e)');
      return null;
    }
  }

  static SavedLine? _lineFromJson(Object? item) {
    try {
      if (item is! Map) return null;
      final speakerId = item['speakerId'];
      final khmer = item['khmer'];
      final english = item['english'];
      final time = item['time'];
      final fromEnglish = item['fromEnglish'];
      final recording = item['recording'];
      if (speakerId is! String || khmer is! String || english is! String) return null;
      if (time is! String) return null;
      if (fromEnglish != null && fromEnglish is! bool) return null;
      return SavedLine(
        speakerId: speakerId,
        khmer: khmer,
        english: english,
        time: DateTime.parse(time).toLocal(),
        fromEnglish: fromEnglish == true,
        // A missing or non-string recording reads as null; the line is kept.
        recording: recording is String ? recording : null,
        fixed: item['fixed'] == true,
      );
    } catch (e) {
      debugPrint('ConversationStore: skipping bad line ($e)');
      return null;
    }
  }
}

/// The current conversation in one private file (`conversation.json` in the
/// app's support folder). Voice sounds are NEVER stored — only speaker
/// metadata and the text of each line.
///
/// Writes go through a queue so calls run one after another in call order,
/// and each write goes to a `.tmp` file first, then is renamed over the real
/// one, so an interrupted write never leaves a half-written file. Nothing
/// happens when the text is the same as the last one written. Failures are
/// only debugPrint-ed; nothing throws.
class ConversationStore {
  ConversationStore({required File file})
      // ignore: prefer_initializing_formals
      : _file = file;

  /// The app's private folder (getApplicationSupportDirectory), file
  /// `conversation.json`. Null when storage is unavailable.
  static Future<ConversationStore?> open() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return ConversationStore(
        file: File('${dir.path}${Platform.pathSeparator}conversation.json'),
      );
    } catch (e) {
      debugPrint('ConversationStore: storage unavailable ($e); not saving conversation.');
      return null;
    }
  }

  /// Only the newest [maxLines] lines are kept.
  static const maxLines = 2000;

  final File _file;
  File get _tmpFile => File('${_file.path}.tmp');
  File get _badFile => File('${_file.parent.path}${Platform.pathSeparator}conversation.bad.json');

  /// Calls run one after another in call order (like FamilyStore's backup chain).
  Future<void> _chain = Future<void>.value();

  /// The text of the last successful write, so an unchanged conversation is not rewritten.
  String? _lastWritten;

  /// The saved conversation, or null when there is no file, it can't be read,
  /// or it is broken (a broken file is renamed to `conversation.bad.json`).
  Future<SavedConversation?> read() async {
    try {
      if (!_file.existsSync()) return null;
      final decoded = jsonDecode(await _file.readAsString());
      final conversation = SavedConversation.fromJson(decoded);
      if (conversation == null) await _quarantineBad();
      return conversation;
    } catch (e) {
      debugPrint('ConversationStore: could not read conversation ($e)');
      await _quarantineBad();
      return null;
    }
  }

  /// Saves [c], keeping only the newest [maxLines] lines. Writing an empty
  /// conversation deletes the file. Queued: calls run one after another.
  Future<void> write(SavedConversation c) {
    _chain = _chain.then((_) => _write(c));
    return _chain;
  }

  Future<void> _write(SavedConversation c) async {
    try {
      final lines = c.lines.length > maxLines
          ? c.lines.sublist(c.lines.length - maxLines)
          : c.lines;
      final text = jsonEncode(SavedConversation(
        speakers: c.speakers,
        lines: lines,
        nextSpeakerNumber: c.nextSpeakerNumber,
      ).toJson());

      if (c.isEmpty) {
        // Nothing was said: the file (and any leftover tmp) goes away.
        if (_lastWritten == null && !_file.existsSync()) return;
        if (_file.existsSync()) await _file.delete();
        if (_tmpFile.existsSync()) await _tmpFile.delete();
        _lastWritten = null;
        return;
      }
      if (text == _lastWritten && _file.existsSync()) return;

      await _tmpFile.writeAsString(text, flush: true);
      await _tmpFile.rename(_file.path);
      _lastWritten = text;
    } catch (e) {
      debugPrint('ConversationStore: could not save conversation ($e)');
    }
  }

  /// Removes the saved conversation, any leftover tmp file and any broken
  /// file kept aside, so nothing said is left. Queued like [write].
  Future<void> delete() {
    _chain = _chain.then((_) async {
      try {
        if (_file.existsSync()) await _file.delete();
        if (_tmpFile.existsSync()) await _tmpFile.delete();
        if (_badFile.existsSync()) await _badFile.delete();
        _lastWritten = null;
      } catch (e) {
        debugPrint('ConversationStore: could not delete conversation ($e)');
      }
    });
    return _chain;
  }

  /// Moves a broken file aside as `conversation.bad.json`, replacing an older one.
  Future<void> _quarantineBad() async {
    try {
      if (_badFile.existsSync()) await _badFile.delete();
      await _file.rename(_badFile.path);
    } catch (e) {
      debugPrint('ConversationStore: could not rename bad conversation ($e)');
    }
  }
}
