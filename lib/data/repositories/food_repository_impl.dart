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

  static const Set<String> _preparationExtraWords = {
    'infusao',
    'preparado',
    'preparada',
    'pronto',
    'pronta',
    'tradicional',
    'simples',
    'comum',
    'generico',
    'generica',
    'tipo',
  };

  String _sourceFilterClause(FoodSourceFilter filter, {String prefix = ''}) {
    switch (filter) {
      case FoodSourceFilter.all:
        return '';
      case FoodSourceFilter.taco:
        return " AND ${prefix}source = 'taco'";
      case FoodSourceFilter.custom:
        return " AND ${prefix}source != 'taco'";
      case FoodSourceFilter.customSimple:
        return " AND ${prefix}source != 'taco' "
            "AND (${prefix}recipe_ingredients_json IS NULL "
            "OR ${prefix}recipe_ingredients_json = '' "
            "OR ${prefix}recipe_ingredients_json = '[]' "
            "OR ${prefix}recipe_yield_g IS NULL "
            "OR ${prefix}recipe_yield_g <= 0)";
      case FoodSourceFilter.recipes:
        return " AND ${prefix}source != 'taco' "
            "AND ${prefix}recipe_ingredients_json IS NOT NULL "
            "AND ${prefix}recipe_ingredients_json != '' "
            "AND ${prefix}recipe_ingredients_json != '[]' "
            "AND ${prefix}recipe_yield_g > 0";
    }
  }

  bool _isNewestFirstEmptyFilter(FoodSourceFilter filter) =>
      filter == FoodSourceFilter.custom ||
      filter == FoodSourceFilter.customSimple ||
      filter == FoodSourceFilter.recipes;

  @override
  Future<List<FoodItem>> searchFoods(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    final scored = await searchFoodsScored(query, limit: limit, filter: filter);
    return scored.map((e) => e.item).toList();
  }

  @override
  Future<List<FoodItem>> getRecentlyLoggedFoods({
    int limit = 15,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    final db = await _appDb.database;
    final filterSql = _sourceFilterClause(filter, prefix: 'f.');
    final rows = await db.rawQuery(
      '''
      SELECT f.*
      FROM foods f
      INNER JOIN (
        SELECT food_id, MAX(created_at) AS last_used
        FROM meal_logs
        WHERE deleted_at IS NULL AND food_id IS NOT NULL
        GROUP BY food_id
      ) recent ON recent.food_id = f.id
      WHERE f.deleted_at IS NULL$filterSql
      ORDER BY recent.last_used DESC
      LIMIT ?
      ''',
      [limit],
    );
    return rows.map(FoodItem.fromDbMap).toList();
  }

  @override
  Future<List<ScoredFoodItem>> searchFoodsScored(
    String query, {
    int limit = 40,
    FoodSourceFilter filter = FoodSourceFilter.all,
  }) async {
    final db = await _appDb.database;
    final profile = TextNormalizer.extractSearchTokens(query);
    final filterSql = _sourceFilterClause(filter);

    if (profile.normalizedQuery.isEmpty) {
      if (_isNewestFirstEmptyFilter(filter)) {
        final rows = await db.rawQuery(
          '''
          SELECT * FROM foods
          WHERE deleted_at IS NULL$filterSql
          ORDER BY updated_at DESC, rowid DESC
          LIMIT ?
          ''',
          [limit],
        );
        return [
          for (final row in rows)
            ScoredFoodItem(
              item: FoodItem.fromDbMap(row),
              rawScore: 1,
              matchScore: 1.0,
            ),
        ];
      }

      final recent = await getRecentlyLoggedFoods(
        limit: math.min(limit, 12),
        filter: filter,
      );
      final seenIds = <String>{for (final item in recent) item.id};
      final results = <ScoredFoodItem>[
        for (final item in recent)
          ScoredFoodItem(item: item, rawScore: 1000, matchScore: 1.0),
      ];

      if (results.length < limit) {
        final rows = await db.rawQuery(
          '''
          SELECT * FROM foods
          WHERE deleted_at IS NULL$filterSql
          ORDER BY name COLLATE NOCASE ASC
          LIMIT ?
          ''',
          [limit + seenIds.length],
        );
        for (final row in rows) {
          final item = FoodItem.fromDbMap(row);
          if (seenIds.add(item.id)) {
            results.add(
              ScoredFoodItem(item: item, rawScore: 1, matchScore: 0.5),
            );
            if (results.length >= limit) break;
          }
        }
      }
      return results;
    }

    final sqlTokens = profile.queryTokens.isNotEmpty
        ? profile.queryTokens
        : [profile.normalizedQuery];
    final candidateFetchLimit = math.max(limit * 5, 140);
    final candidatesById = <String, FoodItem>{};

    // Pass 1: Strict AND across primary food tokens (highest precision,
    // expanding pt-BR irregular plural variants so stored plurals match singulars).
    final andClauses = <String>['deleted_at IS NULL$filterSql'];
    final andArgs = <Object?>[];
    for (final token in sqlTokens) {
      final variants = TextNormalizer.sqlSearchVariants(token);
      if (variants.length == 1) {
        andClauses.add('normalized_search LIKE ?');
        andArgs.add('%${variants.first}%');
      } else {
        andClauses.add(
          '(${variants.map((_) => 'normalized_search LIKE ?').join(' OR ')})',
        );
        for (final v in variants) {
          andArgs.add('%$v%');
        }
      }
    }

    final andRows = await db.query(
      'foods',
      where: andClauses.join(' AND '),
      whereArgs: andArgs,
      orderBy: 'LENGTH(name) ASC, name COLLATE NOCASE ASC',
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
        final variants = TextNormalizer.sqlSearchVariants(token);
        if (variants.length == 1) {
          orClauses.add('normalized_search LIKE ?');
          orArgs.add('%${variants.first}%');
          scoreExprParts.add(
            'CASE WHEN normalized_search LIKE ? THEN 1 ELSE 0 END',
          );
          scoreArgs.add('%${variants.first}%');
        } else {
          final variantPred =
              variants.map((_) => 'normalized_search LIKE ?').join(' OR ');
          orClauses.add('($variantPred)');
          for (final v in variants) {
            orArgs.add('%$v%');
          }
          scoreExprParts.add('CASE WHEN ($variantPred) THEN 1 ELSE 0 END');
          for (final v in variants) {
            scoreArgs.add('%$v%');
          }
        }
      }

      final orRows = await db.rawQuery(
        '''
        SELECT * FROM foods
        WHERE deleted_at IS NULL$filterSql AND (${orClauses.join(' OR ')})
        ORDER BY (${scoreExprParts.join(' + ')}) DESC,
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

    final scored = <ScoredFoodItem>[];
    for (final item in candidatesById.values) {
      final eval = _scoreCandidate(item, profile);
      if (eval.rawScore > 0) {
        scored.add(eval);
      }
    }

    // Pure lexical relevance ordering — NO indiscriminate bias pinning all
    // CUSTOM entries above better TACO matches. Timestamp DESC breaks exact ties.
    scored.sort((a, b) {
      final byScore = b.rawScore.compareTo(a.rawScore);
      if (byScore != 0) return byScore;
      final byMatch = b.matchScore.compareTo(a.matchScore);
      if (byMatch != 0) return byMatch;
      final byUpdated =
          b.item.updatedAt.toUtc().compareTo(a.item.updatedAt.toUtc());
      if (byUpdated != 0) return byUpdated;
      final byLen = a.item.name.length.compareTo(b.item.name.length);
      if (byLen != 0) return byLen;
      return a.item.name.compareTo(b.item.name);
    });

    return scored.take(limit).toList();
  }

  ScoredFoodItem _scoreCandidate(FoodItem item, SearchTokenProfile profile) {
    final nameNorm = TextNormalizer.normalize(item.name);
    final brandNorm = TextNormalizer.normalize(item.brand ?? '');
    final aliasNorm = TextNormalizer.normalize(item.aliases ?? '');
    final nameWithBrandNorm = brandNorm.isEmpty
        ? nameNorm
        : '$nameNorm $brandNorm';

    final nameWords = TextNormalizer.tokenizeStemmedWordsWithCollapsed(
      item.name,
    );
    final brandWords = TextNormalizer.tokenizeStemmedWordsWithCollapsed(
      item.brand ?? '',
    );
    final aliasWords = TextNormalizer.tokenizeStemmedWordsWithCollapsed(
      item.aliases ?? '',
    );
    final firstWord = nameNorm.isEmpty ? '' : nameNorm.split(' ').first;
    final firstWordStem = TextNormalizer.stemToken(firstWord);

    final fullNorm = item.normalizedSearchIndex;
    final fullWords = <String>{
      ...TextNormalizer.tokenizeStemmedWords(fullNorm),
      ...nameWords,
      ...brandWords,
      ...aliasWords,
    };

    var score = 0;
    var phraseSignal = 0.0;

    // 1. Full normalized phrase bonuses
    final fullQuery = profile.normalizedQuery;
    if (fullQuery.isNotEmpty) {
      if (nameNorm == fullQuery || nameWithBrandNorm == fullQuery) {
        score += 125;
        phraseSignal = 0.25;
      } else if (nameNorm.startsWith(fullQuery) ||
          nameWithBrandNorm.startsWith(fullQuery)) {
        score += 78;
        phraseSignal = 0.22;
      } else if (aliasNorm.isNotEmpty &&
          (' $aliasNorm ').contains(' $fullQuery ')) {
        score += 72;
        phraseSignal = 0.22;
      } else if (nameNorm.contains(fullQuery)) {
        score += 42;
        phraseSignal = 0.16;
      } else if (fullNorm.contains(fullQuery)) {
        score += 28;
        phraseSignal = 0.12;
      }
    }

    // 2. Primary food token matching + explicit brand token bonus
    final primary = profile.primaryTokens;
    var primaryMatched = 0;
    var namePrimaryMatched = 0;
    var brandMatched = 0;
    for (var i = 0; i < primary.length; i++) {
      final token = primary[i];
      final inBrand = brandWords.contains(token);
      if (inBrand) {
        brandMatched++;
        score += 45;
      }

      if (nameWords.contains(token)) {
        primaryMatched++;
        namePrimaryMatched++;
        score += 52;
        if (i == 0 && (firstWord == token || firstWordStem == token)) {
          score += 20;
        }
      } else if (inBrand) {
        primaryMatched++;
        namePrimaryMatched++;
        score += 46;
      } else if (aliasWords.contains(token)) {
        primaryMatched++;
        score += 42;
      } else if (fullWords.contains(token)) {
        primaryMatched++;
        score += 34;
      } else if (token.length >= 3 &&
          nameWords.any((w) => w.startsWith(token))) {
        primaryMatched++;
        score += 24;
      } else if (token.length >= 4 &&
          fullWords.any((w) => w.startsWith(token))) {
        primaryMatched++;
        score += 16;
      } else if (token.length >= 4 && fullNorm.contains(token)) {
        primaryMatched++;
        score += 6;
      }
    }

    double coverage = 0.0;
    if (primary.isNotEmpty) {
      if (primaryMatched == 0) {
        return ScoredFoodItem(item: item, rawScore: 0, matchScore: 0.0);
      }
      coverage = primaryMatched / primary.length;
      score += (coverage * 70).round();
      final missingPrimary = primary.length - primaryMatched;
      score -= missingPrimary * 28;
    }

    // 3. Excess unmatched token penalty on candidate display name
    final queryStemSet = <String>{
      ...profile.primaryTokens,
      ...profile.modifierTokens,
      for (final t in profile.allTokens) TextNormalizer.stemToken(t),
      ...profile.allTokens,
    };
    var excessPenalty = 0;
    var excessFoodNouns = 0;
    for (final word in nameNorm.split(' ')) {
      if (word.isEmpty ||
          TextNormalizer.pureStopwords.contains(word) ||
          RegExp(r'^\d+$').hasMatch(word)) {
        continue;
      }
      final stem = TextNormalizer.stemToken(word);
      if (queryStemSet.contains(word) || queryStemSet.contains(stem)) {
        continue;
      }
      if (TextNormalizer.modifierTokens.contains(word) ||
          TextNormalizer.modifierTokens.contains(stem) ||
          _preparationExtraWords.contains(word) ||
          _preparationExtraWords.contains(stem)) {
        excessPenalty += 2;
      } else {
        excessFoodNouns++;
        excessPenalty += 12;
      }
    }
    score -= math.min(excessPenalty, 42);

    // 4. Soft nutritional/preparation modifier scoring
    final modifiers = profile.modifierTokens;
    var modifierDelta = 0.0;
    for (final mod in modifiers) {
      if (mod == 'com' || mod == 'sem') continue;
      if (nameWords.contains(mod)) {
        score += 22;
        modifierDelta += 0.04;
      } else if (fullWords.contains(mod)) {
        score += 16;
        modifierDelta += 0.03;
      } else if (mod.length >= 3 && fullNorm.contains(mod)) {
        score += 8;
        modifierDelta += 0.01;
      }
    }

    // 5. Nutritional polarity scoring (`sem pele` vs `com pele`, `sem acucar`, `com casca`)
    for (final target in profile.negatedModifiers) {
      if (fullNorm.contains('sem $target')) {
        score += 28;
        modifierDelta += 0.06;
      } else if (fullNorm.contains('com $target')) {
        score -= 36;
        modifierDelta -= 0.18;
      }
    }
    for (final target in profile.affirmedModifiers) {
      if (fullNorm.contains('com $target')) {
        score += 24;
        modifierDelta += 0.05;
      } else if (fullNorm.contains('sem $target')) {
        score -= 22;
        modifierDelta -= 0.10;
      }
    }

    // 6. Ready-to-eat tie-breaker when user did not explicitly request raw (`cru`/`crua`)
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

    // Compute normalized matchScore in [0.0, 1.0]
    double normScore;
    if (primary.isNotEmpty) {
      final namePrecision = namePrimaryMatched / primary.length;
      final brandBoost = brandMatched > 0 ? 0.14 : 0.0;
      final isFullMultiTokenNameMatch =
          primary.length >= 2 &&
          coverage == 1.0 &&
          namePrimaryMatched == primary.length;
      final excessNormPenalty = isFullMultiTokenNameMatch
          ? math.min(excessFoodNouns * 0.04, 0.08)
          : math.min(excessFoodNouns * 0.06, 0.24);
      final effectivePhrase = phraseSignal > 0
          ? phraseSignal
          : (namePrecision * 0.20);
      normScore =
          (coverage * 0.62) +
          effectivePhrase +
          brandBoost +
          modifierDelta.clamp(-0.20, 0.12) -
          excessNormPenalty;
    } else {
      normScore = (score / 120.0);
    }

    final clampedNorm = (normScore.clamp(0.0, 1.0) * 100).round() / 100.0;
    return ScoredFoodItem(
      item: item,
      rawScore: score,
      matchScore: clampedNorm,
    );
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

  /// Checks whether two custom foods represent the same catalog item via
  /// normalized name (with compatible brand) or normalized displayName.
  static bool isSameNormalizedCustomFood({
    required String existingName,
    String? existingBrand,
    required String candidateName,
    String? candidateBrand,
  }) {
    final normExistingName = TextNormalizer.normalize(existingName);
    final normCandidateName = TextNormalizer.normalize(candidateName);
    if (normExistingName.isEmpty || normCandidateName.isEmpty) return false;

    final normExistingBrand = TextNormalizer.normalize(existingBrand ?? '');
    final normCandidateBrand = TextNormalizer.normalize(candidateBrand ?? '');

    if (normExistingName == normCandidateName) {
      if (normExistingBrand.isEmpty ||
          normCandidateBrand.isEmpty ||
          normExistingBrand == normCandidateBrand) {
        return true;
      }
    }

    final normExistingDisplay = normExistingBrand.isEmpty
        ? normExistingName
        : '$normExistingName $normExistingBrand';
    final normCandidateDisplay = normCandidateBrand.isEmpty
        ? normCandidateName
        : '$normCandidateName $normCandidateBrand';
    return normExistingDisplay == normCandidateDisplay;
  }

  @override
  Future<void> saveFood(FoodItem item) async {
    final db = await _appDb.database;
    final cleanBarcode = item.barcode?.trim();
    final hasBarcode = cleanBarcode != null && cleanBarcode.isNotEmpty;

    var effective = hasBarcode
        ? item.copyWith(barcode: cleanBarcode)
        : item.copyWith(clearBarcode: true);

    if (effective.isCustomSyncable) {
      FoodItem? duplicate;

      // 1. Deduplicate active custom food by exact barcode when present
      if (hasBarcode) {
        final byBarcode = await db.query(
          'foods',
          where: "barcode = ? AND deleted_at IS NULL AND source != 'taco'",
          whereArgs: [cleanBarcode],
          limit: 1,
        );
        if (byBarcode.isNotEmpty) {
          duplicate = FoodItem.fromDbMap(byBarcode.first);
        }
      }

      // 2. If saving a new ID (not editing an existing row by ID), deduplicate
      //    active custom foods by normalized name + compatible brand
      if (duplicate == null) {
        final existingById = await db.query(
          'foods',
          columns: ['id'],
          where: 'id = ?',
          whereArgs: [effective.id],
          limit: 1,
        );
        if (existingById.isEmpty) {
          final activeCustomRows = await db.query(
            'foods',
            where: "deleted_at IS NULL AND source != 'taco'",
            orderBy: 'updated_at DESC',
          );
          for (final row in activeCustomRows) {
            final existing = FoodItem.fromDbMap(row);
            if (existing.isRecipe != effective.isRecipe) continue;
            if (isSameNormalizedCustomFood(
              existingName: existing.name,
              existingBrand: existing.brand,
              candidateName: effective.name,
              candidateBrand: effective.brand,
            )) {
              duplicate = existing;
              break;
            }
          }
        }
      }

      if (duplicate != null) {
        final mergedBarcode = hasBarcode
            ? cleanBarcode
            : (duplicate.barcode?.trim().isNotEmpty == true
                ? duplicate.barcode!.trim()
                : null);
        final mergedBrand =
            (effective.brand != null && effective.brand!.trim().isNotEmpty)
                ? effective.brand!.trim()
                : duplicate.brand;
        effective = effective.copyWith(
          id: duplicate.id,
          brand: mergedBrand,
          barcode: mergedBarcode,
          clearBarcode: mergedBarcode == null,
          updatedAt: effective.updatedAt.toUtc(),
          clearDeletedAt: true,
          syncedAt: duplicate.syncedAt ?? effective.syncedAt,
        );
      }
    }

    if (effective.syncedAt == null) {
      final byId = await db.query(
        'foods',
        columns: ['synced_at'],
        where: 'id = ?',
        whereArgs: [effective.id],
        limit: 1,
      );
      if (byId.isNotEmpty && byId.first['synced_at'] != null) {
        final existingSyncedAt = DateTime.tryParse(
          byId.first['synced_at'] as String,
        );
        if (existingSyncedAt != null) {
          effective = effective.copyWith(syncedAt: existingSyncedAt);
        }
      }
    }

    await db.insert(
      'foods',
      effective.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    if (effective.isCustomSyncable) {
      await _appDb.markPathDirty(AppConstants.githubCustomFoodsPath);
    }
  }

  @override
  Future<void> softDeleteFood(String id) async {
    final db = await _appDb.database;
    final existing = await db.query(
      'foods',
      columns: ['id', 'synced_at'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (existing.isEmpty) return;

    final syncedAtRaw = existing.first['synced_at'] as String?;
    final wasSynced = syncedAtRaw != null && syncedAtRaw.trim().isNotEmpty;
    if (!wasSynced) {
      // Never synced to GitHub: hard DELETE locally (zero tombstone generated).
      await db.delete('foods', where: 'id = ?', whereArgs: [id]);
      return;
    }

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
  Future<void> markSynced(List<String> ids, DateTime syncedAt) async {
    if (ids.isEmpty) return;
    final db = await _appDb.database;
    final iso = syncedAt.toUtc().toIso8601String();
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final id in ids) {
        batch.update(
          'foods',
          {'synced_at': iso},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<void> hardDeleteByIds(List<String> ids) async {
    if (ids.isEmpty) return;
    final db = await _appDb.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final id in ids) {
        batch.delete('foods', where: 'id = ?', whereArgs: [id]);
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
