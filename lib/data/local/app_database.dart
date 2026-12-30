import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/entities/user_settings.dart';

/// Local-First SQLite engine supporting both mobile (`sqflite`) and desktop
/// Windows/Linux (`sqflite_common_ffi`), with automatic first-run seeding of
/// the Brazilian TACO nutrition database (`assets/data/taco_base.json`).
class AppDatabase {
  Database? _db;
  final String? _overrideDbPath;
  final Future<String> Function()? _tacoAssetLoader;

  AppDatabase({
    this._overrideDbPath,
    this._tacoAssetLoader,
  });

  static bool _ffiInitialized = false;

  /// Must be called before opening SQLite on Windows/Linux (or unit tests).
  static void ensureDesktopFfiInitialized() {
    if (_ffiInitialized || kIsWeb) return;
    if (Platform.isWindows || Platform.isLinux) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      _ffiInitialized = true;
    }
  }

  Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;
    _db = await _open();
    return _db!;
  }

  Future<Database> _open() async {
    ensureDesktopFfiInitialized();

    final String dbPath;
    if (_overrideDbPath != null) {
      dbPath = _overrideDbPath;
    } else if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      final dir = await getApplicationSupportDirectory();
      dbPath = p.join(dir.path, AppConstants.databaseFileName);
    } else {
      final dbDir = await getDatabasesPath();
      dbPath = p.join(dbDir, AppConstants.databaseFileName);
    }

    final db = await openDatabase(
      dbPath,
      version: AppConstants.databaseVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );

    await _ensureSchemaIndexes(db);
    await _ensureTacoSeeded(db);
    return db;
  }

  /// Idempotently creates composite SQLite indexes on filtered/sorted columns
  /// (safe on fresh installs, v1/v2->v3 upgrades, and existing v3 databases).
  Future<void> _ensureSchemaIndexes(Database db) async {
    final tableRows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final tables = {for (final r in tableRows) r['name'] as String};

    if (tables.contains('foods')) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_foods_search ON foods(normalized_search);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_foods_barcode ON foods(barcode);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_foods_source ON foods(source);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_foods_source_deleted ON foods(source, deleted_at);',
      );
    }

    if (tables.contains('meal_logs')) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_meal_logs_date ON meal_logs(date);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_meal_logs_ym ON meal_logs(year_month);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_meal_logs_date_deleted ON meal_logs(date, deleted_at, created_at);',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_meal_logs_food_recent ON meal_logs(food_id, deleted_at, created_at);',
      );
    }

    if (tables.contains('saved_meals')) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_saved_meals_deleted_updated ON saved_meals(deleted_at, updated_at);',
      );
    }
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 3) {
      // Force full TACO v3 dataset refresh on existing installations without
      // touching meal_logs, saved_meals, user_settings, or user custom foods.
      await db.delete(
        'app_meta',
        where: 'key = ?',
        whereArgs: ['taco_seed_version'],
      );

      // Re-normalize existing custom/OpenFoodFacts search indexes so the new
      // punctuation-stripping TextNormalizer applies to user-saved foods too.
      final customRows = await db.query(
        'foods',
        where: 'source != ?',
        whereArgs: [FoodSource.taco.key],
      );
      if (customRows.isNotEmpty) {
        final batch = db.batch();
        for (final row in customRows) {
          final item = FoodItem.fromDbMap(row);
          batch.update(
            'foods',
            {'normalized_search': item.normalizedSearchIndex},
            where: 'id = ?',
            whereArgs: [item.id],
          );
        }
        await batch.commit(noResult: true);
      }
    }

    if (oldVersion < 4) {
      await _migrateToV4SyncedAt(db);
    }

    if (oldVersion < 5) {
      await _migrateToV5Recipes(db);
    }
  }

  /// Idempotent v5 migration: adds nullable `recipe_yield_g REAL` and
  /// `recipe_ingredients_json TEXT` to `foods` so materialized recipes live
  /// directly inside `foods` / `custom_foods.json` with zero parallel tables.
  Future<void> _migrateToV5Recipes(Database db) async {
    final tableRows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'foods'",
    );
    if (tableRows.isEmpty) return;

    final cols = await db.rawQuery("PRAGMA table_info('foods')");
    final existingCols = {for (final c in cols) c['name'] as String};

    if (!existingCols.contains('recipe_yield_g')) {
      await db.execute('ALTER TABLE foods ADD COLUMN recipe_yield_g REAL;');
    }
    if (!existingCols.contains('recipe_ingredients_json')) {
      await db.execute(
        'ALTER TABLE foods ADD COLUMN recipe_ingredients_json TEXT;',
      );
    }
  }

  /// Idempotent v4 migration: adds nullable `synced_at TEXT` to `foods`,
  /// `meal_logs`, and `saved_meals`.
  ///
  /// Critical anti-resurrection rule: pre-existing records already in SQLite
  /// before v4 are conservatively stamped with `synced_at = COALESCE(updated_at, utcNow)`
  /// so deleting them after an in-place app upgrade still emits a tombstone
  /// rather than hard-deleting a record that may already live on GitHub.
  /// Newly inserted rows after v4 start with `synced_at = NULL`.
  Future<void> _migrateToV4SyncedAt(Database db) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final tableRows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final tables = {for (final r in tableRows) r['name'] as String};

    Future<bool> addSyncedAtColumnIfMissing(String table) async {
      if (!tables.contains(table)) return false;
      final cols = await db.rawQuery("PRAGMA table_info('$table')");
      final hasCol = cols.any((c) => c['name'] == 'synced_at');
      if (!hasCol) {
        await db.execute('ALTER TABLE $table ADD COLUMN synced_at TEXT;');
        return true;
      }
      return false;
    }

    final addedFoods = await addSyncedAtColumnIfMissing('foods');
    if (addedFoods) {
      await db.rawUpdate(
        "UPDATE foods SET synced_at = COALESCE(updated_at, ?) "
        "WHERE source != ? AND synced_at IS NULL",
        [nowIso, FoodSource.taco.key],
      );
    }

    final addedLogs = await addSyncedAtColumnIfMissing('meal_logs');
    if (addedLogs) {
      await db.rawUpdate(
        'UPDATE meal_logs SET synced_at = COALESCE(updated_at, ?) '
        'WHERE synced_at IS NULL',
        [nowIso],
      );
    }

    final addedSavedMeals = await addSyncedAtColumnIfMissing('saved_meals');
    if (addedSavedMeals) {
      await db.rawUpdate(
        'UPDATE saved_meals SET synced_at = COALESCE(updated_at, ?) '
        'WHERE synced_at IS NULL',
        [nowIso],
      );
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE foods (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        brand TEXT,
        category TEXT NOT NULL,
        barcode TEXT,
        source TEXT NOT NULL,
        kcal_100g REAL NOT NULL,
        protein_100g REAL NOT NULL,
        carbs_100g REAL NOT NULL,
        fat_100g REAL NOT NULL,
        fiber_100g REAL NOT NULL DEFAULT 0,
        default_serving_g REAL NOT NULL DEFAULT 100,
        default_serving_label TEXT,
        aliases TEXT,
        normalized_search TEXT NOT NULL,
        recipe_yield_g REAL,
        recipe_ingredients_json TEXT,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        synced_at TEXT
      );
    ''');

    await db.execute('''
      CREATE TABLE meal_logs (
        id TEXT PRIMARY KEY,
        date TEXT NOT NULL,
        year_month TEXT NOT NULL,
        meal_type TEXT NOT NULL,
        food_id TEXT,
        food_name TEXT NOT NULL,
        grams REAL NOT NULL,
        kcal_100g REAL NOT NULL,
        protein_100g REAL NOT NULL,
        carbs_100g REAL NOT NULL,
        fat_100g REAL NOT NULL,
        fiber_100g REAL NOT NULL DEFAULT 0,
        source TEXT NOT NULL DEFAULT 'manual',
        notes TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        synced_at TEXT
      );
    ''');

    await db.execute('''
      CREATE TABLE saved_meals (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        default_meal_type TEXT NOT NULL,
        items_json TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        synced_at TEXT
      );
    ''');

    await db.execute('''
      CREATE TABLE user_settings (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        daily_kcal_goal INTEGER NOT NULL,
        protein_pct INTEGER NOT NULL,
        carbs_pct INTEGER NOT NULL,
        fat_pct INTEGER NOT NULL,
        theme_mode TEXT NOT NULL,
        gemini_model TEXT NOT NULL,
        github_owner TEXT NOT NULL DEFAULT '',
        github_repo TEXT NOT NULL DEFAULT '',
        github_branch TEXT NOT NULL DEFAULT 'main',
        onboarding_dismissed INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT NOT NULL
      );
    ''');

    // Tracks last known GitHub blob SHA per partitioned file path
    await db.execute('''
      CREATE TABLE sync_metadata (
        file_path TEXT PRIMARY KEY,
        remote_sha TEXT,
        last_synced_at TEXT,
        dirty INTEGER NOT NULL DEFAULT 0
      );
    ''');

    // App-level key/value metadata (e.g., taco_seed_version)
    await db.execute('''
      CREATE TABLE app_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');

    await _ensureSchemaIndexes(db);

    // Insert default cutting goals (2180 kcal, 30% P / 45% C / 25% G)
    await db.insert(
      'user_settings',
      UserSettings.defaults().toLocalDbMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// Populates `assets/data/taco_base.json` in a single atomic transaction on
  /// first execution (or when the embedded dataset version increments or TACO
  /// row count is inconsistent). Publicly callable for idempotency verification.
  Future<void> ensureTacoSeeded({bool force = false}) async {
    final db = await database;
    await _ensureTacoSeeded(db, force: force);
  }

  Future<void> _ensureTacoSeeded(Database db, {bool force = false}) async {
    final existing = await db.query(
      'app_meta',
      where: 'key = ?',
      whereArgs: ['taco_seed_version'],
      limit: 1,
    );

    final rawJson = _tacoAssetLoader != null
        ? await _tacoAssetLoader()
        : await rootBundle.loadString(AppConstants.tacoAssetPath);

    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    final assetVersion = (decoded['version'] as num?)?.toInt() ?? 1;
    final rawFoods = (decoded['foods'] as List<dynamic>? ?? []);

    if (!force && existing.isNotEmpty) {
      final currentVersion = int.tryParse(existing.first['value'] as String) ?? 0;
      if (currentVersion >= assetVersion) {
        final countRow = await db.rawQuery(
          "SELECT COUNT(*) AS cnt FROM foods WHERE source = 'taco' AND deleted_at IS NULL",
        );
        final tacoCount = (countRow.first['cnt'] as num?)?.toInt() ?? 0;
        if (tacoCount == rawFoods.length) return;
      }
    }

    await db.transaction((txn) async {
      // Purge stale TACO rows only (never touches custom/OpenFoodFacts foods,
      // meal_logs, saved_meals, or user_settings) to prevent ghost duplicates
      // when official UNICAMP TACO IDs change across dataset versions.
      await txn.delete(
        'foods',
        where: 'source = ?',
        whereArgs: [FoodSource.taco.key],
      );
      final batch = txn.batch();
      for (final raw in rawFoods) {
        final item = FoodItem.fromTacoAssetJson(raw as Map<String, dynamic>);
        batch.insert(
          'foods',
          item.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      batch.insert(
        'app_meta',
        {'key': 'taco_seed_version', 'value': '$assetVersion'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await batch.commit(noResult: true);
    });
  }

  /// Marks a partitioned GitHub path (e.g. `logs/2026-12.json`) as dirty in the
  /// persistent offline retry queue.
  Future<void> markPathDirty(String filePath) async {
    final db = await database;
    await db.rawInsert(
      '''
      INSERT INTO sync_metadata (file_path, remote_sha, last_synced_at, dirty)
      VALUES (?, NULL, NULL, 1)
      ON CONFLICT(file_path) DO UPDATE SET dirty = 1
      ''',
      [filePath],
    );
  }

  Future<String?> getStoredSha(String filePath) async {
    final db = await database;
    final rows = await db.query(
      'sync_metadata',
      columns: ['remote_sha'],
      where: 'file_path = ?',
      whereArgs: [filePath],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['remote_sha'] as String?;
  }

  Future<void> updateSyncMetadata({
    required String filePath,
    required String? remoteSha,
    required bool dirty,
  }) async {
    final db = await database;
    await db.insert(
      'sync_metadata',
      {
        'file_path': filePath,
        'remote_sha': remoteSha,
        'last_synced_at': DateTime.now().toUtc().toIso8601String(),
        'dirty': dirty ? 1 : 0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<String>> getDirtyPaths() async {
    final db = await database;
    final rows = await db.query(
      'sync_metadata',
      columns: ['file_path'],
      where: 'dirty = 1',
    );
    return rows.map((r) => r['file_path'] as String).toList();
  }

  Future<DateTime?> getLatestSyncTimestamp() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT MAX(last_synced_at) AS latest FROM sync_metadata WHERE last_synced_at IS NOT NULL',
    );
    if (rows.isEmpty) return null;
    final raw = rows.first['latest'] as String?;
    return raw != null ? DateTime.tryParse(raw) : null;
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
