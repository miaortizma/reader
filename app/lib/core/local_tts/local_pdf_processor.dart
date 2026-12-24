import 'dart:io';
import 'dart:isolate';

import 'package:syncfusion_flutter_pdf/pdf.dart';

import '../../data/models/book_models.dart';

class PdfStyledLine {
  const PdfStyledLine({
    required this.text,
    required this.fontSize,
    required this.pageIndex,
  });

  final String text;
  final double fontSize;
  final int pageIndex;
}

class PdfTocItem {
  const PdfTocItem({
    required this.title,
    required this.pageIndex,
    this.level = 0,
    this.source = 'detected',
  });

  final String title;
  final int pageIndex; // 0-based
  final int level; // 0 = chapter/part, 1 = section, 2 = subsection
  final String source; // 'bookmarks', 'headings', 'pages'
}

class LocalTextChunk {
  const LocalTextChunk({
    required this.chunkIndex,
    required this.chapterIndex,
    required this.text,
    this.pageNumber = 1,
  });

  final int chunkIndex;
  final int chapterIndex;
  final String text;
  final int pageNumber;
}

class LocalBatch {
  const LocalBatch({
    required this.batchIndex,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.chunks,
    this.pageNumber = 1,
  });

  final int batchIndex;
  final int chapterIndex;
  final String chapterTitle;
  final List<LocalTextChunk> chunks;
  final int pageNumber;

  String get previewText => chunks.isEmpty
      ? ''
      : chunks.map((c) => c.text).join(' ');
}

class LocalPdfManifest {
  const LocalPdfManifest({
    required this.language,
    required this.pageCount,
    required this.totalChars,
    required this.batches,
    this.tocEntries = const [],
  });

  final String language;
  final int pageCount;
  final int totalChars;
  final List<LocalBatch> batches;
  final List<TocEntry> tocEntries;
}

class ScannedPdfException implements Exception {
  ScannedPdfException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Pure-Dart on-device PDF text extraction, structure/TOC parsing, cleaning,
/// language detection, and sentence-aligned batch chunking for offline TTS.
class LocalPdfProcessor {
  /// Version signature of the sentence-slicing & text-cleaning pipeline.
  /// Persisted per batch in SQLite (`audio_batches.slicing_version`) so the app
  /// can detect chapters sliced by an older algorithm and surgically reprocess
  /// only that chapter without touching the rest of the book.
  static const String slicingVersion = 'v5-preserve-paragraphs';

  static const Set<String> _nonTerminalAbbreviations = {
    'mr', 'mrs', 'ms', 'dr', 'prof', 'sr', 'sra', 'srta', 'st', 'jr',
    'vs', 'fig', 'figs', 'no', 'nos', 'vol', 'vols', 'cap', 'ch', 'sec',
    'art', 'p', 'pp', 'ed', 'eds', 'inc', 'ltd', 'co', 'corp', 'etc',
    'eg', 'ie', 'al', 'ca', 'approx', 'dept', 'est', 'jan', 'feb', 'mar',
    'apr', 'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec',
    'ene', 'abr', 'ago', 'dic', 'tel', 'av', 'núm', 'num', 'pág', 'págs',
    'phd', 'u.s', 'u.k', 'e.g', 'i.e',
  };

  static final _hyphenBreakRe = RegExp(
    r'([A-Za-zÁÉÍÓÚáéíóúÜüÑñ])-\s*\n\s*([A-Za-zÁÉÍÓÚáéíóúÜüÑñ])',
  );
  static final _urlRe = RegExp(r'https?://\S+|www\.\S+', caseSensitive: false);
  static final _citationRe = RegExp(r'\[\s*\d+(?:\s*[-,]\s*\d+)*\s*\]');
  static final _pageNumberRe = RegExp(
    r'^\s*(?:p(?:ág\.?|age)?\s*)?\d{1,4}\s*$',
    caseSensitive: false,
  );

  // Structural heading patterns for PDFs without embedded bookmarks.
  static final _majorHeadingRe = RegExp(
    r'^(?:CAP[IÍ]TULO|CHAPTER|PARTE|PART|LIBRO|BOOK|UNIDAD|UNIT|TEMA|M[ÓO]DULO|MODULE|LECCI[ÓO]N|LESSON)\s+(?:[IVXLCDM]+|\d+)(?:[\s:.\-–—]+.+)?$',
    caseSensitive: false,
  );
  static final _subHeadingRe = RegExp(
    r'^(?:SECCI[ÓO]N|SECTION|APARTADO|SUBCAP[IÍ]TULO)\s+(?:\d+(?:\.\d+)*|[IVXLCDM]+)(?:[\s:.\-–—]+.+)?$',
    caseSensitive: false,
  );
  static final _frontBackMatterRe = RegExp(
    r'^(?:PR[ÓO]LOGO|PREFACIO|INTRODUCCI[ÓO]N|RESUMEN|SUMARIO|CONCLUSI[ÓO]N|CONCLUSIONES|EP[IÍ]LOGO|AP[ÉE]NDICE(?:\s+[A-Z0-9]+)?|BIBLIOGRAF[IÍ]A|REFERENCIAS|GLOSARIO|AGRADECIMIENTOS|PROLOGUE|PREFACE|INTRODUCTION|ABSTRACT|SUMMARY|CONCLUSION|CONCLUSIONS|EPILOGUE|APPENDIX(?:\s+[A-Z0-9]+)?|BIBLIOGRAPHY|REFERENCES|GLOSSARY|ACKNOWLEDGMENTS?)(?:[\s:.\-–—]+.{0,45})?$',
    caseSensitive: false,
  );
  static final _numberedHeadingRe = RegExp(
    r'^(\d{1,2}(?:\.\d{1,2}){0,2})[\.)]?\s+([A-ZÁÉÍÓÚÜÑ][^\n]{2,85})$',
  );
  static final _romanHeadingRe = RegExp(
    r'^([IVXLCDM]{1,5})\.\s+([A-ZÁÉÍÓÚÜÑ][^\n]{2,80})$',
  );
  static final _tocLeaderRe = RegExp(r'\.{3,}\s*\d+\s*$');

  static final _manifestCache = <String, LocalPdfManifest>{};

  static void clearCacheForPath(String pdfPath) {
    _manifestCache.removeWhere((k, _) => k.startsWith('$pdfPath|'));
  }

  /// Extracts text and hierarchical Table of Contents from [pdfFile] locally
  /// inside a background [Isolate], caching the manifest in memory for instant
  /// section jumps without re-parsing the PDF.
  static Future<LocalPdfManifest> preparePdfFile(
    File pdfFile, {
    String languageOverride = 'auto',
    int chunksPerBatch = 1,
    int maxChunkChars = 220,
  }) async {
    final cacheKey =
        '${pdfFile.path}|$languageOverride|$chunksPerBatch|$maxChunkChars';
    final cached = _manifestCache[cacheKey];
    if (cached != null) return cached;

    final path = pdfFile.path;
    final manifest = await Isolate.run(
      () => _preparePdfFileSync(
        path: path,
        languageOverride: languageOverride,
        chunksPerBatch: chunksPerBatch,
        maxChunkChars: maxChunkChars,
      ),
    );
    _manifestCache[cacheKey] = manifest;
    return manifest;
  }

  static LocalPdfManifest _preparePdfFileSync({
    required String path,
    required String languageOverride,
    required int chunksPerBatch,
    required int maxChunkChars,
  }) {
    final bytes = File(path).readAsBytesSync();
    final document = PdfDocument(inputBytes: bytes);
    try {
      final pageCount = document.pages.count;
      final extractor = PdfTextExtractor(document);
      final rawPages = <String>[];
      final styledPages = <List<PdfStyledLine>>[];

      for (var i = 0; i < pageCount; i++) {
        List<PdfStyledLine> styledLines = const [];
        String pageText = '';
        try {
          final lines = extractor.extractTextLines(
            startPageIndex: i,
            endPageIndex: i,
          );
          if (lines.isNotEmpty) {
            final filteredLines = lines
                .where((ln) => ln.text.replaceAll(RegExp(r'\s+'), ' ').trim().isNotEmpty)
                .toList();
            styledLines = filteredLines
                .map(
                  (ln) => PdfStyledLine(
                    text: ln.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
                    fontSize: ln.fontSize,
                    pageIndex: i,
                  ),
                )
                .toList();
            // Reconstruct real PDF paragraph & heading boundaries using line
            // geometry (vertical gap, first-line indent, and font-size changes)
            // instead of smashing every line on the page together.
            final buf = StringBuffer();
            final bodyLeft = filteredLines.isEmpty
                ? 0.0
                : filteredLines
                      .map((ln) => ln.bounds.left)
                      .reduce((a, b) => a < b ? a : b);
            for (var li = 0; li < filteredLines.length; li++) {
              final cur = filteredLines[li];
              final cleanLine = styledLines[li].text;
              if (li > 0) {
                final prev = filteredLines[li - 1];
                final lineH = prev.bounds.height > 1
                    ? prev.bounds.height
                    : (prev.fontSize > 1 ? prev.fontSize * 1.2 : 12.0);
                final verticalGap = cur.bounds.top - prev.bounds.bottom;
                final fontChanged = (cur.fontSize - prev.fontSize).abs() > 1.2;
                final isIndented =
                    cur.bounds.left - bodyLeft > 8.0 &&
                    (prev.bounds.left - bodyLeft).abs() <= 8.0;
                final prevEndedSentence = RegExp(
                  r'[.!?…:]["”’»)\]]*$',
                ).hasMatch(styledLines[li - 1].text);
                final isParagraphBreak =
                    verticalGap > lineH * 0.55 ||
                    fontChanged ||
                    (isIndented && prevEndedSentence);
                buf.write(isParagraphBreak ? '\n\n' : '\n');
              }
              buf.write(cleanLine);
            }
            pageText = buf.toString();
          }
        } catch (_) {
          // Fall back to plain text extraction below.
        }
        if (pageText.trim().isEmpty) {
          pageText = extractor.extractText(startPageIndex: i, endPageIndex: i);
        }
        rawPages.add(pageText);
        styledPages.add(styledLines);
      }

      // 1. Try recursive embedded PDF bookmarks first.
      final bookmarkToc = <PdfTocItem>[];
      try {
        _collectBookmarks(document.bookmarks, document, 0, bookmarkToc);
      } catch (_) {
        // Bookmarks are optional.
      }

      // 2. If bookmarks are missing or sparse, detect headings via typography + patterns.
      final tocItems = bookmarkToc.length >= 2
          ? bookmarkToc
          : detectHeadingsFromStyledLines(styledPages);

      return preparePagesToManifest(
        rawPages: rawPages,
        tocItems: tocItems,
        languageOverride: languageOverride,
        chunksPerBatch: chunksPerBatch,
        maxChunkChars: maxChunkChars,
      );
    } finally {
      document.dispose();
    }
  }

  static void _collectBookmarks(
    PdfBookmarkBase parent,
    PdfDocument document,
    int level,
    List<PdfTocItem> out,
  ) {
    final pageCount = document.pages.count;
    for (var i = 0; i < parent.count; i++) {
      final bm = parent[i];
      final title = bm.title.replaceAll(RegExp(r'\s+'), ' ').trim();
      final destPage = bm.destination?.page;
      if (title.isNotEmpty && destPage != null) {
        final pageIdx = document.pages.indexOf(destPage);
        if (pageIdx >= 0 && pageIdx < pageCount) {
          out.add(
            PdfTocItem(
              title: title,
              pageIndex: pageIdx,
              level: level.clamp(0, 2),
              source: 'bookmarks',
            ),
          );
        }
      }
      if (bm.count > 0 && level < 2) {
        _collectBookmarks(bm, document, level + 1, out);
      }
    }
  }

  /// Detects hierarchical headings from styled PDF lines (font size + structural regexes).
  static List<PdfTocItem> detectHeadingsFromStyledLines(
    List<List<PdfStyledLine>> styledPages,
  ) {
    if (styledPages.isEmpty) return const [];

    // Compute median body font size from normal prose lines (>= 20 chars).
    final bodySizes = <double>[];
    final firstCounts = <String, int>{};
    final lastCounts = <String, int>{};

    for (final page in styledPages) {
      if (page.isNotEmpty) {
        firstCounts[page.first.text] = (firstCounts[page.first.text] ?? 0) + 1;
        lastCounts[page.last.text] = (lastCounts[page.last.text] ?? 0) + 1;
      }
      for (final ln in page) {
        if (ln.text.length >= 20 && ln.fontSize > 0) {
          bodySizes.add(ln.fontSize);
        }
      }
    }

    double medianFont = 0;
    if (bodySizes.isNotEmpty) {
      bodySizes.sort();
      medianFont = bodySizes[bodySizes.length ~/ 2];
    }

    final minRepeat = (styledPages.length * 0.4).floor().clamp(2, styledPages.length);
    final repeatedEdges = <String>{
      for (final e in firstCounts.entries)
        if (styledPages.length >= 3 && e.value >= minRepeat) e.key,
      for (final e in lastCounts.entries)
        if (styledPages.length >= 3 && e.value >= minRepeat) e.key,
    };

    final detected = <PdfTocItem>[];
    final seenTitles = <String>{};

    for (var pageIdx = 0; pageIdx < styledPages.length; pageIdx++) {
      final pageLines = styledPages[pageIdx];
      final pageCandidates = <(PdfTocItem, double)>[];

      var i = 0;
      while (i < pageLines.length) {
        final ln = pageLines[i];
        final text = ln.text.trim();
        if (text.length < 3 ||
            text.length > 110 ||
            repeatedEdges.contains(text) ||
            _pageNumberRe.hasMatch(text) ||
            _tocLeaderRe.hasMatch(text)) {
          i++;
          continue;
        }

        final patternLevel = _matchHeadingPatternLevel(text);
        int? level = patternLevel;
        double score = patternLevel != null ? (3.0 - patternLevel) : 0.0;

        if (medianFont > 0 && ln.fontSize > 0) {
          final ratio = ln.fontSize / medianFont;
          if (ratio >= 1.24 && !text.endsWith(',') && !text.endsWith(';')) {
            level = level ?? 0;
            score += ratio * 2.0;
          } else if (ratio >= 1.12 &&
              text.length <= 85 &&
              !text.endsWith(',') &&
              !text.endsWith(';') &&
              !text.endsWith('.')) {
            if (_looksLikeTitleLine(text)) {
              level = level ?? 1;
              score += ratio;
            }
          }
        }

        if (level != null) {
          var combinedTitle = text;
          // Merge a wrapped subtitle line directly below with matching font size.
          if (i + 1 < pageLines.length) {
            final next = pageLines[i + 1];
            final sameFont = (next.fontSize - ln.fontSize).abs() <= 0.6;
            if (sameFont &&
                next.text.length >= 3 &&
                next.text.length <= 75 &&
                !repeatedEdges.contains(next.text) &&
                !_pageNumberRe.hasMatch(next.text) &&
                !_tocLeaderRe.hasMatch(next.text) &&
                _matchHeadingPatternLevel(next.text) == null &&
                (combinedTitle.length + next.text.length <= 105) &&
                (_majorHeadingRe.hasMatch(combinedTitle) ||
                    (medianFont > 0 && ln.fontSize / medianFont >= 1.24))) {
              final sep = combinedTitle.endsWith(':') ||
                      combinedTitle.endsWith('-') ||
                      combinedTitle.endsWith('—')
                  ? ' '
                  : ': ';
              combinedTitle = '$combinedTitle$sep${next.text}';
              i++;
            }
          }

          final normKey = '${combinedTitle.toLowerCase()}@$pageIdx';
          if (seenTitles.add(normKey)) {
            pageCandidates.add((
              PdfTocItem(
                title: combinedTitle,
                pageIndex: pageIdx,
                level: level.clamp(0, 2),
                source: 'headings',
              ),
              score,
            ));
          }
        }
        i++;
      }

      // Keep at most 3 strongest headings per page to avoid noisy slides/lists.
      if (pageCandidates.length > 3) {
        pageCandidates.sort((a, b) => b.$2.compareTo(a.$2));
        final top = pageCandidates.take(3).map((e) => e.$1).toList();
        detected.addAll(top);
      } else {
        detected.addAll(pageCandidates.map((e) => e.$1));
      }
    }

    return detected;
  }

  /// Detects headings from plain page text when styled line info is unavailable.
  static List<PdfTocItem> detectHeadingsFromPlainPages(List<String> pages) {
    final detected = <PdfTocItem>[];
    final seen = <String>{};
    for (var pageIdx = 0; pageIdx < pages.length; pageIdx++) {
      final lines = pages[pageIdx]
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      var addedOnPage = 0;
      for (final line in lines) {
        if (addedOnPage >= 3) break;
        if (line.length < 3 ||
            line.length > 100 ||
            _pageNumberRe.hasMatch(line) ||
            _tocLeaderRe.hasMatch(line)) {
          continue;
        }
        final level = _matchHeadingPatternLevel(line);
        if (level != null && seen.add('${line.toLowerCase()}@$pageIdx')) {
          detected.add(
            PdfTocItem(
              title: line,
              pageIndex: pageIdx,
              level: level,
              source: 'headings',
            ),
          );
          addedOnPage++;
        }
      }
    }
    return detected;
  }

  static int? _matchHeadingPatternLevel(String line) {
    final trimmed = line.trim();
    if (_majorHeadingRe.hasMatch(trimmed)) return 0;
    if (_subHeadingRe.hasMatch(trimmed)) return 1;
    if (trimmed.length <= 60 && _frontBackMatterRe.hasMatch(trimmed)) return 0;

    final numMatch = _numberedHeadingRe.firstMatch(trimmed);
    if (numMatch != null) {
      final numPart = numMatch.group(1)!;
      final rest = numMatch.group(2)!;
      // Avoid matching sentences that happen to start with a number.
      if (rest.endsWith('.') && rest.length > 55) return null;
      final dots = '.'.allMatches(numPart).length;
      return dots.clamp(0, 2);
    }

    if (_romanHeadingRe.hasMatch(trimmed) && !trimmed.endsWith('.')) {
      return 0;
    }

    return null;
  }

  static bool _looksLikeTitleLine(String text) {
    if (text.length < 3 || text.length > 85) return false;
    final letters = text.replaceAll(RegExp(r'[^A-Za-zÁÉÍÓÚáéíóúÜüÑñ]'), '');
    if (letters.length < 3) return false;
    // ALL CAPS heading
    if (letters == letters.toUpperCase()) return true;
    // Starts with uppercase and does not have sentence-ending punctuation
    final firstChar = text[0];
    return firstChar == firstChar.toUpperCase() &&
        firstChar != firstChar.toLowerCase();
  }

  /// Pure function converting raw page strings into cleaned chapters, TOC, and batches.
  static LocalPdfManifest preparePagesToManifest({
    required List<String> rawPages,
    List<(String, int)> tocEntries = const [],
    List<PdfTocItem> tocItems = const [],
    String languageOverride = 'auto',
    int chunksPerBatch = 4,
    int maxChunkChars = 320,
  }) {
    final stripped = stripRepeatedHeadersFooters(rawPages);
    final cleanedPages = stripped.map(cleanTextForTts).toList();

    final totalChars = cleanedPages.fold<int>(0, (sum, p) => sum + p.length);
    final avgChars = totalChars / (cleanedPages.isEmpty ? 1 : cleanedPages.length);
    if (totalChars < 60 || (cleanedPages.length >= 3 && avgChars < 25)) {
      throw ScannedPdfException(
        'Este PDF parece ser escaneado o solo imágenes '
        '(promedio ${avgChars.toStringAsFixed(1)} caracteres/página). Se requiere OCR.',
      );
    }

    final detectedLang =
        (languageOverride.isNotEmpty && languageOverride != 'auto')
            ? languageOverride
            : detectLanguageSimple(cleanedPages.take(5).join('\n'));

    final healedPages = cleanedPages
        .map((p) => healKerningSplitWords(p, language: detectedLang))
        .toList();

    final effectiveToc = <PdfTocItem>[
      ...tocItems,
      for (final (title, pageIdx) in tocEntries)
        PdfTocItem(title: title, pageIndex: pageIdx, level: 0, source: 'bookmarks'),
    ];
    final resolvedToc = effectiveToc.isNotEmpty
        ? effectiveToc
        : detectHeadingsFromPlainPages(stripped);

    final chapters = _buildChapters(healedPages, resolvedToc);
    final batches = <LocalBatch>[];
    final builtToc = <TocEntry>[];
    var globalChunkIdx = 0;
    var batchIdx = 0;

    for (var chapIdx = 0; chapIdx < chapters.length; chapIdx++) {
      final chap = chapters[chapIdx];
      final bridgedSegments = mergePageBreakSentences(chap.pageSegments);
      final chapChunks = <LocalTextChunk>[];
      for (final seg in bridgedSegments) {
        final chunkTexts = splitIntoTtsChunks(
          seg.text,
          maxChars: maxChunkChars,
        );
        for (final text in chunkTexts) {
          chapChunks.add(
            LocalTextChunk(
              chunkIndex: globalChunkIdx++,
              chapterIndex: chapIdx,
              text: text,
              pageNumber: seg.pageNumber,
            ),
          );
        }
      }
      if (chapChunks.isEmpty) continue;

      final startBatch = batchIdx;
      for (var i = 0; i < chapChunks.length; i += chunksPerBatch) {
        final end = (i + chunksPerBatch).clamp(0, chapChunks.length);
        final sub = chapChunks.sublist(i, end);
        batches.add(
          LocalBatch(
            batchIndex: batchIdx++,
            chapterIndex: chapIdx,
            chapterTitle: chap.title,
            chunks: sub,
            pageNumber: sub.first.pageNumber,
          ),
        );
      }
      final endBatch = batchIdx - 1;

      builtToc.add(
        TocEntry(
          title: chap.title,
          level: chap.level,
          pageNumber: chap.pageIndex + 1,
          startBatchIndex: startBatch,
          endBatchIndex: endBatch,
          source: chap.source,
        ),
      );
    }

    return LocalPdfManifest(
      language: detectedLang,
      pageCount: cleanedPages.length,
      totalChars: totalChars,
      batches: batches,
      tocEntries: builtToc,
    );
  }

  static List<String> stripRepeatedHeadersFooters(
    List<String> pages, {
    double threshold = 0.4,
  }) {
    if (pages.length < 3) {
      return pages.map((page) {
        return page
            .split('\n')
            .where((ln) => ln.trim().isEmpty || !_pageNumberRe.hasMatch(ln))
            .join('\n');
      }).toList();
    }

    final firstCounts = <String, int>{};
    final lastCounts = <String, int>{};
    final rawSplitPages = <List<String>>[];

    for (final page in pages) {
      final rawLines = page.split('\n').map((l) => l.trim()).toList();
      rawSplitPages.add(rawLines);
      final nonEmpty = rawLines.where((l) => l.isNotEmpty).toList();
      if (nonEmpty.isNotEmpty) {
        firstCounts[nonEmpty.first] = (firstCounts[nonEmpty.first] ?? 0) + 1;
        lastCounts[nonEmpty.last] = (lastCounts[nonEmpty.last] ?? 0) + 1;
      }
    }

    final minCount = (pages.length * threshold).floor().clamp(2, pages.length);
    final headers = firstCounts.entries
        .where((e) => e.value >= minCount && e.key.length <= 120)
        .map((e) => e.key)
        .toSet();
    final footers = lastCounts.entries
        .where((e) => e.value >= minCount && e.key.length <= 120)
        .map((e) => e.key)
        .toSet();

    return rawSplitPages.map((rawLines) {
      // Trim leading/trailing empty lines only to locate the first/last text line,
      // while preserving all internal empty lines (\n\n paragraph & heading breaks!).
      var start = 0;
      while (start < rawLines.length && rawLines[start].isEmpty) {
        start++;
      }
      var end = rawLines.length;
      while (end > start && rawLines[end - 1].isEmpty) {
        end--;
      }
      if (end > start && headers.contains(rawLines[start])) start++;
      if (end > start && footers.contains(rawLines[end - 1])) end--;
      return rawLines
          .sublist(start, end)
          .where((ln) => ln.isEmpty || !_pageNumberRe.hasMatch(ln))
          .join('\n');
    }).toList();
  }

  static String cleanTextForTts(String text) {
    if (text.isEmpty) return '';
    var cleaned = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    cleaned = cleaned.replaceAllMapped(
      _hyphenBreakRe,
      (m) => '${m.group(1)}${m.group(2)}',
    );
    cleaned = cleaned.replaceAll(RegExp(r'\n{2,}'), '\n\n');

    final rawParagraphs = <String>[];
    for (final para in cleaned.split('\n\n')) {
      var joined = para.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();
      if (joined.isEmpty) continue;
      joined = joined.replaceAll(_urlRe, '');
      joined = joined.replaceAll(_citationRe, '');
      joined = joined.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
      if (joined.isNotEmpty) rawParagraphs.add(joined);
    }

    // Invariant: merge false paragraph breaks where a PDF column/blank-line split
    // occurred mid-sentence (no terminal punctuation + lowercase continuation).
    final paragraphs = <String>[];
    for (final para in rawParagraphs) {
      if (paragraphs.isNotEmpty) {
        final prev = paragraphs.last;
        final prevEndsTerminally = RegExp(
          r'[.!?…:]["”’»)\]]*$',
        ).hasMatch(prev);
        final startsContinuation = RegExp(
          r'^[a-záéíóúüñ,;)\]]',
        ).hasMatch(para);
        if (!prevEndsTerminally && startsContinuation) {
          paragraphs[paragraphs.length - 1] = '$prev $para';
          continue;
        }
      }
      paragraphs.add(para);
    }
    return paragraphs.join('\n\n');
  }

  static const Set<String> _commonFunctionWords = {
    'a', 'an', 'and', 'are', 'as', 'at', 'be', 'by', 'for', 'from', 'has',
    'have', 'in', 'is', 'it', 'of', 'on', 'or', 'that', 'the', 'to', 'was',
    'were', 'with',
    'al', 'con', 'de', 'del', 'el', 'en', 'es', 'la', 'las', 'lo', 'los',
    'no', 'o', 'para', 'por', 'que', 'se', 'su', 'un', 'una', 'y',
  };

  /// Repairs PDF kerning/drop-cap splits where Syncfusion inserts a space
  /// immediately after an overhanging capital letter (e.g. `Y ang` -> `Yang`,
  /// `Y e W enjie` -> `Ye Wenjie`, `T he` -> `The`).
  static String healKerningSplitWords(String text, {String language = 'en'}) {
    if (text.isEmpty) return text;
    final isEn = language.toLowerCase().startsWith('en');

    // Letters that are never standalone 1-letter words in English or Spanish.
    // In English, Y/O/E/U are also not standalone 1-letter words.
    final pattern = isEn
        ? RegExp(r'\b([B-HJ-Z])\s+([a-z]{1,})\b')
        : RegExp(r'\b([B-DF-HJ-NP-TV-XZ])\s+([a-z]{2,})\b');

    var healed = text;
    if (isEn) {
      // Heal PDF kerning spaces around apostrophes in English contractions & possessives:
      // e.g. "that' s" / "that’ s" / "that 's" -> "that's", "don’ t" -> "don't", "you’ re" -> "you're".
      healed = healed.replaceAllMapped(
        RegExp(
          r"([A-Za-z]+)\s*['’‘]\s+(s|t|re|ve|ll|d|m)\b",
          caseSensitive: false,
        ),
        (m) => "${m.group(1)}'${m.group(2)}",
      );
      healed = healed.replaceAllMapped(
        RegExp(
          r"([A-Za-z]+)\s+['’‘](s|t|re|ve|ll|d|m)\b",
          caseSensitive: false,
        ),
        (m) => "${m.group(1)}'${m.group(2)}",
      );
    }

    healed = healed.replaceAllMapped(pattern, (m) {
      final cap = m.group(1)!;
      final tail = m.group(2)!;
      // Preserve patterns like "Section B and" or "Appendix C of"
      if (tail.length >= 2 && _commonFunctionWords.contains(tail)) {
        // Exception: "T he" -> "The" or "W as" -> "Was" or "H as" -> "Has"
        final mergedLower = '${cap.toLowerCase()}$tail';
        const knownCommonMerged = {
          'the', 'this', 'that', 'they', 'them', 'then', 'there', 'their',
          'was', 'were', 'with', 'when', 'what', 'where', 'which', 'while',
          'who', 'why', 'has', 'had', 'have', 'her', 'his', 'him', 'for',
          'from', 'not', 'nor', 'but', 'can', 'may', 'del', 'con', 'por',
          'para', 'que', 'los', 'las',
        };
        if (knownCommonMerged.contains(mergedLower)) {
          return '$cap$tail';
        }
        return m.group(0)!;
      }
      return '$cap$tail';
    });

    if (isEn) {
      // Also heal common English drop-cap/kerning splits starting with A or I
      // only when the tail is unambiguously a non-word fragment.
      healed = healed.replaceAllMapped(
        RegExp(r'\b(A)\s+(nd|fter|lso|bout|ll|gain|lways|round|cross|lthough)\b'),
        (m) => '${m.group(1)}${m.group(2)}',
      );
      healed = healed.replaceAllMapped(
        RegExp(r'\b(I)\s+(n|t|f|s|nto|ts|nstead|ndeed)\b'),
        (m) => '${m.group(1)}${m.group(2)}',
      );
    }

    return healed;
  }

  /// Bridges sentences that were split mid-thought across consecutive PDF page
  /// breaks inside a chapter. The trailing incomplete clause from page N is
  /// completed with the opening clause of page N+1 (keeping `pageNumber`
  /// anchored to page N where the sentence started).
  static List<({int pageNumber, String text})> mergePageBreakSentences(
    List<({int pageNumber, String text})> segments,
  ) {
    if (segments.length <= 1) return segments;
    final out = <({int pageNumber, String text})>[segments.first];

    for (var i = 1; i < segments.length; i++) {
      final prev = out.last;
      final next = segments[i];
      final prevText = prev.text.trimRight();
      final nextText = next.text.trimLeft();
      if (prevText.isEmpty || nextText.isEmpty) {
        out.add(next);
        continue;
      }

      final endsTerminally = RegExp(
        r'[.!?…:]["”’»)\]]*$',
      ).hasMatch(prevText);
      final startsContinuation = RegExp(
        r'^[a-záéíóúüñ,;)\]]',
      ).hasMatch(nextText);

      if (!endsTerminally && startsContinuation) {
        // Pull only the first sentence fragment from nextText onto prevText so
        // the rest of nextText stays anchored to next.pageNumber.
        final nextSentences = splitIntoSentences(nextText);
        if (nextSentences.isNotEmpty) {
          final continuation = nextSentences.first;
          final remainder = nextSentences.length > 1
              ? nextSentences.sublist(1).join(' ').trim()
              : '';
          out[out.length - 1] = (
            pageNumber: prev.pageNumber,
            text: '$prevText $continuation',
          );
          if (remainder.isNotEmpty) {
            out.add((pageNumber: next.pageNumber, text: remainder));
          }
          continue;
        }
      }
      out.add(next);
    }
    return out;
  }

  /// Abbreviation-, initial-, decimal-, and dialogue-quote-aware sentence
  /// splitter (`v2-abbrev-quotes-pagebridge`).
  static List<String> splitIntoSentences(String paragraph) {
    final text = paragraph.trim();
    if (text.isEmpty) return const [];

    final sentences = <String>[];
    var start = 0;
    final len = text.length;

    bool isClosingWrapper(String ch) =>
        ch == '"' ||
        ch == '”' ||
        ch == '’' ||
        ch == '»' ||
        ch == ')' ||
        ch == ']';

    bool isOpeningStarter(String ch) => RegExp(
      r'[A-ZÁÉÍÓÚÜÑ0-9"“«¿¡(\[]',
    ).hasMatch(ch);

    var i = 0;
    var inDoubleQuote = false;
    var parenDepth = 0;
    while (i < len) {
      final ch = text[i];
      if (ch == '"') {
        inDoubleQuote = !inDoubleQuote;
      } else if (ch == '“' || ch == '«') {
        inDoubleQuote = true;
      } else if (ch == '”' || ch == '»') {
        inDoubleQuote = false;
      } else if (ch == '(') {
        parenDepth++;
      } else if (ch == ')' && parenDepth > 0) {
        parenDepth--;
      }

      if (ch == '.' || ch == '!' || ch == '?' || ch == '…') {
        // Consume ellipsis "..." or repeated "?!".
        var endPunct = i;
        while (endPunct + 1 < len &&
            (text[endPunct + 1] == '.' ||
                text[endPunct + 1] == '!' ||
                text[endPunct + 1] == '?' ||
                text[endPunct + 1] == '…')) {
          endPunct++;
        }

        // Skip decimals / version numbers like 3.14 or v0.8.0.
        if (ch == '.' &&
            i > 0 &&
            endPunct + 1 < len &&
            RegExp(r'\d').hasMatch(text[i - 1]) &&
            RegExp(r'\d').hasMatch(text[endPunct + 1])) {
          i = endPunct + 1;
          continue;
        }

        // Include any immediately following closing quotes/parentheses,
        // updating quote/paren state as we consume them.
        var boundary = endPunct + 1;
        while (boundary < len && isClosingWrapper(text[boundary])) {
          final w = text[boundary];
          if (w == '"') {
            inDoubleQuote = !inDoubleQuote;
          } else if (w == '”' || w == '»') {
            inDoubleQuote = false;
          } else if (w == ')' && parenDepth > 0) {
            parenDepth--;
          }
          boundary++;
        }

        // Invariant: never split inside an open quote or parenthetical unless
        // the current span is already long (> 200 chars) so dialogue like
        // `She said, "Wait! Stop!" and ran.` stays intact.
        if ((inDoubleQuote || parenDepth > 0) && (boundary - start) < 200) {
          i = boundary;
          continue;
        }

        // Must be followed by whitespace (or end of paragraph).
        if (boundary < len && !RegExp(r'\s').hasMatch(text[boundary])) {
          i = boundary;
          continue;
        }

        // Skip whitespace to peek at the next token.
        var nextNonSpace = boundary;
        while (nextNonSpace < len &&
            RegExp(r'\s').hasMatch(text[nextNonSpace])) {
          nextNonSpace++;
        }

        if (nextNonSpace >= len) {
          i = nextNonSpace;
          continue;
        }

        // If a closing quote was immediately followed by a lowercase dialogue
        // tag (e.g. `"Wait!" she whispered.`), keep the tag attached to the quote.
        final closedQuote =
            boundary > endPunct + 1 &&
            RegExp(r'["”»]$').hasMatch(text.substring(endPunct + 1, boundary));
        if (closedQuote &&
            RegExp(r'^[a-záéíóúüñ]').hasMatch(text[nextNonSpace])) {
          i = nextNonSpace;
          continue;
        }

        // Check if period belongs to a known abbreviation or single-letter initial.
        if (ch == '.' && endPunct == i) {
          final prefix = text.substring(start, i);
          final wordMatch = RegExp(
            r'([A-Za-zÁÉÍÓÚáéíóúÜüÑñ.]+)$',
          ).firstMatch(prefix);
          if (wordMatch != null) {
            final rawWord = wordMatch.group(1)!;
            final lowerWord = rawWord.toLowerCase();
            final strippedDots = lowerWord.replaceAll('.', '');
            final isSingleInitial =
                rawWord.length == 1 && RegExp(r'[A-ZÁÉÍÓÚÜÑ]').hasMatch(rawWord);
            if (isSingleInitial ||
                _nonTerminalAbbreviations.contains(lowerWord) ||
                _nonTerminalAbbreviations.contains(strippedDots)) {
              i = nextNonSpace;
              continue;
            }
          }
        }

        // Split if next token looks like a new sentence starter (or after ! / ? / …).
        final strongTerminal = ch == '!' || ch == '?' || ch == '…';
        if (strongTerminal || isOpeningStarter(text[nextNonSpace])) {
          final slice = text.substring(start, boundary).trim();
          if (slice.isNotEmpty) sentences.add(slice);
          start = nextNonSpace;
          i = nextNonSpace;
          continue;
        }
      }
      i++;
    }

    final tail = text.substring(start).trim();
    if (tail.isNotEmpty) sentences.add(tail);
    return sentences;
  }

  /// Cohesion-maximizing, anti-leftover, punctuation-aware chunker
  /// (`v3-cohesive-punctuation`).
  ///
  /// Uses exact per-paragraph dynamic programming over sentence units so every
  /// chunk ends on strong punctuation whenever possible, avoids tiny leftover
  /// orphan stubs, and balances chunk lengths cleanly within [maxChars].
  static List<String> splitIntoTtsChunks(
    String text, {
    int maxChars = 320,
    int minChars = 90,
  }) {
    if (text.trim().isEmpty) return const [];
    final chunks = <String>[];

    for (final paragraph in text.split('\n\n')) {
      final para = paragraph.trim();
      if (para.isEmpty) continue;
      final rawSentences = splitIntoSentences(para);
      if (rawSentences.isEmpty) continue;

      // Expand any sentence exceeding maxChars using punctuation-ranked
      // balanced clause splitting (never chopping mid-word).
      final units = <String>[];
      for (final raw in rawSentences) {
        final s = raw.trim();
        if (s.isEmpty) continue;
        if (s.length > maxChars) {
          units.addAll(_splitLongSentence(s, maxChars, minChars: minChars));
        } else {
          units.add(s);
        }
      }
      if (units.isEmpty) continue;

      chunks.addAll(
        _partitionCohesively(units, maxChars: maxChars, minChars: minChars),
      );
    }

    return chunks;
  }

  /// Exact DP partitioner over a paragraph's [units] that:
  /// 1. Maximizes cohesion (keeps related sentences together & prefers ending
  ///    chunks on terminal punctuation `. ! ? …`).
  /// 2. Eliminates leftover orphan stubs (`len < minChars`) by balancing chunk
  ///    sizes across the paragraph.
  static List<String> _partitionCohesively(
    List<String> units, {
    required int maxChars,
    required int minChars,
  }) {
    final n = units.length;
    if (n == 1) return units;

    final totalLen =
        units.fold<int>(0, (sum, u) => sum + u.length) + (n - 1);
    if (totalLen <= maxChars) {
      return [units.join(' ')];
    }

    // Ideal balanced length per chunk for this paragraph.
    final effectiveMin = minChars.clamp(20, (maxChars ~/ 2).clamp(20, maxChars));
    final minChunkCount = (totalLen / maxChars).ceil().clamp(1, n);
    final idealLen = (totalLen / minChunkCount).clamp(
      effectiveMin.toDouble(),
      maxChars.toDouble(),
    );
    // Allow slight overflow (+28 chars) only when needed to absorb a tiny stub.
    final softMax = maxChars + 28;

    final dp = List<double>.filled(n + 1, double.infinity);
    final nextBreak = List<int>.filled(n + 1, n);
    dp[n] = 0.0;

    final terminalEndRe = RegExp(r'[.!?…]["”’»)\]]*$');
    final clauseEndRe = RegExp(r'[;:—–,]["”’»)\]]*$');

    for (var i = n - 1; i >= 0; i--) {
      var spanLen = 0;
      for (var j = i; j < n; j++) {
        spanLen += units[j].length + (j > i ? 1 : 0);
        if (j > i && spanLen > softMax) break;

        // Hard limit: only exceed maxChars to absorb a short trailing unit.
        if (j > i && spanLen > maxChars && units[j].length > effectiveMin) {
          break;
        }

        final diff = spanLen - idealLen;
        var cost = diff * diff;

        // Heavy anti-leftover penalty for tiny chunks (< effectiveMin).
        if (spanLen < effectiveMin && n > 1) {
          final shortfall = effectiveMin - spanLen;
          cost += shortfall * shortfall * 6.0;
        }

        // Mild penalty for using the soft overflow buffer.
        if (spanLen > maxChars) {
          final over = spanLen - maxChars;
          cost += over * over * 3.0;
        }

        // Cohesion reward: strongly prefer ending a chunk on terminal
        // punctuation (. ! ? …) over mid-sentence clause punctuation.
        final endUnit = units[j];
        if (terminalEndRe.hasMatch(endUnit)) {
          cost -= 900.0;
        } else if (clauseEndRe.hasMatch(endUnit)) {
          cost -= 250.0;
        } else {
          cost += 600.0;
        }

        final totalCost = cost + dp[j + 1];
        if (totalCost < dp[i]) {
          dp[i] = totalCost;
          nextBreak[i] = j + 1;
        }
      }
    }

    final result = <String>[];
    var cursor = 0;
    while (cursor < n) {
      final end = nextBreak[cursor].clamp(cursor + 1, n);
      result.add(units.sublist(cursor, end).join(' '));
      cursor = end;
    }
    return result;
  }

  /// Splits an over-long sentence into balanced, punctuation-aligned clauses
  /// without ever chopping a word in half or leaving a tiny trailing leftover.
  static List<String> _splitLongSentence(
    String sentence,
    int maxChars, {
    int minChars = 90,
  }) {
    final text = sentence.trim();
    if (text.length <= maxChars) return [text];

    final parts = <String>[];
    var remaining = text;
    final minTail = (minChars * 0.6).round().clamp(35, maxChars ~/ 2);

    while (remaining.length > maxChars) {
      final neededChunks = (remaining.length / maxChars).ceil().clamp(2, 50);
      final ideal = (remaining.length / neededChunks).round().clamp(
        minTail,
        maxChars,
      );
      final maxCut = (remaining.length - minTail).clamp(minTail, maxChars);
      final window = remaining.substring(0, maxCut.clamp(1, remaining.length));

      int bestScoredCut() {
        var bestPos = -1;
        var bestScore = double.infinity;

        void evalDelimiters(List<String> delims, double punctPenalty) {
          for (final d in delims) {
            var from = (minTail * 0.6).round().clamp(1, window.length);
            while (from < window.length) {
              final idx = window.indexOf(d, from);
              if (idx < 0) break;
              final cutPos = idx + d.length;
              final tailLen = remaining.length - cutPos;
              if (cutPos >= 20 && tailLen >= 20) {
                final balancePenalty = (cutPos - ideal).abs().toDouble();
                final leftoverPenalty = tailLen < minTail
                    ? (minTail - tailLen) * 5.0
                    : 0.0;
                final score = punctPenalty + balancePenalty + leftoverPenalty;
                if (score < bestScore) {
                  bestScore = score;
                  bestPos = cutPos;
                }
              }
              from = idx + 1;
            }
          }
        }

        // Rank punctuation marks by linguistic cohesion:
        // Tier 1: strong clause breaks (; — – :)
        evalDelimiters(const ['; ', ' — ', ' – ', ': '], 0.0);
        // Tier 2: comma breaks (, )
        evalDelimiters(const [', '], 22.0);
        // Tier 3: coordinating/subordinating conjunctions (EN + ES)
        evalDelimiters(const [
          ' and ', ' but ', ' because ', ' while ', ' although ', ' which ',
          ' pero ', ' aunque ', ' porque ', ' mientras ', ' donde ', ' cuando ',
        ], 55.0);
        // Tier 4: plain whitespace fallback (never mid-word)
        evalDelimiters(const [' '], 120.0);

        return bestPos;
      }

      var cut = bestScoredCut();
      if (cut < 1) {
        // Invariant: NEVER chop a word in half.
        final prevSpace = window.lastIndexOf(' ');
        final nextSpace = remaining.indexOf(' ', maxChars);
        if (prevSpace > 0) {
          cut = prevSpace + 1;
        } else if (nextSpace > 0) {
          cut = nextSpace + 1;
        } else {
          break;
        }
      }

      parts.add(remaining.substring(0, cut).trim());
      remaining = remaining.substring(cut).trim();
    }
    if (remaining.isNotEmpty) parts.add(remaining);
    return parts;
  }

  /// Surgically replaces ONLY [chapterIndex]'s batches with [replacementChapterBatches],
  /// preserving every other chapter's existing audio, timings, and `done` status
  /// untouched, re-indexing `batchIndex` sequentially, and returning updated TOC ranges.
  static ({
    List<AudioBatchRecord> batches,
    List<TocEntry> tocEntries,
    List<String> staleAudioPaths,
    int chapterStartBatchIndex,
  }) spliceChapterBatches({
    required String bookId,
    required List<AudioBatchRecord> existingBatches,
    required List<TocEntry> existingToc,
    required int chapterIndex,
    required List<LocalBatch> replacementChapterBatches,
  }) {
    final before = <AudioBatchRecord>[];
    final stalePaths = <String>[];
    final after = <AudioBatchRecord>[];
    var sawTarget = false;

    for (final b in existingBatches) {
      if (b.chapterIndex == chapterIndex) {
        sawTarget = true;
        if (b.localAudioPath != null && b.localAudioPath!.isNotEmpty) {
          stalePaths.add(b.localAudioPath!);
        }
      } else if (!sawTarget && b.chapterIndex < chapterIndex) {
        before.add(b);
      } else {
        after.add(b);
      }
    }

    final chapterStart = before.length;
    final spliced = <AudioBatchRecord>[];
    var nextIdx = 0;

    for (final b in before) {
      spliced.add(b.copyWith(batchIndex: nextIdx++));
    }
    for (final lb in replacementChapterBatches) {
      spliced.add(
        AudioBatchRecord(
          bookId: bookId,
          batchIndex: nextIdx++,
          chapterIndex: chapterIndex,
          chapterTitle: lb.chapterTitle,
          previewText: lb.chunks.map((c) => c.text).join(' '),
          status: 'pending',
          pageNumber: lb.pageNumber,
          slicingVersion: slicingVersion,
        ),
      );
    }
    for (final b in after) {
      spliced.add(b.copyWith(batchIndex: nextIdx++));
    }

    // Recompute chapter -> (minBatchIndex, maxBatchIndex) so TOC ranges stay exact.
    final chapRanges = <int, (int start, int end)>{};
    for (final b in spliced) {
      final cur = chapRanges[b.chapterIndex];
      if (cur == null) {
        chapRanges[b.chapterIndex] = (b.batchIndex, b.batchIndex);
      } else {
        chapRanges[b.chapterIndex] = (
          b.batchIndex < cur.$1 ? b.batchIndex : cur.$1,
          b.batchIndex > cur.$2 ? b.batchIndex : cur.$2,
        );
      }
    }

    final updatedToc = <TocEntry>[];
    for (var i = 0; i < existingToc.length; i++) {
      final entry = existingToc[i];
      final range = chapRanges[i];
      if (range != null) {
        updatedToc.add(
          TocEntry(
            title: entry.title,
            level: entry.level,
            pageNumber: entry.pageNumber,
            startBatchIndex: range.$1,
            endBatchIndex: range.$2,
            source: entry.source,
          ),
        );
      } else {
        updatedToc.add(entry);
      }
    }

    return (
      batches: spliced,
      tocEntries: updatedToc,
      staleAudioPaths: stalePaths,
      chapterStartBatchIndex: chapterStart,
    );
  }

  static String detectLanguageSimple(String sampleText) {
    final lower = ' ${sampleText.toLowerCase()} ';
    const esMarkers = [
      ' de ', ' la ', ' que ', ' el ', ' en ',
      ' los ', ' las ', ' por ', ' para ', ' con ',
    ];
    const enMarkers = [
      ' the ', ' and ', ' of ', ' to ', ' in ',
      ' that ', ' is ', ' for ', ' with ', ' this ',
    ];
    var esScore = 0;
    for (final tok in esMarkers) {
      esScore += tok.allMatches(lower).length;
    }
    var enScore = 0;
    for (final tok in enMarkers) {
      enScore += tok.allMatches(lower).length;
    }
    return esScore >= enScore ? 'es' : 'en';
  }

  static List<_BuiltChapter> _buildChapters(
    List<String> cleanedPages,
    List<PdfTocItem> tocItems,
  ) {
    final totalPages = cleanedPages.length;
    if (totalPages == 0) return const [];

    // Group valid TOC items by pageIndex while preserving document order.
    final valid = tocItems
        .where((e) => e.pageIndex >= 0 && e.pageIndex < totalPages)
        .toList();

    if (valid.isEmpty) {
      const sectionSize = 15;
      final chapters = <_BuiltChapter>[];
      for (var start = 0; start < totalPages; start += sectionSize) {
        final end = (start + sectionSize - 1).clamp(0, totalPages - 1);
        final label = totalPages <= sectionSize
            ? 'Documento completo'
            : 'Sección ${chapters.length + 1} (págs. ${start + 1}-${end + 1})';
        final segments = <({int pageNumber, String text})>[
          for (var pIdx = start; pIdx <= end; pIdx++)
            if (cleanedPages[pIdx].trim().isNotEmpty)
              (pageNumber: pIdx + 1, text: cleanedPages[pIdx]),
        ];
        if (segments.isNotEmpty) {
          chapters.add(
            _BuiltChapter(
              title: label,
              pageSegments: segments,
              pageIndex: start,
              level: 0,
              source: 'pages',
            ),
          );
        }
      }
      return chapters;
    }

    // Sort by pageIndex (stable within same page: lower level first).
    final sorted = List<PdfTocItem>.of(valid)
      ..sort((a, b) {
        final cmp = a.pageIndex.compareTo(b.pageIndex);
        if (cmp != 0) return cmp;
        return a.level.compareTo(b.level);
      });

    // Pick one primary chapter boundary per distinct starting page so audio is never duplicated.
    final distinct = <PdfTocItem>[];
    final seenPages = <int>{};
    for (final item in sorted) {
      if (seenPages.add(item.pageIndex)) {
        distinct.add(item);
      }
    }

    final chapters = <_BuiltChapter>[];
    if (distinct.first.pageIndex > 0) {
      final introSegments = <({int pageNumber, String text})>[
        for (var pIdx = 0; pIdx < distinct.first.pageIndex; pIdx++)
          if (cleanedPages[pIdx].trim().isNotEmpty)
            (pageNumber: pIdx + 1, text: cleanedPages[pIdx]),
      ];
      if (introSegments.isNotEmpty) {
        chapters.add(
          _BuiltChapter(
            title: 'Inicio / Portada',
            pageSegments: introSegments,
            pageIndex: 0,
            level: 0,
            source: distinct.first.source,
          ),
        );
      }
    }
    for (var i = 0; i < distinct.length; i++) {
      final item = distinct[i];
      final startIdx = item.pageIndex;
      final endIdx = i + 1 < distinct.length
          ? distinct[i + 1].pageIndex - 1
          : totalPages - 1;
      if (endIdx < startIdx) continue;
      final segments = <({int pageNumber, String text})>[
        for (var pIdx = startIdx; pIdx <= endIdx; pIdx++)
          if (cleanedPages[pIdx].trim().isNotEmpty)
            (pageNumber: pIdx + 1, text: cleanedPages[pIdx]),
      ];
      if (segments.isNotEmpty) {
        chapters.add(
          _BuiltChapter(
            title: item.title,
            pageSegments: segments,
            pageIndex: startIdx,
            level: item.level,
            source: item.source,
          ),
        );
      }
    }
    return chapters;
  }
}

class _BuiltChapter {
  const _BuiltChapter({
    required this.title,
    required this.pageSegments,
    required this.pageIndex,
    required this.level,
    required this.source,
  });

  final String title;
  final List<({int pageNumber, String text})> pageSegments;
  final int pageIndex;
  final int level;
  final String source;
}
