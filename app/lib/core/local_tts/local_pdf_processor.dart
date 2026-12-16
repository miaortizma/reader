import 'dart:io';

import 'package:syncfusion_flutter_pdf/pdf.dart';

class LocalTextChunk {
  const LocalTextChunk({
    required this.chunkIndex,
    required this.chapterIndex,
    required this.text,
  });

  final int chunkIndex;
  final int chapterIndex;
  final String text;
}

class LocalBatch {
  const LocalBatch({
    required this.batchIndex,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.chunks,
  });

  final int batchIndex;
  final int chapterIndex;
  final String chapterTitle;
  final List<LocalTextChunk> chunks;

  String get previewText =>
      chunks.isEmpty ? '' : chunks.first.text.substring(0, chunks.first.text.length.clamp(0, 140));
}

class LocalPdfManifest {
  const LocalPdfManifest({
    required this.language,
    required this.pageCount,
    required this.totalChars,
    required this.batches,
  });

  final String language;
  final int pageCount;
  final int totalChars;
  final List<LocalBatch> batches;
}

class ScannedPdfException implements Exception {
  ScannedPdfException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Pure-Dart on-device PDF text extraction, cleaning, language detection,
/// and sentence-aligned batch chunking for offline TTS synthesis.
class LocalPdfProcessor {
  static final _sentenceSplitRe = RegExp(
    r'(?<=[.!?…])\s+(?=[A-ZÁÉÍÓÚÜÑ0-9"«¿¡(])',
  );
  static final _hyphenBreakRe = RegExp(
    r'([A-Za-zÁÉÍÓÚáéíóúÜüÑñ])-\s*\n\s*([A-Za-zÁÉÍÓÚáéíóúÜüÑñ])',
  );
  static final _urlRe = RegExp(r'https?://\S+|www\.\S+', caseSensitive: false);
  static final _citationRe = RegExp(r'\[\s*\d+(?:\s*[-,]\s*\d+)*\s*\]');
  static final _pageNumberRe = RegExp(
    r'^\s*(?:p(?:ág\.?|age)?\s*)?\d{1,4}\s*$',
    caseSensitive: false,
  );

  /// Extracts text from [pdfFile] locally using Syncfusion PDF and builds batches.
  static Future<LocalPdfManifest> preparePdfFile(
    File pdfFile, {
    String languageOverride = 'auto',
    int chunksPerBatch = 4,
    int maxChunkChars = 320,
  }) async {
    final bytes = await pdfFile.readAsBytes();
    final document = PdfDocument(inputBytes: bytes);
    try {
      final pageCount = document.pages.count;
      final extractor = PdfTextExtractor(document);
      final rawPages = <String>[];
      for (var i = 0; i < pageCount; i++) {
        rawPages.add(extractor.extractText(startPageIndex: i, endPageIndex: i));
      }

      final toc = <(String, int)>[];
      try {
        final bookmarks = document.bookmarks;
        for (var i = 0; i < bookmarks.count; i++) {
          final bm = bookmarks[i];
          final title = bm.title.trim();
          final destPage = bm.destination?.page;
          if (title.isNotEmpty && destPage != null) {
            final pageIdx = document.pages.indexOf(destPage);
            if (pageIdx >= 0 && pageIdx < pageCount) {
              toc.add((title, pageIdx));
            }
          }
        }
      } catch (_) {
        // Bookmarks are optional; fall back to paged sections.
      }

      return preparePagesToManifest(
        rawPages: rawPages,
        tocEntries: toc,
        languageOverride: languageOverride,
        chunksPerBatch: chunksPerBatch,
        maxChunkChars: maxChunkChars,
      );
    } finally {
      document.dispose();
    }
  }

  /// Pure function converting raw page strings into cleaned chapters and batches.
  static LocalPdfManifest preparePagesToManifest({
    required List<String> rawPages,
    List<(String, int)> tocEntries = const [],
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

    final chapters = _buildChapters(cleanedPages, tocEntries);
    final batches = <LocalBatch>[];
    var globalChunkIdx = 0;
    var batchIdx = 0;

    for (var chapIdx = 0; chapIdx < chapters.length; chapIdx++) {
      final (chapTitle, chapText) = chapters[chapIdx];
      final chunkTexts = splitIntoTtsChunks(
        chapText,
        maxChars: maxChunkChars,
      );
      if (chunkTexts.isEmpty) continue;

      final chapChunks = <LocalTextChunk>[];
      for (final text in chunkTexts) {
        chapChunks.add(
          LocalTextChunk(
            chunkIndex: globalChunkIdx++,
            chapterIndex: chapIdx,
            text: text,
          ),
        );
      }

      for (var i = 0; i < chapChunks.length; i += chunksPerBatch) {
        final end = (i + chunksPerBatch).clamp(0, chapChunks.length);
        batches.add(
          LocalBatch(
            batchIndex: batchIdx++,
            chapterIndex: chapIdx,
            chapterTitle: chapTitle,
            chunks: chapChunks.sublist(i, end),
          ),
        );
      }
    }

    return LocalPdfManifest(
      language: detectedLang,
      pageCount: cleanedPages.length,
      totalChars: totalChars,
      batches: batches,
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
            .where((ln) => !_pageNumberRe.hasMatch(ln))
            .join('\n');
      }).toList();
    }

    final firstCounts = <String, int>{};
    final lastCounts = <String, int>{};
    final splitPages = <List<String>>[];

    for (final page in pages) {
      final lines = page
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      splitPages.add(lines);
      if (lines.isNotEmpty) {
        firstCounts[lines.first] = (firstCounts[lines.first] ?? 0) + 1;
        lastCounts[lines.last] = (lastCounts[lines.last] ?? 0) + 1;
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

    return splitPages.map((lines) {
      var start = 0;
      var end = lines.length;
      if (end > start && headers.contains(lines[start])) start++;
      if (end > start && footers.contains(lines[end - 1])) end--;
      return lines
          .sublist(start, end)
          .where((ln) => !_pageNumberRe.hasMatch(ln))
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

    final paragraphs = <String>[];
    for (final para in cleaned.split('\n\n')) {
      var joined = para.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();
      if (joined.isEmpty) continue;
      joined = joined.replaceAll(_urlRe, '');
      joined = joined.replaceAll(_citationRe, '');
      joined = joined.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
      if (joined.isNotEmpty) paragraphs.add(joined);
    }
    return paragraphs.join('\n\n');
  }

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
      final sentences = para.split(_sentenceSplitRe);
      var current = '';

      for (final rawSentence in sentences) {
        final sentence = rawSentence.trim();
        if (sentence.isEmpty) continue;

        if (sentence.length > maxChars) {
          if (current.isNotEmpty) {
            chunks.add(current);
            current = '';
          }
          chunks.addAll(_splitLongSentence(sentence, maxChars));
          continue;
        }

        if (current.isEmpty) {
          current = sentence;
        } else if (current.length + 1 + sentence.length <= maxChars) {
          current = '$current $sentence';
        } else {
          chunks.add(current);
          current = sentence;
        }
      }

      if (current.isNotEmpty) {
        if (chunks.isNotEmpty &&
            current.length < minChars &&
            chunks.last.length + 1 + current.length <= maxChars + 60) {
          chunks[chunks.length - 1] = '${chunks.last} $current';
        } else {
          chunks.add(current);
        }
      }
    }

    return chunks;
  }

  static List<String> _splitLongSentence(String sentence, int maxChars) {
    final parts = <String>[];
    var remaining = sentence.trim();
    while (remaining.length > maxChars) {
      final window = remaining.substring(0, maxChars);
      var cut = window.lastIndexOf('; ');
      final comma = window.lastIndexOf(', ');
      final space = window.lastIndexOf(' ');
      if (comma > cut) cut = comma;
      if (space > cut) cut = space;
      if (cut < maxChars ~/ 3) cut = maxChars;
      parts.add(remaining.substring(0, cut).trim());
      remaining = remaining.substring(cut).trim();
    }
    if (remaining.isNotEmpty) parts.add(remaining);
    return parts;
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

  static List<(String, String)> _buildChapters(
    List<String> cleanedPages,
    List<(String, int)> tocEntries,
  ) {
    final totalPages = cleanedPages.length;
    if (totalPages == 0) return const [];

    final deduped = <(String, int)>[];
    final seenStarts = <int>{};
    final sorted = List<(String, int)>.of(tocEntries)
      ..sort((a, b) => a.$2.compareTo(b.$2));
    for (final entry in sorted) {
      if (entry.$2 >= 0 && entry.$2 < totalPages && seenStarts.add(entry.$2)) {
        deduped.add(entry);
      }
    }

    if (deduped.isEmpty) {
      const sectionSize = 15;
      final chapters = <(String, String)>[];
      for (var start = 0; start < totalPages; start += sectionSize) {
        final end = (start + sectionSize - 1).clamp(0, totalPages - 1);
        final label = totalPages <= sectionSize
            ? 'Documento completo'
            : 'Sección ${chapters.length + 1} (págs. ${start + 1}-${end + 1})';
        final text = cleanedPages.sublist(start, end + 1).join('\n\n');
        if (text.trim().isNotEmpty) chapters.add((label, text));
      }
      return chapters;
    }

    final chapters = <(String, String)>[];
    if (deduped.first.$2 > 0) {
      final introText = cleanedPages.sublist(0, deduped.first.$2).join('\n\n');
      if (introText.trim().isNotEmpty) {
        chapters.add(('Introducción', introText));
      }
    }
    for (var i = 0; i < deduped.length; i++) {
      final (title, startIdx) = deduped[i];
      final endIdx =
          i + 1 < deduped.length ? deduped[i + 1].$2 - 1 : totalPages - 1;
      if (endIdx < startIdx) continue;
      final text = cleanedPages.sublist(startIdx, endIdx + 1).join('\n\n');
      if (text.trim().isNotEmpty) chapters.add((title, text));
    }
    return chapters;
  }
}
