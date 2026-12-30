import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A relative whose voice the app remembers.
class SavedPerson {
  SavedPerson({
    required this.id,
    required this.name,
    required this.voiceIndex,
    required this.lastHeard,
    required this.sample,
  });

  final String id;
  String name;
  int voiceIndex;
  DateTime lastHeard;

  /// 16 kHz mono PCM.
  Int16List sample;
}

/// Saved people: names/metadata in SharedPreferences, voice samples as
/// `<dir>/<id>.pcm` (raw little-endian Int16).
class FamilyStore extends ChangeNotifier {
  FamilyStore({
    SharedPreferences? prefs,
    Future<Directory> Function()? directory,
    Future<Directory?> Function()? backupDirectory,
  })
      // ignore: prefer_initializing_formals
      : _prefs = prefs,
        // ignore: prefer_initializing_formals
        _directory = directory,
        // ignore: prefer_initializing_formals
        _backupDirectory = backupDirectory;

  /// No persistence (tests, or if storage is unavailable).
  FamilyStore.inMemory() : this();

  static const prefsKey = 'familyPeople';

  /// The user's own voice ("Teach my voice"): never in [people], never an identify candidate.
  static const meId = 'me';
  static const mePrefsKey = 'familyMe';

  static Future<FamilyStore> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final store = FamilyStore(
        prefs: prefs,
        directory: () async {
          final base = await getApplicationSupportDirectory();
          return Directory('${base.path}${Platform.pathSeparator}voices');
        },
        backupDirectory: () async {
          if (!Platform.isAndroid) return null;
          try {
            return await getExternalStorageDirectory();
          } catch (e) {
            debugPrint('FamilyStore: no external backup folder ($e)');
            return null;
          }
        },
      );
      await store.init();
      return store;
    } catch (e) {
      debugPrint('FamilyStore: storage unavailable ($e); not saving people.');
      return FamilyStore.inMemory();
    }
  }

  final SharedPreferences? _prefs;
  final Future<Directory> Function()? _directory;
  final Future<Directory?> Function()? _backupDirectory;
  final List<SavedPerson> _people = [];
  SavedPerson? _me;
  Directory? _dir;

  /// Stored entries that couldn't be read at load (e.g. a missing sample file): kept as they
  /// were and written back with every save, so a passing problem doesn't lose them.
  final List<Object?> _skipped = [];

  /// Loading failed (storage unreadable): this session works in memory only and never
  /// writes, so it can't overwrite the saved people with an empty or partial list.
  bool _loadFailed = false;

  /// Your own voice is stored but couldn't be read at load.
  bool _meUnreadable = false;

  Directory? _backupDir;
  Future<void> _backupChain = Future<void>.value();

  /// True when saved people couldn't be loaded; nothing is saved this session.
  bool get loadFailed => _loadFailed;

  /// Most recently heard first. Never includes [me].
  List<SavedPerson> get people => List.unmodifiable(_people);

  /// The user's own voice, if taught.
  SavedPerson? get me => _me;

  SavedPerson? person(String id) {
    for (final p in _people) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Reads prefs and sample files. Never throws; unreadable entries are skipped (and kept
  /// in storage). If storage itself can't be read, nothing is saved this session.
  Future<void> init() async {
    _people.clear();
    _skipped.clear();
    _me = null;
    _meUnreadable = false;
    _loadFailed = false;
    String? raw;
    String? rawMe;
    Directory? dir;
    try {
      raw = _prefs?.getString(prefsKey);
      rawMe = _prefs?.getString(mePrefsKey);
      dir = await _ensureDir();
    } catch (e) {
      debugPrint('FamilyStore.init failed ($e); not saving people this session.');
      _loadFailed = true;
    }
    if (raw != null && dir != null) {
      Object? list;
      try {
        list = jsonDecode(raw);
      } catch (e) {
        // Not JSON at all: nothing in it can be recovered, so it may be replaced.
        debugPrint('FamilyStore: saved people unreadable ($e)');
      }
      if (list is List) {
        for (final item in list) {
          final p = await _read(item, dir);
          if (p != null && p.id != meId) {
            _people.add(p);
          } else {
            _skipped.add(item);
          }
        }
      } else if (list != null) {
        debugPrint('FamilyStore: saved people in an unknown format; not saving people this session.');
        _loadFailed = true;
      }
    }
    if (rawMe != null && dir != null) {
      try {
        final me = await _read(jsonDecode(rawMe), dir);
        if (me != null && me.id == meId) _me = me;
      } catch (e) {
        debugPrint('FamilyStore: your saved voice is unreadable ($e)');
      }
      _meUnreadable = _me == null;
    }
    _sort();
    notifyListeners();
    if (_backupDirectory != null) {
      if (_people.isNotEmpty || _me != null) {
        _queueBackup();
      }
      await _restoreIfNeeded();
    }
  }

  Future<SavedPerson> add({required String name, required Int16List sample, required int voiceIndex}) async {
    final now = DateTime.now();
    // The clock can repeat within a tick (coarse timers), so make sure the id is unused.
    var stamp = now.microsecondsSinceEpoch;
    while (this.person('p$stamp') != null) {
      stamp++;
    }
    final person = SavedPerson(
      id: 'p$stamp',
      name: name,
      voiceIndex: voiceIndex,
      lastHeard: now,
      sample: sample,
    );
    _people.add(person);
    await _writeSample(person);
    await _saveMeta();
    _sort();
    notifyListeners();
    _queueBackup();
    return person;
  }

  Future<void> rename(String id, String name) async {
    final p = person(id);
    if (p == null) return;
    p.name = name;
    await _saveMeta();
    notifyListeners();
    _queueBackup();
  }

  Future<void> updateSample(String id, Int16List sample) async {
    final p = person(id);
    if (p == null) return;
    p.sample = sample;
    await _writeSample(p);
    notifyListeners();
    _queueBackup();
  }

  Future<void> touch(String id, DateTime heard) async {
    final p = person(id);
    if (p == null) return;
    p.lastHeard = heard;
    _sort();
    await _saveMeta();
    notifyListeners();
  }

  Future<void> delete(String id) async {
    final p = person(id);
    if (p == null) return;
    _people.remove(p);
    await _deleteFile(id);
    await _saveMeta();
    notifyListeners();
    _queueBackup();
  }

  Future<void> forgetAll() async {
    final ids = [
      ..._people.map((p) => p.id),
      for (final item in _skipped)
        if (item is Map && item['id'] is String && item['id'] != meId) item['id'] as String,
    ];
    _people.clear();
    _skipped.clear();
    _meUnreadable = false; // Nobody may stay in the backup either.
    for (final id in ids) {
      await _deleteFile(id);
    }
    await _saveMeta();
    notifyListeners();
    _queueBackup();
  }

  /// Saves (or replaces) the user's own voice.
  Future<void> setMe(Int16List sample) async {
    final me = _me ??= SavedPerson(id: meId, name: 'Me', voiceIndex: 0, lastHeard: DateTime.now(), sample: sample);
    _meUnreadable = false;
    me.sample = sample;
    me.lastHeard = DateTime.now();
    await _writeSample(me);
    await _saveMe();
    notifyListeners();
    _queueBackup();
  }

  /// Forgets the user's own voice.
  Future<void> removeMe() async {
    if (_me == null) return;
    _me = null;
    await _deleteFile(meId);
    await _saveMe();
    notifyListeners();
    _queueBackup();
  }

  Future<void> _saveMe() async {
    final prefs = _prefs;
    if (prefs == null || _loadFailed) return;
    final me = _me;
    try {
      if (me == null) {
        await prefs.remove(mePrefsKey);
      } else {
        await prefs.setString(
          mePrefsKey,
          jsonEncode({
            'id': me.id,
            'name': me.name,
            'voiceIndex': me.voiceIndex,
            'lastHeard': me.lastHeard.toIso8601String(),
          }),
        );
      }
    } catch (e) {
      debugPrint('FamilyStore: could not save your voice ($e)');
    }
  }

  void _sort() => _people.sort((a, b) => b.lastHeard.compareTo(a.lastHeard));

  Future<Directory?> _ensureDir() async {
    if (_directory == null) return null;
    final dir = _dir ??= await _directory();
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  Future<SavedPerson?> _read(Object? item, Directory dir) async {
    try {
      if (item is! Map) return null;
      final id = item['id'] as String;
      final file = File('${dir.path}${Platform.pathSeparator}$id.pcm');
      if (!file.existsSync()) return null;
      final bytes = await file.readAsBytes();
      final even = bytes.length - bytes.length % 2;
      final data = ByteData.sublistView(bytes, 0, even);
      final sample = Int16List(even ~/ 2);
      for (var i = 0; i < sample.length; i++) {
        sample[i] = data.getInt16(i * 2, Endian.little);
      }
      return SavedPerson(
        id: id,
        name: item['name'] as String,
        voiceIndex: item['voiceIndex'] as int,
        lastHeard: DateTime.parse(item['lastHeard'] as String),
        sample: sample,
      );
    } catch (e) {
      debugPrint('FamilyStore: skipping unreadable person ($e)');
      return null;
    }
  }

  /// Writes `<id>.pcm.tmp`, then renames it over `<id>.pcm`, so an interrupted write never
  /// leaves a half-written sample.
  Future<void> _writeSample(SavedPerson p) async {
    if (_loadFailed) return;
    File? tmp;
    try {
      final dir = await _ensureDir();
      if (dir == null) return;
      final data = ByteData(p.sample.length * 2);
      for (var i = 0; i < p.sample.length; i++) {
        data.setInt16(i * 2, p.sample[i], Endian.little);
      }
      final path = '${dir.path}${Platform.pathSeparator}${p.id}.pcm';
      tmp = File('$path.tmp');
      await tmp.writeAsBytes(data.buffer.asUint8List(), flush: true);
      await tmp.rename(path);
      tmp = null;
    } catch (e) {
      debugPrint('FamilyStore: could not save voice sample ($e)');
    } finally {
      try {
        if (tmp != null && tmp.existsSync()) await tmp.delete();
      } catch (_) {}
    }
  }

  Future<void> _deleteFile(String id) async {
    if (_loadFailed) return;
    try {
      final dir = await _ensureDir();
      if (dir == null) return;
      final file = File('${dir.path}${Platform.pathSeparator}$id.pcm');
      if (file.existsSync()) await file.delete();
    } catch (e) {
      debugPrint('FamilyStore: could not delete voice sample ($e)');
    }
  }

  /// Completes once every queued backup write/delete has finished (tests wait on this).
  Future<void> get backupDone => _backupChain;

  Future<Directory?> _ensureBackupDir() async {
    if (_backupDirectory == null) return null;
    final dir = _backupDir ??= await _backupDirectory();
    if (dir != null && !dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Queues a backup write (or delete when nobody is left). Never throws; changes don't
  /// wait for it, and overlapping writes run one after another so they can't interleave.
  void _queueBackup() {
    if (_backupDirectory == null || _loadFailed) return;
    _backupChain = _backupChain.then((_) => _writeBackup());
  }

  Future<void> _writeBackup() async {
    try {
      final dir = await _ensureBackupDir();
      if (dir == null) return;
      final path = '${dir.path}${Platform.pathSeparator}people-backup.json';
      final file = File(path);
      // Voices that couldn't be read at load can't be backed up; leave an existing backup
      // alone (it may hold the only good copy). Once forgotten, it's fine again.
      if ((_skipped.isNotEmpty || _meUnreadable) && file.existsSync()) return;
      if (_people.isEmpty && _me == null) {
        if (file.existsSync()) await file.delete();
        return;
      }
      final json = jsonEncode({
        'format': 'khmer-translator-people',
        'version': 1,
        'people': [for (final p in _people) _backupEntry(p)],
        'me': _me == null ? null : _backupEntry(_me!),
      });
      final tmp = File('$path.tmp');
      await tmp.writeAsString(json, flush: true);
      await tmp.rename(path);
    } catch (e) {
      debugPrint('FamilyStore: could not write people backup ($e)');
    }
  }

  String _encodePcm(SavedPerson p) {
    final bytes = Uint8List(p.sample.length * 2);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < p.sample.length; i++) {
      data.setInt16(i * 2, p.sample[i], Endian.little);
    }
    return base64Encode(bytes);
  }

  Map<String, Object?> _backupEntry(SavedPerson p) => {
        'id': p.id,
        'name': p.name,
        'voiceIndex': p.voiceIndex,
        'lastHeard': p.lastHeard.toIso8601String(),
        'pcm': _encodePcm(p),
      };

  bool _validBackupId(Object? id, {bool me = false}) {
    if (id is! String) return false;
    if (me) return id == meId;
    return RegExp(r'^p\d+$').hasMatch(id);
  }

  /// Reads and validates `people-restore.json` (whole file first), deletes it, and only
  /// then adds the people whose id isn't saved yet (and `me` if none is). An invalid file
  /// adds nobody, is renamed to `people-restore.bad.json`, and never throws.
  Future<void> _restoreIfNeeded() async {
    if (_loadFailed) return;
    Directory dir;
    try {
      final base = await _ensureBackupDir();
      if (base == null) return;
      dir = base;
    } catch (e) {
      debugPrint('FamilyStore: backup folder unavailable ($e)');
      return;
    }
    final file = File('${dir.path}${Platform.pathSeparator}people-restore.json');
    if (!file.existsSync()) return;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) throw const FormatException('not an object');
      if (decoded['format'] != 'khmer-translator-people') {
        throw const FormatException('wrong format');
      }
      if (decoded['version'] != 1) throw const FormatException('wrong version');
      final list = decoded['people'];
      if (list is! List) throw const FormatException('people not a list');
      final entries = <Map<String, Object?>>[];
      for (final item in list) {
        entries.add(_validatedEntry(item, me: false));
      }
      Map<String, Object?>? meEntry;
      if (decoded['me'] != null) {
        meEntry = _validatedEntry(decoded['me'], me: true);
      }
      // The whole file is good: consume it before adding anything.
      await file.delete();
      for (final entry in entries) {
        final id = entry['id'] as String;
        if (person(id) != null) continue; // Already saved: left alone.
        await _addRestored(entry);
      }
      if (meEntry != null && _me == null) {
        await _addRestored(meEntry);
      }
      _sort();
      notifyListeners();
      _queueBackup();
    } catch (e) {
      debugPrint('FamilyStore: restore file invalid ($e); adding nobody.');
      try {
        await file.rename('${dir.path}${Platform.pathSeparator}people-restore.bad.json');
      } catch (e2) {
        debugPrint('FamilyStore: could not rename bad restore file ($e2)');
      }
    }
  }

  Map<String, Object?> _validatedEntry(Object? item, {required bool me}) {
    if (item is! Map) throw const FormatException('entry not an object');
    final id = item['id'];
    if (!_validBackupId(id, me: me)) throw const FormatException('bad id');
    final name = item['name'];
    if (name is! String || name.isEmpty) throw const FormatException('bad name');
    final voiceIndex = item['voiceIndex'];
    if (voiceIndex is! int) throw const FormatException('bad voiceIndex');
    final lastHeard = item['lastHeard'];
    if (lastHeard is! String) throw const FormatException('bad lastHeard');
    DateTime.parse(lastHeard); // Throws on a bad date.
    final pcm = item['pcm'];
    if (pcm is! String) throw const FormatException('bad pcm');
    final Uint8List bytes;
    try {
      bytes = base64Decode(pcm);
    } catch (e) {
      throw FormatException('pcm not base64 ($e)');
    }
    if (bytes.isEmpty || bytes.length.isOdd) {
      throw const FormatException('pcm byte count odd or zero');
    }
    return {'id': id as String, 'name': name, 'voiceIndex': voiceIndex, 'lastHeard': lastHeard, 'bytes': bytes};
  }

  Future<void> _addRestored(Map<String, Object?> entry) async {
    final bytes = entry['bytes'] as Uint8List;
    final data = ByteData.sublistView(bytes);
    final sample = Int16List(bytes.length ~/ 2);
    for (var i = 0; i < sample.length; i++) {
      sample[i] = data.getInt16(i * 2, Endian.little);
    }
    final person = SavedPerson(
      id: entry['id'] as String,
      name: entry['name'] as String,
      voiceIndex: entry['voiceIndex'] as int,
      lastHeard: DateTime.parse(entry['lastHeard'] as String),
      sample: sample,
    );
    if (person.id == meId) {
      _me = person;
      _meUnreadable = false;
      await _writeSample(person);
      await _saveMe();
    } else {
      _skipped.removeWhere((item) => item is Map && item['id'] == person.id);
      _people.add(person);
      await _writeSample(person);
      await _saveMeta();
    }
  }

  Future<void> _saveMeta() async {
    final prefs = _prefs;
    if (prefs == null || _loadFailed) return;
    final json = jsonEncode([
      for (final p in _people)
        {
          'id': p.id,
          'name': p.name,
          'voiceIndex': p.voiceIndex,
          'lastHeard': p.lastHeard.toIso8601String(),
        },
      ..._skipped,
    ]);
    try {
      await prefs.setString(prefsKey, json);
    } catch (e) {
      debugPrint('FamilyStore: could not save people ($e)');
    }
  }
}
