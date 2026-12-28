import 'dart:io';

import 'english_phonemizer.dart';

/// Shared default English guided recording script used as ZipVoice's
/// `referenceText` when cloning from a guided voice-profile recording.
const String kDefaultEnglishVoiceScript =
    'Today I want to hear my books read aloud in a warm, clear, and natural voice. '
    'The autumn wind drifts through the quiet valley while bright stars gather above the ridge. '
    "Isn't it amazing how every story comes alive page after page?";

/// Converts Kokoro's Misaki English IPA lexicon (`lexicon-us-en.txt`) into
/// `sherpa-onnx` v2 ZipVoice's space-separated eSpeak-NG IPA lexicon format
/// (`tokens.txt`), and normalizes English text before ZipVoice synthesis.
class ZipVoiceLexiconBuilder {
  /// Essential English contractions guaranteed to exist in the generated
  /// lexicon even if absent from an upstream dictionary file.
  static const Map<String, String> _coreContractionsMisaki = {
    "i'm": 'ˈIm',
    "i've": 'ˈIv',
    "i'll": 'ˈIl',
    "i'd": 'ˈId',
    "you're": 'jˈʊɹ',
    "you've": 'jˈuv',
    "you'll": 'jˈul',
    "you'd": 'jˈud',
    "he's": 'hˈiz',
    "she's": 'ʃˈiz',
    "it's": 'ˈɪts',
    "we're": 'wˈɪɹ',
    "they're": 'ðˈɛɹ',
    "that's": 'ðˈæts',
    "what's": 'wˈʌts',
    "how's": 'hˈWz',
    "there's": 'ðˈɛɹz',
    "isn't": 'ˈɪzənt',
    "aren't": 'ˈɑɹnt',
    "wasn't": 'wˈʌzənt',
    "weren't": 'wˈɜɹnt',
    "don't": 'dˈOnt',
    "doesn't": 'dˈʌzənt',
    "didn't": 'dˈɪdənt',
    "can't": 'kˈænt',
    "won't": 'wˈOnt',
    "wouldn't": 'wˈʊdənt',
    "couldn't": 'kˈʊdənt',
    "shouldn't": 'ʃˈʊdənt',
    "haven't": 'hˈævənt',
    "hasn't": 'hˈæzənt',
  };

  /// Reads ZipVoice's `tokens.txt` (`<token>\t<id>`) into the set of valid
  /// single-character IPA tokens accepted by the encoder.
  static Set<String> loadValidTokens(String tokensPath) {
    final valid = <String>{};
    final file = File(tokensPath);
    if (!file.existsSync()) return valid;
    for (final line in file.readAsLinesSync()) {
      final tabIdx = line.indexOf('\t');
      if (tabIdx > 0) {
        valid.add(line.substring(0, tabIdx));
      }
    }
    return valid;
  }

  /// Converts a Misaki IPA string (from `lexicon-us-en.txt`) into ZipVoice's
  /// space-separated single-character eSpeak-NG IPA tokens filtered by
  /// [validTokens].
  static String convertMisakiToZipVoiceTokens(
    String misakiIpa,
    Set<String> validTokens,
  ) {
    final expanded = StringBuffer();
    for (var i = 0; i < misakiIpa.length; i++) {
      final ch = misakiIpa[i];
      switch (ch) {
        case 'A':
          expanded.write('eɪ');
        case 'I':
          expanded.write('aɪ');
        case 'O':
          expanded.write('oʊ');
        case 'W':
          expanded.write('aʊ');
        case 'Y':
          expanded.write('ɔɪ');
        case 'Q':
          expanded.write('əʊ');
        case 'T':
          expanded.write('ɾ');
        case 'ᵊ':
          expanded.write('ə');
        case 'ʤ':
          expanded.write('dʒ');
        case 'ʧ':
          expanded.write('tʃ');
        case 'g':
          expanded.write('ɡ');
        default:
          expanded.write(ch);
      }
    }

    final raw = expanded.toString();
    final tokens = <String>[];
    for (final rune in raw.runes) {
      final sym = String.fromCharCode(rune);
      if (sym == ' ') continue;
      if (validTokens.isEmpty || validTokens.contains(sym)) {
        tokens.add(sym);
      }
    }
    return tokens.join(' ');
  }

  /// Builds `lexicon_en.txt` in ZipVoice format from [sourceMisakiLexiconPath]
  /// and [tokensPath]. Returns the number of entries written.
  static int buildLexiconFile({
    required String tokensPath,
    required String sourceMisakiLexiconPath,
    required String outputLexiconPath,
  }) {
    final validTokens = loadValidTokens(tokensPath);
    if (validTokens.isEmpty) {
      throw StateError('No se encontraron tokens válidos en $tokensPath');
    }

    final sourceFile = File(sourceMisakiLexiconPath);
    if (!sourceFile.existsSync()) {
      throw StateError(
        'No se encontró el diccionario inglés en $sourceMisakiLexiconPath',
      );
    }

    final entries = <String, String>{};
    for (final rawLine in sourceFile.readAsLinesSync()) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final spaceIdx = line.indexOf(' ');
      if (spaceIdx <= 0) continue;
      final word = line.substring(0, spaceIdx).trim().toLowerCase();
      if (word.isEmpty || entries.containsKey(word)) continue;
      final misaki = line.substring(spaceIdx + 1).replaceAll(' ', '');
      final converted = convertMisakiToZipVoiceTokens(misaki, validTokens);
      if (converted.isNotEmpty) {
        entries[word] = converted;
      }
    }

    for (final entry in _coreContractionsMisaki.entries) {
      entries.putIfAbsent(
        entry.key,
        () => convertMisakiToZipVoiceTokens(entry.value, validTokens),
      );
    }

    final outFile = File(outputLexiconPath);
    outFile.parent.createSync(recursive: true);
    final tmpFile = File('$outputLexiconPath.part');
    final buf = StringBuffer();
    for (final e in entries.entries) {
      buf.writeln('${e.key} ${e.value}');
    }
    tmpFile.writeAsStringSync(buf.toString(), flush: true);
    if (outFile.existsSync()) {
      outFile.deleteSync();
    }
    tmpFile.renameSync(outputLexiconPath);
    return entries.length;
  }

  /// Normalizes English text for ZipVoice's lowercase lexicon lookup:
  /// expands numbers/abbreviations/currency/percentages, heals contractions,
  /// strips quotation marks, and lowercases.
  static String prepareZipVoiceText(String rawText) {
    final normalized = EnglishPhonemizer.normalizeText(rawText)
        .replaceAll(RegExp(r'[“”«»"]'), '')
        .replaceAll(RegExp(r'\s+([,.;:!?])'), r'$1')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim()
        .toLowerCase();
    return normalized;
  }
}
