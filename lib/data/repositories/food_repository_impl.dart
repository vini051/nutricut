import 'dart:math' as math;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/utils/text_normalizer.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';

class FoodRepositoryImpl implements FoodRepository {
  final AppDatabase _appDb;

  FoodRepositoryImpl(this._appDb);

  static const Set<String> _rawFriendlyCategories = {
    'frutas e derivados',
    'verduras hortalicas e derivados',
    'nozes e sementes',
    'gorduras e oleos',
    'bebidas alcoolicas e nao alcoolicas',
  };

  @override
  Future<List<FoodItem>> searchFoods(String query, {int limit = 40}) async {
    final db = await _appDb.database;
    final profile = TextNormalizer.extractSearchTokens(query);

    if (profile.normalizedQuery.isEmpty) {
      // Return custom foods first, then popular TACO staples
      final rows = await db.query(
        'foods',
        where: 'deleted_at IS NULL',
        orderBy:
            "CASE WHEN source != 'taco' THEN 0 ELSE 1 END, name COLLATE NOCASE ASC",
        limit: limit,
      );
      return rows.map(FoodItem.fromDbMap).toList();
    }

    final sqlTokens = profile.queryTokens.isNotEmpty
        ? profile.queryTokens
        : [profile.normalizedQuery];
    final candidateFetchLimit = math.max(limit * 4, 120);
    final candidatesById = <String, FoodItem>{};

    // Pass 1: Strict AND across primary food tokens (highest precision).
    final andClauses = <String>['deleted_at IS NULL'];
    final andArgs = <Object?>[];
    for (final token in sqlTokens) {
      andClauses.add('normalized_search LIKE ?');
      andArgs.add('%$token%');
    }

    final andRows = await db.query(
      'foods',
      where: andClauses.join(' AND '),
      whereArgs: andArgs,
      orderBy:
          "CASE WHEN source != 'taco' THEN 0 ELSE 1 END, LENGTH(name) ASC, name COLLATE NOCASE ASC",
      limit: candidateFetchLimit,
    );
    for (final row in andRows) {
      final item = FoodItem.fromDbMap(row);
      candidatesById[item.id] = item;
    }

    // Pass 2: Token-scored OR fallback when multi-token AND returned too few
    // candidates (e.g., extra qualifier/brand word missing from TACO).
    // Ordering in SQL by matched token count prevents LIMIT starvation.
    if (sqlTokens.length > 1 && candidatesById.length < limit) {
      final orClauses = <String>[];
      final orArgs = <Object?>[];
      final scoreExprParts = <String>[];
      final scoreArgs = <Object?>[];

      for (final token in sqlTokens) {
        orClauses.add('normalized_search LIKE ?');
        orArgs.add('%$token%');
        scoreExprParts.add('CASE WHEN normalized_search LIKE ? THEN 1 ELSE 0 END');
        scoreArgs.add('%$token%');
      }

      final orRows = await db.rawQuery(
        '''
        SELECT * FROM foods
        WHERE deleted_at IS NULL AND (${orClauses.join(' OR ')})
        ORDER BY (${scoreExprParts.join(' + ')}) DESC,
                 CASE WHEN source != 'taco' THEN 0 ELSE 1 END,
                 LENGTH(name) ASC,
                 name COLLATE NOCASE ASC
        LIMIT ?
        ''',
        [...orArgs, ...scoreArgs, candidateFetchLimit],
      );
      for (final row in orRows) {
        final item = FoodItem.fromDbMap(row);
        candidatesById.putIfAbsent(item.id, () => item);
      }
    }

    if (candidatesById.isEmpty) return [];

    final scored = <({FoodItem item, int score})>[];
    for (final item in candidatesById.values) {
      final score = _scoreCandidate(item, profile);
      if (score > 0) {
        scored.add((item: item, score: score));
      }
    }

    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      if (a.item.source != b.item.source) {
        if (a.item.source != FoodSource.taco) return -1;
        if (b.item.source != FoodSource.taco) return 1;
      }
      final byLen = a.item.name.length.compareTo(b.item.name.length);
      if (byLen != 0) return byLen;
      return a.item.name.compareTo(b.item.name);
    });

    return scored.take(limit).map((e) => e.item).toList();
  }

  int _scoreCandidate(FoodItem item, SearchTokenProfile profile) {
    final nameNorm = TextNormalizer.normalize(item.name);
    final nameWords = TextNormalizer.tokenizeStemmedWords(nameNorm);
    final firstWord = nameNorm.isEmpty ? '' : nameNorm.split(' ').first;
    final firstWordStem = TextNormalizer.stemToken(firstWord);

    final fullNorm = item.normalizedSearchIndex;
    final fullWords = TextNormalizer.tokenizeStemmedWords(fullNorm);

    var score = 0;

    // 1. Full normalized phrase bonuses
    final fullQuery = profile.normalizedQuery;
    if (fullQuery.isNotEmpty) {
      if (nameNorm == fullQuery) {
        score += 120;
      } else if (nameNorm.startsWith(fullQuery)) {
        score += 70;
      } else if (nameNorm.contains(fullQuery)) {
        score += 35;
      } else if (fullNorm.contains(fullQuery)) {
        score += 25;
      }
    }

    // 2. Primary food token matching (heaviest weight, preferring whole-word matches)
    final primary = profile.primaryTokens;
    var primaryMatched = 0;
    for (var i = 0; i < primary.length; i++) {
      final token = primary[i];
      if (nameWords.contains(token)) {
        primaryMatched++;
        score += 50;
        if (i == 0 && (firstWord == token || firstWordStem == token)) {
          score += 18;
        }
      } else if (fullWords.contains(token)) {
        primaryMatched++;
        score += 38;
      } else if (nameWords.any((w) => w.startsWith(token))) {
        primaryMatched++;
        score += 26;
      } else if (fullWords.any((w) => w.startsWith(token))) {
        primaryMatched++;
        score += 18;
      } else if (token.length >= 3 && fullNorm.contains(token)) {
        primaryMatched++;
        score += 8;
      }
    }

    if (primary.isNotEmpty) {
      if (primaryMatched == 0) return 0;
      score += ((primaryMatched * 60) / primary.length).round();
    }

    // 3. Soft nutritional/preparation modifier scoring
    final modifiers = profile.modifierTokens;
    for (final mod in modifiers) {
      if (mod == 'com' || mod == 'sem') continue;
      if (nameWords.contains(mod)) {
        score += 22;
      } else if (fullWords.contains(mod)) {
        score += 16;
      } else if (mod.length >= 3 && fullNorm.contains(mod)) {
        score += 8;
      }
    }

    // 4. Nutritional polarity scoring (`sem pele` vs `com pele`, `sem acucar`, `com casca`)
    for (final target in profile.negatedModifiers) {
      if (fullNorm.contains('sem $target')) {
        score += 28;
      } else if (fullNorm.contains('com $target')) {
        score -= 32;
      }
    }
    for (final target in profile.affirmedModifiers) {
      if (fullNorm.contains('com $target')) {
        score += 24;
      } else if (fullNorm.contains('sem $target')) {
        score -= 22;
      }
    }

    // 5. Ready-to-eat tie-breaker when user did not explicitly request raw (`cru`/`crua`)
    final wantsRaw =
        modifiers.contains('cru') || modifiers.contains('crua');
    if (!wantsRaw) {
      final hasCooked = nameWords.contains('cozido') ||
          nameWords.contains('cozida') ||
          nameWords.contains('grelhado') ||
          nameWords.contains('grelhada') ||
          nameWords.contains('assado') ||
          nameWords.contains('assada');
      if (hasCooked) {
        score += 6;
      } else if (nameWords.contains('cru') || nameWords.contains('crua')) {
        final normCategory = TextNormalizer.normalize(item.category);
        if (!_rawFriendlyCategories.contains(normCategory)) {
          score -= 5;
        }
      }
    }

    // 6. User custom food priority over TACO when relevance is comparable
    if (item.source != FoodSource.taco) {
      score += 14;
    }

    return score;
  }

  @override
  Future<FoodItem?> findByBarcode(String barcode) async {
    final db = await _appDb.database;
    final rows = await db.query(
      'foods',
      where: 'barcode = ? AND deleted_at IS NULL',
      whereArgs: [barcode.trim()],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return FoodItem.fromDbMap(rows.first);
  }

  @override
  Future<FoodItem?> findById(String id) async {
    final db = await _appDb.database;
    final rows = await db.query(
      'foods',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return FoodItem.fromDbMap(rows.first);
  }

  @override
  Future<List<FoodItem>> getCustomFoods({bool includeDeleted = false}) async {
    final db = await _appDb.database;
    final where = includeDeleted
        ? "source != 'taco'"
        : "source != 'taco' AND deleted_at IS NULL";
    final rows = await db.query(
      'foods',
      where: where,
      orderBy: 'updated_at DESC',
    );
    return rows.map(FoodItem.fromDbMap).toList();
  }

  @override
  Future<void> saveFood(FoodItem item) async {
    final db = await _appDb.database;
    await db.insert(
      'foods',
      item.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    if (item.isCustomSyncable) {
      await _appDb.markPathDirty(AppConstants.githubCustomFoodsPath);
    }
  }

  @override
  Future<void> softDeleteFood(String id) async {
    final db = await _appDb.database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'foods',
      {'deleted_at': now, 'updated_at': now},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _appDb.markPathDirty(AppConstants.githubCustomFoodsPath);
  }

  @override
  Future<void> upsertMany(List<FoodItem> items) async {
    if (items.isEmpty) return;
    final db = await _appDb.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final item in items) {
        batch.insert(
          'foods',
          item.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<int> countFoods() async {
    final db = await _appDb.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM foods WHERE deleted_at IS NULL',
    );
    return (result.first['cnt'] as num?)?.toInt() ?? 0;
  }
}
