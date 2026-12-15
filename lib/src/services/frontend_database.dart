import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../models/sticker_category.dart';

abstract interface class StickerStore {
  Future<List<StickerCategory>> load();
  Future<void> save(List<StickerCategory> categories);
}

/// Frontend-owned storage, independent of the Go core's message database.
class FrontendDatabase implements StickerStore {
  FrontendDatabase({String? path}) : _configuredPath = path;

  static const schemaVersion = 2;
  static const _migrations = [
    'assets/migrations/001_stickers.sql',
    'assets/migrations/002_frontend_cache.sql',
  ];

  // Every connection runs in its own short-lived worker. Queue operations
  // before spawning the worker, across all owners of the same SQLite file.
  // This includes reads so a later read observes earlier queued writes.
  static final _pending = <String, Future<void>>{};

  static Future<T> _enqueue<T>(String path, Future<T> Function() operation) {
    final previous = _pending[path] ?? Future<void>.value();
    final result = previous.then((_) => operation());
    late final Future<void> tail;
    void release() {
      if (identical(_pending[path], tail)) _pending.remove(path);
    }

    // Only the queue consumes the failure. The original caller gets it, and
    // the next request can retry without waiting on a failed future.
    tail = result.then<void>(
      (_) => release(),
      onError: (Object _, StackTrace _) => release(),
    );
    _pending[path] = tail;
    return result;
  }

  final String? _configuredPath;
  bool _initialized = false;
  Future<String>? _defaultPath;

  Future<String> _path() async {
    try {
      return '${(await getApplicationSupportDirectory()).path}/frontend.sqlite';
    } catch (_) {
      _defaultPath = null;
      rethrow;
    }
  }

  // Reserve a position before loading assets. Even a cold write on one
  // owner must precede the next read on another owner of the same file.
  Future<T> _run<T>(Future<T> Function(String) operation) async {
    final path = File(
      _configuredPath ?? await (_defaultPath ??= _path()),
    ).absolute.uri.normalizePath().toFilePath();
    return _enqueue(path, () async {
      if (!_initialized) {
        await _initialize(path);
        _initialized = true;
      }
      return operation(path);
    });
  }

  Future<void> initialize() => _run((_) async {});

  static Future<void> _initialize(String path) async {
    final migrations = await Future.wait(
      _migrations.map(rootBundle.loadString),
    );
    final defaults = await rootBundle.loadString(
      'assets/default_stickers.json',
    );
    await File(path).parent.create(recursive: true);
    await Isolate.run(() => _migrate(path, migrations, defaults));
  }

  @override
  Future<List<StickerCategory>> load() =>
      _run((path) => Isolate.run(() => _load(path)));

  @override
  Future<void> save(List<StickerCategory> categories) async {
    final snapshot = List<StickerCategory>.of(categories);
    await _run(
      (path) => Isolate.run(() {
        final db = _open(path);
        try {
          _transaction(db, () => _replace(db, snapshot));
        } finally {
          db.close();
        }
      }),
    );
  }

  static Database _open(String path) {
    final db = sqlite3.open(path, mode: OpenMode.readWrite);
    try {
      db.execute('PRAGMA foreign_keys = ON');
      db.execute('PRAGMA busy_timeout = 5000');
      if (db.select('PRAGMA user_version').single.values.single !=
          schemaVersion) {
        throw const FormatException('Unsupported frontend database version');
      }
      return db;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  static void _migrate(
    String path,
    List<String> migrations,
    String defaultsJson,
  ) {
    // Open/create in place. Never copy, rename over, or recreate a user's DB.
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA foreign_keys = ON');
      db.execute('PRAGMA busy_timeout = 5000');
      _transaction(db, () {
        final version =
            db.select('PRAGMA user_version').single.values.single as int;
        if (version < 0 || version > schemaVersion) {
          throw const FormatException('Unsupported frontend database version');
        }
        if (version == 0 &&
            db
                .select(
                  "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
                )
                .isNotEmpty) {
          throw const FormatException(
            'Unrecognized frontend database; refusing to modify it',
          );
        }
        for (var index = version; index < migrations.length; index++) {
          db.execute(migrations[index]);
          db.execute('PRAGMA user_version = ${index + 1}');
        }
        final migrated = db.select(
          "SELECT value FROM frontend_metadata WHERE key = 'stickers_initialized'",
        );
        if (migrated.isEmpty) {
          final defaults = _decodeLegacy(defaultsJson);
          final existing = _readCategories(db);
          var initial = _withMissingDefaults(existing, defaults);
          final legacy = File('${File(path).parent.path}/stickers.json');
          if (legacy.existsSync()) {
            final imported = _decodeLegacy(legacy.readAsStringSync());
            initial = _withMissingDefaults(imported, initial);
          }
          _replace(db, initial);
          db.execute(
            "INSERT INTO frontend_metadata (key, value) VALUES ('stickers_initialized', '1')",
          );
        }
      });
    } finally {
      db.close();
    }
  }

  static List<StickerCategory> _load(String path) {
    final db = _open(path);
    try {
      // A category and its stickers are read with two SELECT statements.
      // Keep them in one snapshot if another process updates the file.
      return _transaction(db, () => _readCategories(db), readOnly: true);
    } finally {
      db.close();
    }
  }

  /// The original cache was scoped to endpoint and username. An endpoint
  /// can be reused by a different signing key, even with the same username.
  /// Let only the first account claim that legacy cache. Retrying migration
  /// must never replace newer edits or lose data needed by older releases.
  Future<void> migrateCache(String previous, String current) async {
    if (previous == current) return;
    await _run(
      (path) => Isolate.run(() {
        final db = _open(path);
        try {
          _transaction(db, () {
            db.execute(
              '''
              INSERT OR IGNORE INTO frontend_cache (scope, key, value)
              SELECT ?, 'account_owner', ? WHERE EXISTS (
                SELECT 1 FROM frontend_cache WHERE scope = ?
              )
            ''',
              ['legacy-owner:$previous', current, previous],
            );
            db.execute(
              '''
              INSERT INTO frontend_cache (scope, key, value)
              SELECT ?, key, value FROM frontend_cache
              WHERE scope = ?
                AND EXISTS (
                  SELECT 1 FROM frontend_cache
                  WHERE scope = ? AND key = 'account_owner' AND value = ?
                )
                AND NOT EXISTS (SELECT 1 FROM frontend_cache WHERE scope = ?)
            ''',
              [current, previous, 'legacy-owner:$previous', current, current],
            );
          });
        } finally {
          db.close();
        }
      }),
    );
  }

  Future<String?> readCacheEntry(String scope, String key) => _run(
    (path) => Isolate.run(() {
      final db = _open(path);
      try {
        return db.select(
              'SELECT value FROM frontend_cache WHERE scope = ? AND key = ?',
              [scope, key],
            ).firstOrNull?['value']
            as String?;
      } finally {
        db.close();
      }
    }),
  );

  Future<Map<String, String>> readCache(String scope) async {
    return _run(
      (path) => Isolate.run(() {
        final db = _open(path);
        try {
          return {
            for (final row in db.select(
              'SELECT key, value FROM frontend_cache WHERE scope = ?',
              [scope],
            ))
              row['key'] as String: row['value'] as String,
          };
        } finally {
          db.close();
        }
      }),
    );
  }

  Future<void> writeCache(String scope, Map<String, String> values) async {
    final snapshot = Map<String, String>.of(values);
    await _run(
      (path) => Isolate.run(() {
        final db = _open(path);
        try {
          _transaction(db, () {
            final insert = db.prepare('''
            INSERT INTO frontend_cache (scope, key, value) VALUES (?, ?, ?)
            ON CONFLICT(scope, key) DO UPDATE SET value = excluded.value
            WHERE value <> excluded.value
          ''');
            final remove = db.prepare(
              'DELETE FROM frontend_cache WHERE scope = ? AND key = ?',
            );
            try {
              for (final entry in snapshot.entries) {
                if (entry.key.startsWith('preview:') && entry.value == 'null') {
                  remove.execute([scope, entry.key]);
                } else {
                  insert.execute([scope, entry.key, entry.value]);
                }
              }
            } finally {
              remove.close();
              insert.close();
            }
          });
        } finally {
          db.close();
        }
      }),
    );
  }

  static List<StickerCategory> _readCategories(Database db) {
    final stickers = <int, List<String>>{};
    for (final row in db.select(
      'SELECT category_id, text FROM stickers ORDER BY category_id, position',
    )) {
      (stickers[row['category_id'] as int] ??= []).add(row['text'] as String);
    }
    return db
        .select('SELECT id, name FROM sticker_categories ORDER BY position')
        .map(
          (row) => StickerCategory(
            name: row['name'] as String,
            stickers: stickers[row['id']] ?? const [],
          ),
        )
        .toList();
  }

  static List<StickerCategory> _withMissingDefaults(
    List<StickerCategory> imported,
    List<StickerCategory> defaults,
  ) {
    final result = List<StickerCategory>.of(imported);
    for (final category in defaults) {
      final index = result.indexWhere(
        (existing) =>
            existing.name.toLowerCase() == category.name.toLowerCase(),
      );
      if (index < 0) {
        result.add(category);
        continue;
      }
      final existing = result[index];
      final stickers = List<String>.of(existing.stickers);
      // Account for existing occurrences so a complete legacy export is not
      // duplicated, while repeated stickers in either collection are retained.
      final available = <String, int>{};
      for (final text in stickers) {
        available[text] = (available[text] ?? 0) + 1;
      }
      for (final text in category.stickers) {
        final count = available[text] ?? 0;
        if (count > 0) {
          available[text] = count - 1;
        } else {
          stickers.add(text);
        }
      }
      result[index] = StickerCategory(name: existing.name, stickers: stickers);
    }
    return result;
  }

  static List<StickerCategory> _decodeLegacy(String data) {
    final json = jsonDecode(data);
    if (json is! Map<String, dynamic> ||
        json['version'] != 1 ||
        json['categories'] is! List) {
      throw const FormatException('Invalid sticker library');
    }
    final categories = <StickerCategory>[];
    final names = <String>{};
    for (final value in json['categories'] as List) {
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Invalid sticker category');
      }
      final category = StickerCategory.fromJson(value);
      if (!names.add(category.name.toLowerCase())) {
        throw const FormatException('Duplicate sticker category');
      }
      categories.add(category);
    }
    return categories;
  }

  static void _replace(Database db, List<StickerCategory> categories) {
    db.execute('DELETE FROM sticker_categories');
    final categoryInsert = db.prepare(
      'INSERT INTO sticker_categories (name, position) VALUES (?, ?)',
    );
    final stickerInsert = db.prepare(
      'INSERT INTO stickers (category_id, text, position) VALUES (?, ?, ?)',
    );
    try {
      for (final (position, category) in categories.indexed) {
        categoryInsert.execute([category.name, position]);
        final id = db.lastInsertRowId;
        for (final (index, text) in category.stickers.indexed) {
          stickerInsert.execute([id, text, index]);
        }
      }
    } finally {
      categoryInsert.close();
      stickerInsert.close();
    }
  }

  static T _transaction<T>(
    Database db,
    T Function() action, {
    bool readOnly = false,
  }) {
    db.execute(readOnly ? 'BEGIN' : 'BEGIN IMMEDIATE');
    try {
      final result = action();
      db.execute('COMMIT');
      return result;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}
