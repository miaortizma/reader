import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../core/colab/runtime_manager.dart';
import '../../core/illustrations/illustration_models.dart';
import '../models/book_models.dart';

/// Local SQLite persistence for offline books, converted audio batches,
/// playback checkpoints, and Reader-owned Colab runtime tracking.
class ReaderDatabase implements OwnedRuntimeStore {
  ReaderDatabase({Database? database, this.dbPathOverride}) : _db = database;

  static const _dbName = 'reader_v1.db';
  static const _dbVersion = 12;

  Database? _db;
  final String? dbPathOverride;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final path = dbPathOverride ?? p.join(await getDatabasesPath(), _dbName);
    _db = await openDatabase(
      path,
      version: _dbVersion,
      onCreate: (db, version) async {
        await _createSchema(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            "ALTER TABLE audio_batches ADD COLUMN chunk_timings_json TEXT NOT NULL DEFAULT ''",
          );
        }
        if (oldVersion < 3) {
          await db.execute(
            "ALTER TABLE books ADD COLUMN toc_json TEXT NOT NULL DEFAULT ''",
          );
        }
        if (oldVersion < 4) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS app_prefs (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )
          ''');
        }
        if (oldVersion < 5) {
          await _ensureReadingProgressColumns(db);
        }
        if (oldVersion < 6) {
          await _ensureBookmarksTable(db);
        }
        if (oldVersion < 7) {
          await _ensureBatchPageColumn(db);
        }
        if (oldVersion < 8) {
          await _ensureVoiceTables(db);
        }
        if (oldVersion < 9) {
          await _ensureBatchPageColumn(db);
        }
        if (oldVersion < 10) {
          await _ensureVoiceTables(db);
        }
        if (oldVersion < 11) {
          await _ensureBatchAudioCacheTable(db);
        }
        if (oldVersion < 12) {
          await _ensureIllustrationTables(db);
        }
      },
    );
    return _db!;
  }

  static Future<void> _createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE books (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        pdf_local_path TEXT NOT NULL,
        language TEXT NOT NULL DEFAULT 'auto',
        tts_engine TEXT NOT NULL DEFAULT 'kokoro_local',
        voice TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'queued',
        total_batches INTEGER NOT NULL DEFAULT 0,
        completed_batches INTEGER NOT NULL DEFAULT 0,
        last_batch_index INTEGER NOT NULL DEFAULT 0,
        last_position_ms INTEGER NOT NULL DEFAULT 0,
        furthest_batch_index INTEGER NOT NULL DEFAULT 0,
        furthest_position_ms INTEGER NOT NULL DEFAULT 0,
        last_read_at TEXT,
        error_message TEXT,
        toc_json TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE audio_batches (
        book_id TEXT NOT NULL,
        batch_index INTEGER NOT NULL,
        chapter_index INTEGER NOT NULL,
        chapter_title TEXT NOT NULL,
        local_audio_path TEXT,
        duration_sec REAL NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'pending',
        preview_text TEXT NOT NULL DEFAULT '',
        chunk_timings_json TEXT NOT NULL DEFAULT '',
        page_number INTEGER NOT NULL DEFAULT 0,
        slicing_version TEXT NOT NULL DEFAULT 'v1-legacy',
        PRIMARY KEY (book_id, batch_index),
        FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE owned_runtimes (
        runtime_name TEXT PRIMARY KEY,
        accelerator TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_prefs (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS bookmarks (
        id TEXT PRIMARY KEY,
        book_id TEXT NOT NULL,
        kind TEXT NOT NULL DEFAULT 'manual',
        batch_index INTEGER NOT NULL,
        position_ms INTEGER NOT NULL DEFAULT 0,
        label TEXT NOT NULL DEFAULT '',
        excerpt TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS voice_profiles (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        default_language TEXT NOT NULL DEFAULT 'es',
        model_variant TEXT NOT NULL DEFAULT 'sherpa_fp32_en',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS voice_samples (
        id TEXT PRIMARY KEY,
        profile_id TEXT NOT NULL,
        language TEXT NOT NULL,
        wav_path TEXT NOT NULL,
        duration_sec REAL NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        UNIQUE(profile_id, language),
        FOREIGN KEY (profile_id) REFERENCES voice_profiles(id) ON DELETE CASCADE
      )
    ''');

    await _ensureIllustrationTables(db);

    await db.execute('''
      CREATE TABLE IF NOT EXISTS batch_audio_cache (
        book_id TEXT NOT NULL,
        voice_key TEXT NOT NULL,
        batch_index INTEGER NOT NULL,
        local_audio_path TEXT NOT NULL,
        duration_sec REAL NOT NULL DEFAULT 0,
        chunk_timings_json TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL,
        PRIMARY KEY (book_id, voice_key, batch_index),
        FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
      )
    ''');
  }

  bool _checkedProgressColumns = false;
  bool _checkedBookmarksTable = false;
  bool _checkedBatchPageColumn = false;
  bool _checkedVoiceTables = false;
  bool _checkedBatchAudioCacheTable = false;

  Future<void> _ensureBatchAudioCacheTable(Database db) async {
    if (_checkedBatchAudioCacheTable) return;
    await db.execute('''
      CREATE TABLE IF NOT EXISTS batch_audio_cache (
        book_id TEXT NOT NULL,
        voice_key TEXT NOT NULL,
        batch_index INTEGER NOT NULL,
        local_audio_path TEXT NOT NULL,
        duration_sec REAL NOT NULL DEFAULT 0,
        chunk_timings_json TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL,
        PRIMARY KEY (book_id, voice_key, batch_index),
        FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
      )
    ''');
    _checkedBatchAudioCacheTable = true;
  }

  Future<void> _ensureVoiceTables(Database db) async {
    if (_checkedVoiceTables) return;
    await db.execute('''
      CREATE TABLE IF NOT EXISTS voice_profiles (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        default_language TEXT NOT NULL DEFAULT 'es',
        model_variant TEXT NOT NULL DEFAULT 'sherpa_fp32_en',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    final vpCols = await db.rawQuery('PRAGMA table_info(voice_profiles)');
    final vpNames = vpCols.map((c) => c['name'] as String).toSet();
    if (!vpNames.contains('model_variant')) {
      await db.execute(
        "ALTER TABLE voice_profiles ADD COLUMN model_variant TEXT NOT NULL DEFAULT 'sherpa_fp32_en'",
      );
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS voice_samples (
        id TEXT PRIMARY KEY,
        profile_id TEXT NOT NULL,
        language TEXT NOT NULL,
        wav_path TEXT NOT NULL,
        duration_sec REAL NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        UNIQUE(profile_id, language),
        FOREIGN KEY (profile_id) REFERENCES voice_profiles(id) ON DELETE CASCADE
      )
    ''');

    await _ensureIllustrationTables(db);
    _checkedVoiceTables = true;
  }

  Future<void> _ensureBatchPageColumn(Database db) async {
    if (_checkedBatchPageColumn) return;
    final cols = await db.rawQuery('PRAGMA table_info(audio_batches)');
    final names = cols.map((c) => c['name'] as String).toSet();
    if (!names.contains('page_number')) {
      await db.execute(
        'ALTER TABLE audio_batches ADD COLUMN page_number INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!names.contains('slicing_version')) {
      await db.execute(
        "ALTER TABLE audio_batches ADD COLUMN slicing_version TEXT NOT NULL DEFAULT 'v1-legacy'",
      );
    }
    _checkedBatchPageColumn = true;
  }

  Future<void> _ensureBookmarksTable(Database db) async {
    if (_checkedBookmarksTable) return;
    await db.execute('''
      CREATE TABLE IF NOT EXISTS bookmarks (
        id TEXT PRIMARY KEY,
        book_id TEXT NOT NULL,
        kind TEXT NOT NULL DEFAULT 'manual',
        batch_index INTEGER NOT NULL,
        position_ms INTEGER NOT NULL DEFAULT 0,
        label TEXT NOT NULL DEFAULT '',
        excerpt TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
      )
    ''');
    _checkedBookmarksTable = true;
  }

  Future<void> _ensureReadingProgressColumns(Database db) async {
    if (_checkedProgressColumns) return;
    final cols = await db.rawQuery('PRAGMA table_info(books)');
    final names = cols.map((c) => c['name'] as String).toSet();
    if (!names.contains('furthest_batch_index')) {
      await db.execute(
        'ALTER TABLE books ADD COLUMN furthest_batch_index INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'UPDATE books SET furthest_batch_index = last_batch_index',
      );
    }
    if (!names.contains('furthest_position_ms')) {
      await db.execute(
        'ALTER TABLE books ADD COLUMN furthest_position_ms INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'UPDATE books SET furthest_position_ms = last_position_ms',
      );
    }
    if (!names.contains('last_read_at')) {
      await db.execute('ALTER TABLE books ADD COLUMN last_read_at TEXT');
    }
    _checkedProgressColumns = true;
  }

  Future<void> upsertBook(BookRecord book) async {
    final db = await database;
    await _ensureReadingProgressColumns(db);
    await db.insert(
      'books',
      book.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Updates book metadata/conversion progress WITHOUT overwriting the user's
  /// live playback checkpoint (`last_batch_index`, `last_position_ms`).
  Future<void> updateBookMetadataPreservingCheckpoint(BookRecord book) async {
    final db = await database;
    final rowsAffected = await db.update(
      'books',
      {
        'title': book.title,
        'language': book.language,
        'tts_engine': book.ttsEngine,
        'voice': book.voice,
        'status': book.status.name,
        'total_batches': book.totalBatches,
        'completed_batches': book.completedBatches,
        'error_message': book.errorMessage,
        'toc_json': TocEntry.encodeList(book.tocEntries),
        'updated_at': book.updatedAt.toUtc().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [book.id],
    );
    if (rowsAffected == 0) {
      await upsertBook(book);
    }
  }

  Future<List<BookRecord>> listBooks() async {
    final db = await database;
    await _ensureReadingProgressColumns(db);
    final rows = await db.query(
      'books',
      orderBy: 'COALESCE(last_read_at, updated_at) DESC',
    );
    return rows.map(BookRecord.fromMap).toList();
  }

  Future<BookRecord?> getBook(String bookId) async {
    final db = await database;
    final rows = await db.query('books', where: 'id = ?', whereArgs: [bookId]);
    if (rows.isEmpty) return null;
    return BookRecord.fromMap(rows.first);
  }

  Future<void> deleteBatchesForBook(String bookId) async {
    final db = await database;
    await db.delete('audio_batches', where: 'book_id = ?', whereArgs: [bookId]);
  }

  /// Invalidates ONLY synthesized audio paths/timings for [bookId] (e.g. when
  /// switching TTS voice or engine), preserving extracted text, chapter/page
  /// layout, slicing versions, TOC, and reading progress untouched.
  Future<void> clearAudioForBookPreservingText(String bookId) async {
    final db = await database;
    await db.update(
      'audio_batches',
      {
        'local_audio_path': null,
        'duration_sec': 0.0,
        'status': 'pending',
        'chunk_timings_json': '',
      },
      where: 'book_id = ?',
      whereArgs: [bookId],
    );
  }

  /// Snapshots all completed audio batches under [oldVoiceKey] into
  /// `batch_audio_cache`, clears active audio pointers in `audio_batches`, and
  /// immediately restores any previously synthesized batches cached under
  /// [newVoiceKey] whose files still exist on disk. Returns the restored count.
  Future<int> switchBookVoiceAudioCache({
    required String bookId,
    required String oldVoiceKey,
    required String newVoiceKey,
    bool verifyFilesOnDisk = true,
  }) async {
    final db = await database;
    await _ensureBatchAudioCacheTable(db);
    final nowIso = DateTime.now().toUtc().toIso8601String();

    // 1) Snapshot currently completed batches for oldVoiceKey.
    final doneRows = await db.query(
      'audio_batches',
      columns: [
        'batch_index',
        'local_audio_path',
        'duration_sec',
        'chunk_timings_json',
      ],
      where: "book_id = ? AND status = 'done' AND local_audio_path IS NOT NULL",
      whereArgs: [bookId],
    );
    if (doneRows.isNotEmpty) {
      final snapBatch = db.batch();
      for (final row in doneRows) {
        final path = row['local_audio_path'] as String?;
        if (path == null || path.isEmpty) continue;
        snapBatch.insert(
          'batch_audio_cache',
          {
            'book_id': bookId,
            'voice_key': oldVoiceKey,
            'batch_index': row['batch_index'] as int,
            'local_audio_path': path,
            'duration_sec': ((row['duration_sec'] as num?) ?? 0).toDouble(),
            'chunk_timings_json': row['chunk_timings_json'] as String? ?? '',
            'updated_at': nowIso,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await snapBatch.commit(noResult: true);
    }

    // 2) Reset active audio columns while preserving text, pages, & slicing.
    await clearAudioForBookPreservingText(bookId);

    // 3) Restore any previously cached audio for newVoiceKey!
    final cachedRows = await db.query(
      'batch_audio_cache',
      where: 'book_id = ? AND voice_key = ?',
      whereArgs: [bookId, newVoiceKey],
    );
    var restoredCount = 0;
    if (cachedRows.isNotEmpty) {
      final restoreBatch = db.batch();
      for (final row in cachedRows) {
        final path = row['local_audio_path'] as String? ?? '';
        if (path.isEmpty) continue;
        if (verifyFilesOnDisk && !File(path).existsSync()) continue;
        restoreBatch.update(
          'audio_batches',
          {
            'local_audio_path': path,
            'duration_sec': ((row['duration_sec'] as num?) ?? 0).toDouble(),
            'status': 'done',
            'chunk_timings_json': row['chunk_timings_json'] as String? ?? '',
          },
          where: 'book_id = ? AND batch_index = ?',
          whereArgs: [bookId, row['batch_index'] as int],
        );
        restoredCount++;
      }
      if (restoredCount > 0) {
        await restoreBatch.commit(noResult: true);
      }
    }
    return restoredCount;
  }

  Future<void> deleteBook(String bookId) async {
    final db = await database;
    await _ensureBookmarksTable(db);
    await _ensureBatchAudioCacheTable(db);
    await db.delete('batch_audio_cache', where: 'book_id = ?', whereArgs: [bookId]);
    await db.delete('bookmarks', where: 'book_id = ?', whereArgs: [bookId]);
    await db.delete('audio_batches', where: 'book_id = ?', whereArgs: [bookId]);
    await db.delete('books', where: 'id = ?', whereArgs: [bookId]);
  }

  Future<void> updatePlaybackPosition(
    String bookId, {
    required int batchIndex,
    required int positionMs,
  }) async {
    final db = await database;
    await _ensureReadingProgressColumns(db);
    await _ensureBookmarksTable(db);
    final now = DateTime.now().toUtc();
    final nowIso = now.toIso8601String();
    final rows = await db.query(
      'books',
      columns: ['furthest_batch_index', 'furthest_position_ms'],
      where: 'id = ?',
      whereArgs: [bookId],
    );
    var furthestBatch = batchIndex;
    var furthestPos = positionMs;
    var advancedFurthest = true;
    if (rows.isNotEmpty) {
      final existingBatch = (rows.first['furthest_batch_index'] as int?) ?? 0;
      final existingPos = (rows.first['furthest_position_ms'] as int?) ?? 0;
      if (existingBatch > batchIndex ||
          (existingBatch == batchIndex && existingPos > positionMs)) {
        furthestBatch = existingBatch;
        furthestPos = existingPos;
        advancedFurthest = false;
      }
    }
    await db.update(
      'books',
      {
        'last_batch_index': batchIndex,
        'last_position_ms': positionMs,
        'furthest_batch_index': furthestBatch,
        'furthest_position_ms': furthestPos,
        'last_read_at': nowIso,
        'updated_at': nowIso,
      },
      where: 'id = ?',
      whereArgs: [bookId],
    );

    if (advancedFurthest) {
      await _upsertAutoFurthestBookmarkRow(
        db,
        bookId: bookId,
        batchIndex: furthestBatch,
        positionMs: furthestPos,
        nowIso: nowIso,
      );
    }
  }

  Future<void> _upsertAutoFurthestBookmarkRow(
    Database db, {
    required String bookId,
    required int batchIndex,
    required int positionMs,
    required String nowIso,
    String label = '',
    String excerpt = '',
  }) async {
    var resolvedLabel = label;
    var resolvedExcerpt = excerpt;
    if (resolvedLabel.isEmpty || resolvedExcerpt.isEmpty) {
      final bRows = await db.query(
        'audio_batches',
        columns: ['chapter_title', 'preview_text'],
        where: 'book_id = ? AND batch_index = ?',
        whereArgs: [bookId, batchIndex],
      );
      if (bRows.isNotEmpty) {
        if (resolvedLabel.isEmpty) {
          resolvedLabel = bRows.first['chapter_title'] as String? ?? '';
        }
        if (resolvedExcerpt.isEmpty) {
          resolvedExcerpt = bRows.first['preview_text'] as String? ?? '';
        }
      }
    }
    await db.insert(
      'bookmarks',
      {
        'id': BookmarkRecord.autoFurthestId(bookId),
        'book_id': bookId,
        'kind': BookmarkKind.autoFurthest.id,
        'batch_index': batchIndex,
        'position_ms': positionMs,
        'label': resolvedLabel,
        'excerpt': resolvedExcerpt,
        'created_at': nowIso,
        'updated_at': nowIso,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Manually moves the user's automatic reading bookmark forward OR backward
  /// (e.g. "Fijar mi progreso aquí" after falling asleep or reading on paper).
  /// Also updates `last_batch_index` so an old playback position cannot
  /// immediately overwrite the manual override on the next checkpoint tick.
  Future<void> setFurthestBookmark(
    String bookId, {
    required int batchIndex,
    int positionMs = 0,
    String label = '',
    String excerpt = '',
  }) async {
    final db = await database;
    await _ensureReadingProgressColumns(db);
    await _ensureBookmarksTable(db);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'books',
      {
        'last_batch_index': batchIndex,
        'last_position_ms': positionMs,
        'furthest_batch_index': batchIndex,
        'furthest_position_ms': positionMs,
        'last_read_at': nowIso,
        'updated_at': nowIso,
      },
      where: 'id = ?',
      whereArgs: [bookId],
    );
    await _upsertAutoFurthestBookmarkRow(
      db,
      bookId: bookId,
      batchIndex: batchIndex,
      positionMs: positionMs,
      nowIso: nowIso,
      label: label,
      excerpt: excerpt,
    );
  }

  /// Persists the single automatic "last manual scroll" bookmark for [bookId].
  Future<void> setAutoScrollBookmark(
    String bookId, {
    required int batchIndex,
    String label = '',
    String excerpt = '',
  }) async {
    final db = await database;
    await _ensureBookmarksTable(db);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await db.insert(
      'bookmarks',
      {
        'id': BookmarkRecord.autoScrollId(bookId),
        'book_id': bookId,
        'kind': BookmarkKind.autoScroll.id,
        'batch_index': batchIndex,
        'position_ms': 0,
        'label': label,
        'excerpt': excerpt,
        'created_at': nowIso,
        'updated_at': nowIso,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<BookmarkRecord>> listBookmarksForBook(String bookId) async {
    final db = await database;
    await _ensureBookmarksTable(db);
    final rows = await db.query(
      'bookmarks',
      where: 'book_id = ?',
      whereArgs: [bookId],
      orderBy:
          "CASE kind WHEN 'auto_furthest' THEN 0 WHEN 'auto_scroll' THEN 1 ELSE 2 END, updated_at DESC",
    );
    return rows.map(BookmarkRecord.fromMap).toList();
  }

  Future<void> upsertBookmark(BookmarkRecord bookmark) async {
    final db = await database;
    await _ensureBookmarksTable(db);
    await db.insert(
      'bookmarks',
      bookmark.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteBookmark(String bookmarkId) async {
    final db = await database;
    await _ensureBookmarksTable(db);
    await db.delete('bookmarks', where: 'id = ?', whereArgs: [bookmarkId]);
  }

  Future<void> upsertBatches(List<AudioBatchRecord> batches) async {
    final db = await database;
    await _ensureBatchPageColumn(db);
    final batch = db.batch();
    for (final item in batches) {
      batch.insert(
        'audio_batches',
        item.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<List<AudioBatchRecord>> listBatchesForBook(String bookId) async {
    final db = await database;
    final rows = await db.query(
      'audio_batches',
      where: 'book_id = ?',
      whereArgs: [bookId],
      orderBy: 'batch_index ASC',
    );
    return rows.map(AudioBatchRecord.fromMap).toList();
  }

  Future<void> markBatchCompleted({
    required String bookId,
    required int batchIndex,
    required String localAudioPath,
    required double durationSec,
    List<ChunkTiming> chunkTimings = const [],
    String? voiceKey,
  }) async {
    final db = await database;
    final timingsJson = chunkTimings.isNotEmpty
        ? jsonEncode(chunkTimings.map((c) => c.toJson()).toList())
        : null;
    await db.update(
      'audio_batches',
      {
        'local_audio_path': localAudioPath,
        'duration_sec': durationSec,
        'status': 'done',
        'chunk_timings_json': ?timingsJson,
      },
      where: 'book_id = ? AND batch_index = ?',
      whereArgs: [bookId, batchIndex],
    );
    if (voiceKey != null && voiceKey.isNotEmpty) {
      await _ensureBatchAudioCacheTable(db);
      await db.insert(
        'batch_audio_cache',
        {
          'book_id': bookId,
          'voice_key': voiceKey,
          'batch_index': batchIndex,
          'local_audio_path': localAudioPath,
          'duration_sec': durationSec,
          'chunk_timings_json': timingsJson ?? '',
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  // --- OwnedRuntimeStore implementation ---

  @override
  Future<Set<String>> getOwnedRuntimeNames() async {
    final db = await database;
    final rows = await db.query('owned_runtimes', columns: ['runtime_name']);
    return rows.map((r) => r['runtime_name'] as String).toSet();
  }

  @override
  Future<void> markRuntimeOwned(
    String runtimeName, {
    String? accelerator,
  }) async {
    final db = await database;
    await db.insert(
      'owned_runtimes',
      {
        'runtime_name': runtimeName,
        'accelerator': accelerator,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> removeOwnedRuntime(String runtimeName) async {
    final db = await database;
    await db.delete(
      'owned_runtimes',
      where: 'runtime_name = ?',
      whereArgs: [runtimeName],
    );
  }

  // --- App-wide persistent preferences ---

  Future<void> _ensurePrefsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_prefs (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS bookmarks (
        id TEXT PRIMARY KEY,
        book_id TEXT NOT NULL,
        kind TEXT NOT NULL DEFAULT 'manual',
        batch_index INTEGER NOT NULL,
        position_ms INTEGER NOT NULL DEFAULT 0,
        label TEXT NOT NULL DEFAULT '',
        excerpt TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS voice_profiles (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        default_language TEXT NOT NULL DEFAULT 'es',
        model_variant TEXT NOT NULL DEFAULT 'sherpa_fp32_en',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS voice_samples (
        id TEXT PRIMARY KEY,
        profile_id TEXT NOT NULL,
        language TEXT NOT NULL,
        wav_path TEXT NOT NULL,
        duration_sec REAL NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        UNIQUE(profile_id, language),
        FOREIGN KEY (profile_id) REFERENCES voice_profiles(id) ON DELETE CASCADE
      )
    ''');

    await _ensureIllustrationTables(db);
  }

  Future<Map<String, String>> getAllPrefs() async {
    final db = await database;
    await _ensurePrefsTable(db);
    final rows = await db.query('app_prefs');
    return {
      for (final r in rows) r['key'] as String: r['value'] as String,
    };
  }

  Future<void> setPref(String key, String value) async {
    final db = await database;
    await _ensurePrefsTable(db);
    await db.insert(
      'app_prefs',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // --- Private on-device Voice Profiles & per-language samples ---

  Future<List<VoiceProfileRecord>> listVoiceProfiles() async {
    final db = await database;
    await _ensureVoiceTables(db);
    await _splitLegacyBilingualProfiles(db);
    final profileRows = await db.query(
      'voice_profiles',
      orderBy: 'updated_at DESC',
    );
    final sampleRows = await db.query(
      'voice_samples',
      orderBy: 'created_at ASC',
    );
    final samplesByProfile = <String, List<VoiceSampleRecord>>{};
    for (final row in sampleRows) {
      final s = VoiceSampleRecord.fromMap(row);
      samplesByProfile.putIfAbsent(s.profileId, () => []).add(s);
    }
    return profileRows
        .map(
          (r) => VoiceProfileRecord.fromMap(
            r,
            samples: samplesByProfile[r['id'] as String] ?? const [],
          ),
        )
        .toList();
  }

  /// Automatically migrates legacy pre-v0.8.14 bilingual profiles (which held
  /// both `es` and `en` samples under one profile) into separate 1-language
  /// profiles without deleting or moving any `.wav` files.
  Future<void> _splitLegacyBilingualProfiles(Database db) async {
    final profileRows = await db.query('voice_profiles');
    final sampleRows = await db.query('voice_samples');
    final samplesByProfile = <String, List<Map<String, Object?>>>{};
    for (final s in sampleRows) {
      final pid = s['profile_id'] as String;
      samplesByProfile.putIfAbsent(pid, () => []).add(s);
    }

    for (final pRow in profileRows) {
      final pid = pRow['id'] as String;
      final samples = samplesByProfile[pid];
      if (samples == null || samples.length <= 1) continue;

      final origName = (pRow['name'] as String? ?? 'Mi Voz').trim();
      final defLang = (pRow['default_language'] as String? ?? 'es')
          .toLowerCase()
          .startsWith('en')
          ? 'en'
          : 'es';
      final createdAt =
          pRow['created_at'] as String? ?? DateTime.now().toUtc().toIso8601String();
      final nowIso = DateTime.now().toUtc().toIso8601String();

      // Keep the sample matching default_language on the original profile;
      // promote every other language sample into its own sibling profile.
      var keptPrimary = false;
      for (final s in samples) {
        final sLang = (s['language'] as String? ?? 'es')
            .toLowerCase()
            .startsWith('en')
            ? 'en'
            : 'es';
        if (!keptPrimary && sLang == defLang) {
          keptPrimary = true;
          continue;
        }
        final newProfileId = '${pid}_$sLang';
        final newModel = sLang == 'en' ? 'sherpa_fp32_en' : 'kevin_fp32_es';
        await db.insert(
          'voice_profiles',
          {
            'id': newProfileId,
            'name': '$origName (${sLang.toUpperCase()})',
            'default_language': sLang,
            'model_variant': newModel,
            'created_at': createdAt,
            'updated_at': nowIso,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        await db.update(
          'voice_samples',
          {'profile_id': newProfileId},
          where: 'id = ?',
          whereArgs: [s['id']],
        );
      }
    }
  }

  Future<VoiceProfileRecord?> getVoiceProfile(String profileId) async {
    final all = await listVoiceProfiles();
    for (final p in all) {
      if (p.id == profileId) return p;
    }
    return null;
  }

  Future<void> upsertVoiceProfile(VoiceProfileRecord profile) async {
    final db = await database;
    await _ensureVoiceTables(db);
    await db.insert(
      'voice_profiles',
      profile.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> upsertVoiceSample(VoiceSampleRecord sample) async {
    final db = await database;
    await _ensureVoiceTables(db);
    await db.delete(
      'voice_samples',
      where: 'profile_id = ? AND language = ?',
      whereArgs: [sample.profileId, sample.language],
    );
    await db.insert(
      'voice_samples',
      sample.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await db.update(
      'voice_profiles',
      {'updated_at': DateTime.now().toUtc().toIso8601String()},
      where: 'id = ?',
      whereArgs: [sample.profileId],
    );
  }

  Future<void> deleteVoiceSample(String sampleId) async {
    final db = await database;
    await _ensureVoiceTables(db);
    await db.delete('voice_samples', where: 'id = ?', whereArgs: [sampleId]);
  }

  Future<void> deleteVoiceProfile(String profileId) async {
    final db = await database;
    await _ensureVoiceTables(db);
    await db.delete(
      'voice_samples',
      where: 'profile_id = ?',
      whereArgs: [profileId],
    );
    await db.delete(
      'voice_profiles',
      where: 'id = ?',
      whereArgs: [profileId],
    );
  }

  // ---------------------------------------------------------------------------
  // JIT Spoiler-Free Chapter Illustrations (DB v12)
  // ---------------------------------------------------------------------------

  static Future<void> _ensureIllustrationTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chapter_illustration_plans (
        book_id TEXT NOT NULL,
        chapter_index INTEGER NOT NULL,
        planned_count INTEGER NOT NULL DEFAULT 0,
        planned_at TEXT NOT NULL,
        PRIMARY KEY (book_id, chapter_index),
        FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chapter_illustrations (
        book_id TEXT NOT NULL,
        chapter_index INTEGER NOT NULL,
        batch_index INTEGER NOT NULL,
        visual_score REAL NOT NULL DEFAULT 0,
        scene_prompt TEXT NOT NULL DEFAULT '',
        caption TEXT NOT NULL DEFAULT '',
        style_id TEXT NOT NULL DEFAULT 'woodcut_etching',
        status TEXT NOT NULL DEFAULT 'planned',
        local_image_path TEXT,
        error_message TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (book_id, batch_index),
        FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
      )
    ''');
  }

  Future<bool> hasPlannedChapterIllustrations(
    String bookId,
    int chapterIndex,
  ) async {
    final db = await database;
    await _ensureIllustrationTables(db);
    final rows = await db.query(
      'chapter_illustration_plans',
      where: 'book_id = ? AND chapter_index = ?',
      whereArgs: [bookId, chapterIndex],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> saveChapterIllustrationPlan({
    required String bookId,
    required int chapterIndex,
    required List<BookIllustrationRecord> illustrations,
  }) async {
    final db = await database;
    await _ensureIllustrationTables(db);
    final batch = db.batch();
    batch.insert(
      'chapter_illustration_plans',
      {
        'book_id': bookId,
        'chapter_index': chapterIndex,
        'planned_count': illustrations.length,
        'planned_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    for (final item in illustrations) {
      batch.insert(
        'chapter_illustrations',
        item.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<void> upsertIllustration(BookIllustrationRecord record) async {
    final db = await database;
    await _ensureIllustrationTables(db);
    await db.insert(
      'chapter_illustrations',
      record.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<BookIllustrationRecord>> listIllustrationsForBook(
    String bookId,
  ) async {
    final db = await database;
    await _ensureIllustrationTables(db);
    final rows = await db.query(
      'chapter_illustrations',
      where: 'book_id = ?',
      whereArgs: [bookId],
      orderBy: 'batch_index ASC',
    );
    return rows.map(BookIllustrationRecord.fromMap).toList();
  }

  Future<List<BookIllustrationRecord>> listIllustrationsForChapter(
    String bookId,
    int chapterIndex,
  ) async {
    final db = await database;
    await _ensureIllustrationTables(db);
    final rows = await db.query(
      'chapter_illustrations',
      where: 'book_id = ? AND chapter_index = ?',
      whereArgs: [bookId, chapterIndex],
      orderBy: 'batch_index ASC',
    );
    return rows.map(BookIllustrationRecord.fromMap).toList();
  }

  Future<void> deleteIllustrationsForBook(String bookId) async {
    final db = await database;
    await _ensureIllustrationTables(db);
    await db.delete(
      'chapter_illustrations',
      where: 'book_id = ?',
      whereArgs: [bookId],
    );
    await db.delete(
      'chapter_illustration_plans',
      where: 'book_id = ?',
      whereArgs: [bookId],
    );
  }
}
