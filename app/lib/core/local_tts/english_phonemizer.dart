import 'dart:io';

/// Hybrid lexicon + morphology + acronym + rule-based G2P phonemizer for
/// English (`kokoro-int8-multi-lang-v1_0` without `espeak-ng`).
///
/// Prevents sherpa-onnx from silently skipping OOV words, curly-apostrophe
/// possessives (`humanity’s`), plurals (`humanities`), acronyms (`AI`, `PDF`),
/// abbreviations (`e.g.`, `Dr.`), hyphenated compounds, and numbers.
class EnglishPhonemizer {
  static const Map<String, String> _letterIpa = {
    'a': 'ˈA',
    'b': 'bˈi',
    'c': 'sˈi',
    'd': 'dˈi',
    'e': 'ˈi',
    'f': 'ˈɛf',
    'g': 'ʤˈi',
    'h': 'ˈAʧ',
    'i': 'ˈI',
    'j': 'ʤˈA',
    'k': 'kˈA',
    'l': 'ˈɛl',
    'm': 'ˈɛm',
    'n': 'ˈɛn',
    'o': 'ˈO',
    'p': 'pˈi',
    'q': 'kjˈu',
    'r': 'ˈɑɹ',
    's': 'ˈɛs',
    't': 'tˈi',
    'u': 'jˈu',
    'v': 'vˈi',
    'w': 'dˈʌbəljˌu',
    'x': 'ˈɛks',
    'y': 'wˈI',
    'z': 'zˈi',
  };

  static final List<(RegExp, String)> _abbreviations = [
    (RegExp(r'\be\.g\.', caseSensitive: false), 'for example'),
    (RegExp(r'\bi\.e\.', caseSensitive: false), 'that is'),
    (RegExp(r'\betc\.', caseSensitive: false), 'et cetera'),
    (RegExp(r'\bvs\.?', caseSensitive: false), 'versus'),
    (RegExp(r'\bDr\.'), 'Doctor'),
    (RegExp(r'\bMr\.'), 'Mister'),
    (RegExp(r'\bMrs\.'), 'Missus'),
    (RegExp(r'\bMs\.'), 'Miz'),
    (RegExp(r'\bProf\.'), 'Professor'),
    (RegExp(r'\bSt\.'), 'Saint'),
    (RegExp(r'\bFig\.'), 'Figure'),
    (RegExp(r'\bVol\.'), 'Volume'),
    (RegExp(r'\bNo\.'), 'Number'),
    (RegExp(r'\bPh\.?D\.?'), 'P H D'),
    (RegExp(r'\bU\.S\.A\.?'), 'U S A'),
    (RegExp(r'\bU\.S\.'), 'U S'),
    (RegExp(r'\bU\.K\.'), 'U K'),
  ];

  /// Loads `lexicon-us-en.txt` / `lexicon-gb-en.txt` into a lowercase word -> IPA map.
  static Map<String, String> loadLexiconFiles(List<String> paths) {
    final map = <String, String>{};
    for (final path in paths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      for (final rawLine in file.readAsLinesSync()) {
        final line = rawLine.trim();
        if (line.isEmpty) continue;
        final spaceIdx = line.indexOf(' ');
        if (spaceIdx <= 0) continue;
        final word = line.substring(0, spaceIdx).trim().toLowerCase();
        final phonemes = line.substring(spaceIdx + 1).replaceAll(' ', '');
        if (word.isNotEmpty && phonemes.isNotEmpty) {
          map.putIfAbsent(word, () => phonemes);
        }
      }
    }
    return map;
  }

  /// Normalizes punctuation, curly apostrophes, abbreviations, and numbers.
  static String normalizeText(String input) {
    var text = input
        .replaceAll('’', "'")
        .replaceAll('‘', "'")
        .replaceAll('`', "'")
        .replaceAll('“', '"')
        .replaceAll('”', '"')
        .replaceAll('—', ', ')
        .replaceAll('–', ' ')
        .replaceAll('&', ' and ');

    // Heal PDF-split apostrophes in contractions/possessives ("that' s" -> "that's").
    text = text.replaceAllMapped(
      RegExp(r"([A-Za-z]+)\s*'\s+(s|t|re|ve|ll|d|m)\b", caseSensitive: false),
      (m) => "${m.group(1)}'${m.group(2)}",
    );
    text = text.replaceAllMapped(
      RegExp(r"([A-Za-z]+)\s+'(s|t|re|ve|ll|d|m)\b", caseSensitive: false),
      (m) => "${m.group(1)}'${m.group(2)}",
    );

    for (final (re, replacement) in _abbreviations) {
      text = text.replaceAll(re, replacement);
    }

    // Expand percentages and dollar amounts before generic numbers.
    text = text.replaceAllMapped(
      RegExp(r'\$(\d{1,6})'),
      (m) => '${_numberToWords(int.parse(m.group(1)!))} dollars',
    );
    text = text.replaceAllMapped(
      RegExp(r'(\d{1,4})%'),
      (m) => '${_numberToWords(int.parse(m.group(1)!))} percent',
    );
    text = text.replaceAllMapped(
      RegExp(r'\b(\d{1,6})\b'),
      (m) => _numberToWords(int.parse(m.group(1)!)),
    );

    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Converts English [text] into Kokoro IPA phonemes using [lexicon] with
  /// morphological, acronym, and rule-based G2P fallbacks so no word is skipped.
  static String phonemize(
    String text, {
    required Map<String, String> lexicon,
  }) {
    final normalized = normalizeText(text);
    if (normalized.isEmpty) return '';

    final tokenRe = RegExp(r"[A-Za-z]+(?:'[A-Za-z]+)?(?:-[A-Za-z]+)*|[.,!?;:]");
    final out = <String>[];

    for (final match in tokenRe.allMatches(normalized)) {
      final token = match.group(0)!;
      if (token.length == 1 && '.,!?;:'.contains(token)) {
        if (out.isNotEmpty) {
          out[out.length - 1] = '${out.last}$token';
        }
        continue;
      }

      // Handle hyphenated words: try whole token first, else split parts.
      if (token.contains('-')) {
        final whole = lexicon[token.toLowerCase()];
        if (whole != null) {
          out.add(whole);
          continue;
        }
        for (final part in token.split('-')) {
          if (part.isNotEmpty) {
            out.add(_phonemizeWord(part, lexicon));
          }
        }
        continue;
      }

      out.add(_phonemizeWord(token, lexicon));
    }

    return out.where((s) => s.isNotEmpty).join(' ');
  }

  /// Converts English [text] directly into Kokoro token codepoints ready for
  /// `OfflineTtsGenerationConfig.phonemeCodepoints`.
  static List<List<int>> toCodepoints(
    String text, {
    required Map<String, String> lexicon,
    Set<int>? validCodepoints,
  }) {
    final ipa = phonemize(text, lexicon: lexicon);
    if (ipa.isEmpty) return const [];
    final runes = ipa.runes
        .where((cp) => validCodepoints == null || validCodepoints.contains(cp))
        .toList();
    if (runes.isEmpty) return const [];
    return [runes];
  }

  static String _phonemizeWord(String rawWord, Map<String, String> lexicon) {
    final lower = rawWord.toLowerCase();

    // 1. Pluralized acronyms like PDFs, APIs, GPUs, URLs.
    final pluralAcronym = RegExp(r'^([A-Z]{2,5})s$').firstMatch(rawWord);
    if (pluralAcronym != null) {
      final letters = pluralAcronym.group(1)!;
      return '${_spellAcronym(letters)}z';
    }

    // 2. Acronyms / initialisms (ALL CAPS 2-5 letters, e.g. AI, PDF, CPU, GPU).
    if (RegExp(r'^[A-Z]{2,5}$').hasMatch(rawWord)) {
      // Pronounceable acronyms present in lexicon (like NASA, NATO) keep natural pronunciation
      // if they contain a vowel and length >= 4; short ones (AI, US, IT, PDF, GPU) spell out.
      final hasVowel = RegExp(r'[AEIOU]').hasMatch(rawWord);
      if (rawWord.length >= 4 && hasVowel && lexicon.containsKey(lower)) {
        return lexicon[lower]!;
      }
      return _spellAcronym(rawWord);
    }

    // 3. Direct lexicon hit.
    final direct = lexicon[lower];
    if (direct != null) return direct;

    // 4. Possessives & common contractions (humanity's, that's, don't, you're, I'm, we've, he'll).
    if (lower.endsWith("'s") && lower.length > 2) {
      final base = lower.substring(0, lower.length - 2);
      final baseIpa = lexicon[base] ?? _morphologyOrG2p(base, lexicon);
      return _appendPluralSuffix(baseIpa);
    }
    if (lower.endsWith("n't") && lower.length > 3) {
      const irregularNt = {
        "don't": 'dˈOnt',
        "won't": 'wˈOnt',
        "can't": 'kˈænt',
        "shan't": 'ʃˈænt',
        "ain't": 'ˈAnt',
      };
      if (irregularNt.containsKey(lower)) return irregularNt[lower]!;
      final base = lower.substring(0, lower.length - 3);
      final baseIpa = lexicon[base] ?? _morphologyOrG2p(base, lexicon);
      return '$baseIpaənt';
    }
    if (lower.endsWith("'re") && lower.length > 3) {
      final base = lower.substring(0, lower.length - 3);
      final baseIpa = lexicon[base] ?? _morphologyOrG2p(base, lexicon);
      return '$baseIpaɹ';
    }
    if (lower.endsWith("'ve") && lower.length > 3) {
      final base = lower.substring(0, lower.length - 3);
      final baseIpa = lexicon[base] ?? _morphologyOrG2p(base, lexicon);
      return '${baseIpa}v';
    }
    if (lower.endsWith("'ll") && lower.length > 3) {
      final base = lower.substring(0, lower.length - 3);
      final baseIpa = lexicon[base] ?? _morphologyOrG2p(base, lexicon);
      return '${baseIpa}l';
    }
    if (lower.endsWith("'m") && lower.length > 2) {
      final base = lower.substring(0, lower.length - 2);
      final baseIpa = lexicon[base] ?? _morphologyOrG2p(base, lexicon);
      return '${baseIpa}m';
    }
    if (lower.endsWith("'d") && lower.length > 2) {
      final base = lower.substring(0, lower.length - 2);
      final baseIpa = lexicon[base] ?? _morphologyOrG2p(base, lexicon);
      return '${baseIpa}d';
    }
    if (lower.endsWith("'") && lower.length > 1) {
      final base = lower.substring(0, lower.length - 1);
      return lexicon[base] ?? _morphologyOrG2p(base, lexicon);
    }

    // 5. Morphological inflection fallback + rule-based G2P fallback.
    return _morphologyOrG2p(lower, lexicon);
  }

  static String _morphologyOrG2p(String lower, Map<String, String> lexicon) {
    // -ies -> -y + z (e.g. humanities -> humanity + z)
    if (lower.endsWith('ies') && lower.length > 4) {
      final stem = '${lower.substring(0, lower.length - 3)}y';
      final base = lexicon[stem];
      if (base != null) return '${base}z';
    }
    // -es -> base + ɪz / z
    if (lower.endsWith('es') && lower.length > 3) {
      final stem = lower.substring(0, lower.length - 2);
      final base = lexicon[stem] ?? lexicon[lower.substring(0, lower.length - 1)];
      if (base != null) return _appendPluralSuffix(base);
    }
    // -s -> base + s/z
    if (lower.endsWith('s') && !lower.endsWith('ss') && lower.length > 2) {
      final stem = lower.substring(0, lower.length - 1);
      final base = lexicon[stem];
      if (base != null) return _appendPluralSuffix(base);
    }
    // -ed -> base + d/t/ɪd
    if (lower.endsWith('ed') && lower.length > 3) {
      final stem1 = lower.substring(0, lower.length - 2);
      final stem2 = lower.substring(0, lower.length - 1);
      final base = lexicon[stem1] ?? lexicon[stem2];
      if (base != null) return '${base}d';
    }
    // -ing -> base + ɪŋ
    if (lower.endsWith('ing') && lower.length > 4) {
      final stem1 = lower.substring(0, lower.length - 3);
      final stem2 = '${stem1}e';
      final base = lexicon[stem1] ?? lexicon[stem2];
      if (base != null) return '$baseɪŋ';
    }
    // -ly -> base + li
    if (lower.endsWith('ly') && lower.length > 3) {
      final stem = lower.substring(0, lower.length - 2);
      final base = lexicon[stem];
      if (base != null) return '${base}li';
    }

    // Final fallback: rule-based English G2P so NO word is ever dropped.
    return _fallbackG2p(lower);
  }

  static String _appendPluralSuffix(String baseIpa) {
    if (baseIpa.isEmpty) return 's';
    final last = baseIpa[baseIpa.length - 1];
    if ('szʃʒʧʤ'.contains(last)) return '$baseIpaɪz';
    if ('ptkfθ'.contains(last)) return '${baseIpa}s';
    return '${baseIpa}z';
  }

  static String _spellAcronym(String letters) {
    final parts = <String>[];
    for (var i = 0; i < letters.length; i++) {
      final ch = letters[i].toLowerCase();
      final ipa = _letterIpa[ch];
      if (ipa != null) parts.add(ipa);
    }
    return parts.join(' ');
  }

  static String _fallbackG2p(String word) {
    final buf = StringBuffer();
    var i = 0;
    final n = word.length;
    while (i < n) {
      final rest = word.substring(i);
      if (rest.startsWith('tion')) {
        buf.write('ʃən');
        i += 4;
      } else if (rest.startsWith('sion')) {
        buf.write('ʒən');
        i += 4;
      } else if (rest.startsWith('igh')) {
        buf.write('I');
        i += 3;
      } else if (rest.startsWith('ch')) {
        buf.write('ʧ');
        i += 2;
      } else if (rest.startsWith('sh')) {
        buf.write('ʃ');
        i += 2;
      } else if (rest.startsWith('th')) {
        buf.write('θ');
        i += 2;
      } else if (rest.startsWith('ph')) {
        buf.write('f');
        i += 2;
      } else if (rest.startsWith('ng')) {
        buf.write('ŋ');
        i += 2;
      } else if (rest.startsWith('qu')) {
        buf.write('kw');
        i += 2;
      } else if (rest.startsWith('ee') || rest.startsWith('ea') || rest.startsWith('ie')) {
        buf.write('i');
        i += 2;
      } else if (rest.startsWith('oo')) {
        buf.write('u');
        i += 2;
      } else if (rest.startsWith('ou') || rest.startsWith('ow')) {
        buf.write('W');
        i += 2;
      } else if (rest.startsWith('ai') || rest.startsWith('ay')) {
        buf.write('A');
        i += 2;
      } else if (rest.startsWith('ck')) {
        buf.write('k');
        i += 2;
      } else {
        final ch = word[i];
        switch (ch) {
          case 'a':
            buf.write('æ');
          case 'e':
            if (i == n - 1 && n > 2) {
              // Silent trailing 'e'
            } else {
              buf.write('ɛ');
            }
          case 'i':
            buf.write('ɪ');
          case 'o':
            buf.write('ɑ');
          case 'u':
            buf.write('ʌ');
          case 'y':
            buf.write(i == n - 1 ? 'i' : 'j');
          case 'c':
            final next = i + 1 < n ? word[i + 1] : '';
            buf.write('eiy'.contains(next) ? 's' : 'k');
          case 'g':
            buf.write('ɡ');
          case 'j':
            buf.write('ʤ');
          case 'r':
            buf.write('ɹ');
          case 'x':
            buf.write('ks');
          case 'q':
            buf.write('k');
          default:
            if (RegExp(r'[a-z]').hasMatch(ch)) {
              buf.write(ch);
            }
        }
        i++;
      }
    }
    return buf.toString();
  }

  static String _numberToWords(int n) {
    if (n == 0) return 'zero';
    const ones = [
      '', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine',
      'ten', 'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen', 'sixteen',
      'seventeen', 'eighteen', 'nineteen',
    ];
    const tens = [
      '', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy',
      'eighty', 'ninety',
    ];

    if (n < 20) return ones[n];
    if (n < 100) {
      final t = tens[n ~/ 10];
      final r = n % 10;
      return r == 0 ? t : '$t ${ones[r]}';
    }
    // Years like 1984 or 2025.
    if (n >= 1100 && n <= 2099) {
      final hi = n ~/ 100;
      final lo = n % 100;
      if (hi == 20 && lo < 10) {
        return lo == 0 ? 'two thousand' : 'two thousand ${ones[lo]}';
      }
      final hiStr = _numberToWords(hi);
      if (lo == 0) return '$hiStr hundred';
      if (lo < 10) return '$hiStr oh ${ones[lo]}';
      return '$hiStr ${_numberToWords(lo)}';
    }
    if (n < 1000) {
      final h = ones[n ~/ 100];
      final r = n % 100;
      return r == 0 ? '$h hundred' : '$h hundred ${_numberToWords(r)}';
    }
    if (n < 1000000) {
      final th = _numberToWords(n ~/ 1000);
      final r = n % 1000;
      return r == 0 ? '$th thousand' : '$th thousand ${_numberToWords(r)}';
    }
    return n.toString();
  }
}
