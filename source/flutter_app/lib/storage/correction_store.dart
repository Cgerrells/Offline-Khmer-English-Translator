import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// One correction the user taught the app: this exact sentence means this.
/// A fix is reused only for the same whole sentence, never for near matches.
class Correction {
  Correction({
    required this.id,
    required this.said,
    required this.meaning,
    required this.fromEnglish,
    this.heard = '',
    this.oldMeaning = '',
    required this.date,
    this.timesUsed = 0,
    this.clip,
  });

  /// Unique and only going up, also after a restart, so ids never repeat.
  final int id;

  /// What was really said (Khmer, or English when [fromEnglish]).
  final String said;

  /// The right translation.
  final String meaning;

  /// Direction: true when the user corrected an English line.
  final bool fromEnglish;

  /// What the app had heard ('' for an unclear line).
  final String heard;

  /// What the app had translated ('' when none).
  final String oldMeaning;

  final DateTime date;
  final int timesUsed;

  /// File name in the clips folder, when a corrected voice clip was kept.
  final String? clip;

  /// What [said] is compared by. Worked out once: every new line is compared
  /// with all fixes.
  late final String key = CorrectionStore.keyOf(said, fromEnglish: fromEnglish);

  Correction copyWith({String? meaning, int? timesUsed, String? clip}) =>
      Correction(
        id: id,
        said: said,
        meaning: meaning ?? this.meaning,
        fromEnglish: fromEnglish,
        heard: heard,
        oldMeaning: oldMeaning,
        date: date,
        timesUsed: timesUsed ?? this.timesUsed,
        clip: clip ?? this.clip,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'said': said,
        'meaning': meaning,
        'fromEnglish': fromEnglish,
        'heard': heard,
        'oldMeaning': oldMeaning,
        'date': date.toUtc().toIso8601String(),
        'timesUsed': timesUsed,
        if (clip != null) 'clip': clip,
      };

  /// Null when the entry is broken, so one bad fix never loses the rest.
  static Correction? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = json['id'];
    final said = json['said'];
    final meaning = json['meaning'];
    final date = json['date'];
    if (id is! int || said is! String || meaning is! String || date is! String) {
      return null;
    }
    final parsed = DateTime.tryParse(date);
    if (parsed == null) return null;
    return Correction(
      id: id,
      said: said,
      meaning: meaning,
      fromEnglish: json['fromEnglish'] == true,
      heard: json['heard'] is String ? json['heard'] as String : '',
      oldMeaning: json['oldMeaning'] is String ? json['oldMeaning'] as String : '',
      date: parsed,
      timesUsed: json['timesUsed'] is int ? json['timesUsed'] as int : 0,
      clip: json['clip'] is String ? json['clip'] as String : null,
    );
  }
}

/// The user's corrections in one private file (`corrections.json` in the
/// app's support folder), with optional voice clips in `fix_clips`.
///
/// Writes go through a queue so calls run one after another in call order,
/// and each write goes to a `.tmp` file first, then is renamed over the real
/// one, so an interrupted write never leaves a half-written file. A broken
/// file is moved aside as `corrections.bad.json`. Failures are only
/// debugPrint-ed; nothing throws.
class CorrectionStore extends ChangeNotifier {
  CorrectionStore({required File file, required Directory clips})
      // ignore: prefer_initializing_formals
      : _file = file,
        // ignore: prefer_initializing_formals
        _clips = clips;

  /// No files at all, for tests: everything stays in memory.
  CorrectionStore.inMemory()
      : _file = null,
        _clips = null;

  /// The app's private folder (getApplicationSupportDirectory): file
  /// `corrections.json` and the folder `fix_clips`. Null when storage is
  /// unavailable.
  static Future<CorrectionStore?> open() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final store = CorrectionStore(
        file: File('${dir.path}${Platform.pathSeparator}corrections.json'),
        clips: Directory('${dir.path}${Platform.pathSeparator}fix_clips'),
      );
      await store.load();
      return store;
    } catch (e) {
      debugPrint('CorrectionStore: storage unavailable ($e); not saving corrections.');
      return null;
    }
  }

  /// Only the newest [maxFixes] fixes are kept.
  static const maxFixes = 2000;

  final File? _file;
  final Directory? _clips;

  /// Calls run one after another in call order (like ConversationStore's chain).
  Future<void> _chain = Future<void>.value();

  /// The text of the last successful write, so unchanged fixes are not rewritten.
  String? _lastWritten;

  final List<Correction> _fixes = [];
  int _nextId = 1;

  /// Reads the file, skipping broken fixes and keeping the rest. A broken
  /// file is renamed to `corrections.bad.json`. Clip files no fix names are
  /// swept away here, so a replaced fix's clip only goes at the next load.
  Future<void> load() async {
    _fixes.clear();
    _nextId = 1;
    final file = _file;
    if (file == null) return;
    try {
      if (!file.existsSync()) {
        await _sweepClips();
        return;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic> || decoded['fixes'] is! List) {
        await _quarantineBad();
        return;
      }
      _nextId = decoded['nextId'] is int ? decoded['nextId'] as int : 1;
      for (final entry in decoded['fixes'] as List) {
        final fix = Correction.fromJson(entry);
        if (fix == null) continue;
        _fixes.add(fix);
        if (fix.id >= _nextId) _nextId = fix.id + 1;
      }
      await _sweepClips();
    } catch (e) {
      debugPrint('CorrectionStore: could not read corrections ($e)');
      await _quarantineBad();
    }
  }

  /// The key two sentences share when they are the same whole sentence:
  /// white space, invisible characters and punctuation that carries no
  /// meaning are removed, so the fix is found again however it was typed.
  static String keyOf(String said, {required bool fromEnglish}) {
    var text = fromEnglish ? said.toLowerCase() : said;
    for (final ch in _invisible.split('')) {
      text = text.replaceAll(ch, '');
    }
    if (fromEnglish) {
      text = text.replaceAll('\u2018', "'").replaceAll('\u2019', "'");
    }
    final out = StringBuffer();
    var spacePending = false;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (_isWhitespace(ch)) {
        // Khmer: white space carries no meaning. English: runs become one space.
        if (fromEnglish) spacePending = true;
        continue;
      }
      if (_punctuation.contains(ch)) {
        if (_keepPunctuation(text, i, ch, fromEnglish)) {
          // "Going ?" is "Going?".
          if (fromEnglish && spacePending && out.isNotEmpty && ch != '?') out.write(' ');
          spacePending = false;
          out.write(ch);
        }
        continue;
      }
      if (fromEnglish && spacePending && out.isNotEmpty) out.write(' ');
      spacePending = false;
      out.write(ch);
    }
    return fromEnglish ? out.toString().trim() : out.toString();
  }

  static const _invisible = '\u200B\u200C\u200D\u2060\uFEFF\u00AD';
  static const _punctuation = '.!,;:()[]-"?\'…\u2018\u2019\u201C\u201D\u00AB\u00BB\u17D4\u17D5\u17D6';

  static final _space = RegExp(r'\s');
  static final _letter = RegExp(r'[a-z]');

  static bool _isWhitespace(String ch) => _space.hasMatch(ch);

  static bool _isDigitAt(String text, int i) {
    if (i < 0 || i >= text.length) return false;
    final c = text.codeUnitAt(i);
    return (c >= 0x30 && c <= 0x39) || (c >= 0x17E0 && c <= 0x17E9);
  }

  static bool _isLetterAt(String text, int i) =>
      i >= 0 && i < text.length && _letter.hasMatch(text[i]);

  /// Punctuation is kept only when it carries meaning: digits around it
  /// (phone numbers, dates), a minus sign before a digit, and for English
  /// the question mark and an apostrophe between two letters.
  static bool _keepPunctuation(String text, int i, String ch, bool fromEnglish) {
    if (ch == '.' || ch == ',' || ch == ':') {
      return _isDigitAt(text, i - 1) && _isDigitAt(text, i + 1);
    }
    if (ch == '-') {
      if (!_isDigitAt(text, i + 1)) return false;
      return i == 0 || _isWhitespace(text[i - 1]);
    }
    if (fromEnglish) {
      if (ch == '?') return true;
      if (ch == "'" && _isLetterAt(text, i - 1) && _isLetterAt(text, i + 1)) {
        return true;
      }
    }
    return false;
  }

  /// The fixes, newest first.
  List<Correction> get all {
    final sorted = List<Correction>.of(_fixes)
      ..sort((a, b) {
        final byDate = b.date.compareTo(a.date);
        return byDate != 0 ? byDate : b.id.compareTo(a.id);
      });
    return sorted;
  }

  /// The meaning of the same whole sentence, or null when there is no fix.
  String? meaningOf(String said, {required bool fromEnglish}) {
    final key = keyOf(said, fromEnglish: fromEnglish);
    if (key.isEmpty) return null;
    for (final fix in _fixes) {
      if (fix.fromEnglish == fromEnglish && fix.key == key) {
        return fix.meaning;
      }
    }
    return null;
  }

  /// Remembers what the user said. A fix with the same key and direction is
  /// replaced (the newest wins); over [maxFixes] the oldest goes, with its
  /// clip. Null when the key or the meaning is empty.
  ({Correction added, Correction? replaced})? remember({
    required String said,
    required String meaning,
    required bool fromEnglish,
    String heard = '',
    String oldMeaning = '',
  }) {
    final key = keyOf(said, fromEnglish: fromEnglish);
    final trimmed = meaning.trim();
    if (key.isEmpty || trimmed.isEmpty) return null;

    Correction? replaced;
    for (var i = 0; i < _fixes.length; i++) {
      final fix = _fixes[i];
      if (fix.fromEnglish == fromEnglish && fix.key == key) {
        replaced = fix;
        _fixes.removeAt(i);
        break;
      }
    }

    final added = Correction(
      id: _nextId++,
      said: said,
      meaning: trimmed,
      fromEnglish: fromEnglish,
      heard: heard,
      oldMeaning: oldMeaning,
      date: DateTime.now().toUtc(),
    );
    _fixes.add(added);

    while (_fixes.length > maxFixes) {
      var oldest = 0;
      for (var i = 1; i < _fixes.length; i++) {
        if (_fixes[i].date.isBefore(_fixes[oldest].date)) oldest = i;
      }
      final evicted = _fixes.removeAt(oldest);
      _deleteClip(evicted.clip);
    }

    _changed();
    return (added: added, replaced: replaced);
  }

  /// Takes [added] out and puts [replaced] back, so an accidental fix can be
  /// undone. The replaced fix keeps its clip.
  void undoRemember(({Correction added, Correction? replaced}) change) {
    _fixes.removeWhere((f) => f.id == change.added.id);
    final replaced = change.replaced;
    if (replaced != null) _fixes.add(replaced);
    _changed();
  }

  /// Counts one use of the fix for this exact sentence.
  void countUse(String said, {required bool fromEnglish}) {
    final key = keyOf(said, fromEnglish: fromEnglish);
    if (key.isEmpty) return;
    for (var i = 0; i < _fixes.length; i++) {
      final fix = _fixes[i];
      if (fix.fromEnglish == fromEnglish && fix.key == key) {
        _fixes[i] = fix.copyWith(timesUsed: fix.timesUsed + 1);
        _changed();
        return;
      }
    }
  }

  /// Changes the meaning of fix [id]. A blank meaning does nothing.
  void changeMeaning(int id, String meaning) {
    final trimmed = meaning.trim();
    if (trimmed.isEmpty) return;
    for (var i = 0; i < _fixes.length; i++) {
      if (_fixes[i].id == id) {
        _fixes[i] = _fixes[i].copyWith(meaning: trimmed);
        _changed();
        return;
      }
    }
  }

  /// Puts a fix back that [delete] took out. Its clip is gone for good. Does
  /// nothing when the same sentence was fixed again meanwhile.
  void restore(Correction fix) {
    if (meaningOf(fix.said, fromEnglish: fix.fromEnglish) != null) return;
    _fixes.add(Correction(
      id: fix.id,
      said: fix.said,
      meaning: fix.meaning,
      fromEnglish: fix.fromEnglish,
      heard: fix.heard,
      oldMeaning: fix.oldMeaning,
      date: fix.date,
      timesUsed: fix.timesUsed,
    ));
    _changed();
  }

  /// Removes fix [id], and its clip file with it.
  void delete(int id) {
    for (var i = 0; i < _fixes.length; i++) {
      if (_fixes[i].id == id) {
        final removed = _fixes.removeAt(i);
        _deleteClip(removed.clip);
        _changed();
        return;
      }
    }
  }

  /// Forgets everything: the file, the .tmp, corrections.bad.json and every
  /// clip. The fixes are gone from memory too.
  Future<void> forgetAll() {
    _fixes.clear();
    _nextId = 1;
    _lastWritten = null;
    notifyListeners();
    _chain = _chain.then((_) async {
      final file = _file;
      if (file == null) return;
      try {
        if (file.existsSync()) await file.delete();
        final tmp = File('${file.path}.tmp');
        if (tmp.existsSync()) await tmp.delete();
        final bad = File('${file.parent.path}${Platform.pathSeparator}corrections.bad.json');
        if (bad.existsSync()) await bad.delete();
        final clips = _clips;
        if (clips != null && clips.existsSync()) await clips.delete(recursive: true);
      } catch (e) {
        debugPrint('CorrectionStore: could not forget corrections ($e)');
      }
    });
    return _chain;
  }

  /// Saves [wav] as `fix_clips/<id>.wav` and names it on the fix. Queued, so
  /// a [delete] or [forgetAll] around it never leaves the sound behind.
  Future<void> keepClip(int id, Uint8List wav) {
    _chain = _chain.then((_) async {
      final clips = _clips;
      if (clips == null || !_fixes.any((f) => f.id == id)) return;
      final name = '$id.wav';
      final file = File('${clips.path}${Platform.pathSeparator}$name');
      try {
        await clips.create(recursive: true);
        await file.writeAsBytes(wav, flush: true);
        // The fix may have gone while the sound was being written.
        final at = _fixes.indexWhere((f) => f.id == id);
        if (at < 0) {
          await file.delete();
          return;
        }
        _fixes[at] = _fixes[at].copyWith(clip: name);
        notifyListeners();
        await _write();
      } catch (e) {
        debugPrint('CorrectionStore: could not save clip ($e)');
      }
    });
    return _chain;
  }

  /// Waits for queued writes to finish.
  Future<void> flush() => _chain;

  void _changed() {
    notifyListeners();
    _chain = _chain.then((_) => _write());
  }

  Future<void> _write() async {
    final file = _file;
    if (file == null) return;
    try {
      if (_fixes.isEmpty) {
        // Nothing to keep: the file (and any leftover tmp) goes away.
        if (_lastWritten == null && !file.existsSync()) return;
        if (file.existsSync()) await file.delete();
        final tmp = File('${file.path}.tmp');
        if (tmp.existsSync()) await tmp.delete();
        _lastWritten = null;
        return;
      }
      final text = jsonEncode({
        'version': 1,
        'nextId': _nextId,
        'fixes': _fixes.map((f) => f.toJson()).toList(),
      });
      if (text == _lastWritten && file.existsSync()) return;
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(file.path);
      _lastWritten = text;
    } catch (e) {
      debugPrint('CorrectionStore: could not save corrections ($e)');
    }
  }

  /// Moves a broken file aside as `corrections.bad.json`, replacing an older one.
  Future<void> _quarantineBad() async {
    final file = _file;
    if (file == null) return;
    try {
      final bad = File('${file.parent.path}${Platform.pathSeparator}corrections.bad.json');
      if (bad.existsSync()) await bad.delete();
      await file.rename(bad.path);
    } catch (e) {
      debugPrint('CorrectionStore: could not rename bad corrections ($e)');
    }
  }

  /// Deletes clip files no fix names, so replaced fixes leave nothing behind.
  Future<void> _sweepClips() async {
    final clips = _clips;
    if (clips == null || !clips.existsSync()) return;
    final named = _fixes.map((f) => f.clip).whereType<String>().toSet();
    try {
      await for (final entity in clips.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (!named.contains(name)) await entity.delete();
      }
    } catch (e) {
      debugPrint('CorrectionStore: could not sweep clips ($e)');
    }
  }

  /// Queued like writes, so [flush] waits for it.
  void _deleteClip(String? clip) {
    final clips = _clips;
    if (clips == null || clip == null) return;
    _chain = _chain.then((_) async {
      try {
        final file = File('${clips.path}${Platform.pathSeparator}$clip');
        if (file.existsSync()) await file.delete();
      } catch (e) {
        debugPrint('CorrectionStore: could not delete clip ($e)');
      }
    });
  }
}