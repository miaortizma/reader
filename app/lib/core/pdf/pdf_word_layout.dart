import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:syncfusion_flutter_pdf/pdf.dart';

/// Normalized `[0..1]` bounding box of a single word on a PDF page so overlays
/// stay pixel-locked across any screen size, orientation, or zoom factor.
class PdfWordBox {
  const PdfWordBox({
    required this.text,
    required this.normLeft,
    required this.normTop,
    required this.normWidth,
    required this.normHeight,
  });

  final String text;
  final double normLeft;
  final double normTop;
  final double normWidth;
  final double normHeight;
}

class PdfPageWordLayout {
  const PdfPageWordLayout({
    required this.pageIndex,
    required this.pageWidth,
    required this.pageHeight,
    required this.words,
  });

  final int pageIndex;
  final double pageWidth;
  final double pageHeight;
  final List<PdfWordBox> words;

  double get aspectRatio =>
      pageHeight > 0 ? (pageWidth / pageHeight).clamp(0.4, 2.5) : (8.5 / 11.0);
}

class PdfKaraokeMatch {
  const PdfKaraokeMatch({
    required this.sentenceBoxes,
    required this.activeWordBox,
  });

  static const empty = PdfKaraokeMatch(
    sentenceBoxes: [],
    activeWordBox: null,
  );

  final List<PdfWordBox> sentenceBoxes;
  final PdfWordBox? activeWordBox;
}

/// Abstracts word-box extraction from a PDF page so widget tests can inject
/// deterministic layouts without disk I/O.
abstract class PdfWordLayoutExtractor {
  Future<PdfPageWordLayout?> extractPageWords(
    String pdfPath, {
    required int pageIndex,
  });
}

/// Extracts normalized word bounding boxes from any PDF page using
/// `syncfusion_flutter_pdf`'s `extractTextLines` inside a background `Isolate`
/// with an in-memory LRU cache.
class SyncfusionPdfWordLayoutExtractor implements PdfWordLayoutExtractor {
  SyncfusionPdfWordLayoutExtractor({this.maxCachedPages = 8});

  final int maxCachedPages;
  final LinkedHashMap<String, PdfPageWordLayout> _cache = LinkedHashMap();

  @override
  Future<PdfPageWordLayout?> extractPageWords(
    String pdfPath, {
    required int pageIndex,
  }) async {
    final key = '$pdfPath#$pageIndex';
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      return existing;
    }

    final file = File(pdfPath);
    if (!file.existsSync()) return null;

    final layout = await Isolate.run(
      () => _extractSync(pdfPath, pageIndex),
    );
    if (layout != null) {
      _cache[key] = layout;
      while (_cache.length > maxCachedPages) {
        _cache.remove(_cache.keys.first);
      }
    }
    return layout;
  }

  static PdfPageWordLayout? _extractSync(String pdfPath, int pageIndex) {
    final bytes = File(pdfPath).readAsBytesSync();
    final document = PdfDocument(inputBytes: bytes);
    try {
      if (pageIndex < 0 || pageIndex >= document.pages.count) return null;
      final page = document.pages[pageIndex];
      final pageW = page.size.width <= 0 ? 612.0 : page.size.width;
      final pageH = page.size.height <= 0 ? 792.0 : page.size.height;

      final extractor = PdfTextExtractor(document);
      final lines = extractor.extractTextLines(
        startPageIndex: pageIndex,
        endPageIndex: pageIndex,
      );

      final words = <PdfWordBox>[];
      for (final line in lines) {
        if (line.wordCollection.isNotEmpty) {
          for (final w in line.wordCollection) {
            final clean = w.text.trim();
            if (clean.isEmpty) continue;
            final b = w.bounds;
            words.add(
              PdfWordBox(
                text: clean,
                normLeft: (b.left / pageW).clamp(0.0, 1.0),
                normTop: (b.top / pageH).clamp(0.0, 1.0),
                normWidth: (b.width / pageW).clamp(0.005, 1.0),
                normHeight: (b.height / pageH).clamp(0.005, 1.0),
              ),
            );
          }
        } else {
          // Fallback: subdivide line bounds proportionally across its tokens.
          final tokens = line.text
              .trim()
              .split(RegExp(r'\s+'))
              .where((t) => t.isNotEmpty)
              .toList();
          if (tokens.isEmpty) continue;
          final totalChars = tokens.fold<int>(0, (s, t) => s + t.length);
          if (totalChars <= 0) continue;
          final b = line.bounds;
          var cursor = b.left;
          for (final tok in tokens) {
            final w = b.width * (tok.length / totalChars);
            words.add(
              PdfWordBox(
                text: tok,
                normLeft: (cursor / pageW).clamp(0.0, 1.0),
                normTop: (b.top / pageH).clamp(0.0, 1.0),
                normWidth: (w / pageW).clamp(0.005, 1.0),
                normHeight: (b.height / pageH).clamp(0.005, 1.0),
              ),
            );
            cursor += w;
          }
        }
      }

      return PdfPageWordLayout(
        pageIndex: pageIndex,
        pageWidth: pageW,
        pageHeight: pageH,
        words: words,
      );
    } catch (_) {
      return null;
    } finally {
      document.dispose();
    }
  }
}

/// Pure fuzzy sequence aligner that maps a spoken karaoke sentence + active
/// word index onto its exact [PdfWordBox] spans on the source PDF page.
class PdfKaraokeAligner {
  static String _norm(String raw) {
    return raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9áéíóúüñ]'), '');
  }

  static PdfKaraokeMatch align({
    required PdfPageWordLayout? layout,
    required List<String> spokenWords,
    required int activeWordIndex,
  }) {
    if (layout == null || layout.words.isEmpty || spokenWords.isEmpty) {
      return PdfKaraokeMatch.empty;
    }

    final pageWords = layout.words;
    final pageNorm = pageWords.map((w) => _norm(w.text)).toList();
    final spokenNorm = spokenWords.map(_norm).toList();
    final nonEmptySpoken = <int>[
      for (var i = 0; i < spokenNorm.length; i++)
        if (spokenNorm[i].isNotEmpty) i,
    ];
    if (nonEmptySpoken.isEmpty) return PdfKaraokeMatch.empty;

    // Slide across the PDF page words to find the best contiguous matching start.
    var bestScore = -999999;
    var bestMatchedCount = 0;
    var bestStart = -1;
    var bestSpanEnd = -1;
    final probeLen = nonEmptySpoken.length.clamp(1, 16);

    for (var pStart = 0; pStart < pageNorm.length; pStart++) {
      final firstTok = spokenNorm[nonEmptySpoken.first];
      if (_tokenMatchQuality(pageNorm, pStart, firstTok) == 0) continue;

      var score = 0;
      var matchedCount = 0;
      var pCursor = pStart;
      for (var s = 0; s < probeLen && pCursor < pageNorm.length; s++) {
        final target = spokenNorm[nonEmptySpoken[s]];
        var matched = false;
        for (var look = 0; look < 3 && pCursor + look < pageNorm.length; look++) {
          final quality = _tokenMatchQuality(pageNorm, pCursor + look, target);
          if (quality > 0) {
            // Exact contiguous match (+6) heavily outweighs scattered or fuzzy hits.
            score += quality + (look == 0 ? 2 : -2 * look);
            matchedCount++;
            pCursor = pCursor + look + 1;
            matched = true;
            break;
          }
        }
        if (!matched) {
          score -= 2;
          pCursor++;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        bestMatchedCount = matchedCount;
        bestStart = pStart;
        bestSpanEnd = pCursor;
      }
    }

    final minRequiredMatches = (probeLen * 0.4).ceil().clamp(1, probeLen);
    if (bestStart < 0 ||
        bestScore <= 0 ||
        bestMatchedCount < minRequiredMatches) {
      return PdfKaraokeMatch.empty;
    }

    // Expand full sentence span from bestStart across all spoken words.
    final matchedPairs = <(int spokenIdx, int pageIdx)>[];
    var pCursor = bestStart;
    for (var sIdx = 0; sIdx < spokenNorm.length && pCursor < pageNorm.length; sIdx++) {
      final target = spokenNorm[sIdx];
      if (target.isEmpty) continue;
      var found = -1;
      for (var look = 0; look < 4 && pCursor + look < pageNorm.length; look++) {
        if (_tokenMatchQuality(pageNorm, pCursor + look, target) > 0) {
          found = pCursor + look;
          break;
        }
      }
      if (found >= 0) {
        matchedPairs.add((sIdx, found));
        pCursor = found + 1;
      }
    }

    final spanEnd = (matchedPairs.isNotEmpty
            ? matchedPairs.last.$2 + 1
            : bestSpanEnd)
        .clamp(bestStart + 1, pageWords.length);
    final sentenceBoxes = pageWords.sublist(bestStart, spanEnd);

    // Resolve the exact active word box (or proportional fallback within span).
    PdfWordBox? activeBox;
    for (final (sIdx, pIdx) in matchedPairs) {
      if (sIdx == activeWordIndex) {
        activeBox = pageWords[pIdx];
        break;
      }
      if (sIdx < activeWordIndex) {
        activeBox = pageWords[pIdx];
      }
    }
    if (activeBox == null && sentenceBoxes.isNotEmpty) {
      final frac = (activeWordIndex / spokenWords.length.clamp(1, 9999))
          .clamp(0.0, 0.999);
      final idx = (frac * sentenceBoxes.length).floor().clamp(
        0,
        sentenceBoxes.length - 1,
      );
      activeBox = sentenceBoxes[idx];
    }

    return PdfKaraokeMatch(
      sentenceBoxes: sentenceBoxes,
      activeWordBox: activeBox,
    );
  }

  /// Returns match quality: 4 = exact or kerning-merged exact, 1 = safe prefix
  /// match (length >= 5 so short words like "year" never falsely match "years"),
  /// 0 = no match.
  static int _tokenMatchQuality(List<String> pageNorm, int idx, String target) {
    if (idx < 0 || idx >= pageNorm.length || target.isEmpty) return 0;
    final tok = pageNorm[idx];
    if (tok == target) return 4;
    // Handle hyphenated/kerning-split words on the PDF (e.g. "y" + "ang" -> "yang").
    if (idx + 1 < pageNorm.length && (tok + pageNorm[idx + 1]) == target) {
      return 4;
    }
    if (tok.length >= 5 &&
        target.length >= 5 &&
        (tok.startsWith(target) || target.startsWith(tok))) {
      return 1;
    }
    return 0;
  }
}
