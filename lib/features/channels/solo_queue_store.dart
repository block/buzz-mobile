import 'dart:convert';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:sqlite3/sqlite3.dart';
import '../../shared/crypto/nip44.dart';
import '../../shared/drafts/compose_drafts_provider.dart';
import '../../shared/me/me_sync.dart';
import '../../shared/theme/theme_provider.dart';

typedef QueueRow = Map<String, dynamic>;

final queueDatabasePath = Provider<String?>((ref) => null);
final queueDatabase = Provider<Database>((ref) {
  final path = ref.watch(queueDatabasePath);
  final db = _openQueueDatabase(path);
  ref.onDispose(db.close);
  return db;
});

Database _openQueueDatabase(String? path) {
  final db = path == null ? sqlite3.openInMemory() : sqlite3.open(path);
  db.execute('PRAGMA busy_timeout=10000');
  db.execute('PRAGMA synchronous=FULL');
  db.execute(
    'CREATE TABLE IF NOT EXISTS queue_records (scope TEXT, id TEXT, chunks TEXT NOT NULL, PRIMARY KEY(scope,id))',
  );
  db.execute(
    'CREATE TABLE IF NOT EXISTS queue_order (scope TEXT PRIMARY KEY, ids TEXT NOT NULL)',
  );
  return db;
}

final soloQueueStore = Provider.family<SoloQueueStore, String>((ref, scope) {
  final sync = ref.read(meSyncProvider);
  final store = SoloQueueStore(
    scope,
    ref.watch(savedPrefsProvider),
    () => sync.key,
    ref.watch(queueDatabasePath) == null ? ref.watch(queueDatabase) : null,
    path: ref.watch(queueDatabasePath),
  );
  ref.onDispose(store.dispose);
  return store;
});

class SoloQueueStore extends ChangeNotifier {
  SoloQueueStore(this.scope, this.prefs, this.key, this.db, {this.path}) {
    final location = path;
    final legacy = prefs.getString(oldKey);
    if (location == null) {
      _apply(_load(db!, scope, key, legacy));
    } else {
      ready = _restore(location, legacy);
      // A submitter also observes this failure when it awaits initialization.
      ready.catchError((Object _) {});
    }
  }
  Future<void> ready = Future.value();
  bool _disposed = false;
  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _restore(String location, String? legacy) async {
    try {
      final data = await _loadOnDisk(location, scope, key(), legacy);
      _apply(data);
      if (rows.isNotEmpty || editing != null) changed();
    } catch (_) {
      error = 'Couldn’t load queued follow-ups. Restart the app to retry.';
      changed();
      rethrow;
    }
  }

  void _apply(_QueueData data) {
    rows.addAll(data.rows);
    editing = switch (data.editing) {
      final row? => _restoredEdit(row),
      null => null,
    };
    records.addAll(data.records);
  }

  final String? path;
  final Database? db;
  final String scope;
  final SharedPreferences prefs;
  final Uint8List Function() key;
  String get oldKey => 'solo-follow-ups.v1.$scope';
  final rows = <QueueRow>[];
  final views = <Object>[];
  QueueRow? editing, delivering;
  String? error;
  final records = <String, String>{};
  Future<void> pending = Future.value();
  void changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> save() {
    final snapshot = [
      for (final row in rows) jsonEncode({'row': row}),
      if (editing case final row?)
        jsonEncode({'edit': true, 'row': _savedEdit(row)}),
    ];
    final operation = pending.then((_) => _write(snapshot));
    pending = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _write(List<String> snapshot) async {
    final location = path;
    final next = location == null
        ? _commit(db!, scope, key(), snapshot, records)
        : await _commitOnDisk(location, scope, key(), snapshot, records);
    records
      ..clear()
      ..addAll(next);
    if (prefs.containsKey(oldKey)) await prefs.remove(oldKey);
  }
}

Future<Map<String, String>> _commitOnDisk(
  String path,
  String scope,
  Uint8List key,
  List<String> snapshot,
  Map<String, String> records,
) => Isolate.run(() {
  final db = sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout=10000');
    db.execute('PRAGMA synchronous=FULL');
    return _commit(db, scope, key, snapshot, records);
  } finally {
    db.close();
  }
});

Map<String, String> _commit(
  Database db,
  String scope,
  Uint8List key,
  List<String> snapshot,
  Map<String, String> records,
) {
  final next = <String, String>{};
  final ids = <String>[];
  db.execute('BEGIN IMMEDIATE');
  try {
    for (final json in snapshot) {
      var id = records[json] ?? next[json];
      if (id == null) {
        id = const Uuid().v4();
        final data = base64Encode(utf8.encode(json));
        final chunks = [
          for (var i = 0; i < data.length; i += 60000)
            nip44Encrypt(
              key,
              data.substring(i, (i + 60000).clamp(0, data.length)),
            ),
        ];
        db.execute('INSERT INTO queue_records(scope,id,chunks) VALUES(?,?,?)', [
          scope,
          id,
          jsonEncode(chunks),
        ]);
      }
      next[json] = id;
      ids.add(id);
    }
    db.execute('INSERT OR REPLACE INTO queue_order(scope,ids) VALUES(?,?)', [
      scope,
      jsonEncode(ids),
    ]);
    for (final id in records.values.where((id) => !ids.contains(id))) {
      db.execute('DELETE FROM queue_records WHERE scope=? AND id=?', [
        scope,
        id,
      ]);
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
  return next;
}

typedef _QueueData = ({
  List<QueueRow> rows,
  QueueRow? editing,
  Map<String, String> records,
});
Future<_QueueData> _loadOnDisk(
  String path,
  String scope,
  Uint8List key,
  String? legacy,
) => Isolate.run(() {
  final db = _openQueueDatabase(path);
  try {
    db.execute('BEGIN');
    return _load(db, scope, () => key, legacy);
  } finally {
    db.close();
  }
});
_QueueData _load(
  Database db,
  String scope,
  Uint8List Function() key,
  String? legacy,
) {
  final rows = <QueueRow>[];
  QueueRow? editing;
  final records = <String, String>{};
  final index = db.select('SELECT ids FROM queue_order WHERE scope=?', [scope]);
  if (index.isNotEmpty) {
    final entries = {
      for (final record in db.select(
        'SELECT id,chunks FROM queue_records WHERE scope=?',
        [scope],
      ))
        record['id']: record['chunks'],
    };
    for (final id in jsonDecode(index.single['ids'] as String) as List) {
      final chunks = jsonDecode(entries[id] as String) as List;
      final data = chunks.map((c) => nip44Decrypt(key(), c as String)).join();
      final json = utf8.decode(base64Decode(data));
      records[json] = id as String;
      final entry = jsonDecode(json);
      if (entry['edit'] == true) {
        editing = entry['row'] as QueueRow;
      } else {
        rows.add(entry['row'] as QueueRow);
      }
    }
  } else if (legacy != null) {
    final data = jsonDecode(nip44Decrypt(key(), legacy));
    rows.addAll(
      ((data is List ? data : data['rows']) as List).cast<QueueRow>(),
    );
    editing = data is Map ? data['draft'] as QueueRow? : null;
  }
  return (rows: rows, editing: editing, records: records);
}

/// The queued row being edited, saved as drafts are: each quiet name spelled
/// `@.Name` in its text and bound under `quietBindings`, apart from
/// `bindings`. An older build that reopens the edit after a restart then
/// shows the dot and binds no chip, so it never notifies the quiet name.
QueueRow _savedEdit(QueueRow row) {
  final text = row['text'];
  final raw = row['bindings'];
  if (text is! String || raw is! List) return row;
  final mentions = [
    for (final binding in raw) ?ComposeDraftMention.fromJson(binding, text),
  ];
  final quiet = readQuietKeys(row['quietKeys']);
  if (quiet.isEmpty && !mentions.any((mention) => mention.quiet)) return row;
  final saved = savedDraftMentions(text, mentions, quiet);
  return {
    ...row,
    'text': saved.text,
    'bindings': saved.mentions,
    'quietBindings': saved.quiet,
  };
}

/// [row] as [_savedEdit] wrote it, back in editor form. Bindings that no
/// longer fit the saved text, as after an older build changed it, leave the
/// dots in place and bind nothing.
QueueRow _restoredEdit(QueueRow row) {
  final text = row['text'];
  if (text is! String || !row.containsKey('quietBindings')) return row;
  final read = readSavedDraftMentions(
    text,
    row['bindings'],
    row['quietBindings'],
    readQuietKeys(row['quietKeys']),
  );
  return {
    ...row,
    'text': read?.text ?? text,
    'bindings': [...?read?.mentions.map((mention) => mention.toJson())],
  }..remove('quietBindings');
}
