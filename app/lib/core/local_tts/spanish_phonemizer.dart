/// Lightweight rule-based Spanish grapheme-to-IPA phonemizer targeting
/// Kokoro-82M's phoneme inventory (`tokens.txt`), enabling offline Spanish TTS
/// with `sherpa_onnx >= 2.0.0` (which removed GPL `espeak-ng`) via
/// `OfflineTtsGenerationConfig.phonemeCodepoints`.
class SpanishPhonemizer {
  static const _vowels = {'a', 'e', 'i', 'o', 'u', 'á', 'é', 'í', 'ó', 'ú', 'ü'};
  static const _accented = {
    'á': 'a',
    'é': 'e',
    'í': 'i',
    'ó': 'o',
    'ú': 'u',
  };
  static const _allowedPunctuation = {
    ' ', '.', ',', '!', '?', ';', ':', '-', '—', '"', '(', ')',
  };

  /// Converts Spanish [text] into Kokoro-compatible IPA string.
  static String phonemize(String text) {
    final normalized = _normalizeNumbersAndSymbols(text.trim());
    if (normalized.isEmpty) return '';

    final buffer = StringBuffer();
    final tokenRe = RegExp(r'[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]+|[^\sA-Za-zÁÉÍÓÚÜÑáéíóúüñ]+|\s+');

    for (final match in tokenRe.allMatches(normalized)) {
      final tok = match.group(0)!;
      if (tok.trim().isEmpty) {
        if (buffer.isNotEmpty && !buffer.toString().endsWith(' ')) {
          buffer.write(' ');
        }
      } else if (RegExp(r'^[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]+$').hasMatch(tok)) {
        buffer.write(_phonemizeWord(tok.toLowerCase()));
      } else {
        for (final rune in tok.runes) {
          final ch = String.fromCharCode(rune);
          if (_allowedPunctuation.contains(ch)) {
            buffer.write(ch);
          }
        }
      }
    }

    return buffer.toString().replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  }

  /// Converts Spanish [text] into per-sentence Unicode codepoint arrays
  /// ready for `OfflineTtsGenerationConfig.phonemeCodepoints`, optionally
  /// filtering against [validCodepoints] parsed from Kokoro's `tokens.txt`.
  static List<List<int>> toCodepoints(
    String text, {
    Set<int>? validCodepoints,
  }) {
    final ipa = phonemize(text);
    if (ipa.isEmpty) return const [];
    final filtered = ipa.runes
        .where((cp) => validCodepoints == null || validCodepoints.contains(cp))
        .toList();
    if (filtered.isEmpty) return const [];
    return [filtered];
  }

  static String _phonemizeWord(String word) {
    if (word == 'y') return 'i';

    final out = StringBuffer();
    final chars = word.split('');
    final n = chars.length;

    for (var i = 0; i < n; i++) {
      final c = chars[i];
      final next = i + 1 < n ? chars[i + 1] : '';
      final prev = i > 0 ? chars[i - 1] : '';

      // Accented vowels carry primary stress marker before the vowel.
      if (_accented.containsKey(c)) {
        out.write('ˈ${_accented[c]}');
        continue;
      }

      switch (c) {
        case 'a':
        case 'e':
        case 'i':
        case 'o':
        case 'u':
          out.write(c);
        case 'ü':
          out.write('u');
        case 'h':
          // Silent in Spanish unless part of 'ch' (handled below).
          break;
        case 'c':
          if (next == 'h') {
            out.write('tʃ');
            i++;
          } else if (next == 'e' || next == 'i' || next == 'é' || next == 'í') {
            out.write('s');
          } else {
            out.write('k');
          }
        case 'q':
          if (next == 'u' &&
              i + 2 < n &&
              (chars[i + 2] == 'e' ||
                  chars[i + 2] == 'i' ||
                  chars[i + 2] == 'é' ||
                  chars[i + 2] == 'í')) {
            out.write('k');
            i++; // skip silent u
          } else {
            out.write('k');
          }
        case 'g':
          if (next == 'e' || next == 'i' || next == 'é' || next == 'í') {
            out.write('x');
          } else if (next == 'u' &&
              i + 2 < n &&
              (chars[i + 2] == 'e' ||
                  chars[i + 2] == 'i' ||
                  chars[i + 2] == 'é' ||
                  chars[i + 2] == 'í')) {
            out.write('ɡ');
            i++; // skip silent u
          } else {
            out.write('ɡ');
          }
        case 'j':
          out.write('x');
        case 'l':
          if (next == 'l') {
            out.write('ʝ');
            i++;
          } else {
            out.write('l');
          }
        case 'r':
          if (next == 'r') {
            out.write('r');
            i++;
          } else if (i == 0 || prev == 'n' || prev == 'l' || prev == 's') {
            out.write('r');
          } else {
            out.write('ɾ');
          }
        case 'ñ':
          out.write('ɲ');
        case 'v':
        case 'b':
          out.write('b');
        case 'z':
          out.write('s');
        case 'x':
          out.write(i == 0 ? 's' : 'ks');
        case 'y':
          if (i == n - 1 || !_vowels.contains(next)) {
            out.write('i');
          } else {
            out.write('ʝ');
          }
        case 'w':
          out.write('w');
        case 'k':
          out.write('k');
        case 'd':
        case 'f':
        case 'm':
        case 'n':
        case 'p':
        case 's':
        case 't':
          out.write(c);
        default:
          break;
      }
    }

    return out.toString();
  }

  static String _normalizeNumbersAndSymbols(String input) {
    return input
        .replaceAll('¿', '')
        .replaceAll('¡', '')
        .replaceAll('«', '"')
        .replaceAll('»', '"')
        .replaceAll('“', '"')
        .replaceAll('”', '"')
        .replaceAll('’', "'")
        .replaceAll('%', ' por ciento ')
        .replaceAll('&', ' y ');
  }
}
