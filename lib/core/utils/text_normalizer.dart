/// Parsed search tokens for smart Brazilian Portuguese nutrition search.
///
/// Separates primary food nouns (e.g. `jabuticaba`, `frango`, `peito`) from
/// nutritional/preparation modifiers (e.g. `grelhado`, `sem pele`, `com casca`,
/// `integral`, `zero`) so modifiers act as precision relevance signals instead
/// of brittle hard-AND filters that cause false empty results.
class SearchTokenProfile {
  final String normalizedQuery;
  final List<String> allTokens;
  final List<String> primaryTokens;
  final List<String> modifierTokens;
  final Set<String> negatedModifiers;
  final Set<String> affirmedModifiers;

  const SearchTokenProfile({
    required this.normalizedQuery,
    required this.allTokens,
    required this.primaryTokens,
    required this.modifierTokens,
    required this.negatedModifiers,
    required this.affirmedModifiers,
  });

  bool get isEmpty => primaryTokens.isEmpty && modifierTokens.isEmpty;

  /// Effective tokens used for SQL retrieval (falls back to modifiers if the
  /// user searched only a modifier such as "integral" or "desnatado").
  List<String> get queryTokens =>
      primaryTokens.isNotEmpty ? primaryTokens : modifierTokens;
}

/// Accent-insensitive, punctuation-free text normalizer and Brazilian Portuguese
/// food query tokenizer for local SQLite search and Agentic RAG lookup.
class TextNormalizer {
  TextNormalizer._();

  static const Map<String, String> _diacriticsMap = {
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ã': 'a',
    'ä': 'a',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'õ': 'o',
    'ö': 'o',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ç': 'c',
    'ñ': 'n',
  };

  /// Pure grammatical stopwords safe to drop without altering nutritional meaning.
  /// Note: `com` and `sem` are intentionally NOT here because they carry
  /// critical nutritional polarity (`sem pele` vs `com pele`, `sem acucar` vs `com acucar`).
  static const Set<String> pureStopwords = {
    'de',
    'da',
    'do',
    'das',
    'dos',
    'em',
    'no',
    'na',
    'nos',
    'nas',
    'ao',
    'aos',
    'a',
    'o',
    'os',
    'as',
    'e',
    'ou',
    'um',
    'uma',
    'uns',
    'umas',
    'por',
    'para',
    'pro',
    'pra',
  };

  /// Non-nutritional serving/discard phrasing dropped from required search tokens
  /// (e.g., "jabuticaba sem caroco", "1 unidade media", "2 colheres").
  static const Set<String> discardNoiseTokens = {
    'caroco',
    'semente',
    'unidade',
    'porcao',
    'fatia',
    'colher',
    'xicara',
    'copo',
    'prato',
    'pedaco',
    'tigela',
    'pote',
    'lata',
    'pacote',
    'pequeno',
    'pequena',
    'medio',
    'media',
    'grande',
    'grama',
    'ml',
    'g',
    'artesanal',
    'caseiro',
    'caseira',
    'gostoso',
    'gostosa',
  };

  /// Nutritional/preparation modifiers preserved as soft relevance signals
  /// (bonus when matched, never causing 0-result failures when absent in TACO).
  static const Set<String> modifierTokens = {
    'com',
    'sem',
    'casca',
    'pele',
    'gordura',
    'acucar',
    'sal',
    'oleo',
    'agua',
    'cru',
    'crua',
    'cozido',
    'cozida',
    'grelhado',
    'grelhada',
    'assado',
    'assada',
    'frito',
    'frita',
    'refogado',
    'refogada',
    'moido',
    'moida',
    'desfiado',
    'desfiada',
    'integral',
    'desnatado',
    'desnatada',
    'semidesnatado',
    'light',
    'zero',
    'diet',
    'puro',
    'pura',
    'natural',
    'fresco',
    'fresca',
    'congelado',
    'congelada',
    'torrado',
    'torrada',
    'defumado',
    'defumada',
    'enlatado',
    'enlatada',
    'conserva',
    'empanado',
    'empanada',
    'tipo',
  };

  /// Polarity targets where `sem <target>` vs `com <target>` changes macros.
  static const Set<String> _polarityTargets = {
    'pele',
    'gordura',
    'acucar',
    'casca',
    'sal',
    'oleo',
    'lactose',
    'gluten',
  };

  /// Singular pt-BR words ending in `s` that must not be stripped by stemming.
  static const Set<String> _singularEndingInS = {
    'minas',
    'frances',
    'ingles',
    'portugues',
    'mais',
    'menos',
    'tres',
    'hummus',
    'simples',
    'gratis',
    'lapis',
    'pires',
    'anis',
    'couscous',
  };

  /// Normalizes text to lowercase, ASCII without accents, and strips all
  /// punctuation (commas, slashes, hyphens, parentheses) into clean single spaces.
  static String normalize(String input) {
    final lower = input.toLowerCase().trim();
    if (lower.isEmpty) return '';
    final buffer = StringBuffer();
    for (var i = 0; i < lower.length; i++) {
      final char = lower[i];
      buffer.write(_diacriticsMap[char] ?? char);
    }
    return buffer
        .toString()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Sanitizes an AI-generated lookup query by stripping long explanatory
  /// parenthetical notes (e.g. "(produto industrializado)") and collapsing
  /// whitespace without discarding meaningful food or brand tokens.
  static String sanitizeLookupQuery(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return '';

    // Remove parenthetical annotations when meaningful text remains outside them.
    final withoutParens = cleaned
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (withoutParens.isNotEmpty) {
      cleaned = withoutParens;
    } else {
      cleaned = cleaned
          .replaceAll('(', ' ')
          .replaceAll(')', ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
    }

    // Strip redundant leading generic commercial wrappers (e.g., "produto ", "alimento ")
    cleaned = cleaned.replaceFirst(
      RegExp(
        r'^(?:produto|alimento)\s+(?:industrializado|comercial)\s+(?:de\s+|da\s+|do\s+)?',
        caseSensitive: false,
      ),
      '',
    );

    return cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Conservative pt-BR singular stemmer for food search tokens
  /// (e.g., `ovos -> ovo`, `paes -> pao`, `feijoes -> feijao`, `bombons -> bombom`,
  /// `pasteis -> pastel`, `jabuticabas -> jabuticaba`).
  static String stemToken(String token) {
    if (token.length < 4 || _singularEndingInS.contains(token)) {
      return token;
    }
    if (token.endsWith('oes') && token.length >= 5) {
      return '${token.substring(0, token.length - 3)}ao';
    }
    if (token.endsWith('aes') && token.length >= 4) {
      return '${token.substring(0, token.length - 3)}ao';
    }
    if (token.endsWith('ais') && token.length >= 6) {
      return '${token.substring(0, token.length - 3)}al';
    }
    if (token.endsWith('eis') && token.length >= 6) {
      return '${token.substring(0, token.length - 3)}el';
    }
    if (token.endsWith('ois') && token.length >= 6) {
      return '${token.substring(0, token.length - 3)}ol';
    }
    if (token.endsWith('ns') && token.length >= 5) {
      return '${token.substring(0, token.length - 2)}m';
    }
    if (token.endsWith('res') && token.length >= 6) {
      return token.substring(0, token.length - 2);
    }
    if (token.endsWith('zes') && token.length >= 5) {
      return token.substring(0, token.length - 2);
    }
    if (token.endsWith('s') &&
        !token.endsWith('ss') &&
        !token.endsWith('us') &&
        !token.endsWith('is')) {
      return token.substring(0, token.length - 1);
    }
    return token;
  }

  /// Returns minimal pt-BR SQL `LIKE` token variants for a stemmed token so
  /// already-indexed irregular plurals in `foods.normalized_search` (e.g.
  /// `paes`, `feijoes`, `bombons`, `pasteis`, `integrais`, `pudins`, `nozes`)
  /// match singular queries directly in SQLite without requiring a DB migration.
  static List<String> sqlSearchVariants(String stemmedToken) {
    final t = stemmedToken.trim();
    if (t.isEmpty) return const [];
    final variants = <String>[t];
    if (t.endsWith('ao') && t.length >= 3) {
      final root = t.substring(0, t.length - 2);
      variants.add('${root}oes');
      variants.add('${root}aes');
    } else if (t.endsWith('om') && t.length >= 4) {
      variants.add('${t.substring(0, t.length - 2)}ons');
    } else if (t.endsWith('al') && t.length >= 4) {
      variants.add('${t.substring(0, t.length - 2)}ais');
    } else if (t.endsWith('el') && t.length >= 4) {
      variants.add('${t.substring(0, t.length - 2)}eis');
    } else if (t.endsWith('ol') && t.length >= 4) {
      variants.add('${t.substring(0, t.length - 2)}ois');
    } else if (t.endsWith('m') && t.length >= 4) {
      variants.add('${t.substring(0, t.length - 1)}ns');
    } else if (t.endsWith('z') && t.length >= 3) {
      variants.add('${t}es');
    }
    return variants;
  }

  /// Tokenizes a normalized text into stemmed whole-word tokens for exact matching.
  static Set<String> tokenizeStemmedWords(String normalizedText) {
    final words = <String>{};
    for (final raw in normalizedText.split(' ')) {
      if (raw.isEmpty) continue;
      words.add(raw);
      final stemmed = stemToken(raw);
      if (stemmed.isNotEmpty) words.add(stemmed);
    }
    return words;
  }

  /// Tokenizes raw text into stemmed words AND apostrophe/hyphen-collapsed
  /// forms (e.g., `"Hellmann's"` -> `{"hellmann", "hellmanns"}`,
  /// `"Kit-Kat"` -> `{"kit", "kat", "kitkat"}`).
  static Set<String> tokenizeStemmedWordsWithCollapsed(String raw) {
    final norm = normalize(raw);
    if (norm.isEmpty) return const {};
    final out = <String>{...tokenizeStemmedWords(norm)};
    final collapsed = raw
        .toLowerCase()
        .replaceAll(RegExp(r"['’`\-]"), '')
        .trim();
    final normCollapsed = normalize(collapsed);
    if (normCollapsed.isNotEmpty && normCollapsed != norm) {
      out.addAll(tokenizeStemmedWords(normCollapsed));
    }
    return out;
  }

  /// Extracts primary food tokens and soft nutritional modifiers from a user or AI query.
  static SearchTokenProfile extractSearchTokens(String query) {
    final normalized = normalize(query);
    if (normalized.isEmpty) {
      return const SearchTokenProfile(
        normalizedQuery: '',
        allTokens: [],
        primaryTokens: [],
        modifierTokens: [],
        negatedModifiers: {},
        affirmedModifiers: {},
      );
    }

    final rawWords = normalized.split(' ').where((w) => w.isNotEmpty).toList();
    final primary = <String>[];
    final modifiers = <String>[];
    final negated = <String>{};
    final affirmed = <String>{};
    final seenPrimary = <String>{};
    final seenModifiers = <String>{};

    for (var i = 0; i < rawWords.length; i++) {
      final raw = rawWords[i];
      if (pureStopwords.contains(raw)) continue;

      final stemmed = stemToken(raw);
      if (pureStopwords.contains(stemmed)) continue;

      // Capture polarity pairs: `sem pele`, `com casca`, `sem acucar`, `com gordura`
      if (raw == 'sem' || raw == 'com') {
        final nextRaw = i + 1 < rawWords.length ? rawWords[i + 1] : null;
        final nextStem = nextRaw != null ? stemToken(nextRaw) : null;

        // Ignore `sem caroco` / `com semente` completely (non-nutritional discard noise)
        if (nextStem != null && discardNoiseTokens.contains(nextStem)) {
          i++; // skip the discard word too
          continue;
        }

        if (nextStem != null && _polarityTargets.contains(nextStem)) {
          if (raw == 'sem') {
            negated.add(nextStem);
          } else {
            affirmed.add(nextStem);
          }
          if (seenModifiers.add(raw)) modifiers.add(raw);
          if (seenModifiers.add(nextStem)) modifiers.add(nextStem);
          i++;
          continue;
        }

        if (seenModifiers.add(raw)) modifiers.add(raw);
        continue;
      }

      if (discardNoiseTokens.contains(raw) ||
          discardNoiseTokens.contains(stemmed)) {
        continue;
      }

      // Skip standalone pure numbers like "100" or "2" unless it's part of a name like "tipo 1"
      if (RegExp(r'^\d+$').hasMatch(raw)) {
        final prev = i > 0 ? rawWords[i - 1] : '';
        if (prev != 'tipo') continue;
      }

      if (modifierTokens.contains(raw) || modifierTokens.contains(stemmed)) {
        if (seenModifiers.add(stemmed)) modifiers.add(stemmed);
        continue;
      }

      if (stemmed.length > 1 && seenPrimary.add(stemmed)) {
        primary.add(stemmed);
      }
    }

    return SearchTokenProfile(
      normalizedQuery: normalized,
      allTokens: rawWords,
      primaryTokens: primary,
      modifierTokens: modifiers,
      negatedModifiers: negated,
      affirmedModifiers: affirmed,
    );
  }
}
