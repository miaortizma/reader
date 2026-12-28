import 'dart:math' as math;

import 'illustration_models.dart';

/// Input slice representing a single batch inside a chapter for whole-chapter
/// visual moment planning.
class ChapterBatchSlice {
  const ChapterBatchSlice({
    required this.batchIndex,
    required this.chapterIndex,
    required this.text,
  });

  final int batchIndex;
  final int chapterIndex;
  final String text;
}

/// Whole-chapter visual moment decision engine.
///
/// Runs ONCE when the user enters a chapter: evaluates every paragraph against
/// the full chapter arc and selects **min 0, max 3** globally optimal, spaced
/// visual moments worthy of an illustrated bookplate. Pure dialogue or dry
/// expository chapters naturally receive 0 illustrations.
class ChapterIllustrationPlanner {
  static const int maxIllustrationsPerChapter = 3;
  static const double defaultScoreThreshold = 4.2;

  /// Bilingual (EN + ES) concrete visual imagery lexicon grouped by visual cue
  /// richness (landscapes, celestial/light, architecture, weather, colors).
  static const Set<String> _highVisualCues = {
    // English landscapes, celestial, architecture, light, atmosphere
    'sky', 'stars', 'starlight', 'moon', 'moonlight', 'sun', 'sunlight',
    'sunset', 'sunrise', 'dawn', 'dusk', 'horizon', 'clouds', 'storm',
    'lightning', 'rain', 'snow', 'fog', 'mist', 'shadow', 'shadows', 'glow',
    'glowing', 'shimmering', 'gleaming', 'crimson', 'golden', 'silver',
    'emerald', 'azure', 'amber', 'obsidian', 'scarlet', 'violet', 'indigo',
    'mountain', 'mountains', 'valley', 'ridge', 'cliff', 'canyon', 'desert',
    'ocean', 'sea', 'waves', 'river', 'lake', 'forest', 'woods', 'trees',
    'garden', 'meadow', 'island', 'harbor', 'ship', 'fleet', 'vessel',
    'tower', 'castle', 'cathedral', 'palace', 'temple', 'bridge', 'gate',
    'archway', 'courtyard', 'hall', 'corridor', 'chamber', 'ruins', 'city',
    'citadel', 'fortress', 'dome', 'spire', 'statue', 'monument', 'lantern',
    'candle', 'torch', 'flame', 'fire', 'ember', 'smoke', 'ash', 'mirror',
    'crystal', 'glass', 'window', 'stained', 'silhouette', 'cosmos',
    'nebula', 'planet', 'orbit', 'spaceship', 'starship', 'vast', 'towering',
    'ancient', 'luminous', 'radiant', 'silvery', 'misty', 'twilight',
    // Spanish equivalents
    'cielo', 'estrellas', 'luna', 'sol', 'amanecer', 'atardecer', 'crepúsculo',
    'horizonte', 'nubes', 'tormenta', 'relámpago', 'lluvia', 'nieve', 'niebla',
    'bruma', 'sombra', 'sombras', 'resplandor', 'brillo', 'brillaba',
    'dorado', 'dorada', 'plateado', 'plateada', 'carmesí', 'esmeralda',
    'ámbar', 'montaña', 'montañas', 'valle', 'acantilado', 'desierto',
    'océano', 'mar', 'olas', 'río', 'lago', 'bosque', 'árboles', 'jardín',
    'isla', 'puerto', 'barco', 'nave', 'flota', 'torre', 'castillo',
    'catedral', 'palacio', 'templo', 'puente', 'puerta', 'arco', 'patio',
    'salón', 'pasillo', 'cámara', 'ruinas', 'ciudad', 'ciudadela', 'fortaleza',
    'cúpula', 'estatua', 'linterna', 'vela', 'antorcha', 'llama', 'fuego',
    'humo', 'ceniza', 'espejo', 'cristal', 'ventana', 'silueta', 'planeta',
    'órbita', 'inmenso', 'antiguo', 'luminoso', 'radiante', 'oscuro',
  };

  static const Set<String> _dialogueVerbs = {
    'said', 'asked', 'replied', 'answered', 'whispered', 'shouted', 'told',
    'exclaimed', 'muttered', 'nodded', 'dijo', 'preguntó', 'respondió',
    'contestó', 'susurró', 'gritó', 'exclamó', 'murmuró', 'habló',
  };

  /// Evaluates the full [chapterBatches] and returns **0 to [maxPerChapter]**
  /// planned [BookIllustrationRecord]s ordered by `batchIndex`.
  static List<BookIllustrationRecord> planChapter({
    required String bookId,
    required int chapterIndex,
    required List<ChapterBatchSlice> chapterBatches,
    IllustrationStyle style = IllustrationStyle.woodcutEtching,
    int maxPerChapter = maxIllustrationsPerChapter,
    double scoreThreshold = defaultScoreThreshold,
  }) {
    if (chapterBatches.isEmpty || maxPerChapter <= 0) return const [];
    final cap = maxPerChapter.clamp(0, maxIllustrationsPerChapter);
    if (cap == 0) return const [];

    // Score every batch in the chapter (skip index 0 if it's just a short title).
    final scored = <_ScoredCandidate>[];
    for (var i = 0; i < chapterBatches.length; i++) {
      final slice = chapterBatches[i];
      if (i == 0 && slice.text.trim().length < 70) continue;
      final score = scoreVisualWorthiness(slice.text);
      if (score >= scoreThreshold) {
        scored.add(_ScoredCandidate(listPos: i, slice: slice, score: score));
      }
    }

    if (scored.isEmpty) return const [];

    // Sort globally highest-scoring first across the entire chapter.
    scored.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.slice.batchIndex.compareTo(b.slice.batchIndex);
    });

    // Enforce narrative spacing so illustrations are rare and evenly distributed
    // across the chapter rather than bunched at the beginning.
    final minSpacing = chapterBatches.length <= 6
        ? 2
        : math.max(4, (chapterBatches.length / (cap + 1)).floor());

    final chosen = <_ScoredCandidate>[];
    for (final candidate in scored) {
      if (chosen.length >= cap) break;
      final tooClose = chosen.any(
        (other) => (other.listPos - candidate.listPos).abs() < minSpacing,
      );
      if (!tooClose) {
        chosen.add(candidate);
      }
    }

    // Return in reading order.
    chosen.sort((a, b) => a.slice.batchIndex.compareTo(b.slice.batchIndex));

    return chosen.map((c) {
      return BookIllustrationRecord(
        bookId: bookId,
        chapterIndex: chapterIndex,
        batchIndex: c.slice.batchIndex,
        visualScore: double.parse(c.score.toStringAsFixed(2)),
        scenePrompt: buildScenePrompt(c.slice.text, style: style),
        caption: buildCaption(c.slice.text),
        styleId: style.id,
        status: IllustrationStatus.planned,
      );
    }).toList();
  }

  /// Scores a single paragraph's visual illustration worthiness (`0.0` to `10.0`).
  static double scoreVisualWorthiness(String rawText) {
    final text = rawText.trim();
    if (text.length < 65) return 0.0;

    final words = RegExp(r"[\p{L}']+", unicode: true)
        .allMatches(text.toLowerCase())
        .map((m) => m.group(0)!)
        .toList();
    if (words.length < 14) return 0.0;

    // 1. Measure quoted / dialogue ratio — pure dialogue makes poor bookplates.
    var quotedChars = 0;
    for (final m in RegExp(r'["“«][^"”»]*["”»]').allMatches(text)) {
      quotedChars += m.end - m.start;
    }
    final hasEmDashDialogue = RegExp(r'(^|\n)\s*[—–-]\s*\S').hasMatch(text);
    final quoteRatio = quotedChars / math.max(1, text.length);
    final dialogueHits = words.where(_dialogueVerbs.contains).length;

    // 2. Count distinct visual imagery cues so repetitive single words don't
    // artificially inflate the score.
    final distinctVisualHits = <String>{};
    var totalVisualHits = 0;
    for (final w in words) {
      if (_highVisualCues.contains(w)) {
        distinctVisualHits.add(w);
        totalVisualHits++;
      }
    }
    if (distinctVisualHits.isEmpty) return 0.0;

    // Base score from distinct visual richness + density.
    final density = totalVisualHits / words.length;
    var score =
        distinctVisualHits.length * 1.45 +
        math.min(2.5, density * 24.0) +
        (words.length >= 25 && words.length <= 140 ? 0.8 : 0.2);

    // Penalize dialogue-heavy passages.
    if (quoteRatio > 0.35) {
      score -= quoteRatio * 5.0;
    }
    if (hasEmDashDialogue) {
      score -= 2.2;
    }
    if (dialogueHits >= 2) {
      score -= dialogueHits * 0.9;
    }

    return score.clamp(0.0, 10.0);
  }

  /// Builds a concise, style-coherent diffusion prompt from the paragraph's
  /// most descriptive clause.
  static String buildScenePrompt(
    String rawText, {
    IllustrationStyle style = IllustrationStyle.woodcutEtching,
  }) {
    final cleaned = rawText
        .replaceAll(RegExp(r'["“”«»]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final sentences = cleaned
        .split(RegExp(r'(?<=[.!?])\s+'))
        .where((s) => s.trim().length > 15)
        .toList();

    var bestExcerpt = cleaned;
    if (sentences.isNotEmpty) {
      sentences.sort(
        (a, b) => scoreVisualWorthiness(b).compareTo(scoreVisualWorthiness(a)),
      );
      bestExcerpt = sentences.take(2).join(' ');
    }
    if (bestExcerpt.length > 220) {
      bestExcerpt = '${bestExcerpt.substring(0, 217).trim()}...';
    }
    return '${style.promptPrefix}$bestExcerpt';
  }

  /// Builds a short, understated literary caption for the bookplate footer.
  static String buildCaption(String rawText) {
    final cleaned = rawText
        .replaceAll(RegExp(r'["“”«»]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final firstSentence = cleaned.split(RegExp(r'(?<=[.!?])\s+')).first.trim();
    if (firstSentence.length <= 92) return firstSentence;
    return '${firstSentence.substring(0, 89).trim()}…';
  }
}

class _ScoredCandidate {
  const _ScoredCandidate({
    required this.listPos,
    required this.slice,
    required this.score,
  });

  final int listPos;
  final ChapterBatchSlice slice;
  final double score;
}
