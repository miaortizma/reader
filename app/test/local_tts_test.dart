import 'package:flutter_test/flutter_test.dart';
import 'package:reader/core/local_tts/local_kokoro_tts_service.dart';
import 'package:reader/core/local_tts/local_pdf_processor.dart';
import 'package:reader/core/local_tts/spanish_phonemizer.dart';

void main() {
  group('LocalPdfProcessor', () {
    test('strips repeated headers/footers, dehyphenates, and detects Spanish', () {
      final manifest = LocalPdfProcessor.preparePagesToManifest(
        rawPages: [
          'Mi Libro\nLa arquitec-\ntura moderna [1] permite ejecutar modelos de voz en el celular.\n1',
          'Mi Libro\nAdemás, los modelos cuantizados reducen el uso de memoria y mejoran la velocidad.\n2',
          'Mi Libro\nFinalmente, todo funciona sin conexión a internet de forma privada.\n3',
        ],
        tocEntries: const [('Capítulo 1', 0), ('Capítulo 2', 2)],
      );

      expect(manifest.language, 'es');
      expect(manifest.pageCount, 3);
      expect(manifest.batches.length, greaterThanOrEqualTo(2));
      expect(manifest.batches.first.chunks.first.text, contains('arquitectura moderna'));
      expect(manifest.batches.first.chunks.first.text, isNot(contains('Mi Libro')));
      expect(manifest.batches.first.chunks.first.text, isNot(contains('[1]')));
    });

    test('throws ScannedPdfException when PDF has almost no extractable text', () {
      expect(
        () => LocalPdfProcessor.preparePagesToManifest(
          rawPages: const ['', '   ', '12', '\n'],
        ),
        throwsA(isA<ScannedPdfException>()),
      );
    });

    test('keeps local batches compact (<= 4 chunks per batch)', () {
      final longText = List.generate(
        30,
        (i) => 'Sentence number $i with enough words to create multiple chunks for offline synthesis.',
      ).join(' ');
      final manifest = LocalPdfProcessor.preparePagesToManifest(
        rawPages: [longText],
      );
      expect(manifest.language, 'en');
      expect(manifest.batches.length, greaterThanOrEqualTo(2));
      for (final b in manifest.batches) {
        expect(b.chunks.length, lessThanOrEqualTo(4));
      }
    });
  });

  group('SpanishPhonemizer', () {
    test('converts Spanish orthography rules into Kokoro IPA phonemes', () {
      final ipa = SpanishPhonemizer.phonemize('¡Hola niño! La lluvia en la guerra suena rápido.');
      expect(ipa, contains('ola'));
      expect(ipa, contains('niɲo'));
      expect(ipa, contains('ʝubia'));
      expect(ipa, contains('ɡera'));
      expect(ipa, contains('rˈapi'));
    });

    test('filters codepoints against valid token set', () {
      final valid = 'ola '.runes.toSet();
      final cps = SpanishPhonemizer.toCodepoints('hola!', validCodepoints: valid);
      expect(cps.length, 1);
      expect(String.fromCharCodes(cps.first), 'ola');
    });
  });

  group('LocalKokoroTtsService', () {
    test('resolves speaker IDs for Spanish and English defaults and explicit names', () {
      expect(
        LocalKokoroTtsService.resolveSpeakerId(voice: '', language: 'es'),
        28, // ef_dora
      );
      expect(
        LocalKokoroTtsService.resolveSpeakerId(voice: '', language: 'en'),
        3, // af_heart
      );
      expect(
        LocalKokoroTtsService.resolveSpeakerId(voice: 'em_alex', language: 'es'),
        29,
      );
      expect(
        LocalKokoroTtsService.resolveSpeakerId(voice: '16', language: 'en'),
        16,
      );
    });
  });
}
