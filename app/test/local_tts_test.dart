import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reader/core/local_tts/english_phonemizer.dart';
import 'package:reader/core/local_tts/local_kokoro_tts_service.dart';
import 'package:reader/core/local_tts/local_pdf_processor.dart';
import 'package:reader/core/local_tts/local_pocket_tts_service.dart';
import 'package:reader/core/local_tts/local_zipvoice_tts_service.dart';
import 'package:reader/core/local_tts/pocket_model_manager.dart';
import 'package:reader/core/local_tts/spanish_phonemizer.dart';
import 'package:reader/core/local_tts/wav_utils.dart';
import 'package:reader/core/local_tts/zipvoice_lexicon_builder.dart';
import 'package:reader/core/pdf/pdf_word_layout.dart';
import 'package:reader/core/system/device_resource_monitor.dart';
import 'package:reader/core/system/wakelock_coordinator.dart';
import 'package:reader/data/models/book_models.dart';
import 'package:reader/services/audio_player_service.dart';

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

    test('detects hierarchical headings from styled PDF lines (font size + patterns)', () {
      final styledPages = <List<PdfStyledLine>>[
        const [
          PdfStyledLine(text: 'Libro de Prueba', fontSize: 9, pageIndex: 0),
          PdfStyledLine(text: 'CAPÍTULO 1', fontSize: 20, pageIndex: 0),
          PdfStyledLine(text: 'Los fundamentos del audio', fontSize: 20, pageIndex: 0),
          PdfStyledLine(
            text: 'Este es un párrafo normal con suficiente texto para definir el tamaño base del cuerpo.',
            fontSize: 11,
            pageIndex: 0,
          ),
        ],
        const [
          PdfStyledLine(text: 'Libro de Prueba', fontSize: 9, pageIndex: 1),
          PdfStyledLine(text: '1.1 Procesamiento de señal', fontSize: 14, pageIndex: 1),
          PdfStyledLine(
            text: 'Aquí explicamos con detalle cómo se procesa la señal digital en tiempo real.',
            fontSize: 11,
            pageIndex: 1,
          ),
        ],
        const [
          PdfStyledLine(text: 'Libro de Prueba', fontSize: 9, pageIndex: 2),
          PdfStyledLine(text: 'CAPÍTULO 2: Modelos neuronales', fontSize: 20, pageIndex: 2),
          PdfStyledLine(
            text: 'Los modelos cuantizados permiten ejecutar síntesis de voz directamente en el teléfono.',
            fontSize: 11,
            pageIndex: 2,
          ),
        ],
      ];

      final detected = LocalPdfProcessor.detectHeadingsFromStyledLines(styledPages);
      expect(detected.length, 3);
      expect(detected[0].title, 'CAPÍTULO 1: Los fundamentos del audio');
      expect(detected[0].level, 0);
      expect(detected[0].pageIndex, 0);
      expect(detected[1].title, '1.1 Procesamiento de señal');
      expect(detected[1].level, 1);
      expect(detected[1].pageIndex, 1);
      expect(detected[2].title, 'CAPÍTULO 2: Modelos neuronales');
      expect(detected[2].level, 0);
      expect(detected[2].pageIndex, 2);
    });

    test('builds interactive TocEntry list mapped to batch ranges automatically', () {
      final manifest = LocalPdfProcessor.preparePagesToManifest(
        rawPages: const [
          'INTRODUCCIÓN\nEste documento presenta una guía práctica sobre lectura asistida por voz en dispositivos móviles modernos.',
          'Capítulo 1: Arquitectura\nLa arquitectura local procesa el documento completo sin depender de servidores externos ni conexión.',
          '1.1 Motor de voz\nEl motor sintetiza el texto oración por oración con baja latencia y alta calidad sonora.',
        ],
      );

      expect(manifest.tocEntries.length, 3);
      expect(manifest.tocEntries[0].title, 'INTRODUCCIÓN');
      expect(manifest.tocEntries[0].pageNumber, 1);
      expect(manifest.tocEntries[0].source, 'headings');
      expect(manifest.tocEntries[1].title, 'Capítulo 1: Arquitectura');
      expect(manifest.tocEntries[1].pageNumber, 2);
      expect(manifest.tocEntries[2].title, '1.1 Motor de voz');
      expect(manifest.tocEntries[2].level, 1);
      expect(manifest.tocEntries[2].pageNumber, 3);
      expect(
        manifest.tocEntries.last.endBatchIndex,
        manifest.batches.length - 1,
      );

      final encoded = TocEntry.encodeList(manifest.tocEntries);
      final decoded = TocEntry.decodeList(encoded);
      expect(decoded.length, manifest.tocEntries.length);
      expect(decoded[1].title, 'Capítulo 1: Arquitectura');
      expect(decoded[2].startBatchIndex, manifest.tocEntries[2].startBatchIndex);
    });

    test('heals PDF kerning-split capital letters without touching valid words', () {
      final fixedEn = LocalPdfProcessor.healKerningSplitWords(
        'Y ang Dong met Y e W enjie. T he book says I n 1967 A nd I am a reader of A book in Appendix B and C.',
        language: 'en',
      );
      expect(fixedEn, contains('Yang Dong met Ye Wenjie.'));
      expect(fixedEn, contains('The book says In 1967 And I am a reader of A book'));
      expect(fixedEn, contains('Appendix B and C.'));

      final fixedEs = LocalPdfProcessor.healKerningSplitWords(
        'Y el libro de W enjie cuenta T odo.',
        language: 'es',
      );
      expect(fixedEs, 'Y el libro de Wenjie cuenta Todo.');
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

  group('EnglishPhonemizer', () {
    test('never skips possessives, plurals, acronyms, abbreviations, or numbers', () {
      const miniLexicon = {
        'humanity': 'hjumˈænɪti',
        'tendency': 'tˈɛndənsi',
        'to': 'tu',
        'focus': 'fˈOkəs',
        'on': 'ɑn',
        'and': 'ænd',
        'for': 'fɔɹ',
        'example': 'ɪɡzˈæmpəl',
        'doctor': 'dˈɑktəɹ',
        'in': 'ɪn',
        'twenty': 'twˈɛnti',
        'five': 'fˈIv',
      };

      final ipa = EnglishPhonemizer.phonemize(
        'Dr. Smith studied humanity’s tendency to focus on AI, PDFs, e.g. humanities in 2025.',
        lexicon: miniLexicon,
      );

      // humanity's -> humanity + z
      expect(ipa, contains('hjumˈænɪtiz'));
      // AI -> spelled out
      expect(ipa, contains('ˈA ˈI'));
      // PDFs -> spelled out + z
      expect(ipa, contains('pˈi dˈi ˈɛfz'));
      // e.g. -> for example
      expect(ipa, contains('fɔɹ ɪɡzˈæmpəl'));
      // Dr. -> doctor
      expect(ipa, contains('dˈɑktəɹ'));
      // 2025 -> twenty twenty five
      expect(ipa, contains('twˈɛnti twˈɛnti fˈIv'));
      // OOV proper noun "Smith" -> G2P fallback (never skipped)
      expect(ipa, contains('smɪθ'));
    });
  });

  group('DeviceResourceMonitor', () {
    test('parses utime + stime ticks from Linux /proc/self/stat', () {
      const sample =
          '12345 (miaortizma.read) R 1 12345 12345 0 -1 4194304 100 0 0 0 420 85 0 0 20 0 12 0';
      expect(DeviceResourceMonitor.parseProcSelfStatTicks(sample), 505);
      expect(DeviceResourceMonitor.parseProcSelfStatTicks('invalid'), isNull);
    });
  });

  group('WakelockCoordinator', () {
    test('keeps screen awake across overlapping player and conversion holders', () async {
      final events = <bool>[];
      WakelockCoordinator.setDriverForTest((enabled) async {
        events.add(enabled);
      });

      await WakelockCoordinator.acquire('player_screen');
      await WakelockCoordinator.acquire('conversion');
      expect(events, [true]);

      // Conversion finishes -> player_screen still holds lock, so screen stays ON.
      await WakelockCoordinator.release('conversion');
      expect(WakelockCoordinator.isActive, isTrue);
      expect(events, [true]);

      // User leaves PlayerScreen -> now lock releases cleanly.
      await WakelockCoordinator.release('player_screen');
      expect(WakelockCoordinator.isActive, isFalse);
      expect(events, [true, false]);
    });
  });

  group('AudioPlayerService playlist sync', () {
    AudioBatchRecord doneBatch(int idx) => AudioBatchRecord(
      bookId: 'b1',
      batchIndex: idx,
      chapterIndex: 0,
      chapterTitle: 'Cap $idx',
      localAudioPath: '/tmp/batch_$idx.wav',
      status: 'done',
    );

    test('inserts out-of-order batches at exact sorted playlist indices', () {
      final loaded = [doneBatch(50)];
      final incoming = [doneBatch(10), doneBatch(30), doneBatch(50), doneBatch(60)];

      final plan = AudioPlayerService.computeInsertions(loaded, incoming);
      expect(plan.length, 3);

      final simulated = List<AudioBatchRecord>.of(loaded);
      for (final (insertAt, batch) in plan) {
        simulated.insert(insertAt, batch);
      }
      expect(simulated.map((b) => b.batchIndex).toList(), [10, 30, 50, 60]);
    });
  });

  group('LocalPdfProcessor — Per-Batch Page Tracking', () {
    test('assigns exact 1-based pageNumber to every batch across multi-page chapters', () {
      final manifest = LocalPdfProcessor.preparePagesToManifest(
        rawPages: [
          'Page one has a full opening sentence for testing page tracking.',
          'Page two continues the same chapter with another clear sentence.',
          'Page three finishes the chapter cleanly on the third PDF page.',
        ],
        chunksPerBatch: 1,
      );

      expect(manifest.batches.length, 3);
      expect(manifest.batches[0].pageNumber, 1);
      expect(manifest.batches[1].pageNumber, 2);
      expect(manifest.batches[2].pageNumber, 3);
    });
  });

  group('PdfKaraokeAligner — Direct PDF Word Highlighting', () {
    test('aligns spoken sentence and active word onto normalized PDF boxes including kerning splits', () {
      const layout = PdfPageWordLayout(
        pageIndex: 0,
        pageWidth: 612,
        pageHeight: 792,
        words: [
          PdfWordBox(text: 'Header', normLeft: 0.1, normTop: 0.05, normWidth: 0.1, normHeight: 0.02),
          PdfWordBox(text: 'Y', normLeft: 0.1, normTop: 0.2, normWidth: 0.02, normHeight: 0.02),
          PdfWordBox(text: 'ang', normLeft: 0.12, normTop: 0.2, normWidth: 0.05, normHeight: 0.02),
          PdfWordBox(text: 'Dong', normLeft: 0.18, normTop: 0.2, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'looked', normLeft: 0.27, normTop: 0.2, normWidth: 0.1, normHeight: 0.02),
          PdfWordBox(text: 'up.', normLeft: 0.38, normTop: 0.2, normWidth: 0.05, normHeight: 0.02),
        ],
      );

      final match = PdfKaraokeAligner.align(
        layout: layout,
        spokenWords: const ['Yang', 'Dong', 'looked', 'up.'],
        activeWordIndex: 2,
      );

      expect(match.sentenceBoxes.length, greaterThanOrEqualTo(4));
      expect(match.activeWordBox?.text, 'looked');
    });

    test('matches exact top-of-page heading instead of scattered bottom-of-page lookalikes', () {
      const layout = PdfPageWordLayout(
        pageIndex: 0,
        pageWidth: 612,
        pageHeight: 792,
        words: [
          PdfWordBox(text: 'Broadcast', normLeft: 0.3, normTop: 0.1, normWidth: 0.1, normHeight: 0.02),
          PdfWordBox(text: 'Era,', normLeft: 0.41, normTop: 0.1, normWidth: 0.05, normHeight: 0.02),
          PdfWordBox(text: 'Year', normLeft: 0.47, normTop: 0.1, normWidth: 0.05, normHeight: 0.02),
          PdfWordBox(text: '7', normLeft: 0.53, normTop: 0.1, normWidth: 0.02, normHeight: 0.02),
          PdfWordBox(text: 'Sophon', normLeft: 0.56, normTop: 0.1, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'After', normLeft: 0.1, normTop: 0.85, normWidth: 0.06, normHeight: 0.02),
          PdfWordBox(text: 'the', normLeft: 0.17, normTop: 0.85, normWidth: 0.04, normHeight: 0.02),
          PdfWordBox(text: 'broadcast', normLeft: 0.22, normTop: 0.85, normWidth: 0.1, normHeight: 0.02),
          PdfWordBox(text: 'of', normLeft: 0.33, normTop: 0.85, normWidth: 0.03, normHeight: 0.02),
          PdfWordBox(text: 'six', normLeft: 0.37, normTop: 0.85, normWidth: 0.04, normHeight: 0.02),
          PdfWordBox(text: 'years', normLeft: 0.42, normTop: 0.85, normWidth: 0.06, normHeight: 0.02),
          PdfWordBox(text: 'ago,', normLeft: 0.49, normTop: 0.85, normWidth: 0.05, normHeight: 0.02),
          PdfWordBox(text: 'Sophon', normLeft: 0.55, normTop: 0.85, normWidth: 0.08, normHeight: 0.02),
        ],
      );

      final match = PdfKaraokeAligner.align(
        layout: layout,
        spokenWords: const ['Broadcast', 'Era,', 'Year', '7', 'Sophon'],
        activeWordIndex: 3,
      );

      expect(match.activeWordBox?.text, '7');
      expect(match.activeWordBox?.normTop, 0.1);
    });

    test('detects cross-page spillover on Page N and aligns continuation suffix on Page N+1', () {
      const spoken = [
        'The', 'expedition', 'crossed', 'the', 'frozen', 'river',
        'while', 'bright', 'stars', 'vanished', 'behind', 'the', 'ridge.',
      ];
      // Page 10 ends with the first 6 words of the cross-page sentence.
      const page10 = PdfPageWordLayout(
        pageIndex: 9,
        pageWidth: 612,
        pageHeight: 792,
        words: [
          PdfWordBox(text: 'Earlier', normLeft: 0.1, normTop: 0.2, normWidth: 0.1, normHeight: 0.02),
          PdfWordBox(text: 'paragraph.', normLeft: 0.21, normTop: 0.2, normWidth: 0.12, normHeight: 0.02),
          PdfWordBox(text: 'The', normLeft: 0.1, normTop: 0.88, normWidth: 0.05, normHeight: 0.02),
          PdfWordBox(text: 'expedition', normLeft: 0.16, normTop: 0.88, normWidth: 0.12, normHeight: 0.02),
          PdfWordBox(text: 'crossed', normLeft: 0.29, normTop: 0.88, normWidth: 0.09, normHeight: 0.02),
          PdfWordBox(text: 'the', normLeft: 0.39, normTop: 0.88, normWidth: 0.04, normHeight: 0.02),
          PdfWordBox(text: 'frozen', normLeft: 0.44, normTop: 0.88, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'river', normLeft: 0.53, normTop: 0.88, normWidth: 0.07, normHeight: 0.02),
        ],
      );
      // Page 11 starts with a running header + the remaining 7 words of the sentence!
      const page11 = PdfPageWordLayout(
        pageIndex: 10,
        pageWidth: 612,
        pageHeight: 792,
        words: [
          PdfWordBox(text: 'RunningHeader', normLeft: 0.4, normTop: 0.04, normWidth: 0.2, normHeight: 0.02),
          PdfWordBox(text: 'while', normLeft: 0.1, normTop: 0.12, normWidth: 0.07, normHeight: 0.02),
          PdfWordBox(text: 'bright', normLeft: 0.18, normTop: 0.12, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'stars', normLeft: 0.27, normTop: 0.12, normWidth: 0.07, normHeight: 0.02),
          PdfWordBox(text: 'vanished', normLeft: 0.35, normTop: 0.12, normWidth: 0.1, normHeight: 0.02),
          PdfWordBox(text: 'behind', normLeft: 0.46, normTop: 0.12, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'the', normLeft: 0.55, normTop: 0.12, normWidth: 0.04, normHeight: 0.02),
          PdfWordBox(text: 'ridge.', normLeft: 0.60, normTop: 0.12, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'Next', normLeft: 0.1, normTop: 0.25, normWidth: 0.06, normHeight: 0.02),
          PdfWordBox(text: 'chapter.', normLeft: 0.17, normTop: 0.25, normWidth: 0.1, normHeight: 0.02),
        ],
      );

      // 1) Reading word 4 ("frozen") on Page 10 -> highlighted on Page 10, not past page end.
      final m10Before = PdfKaraokeAligner.align(
        layout: page10,
        spokenWords: spoken,
        activeWordIndex: 4,
      );
      expect(m10Before.activeWordBox?.text, 'frozen');
      expect(m10Before.isActiveWordPastPageEnd, isFalse);

      // 2) Reading word 8 ("stars") -> crosses past end of Page 10!
      final m10Past = PdfKaraokeAligner.align(
        layout: page10,
        spokenWords: spoken,
        activeWordIndex: 8,
      );
      expect(m10Past.isActiveWordPastPageEnd, isTrue);

      // 3) On Page 11, continuation aligner matches the top-of-page-11 suffix and highlights "stars"!
      final m11Active = PdfKaraokeAligner.align(
        layout: page11,
        spokenWords: spoken,
        activeWordIndex: 8,
      );
      expect(m11Active.sentenceBoxes.length, 7);
      expect(m11Active.activeWordBox?.text, 'stars');
      expect(m11Active.isActiveWordBeforePageStart, isFalse);

      // 4) Rewinding to word 3 ("the" on Page 10) while viewing Page 11 flags flip-back!
      final m11Rewind = PdfKaraokeAligner.align(
        layout: page11,
        spokenWords: spoken,
        activeWordIndex: 3,
      );
      expect(m11Rewind.isActiveWordBeforePageStart, isTrue);
    });

    test('LocalBatch.previewText never truncates sentences longer than 140 chars', () {
      const longText =
          'The Earth Security Force and the droplets had made every effort to seek him out and kill him, '
          'but somehow, he had managed to evade them. Not even the sophons could locate him.';
      const batch = LocalBatch(
        batchIndex: 0,
        chapterIndex: 0,
        chapterTitle: 'Cap',
        chunks: [
          LocalTextChunk(chunkIndex: 0, chapterIndex: 0, text: longText),
        ],
      );
      expect(batch.previewText, longText);
      expect(batch.previewText.length, greaterThan(170));
    });

    test('stripRepeatedHeadersFooters preserves paragraph/heading breaks so titles are standalone batches', () {
      final manifest = LocalPdfProcessor.preparePagesToManifest(
        rawPages: [
          'Running Header\nBroadcast Era, Year 7 Sophon\n\nFor the first time, humanity witnessed the extinction of a civilization.\n1',
          'Running Header\nHowever, the anticipated mass hysteria did not occur.\n\nEver since the Great Ravine, humanity lived in a democratic society.\n2',
          'Running Header\nOn the third day, Sophon invited Cheng Xin and Luo Ji to tea.\n3',
        ],
        tocEntries: const [('Broadcast Era, Year 7 Sophon', 0)],
        chunksPerBatch: 1,
        maxChunkChars: 220,
      );

      // The chapter title MUST be its own standalone batch, never glued to "For the first time...".
      expect(manifest.batches.first.chunks.first.text, 'Broadcast Era, Year 7 Sophon');
      expect(
        manifest.batches[1].chunks.first.text,
        startsWith('For the first time, humanity witnessed'),
      );
    });
  });

  group('WavUtils & VoiceProfileRecord (Voice Cloning)', () {
    test('encodes, decodes, trims silence, and peak-normalizes 16-bit PCM WAV', () {
      const sampleRate = 24000;
      final raw = Float32List(sampleRate * 9 ~/ 10);
      for (var i = sampleRate * 2 ~/ 10; i < sampleRate * 7 ~/ 10; i++) {
        raw[i] = i.isEven ? 0.4 : -0.4;
      }

      final encoded = WavUtils.encodePcm16Wav(raw, sampleRate);
      final decoded = WavUtils.decodePcm16Wav(encoded);
      expect(decoded.sampleRate, sampleRate);
      expect(decoded.samples.length, raw.length);

      final prepared = WavUtils.prepareReferenceAudio(decoded);
      // 0.5s signal + 60ms leading/trailing edge padding = 0.62s
      expect(prepared.durationSec, closeTo(0.62, 0.03));
      var maxAmp = 0.0;
      var sum = 0.0;
      for (final s in prepared.samples) {
        if (s.abs() > maxAmp) maxAmp = s.abs();
        sum += s;
      }
      // Safe -3 dB (~0.71) peak normalization and centered near 0 DC offset.
      expect(maxAmp, closeTo(0.71, 0.04));
      expect((sum / prepared.samples.length).abs(), lessThan(0.01));
    });

    test('prepareReferenceAudio strips DC offset and attenuates stationary background noise floor', () {
      const sr = 24000;
      final raw = Float32List(sr * 2);
      // 0.5s low-level background hiss + DC offset + 1.0s strong speech + 0.5s hiss
      for (var i = 0; i < raw.length; i++) {
        final hiss = (i % 7 - 3) * 0.006; // stationary noise floor ~0.012 RMS
        final speech = (i >= sr ~/ 2 && i < sr * 3 ~/ 2)
            ? ((i % 40 < 20) ? 0.35 : -0.35) // 600 Hz speech-like tone
            : 0.0;
        raw[i] = (0.18 + hiss + speech).clamp(-1.0, 1.0); // +0.18 DC offset!
      }
      final prepared = WavUtils.prepareReferenceAudio(
        DecodedWav(samples: raw, sampleRate: sr),
        silenceThreshold: 0.005,
      );
      var mean = 0.0;
      for (final s in prepared.samples) {
        mean += s;
      }
      mean /= prepared.samples.length;
      // DC offset of +0.18 is completely removed.
      expect(mean.abs(), lessThan(0.01));
    });

    test('resolves exact language sample first and falls back cross-lingually', () {
      final now = DateTime.utc(2026, 12, 24);
      final esSample = VoiceSampleRecord(
        id: 'p1_es',
        profileId: 'p1',
        language: 'es',
        wavPath: '/tmp/es.wav',
        durationSec: 8.5,
        createdAt: now,
      );
      final enSample = VoiceSampleRecord(
        id: 'p1_en',
        profileId: 'p1',
        language: 'en',
        wavPath: '/tmp/en.wav',
        durationSec: 9.2,
        createdAt: now,
      );

      final bilingual = VoiceProfileRecord(
        id: 'p1',
        name: 'Mi Voz',
        createdAt: now,
        samples: [esSample, enSample],
      );
      expect(bilingual.resolveSampleForLanguage('es')?.id, 'p1_es');
      expect(bilingual.resolveSampleForLanguage('en')?.id, 'p1_en');

      final esOnly = VoiceProfileRecord(
        id: 'p1',
        name: 'Solo ES',
        createdAt: now,
        samples: [esSample],
      );
      expect(esOnly.resolveSampleForLanguage('en')?.id, 'p1_es');
    });

    test('analyzeVoicePrompt rejects silent or too-short clips and accepts clean 6s+ speech', () {
      const sr = 24000;
      // Silent clip -> rejected
      final silent = WavUtils.analyzeVoicePrompt(
        DecodedWav(samples: Float32List(sr * 8), sampleRate: sr),
      );
      expect(silent.isAcceptable, isFalse);

      // Too short (2s) -> rejected
      final shortSamples = Float32List(sr * 2);
      for (var i = 0; i < shortSamples.length; i++) {
        shortSamples[i] = i.isEven ? 0.3 : -0.3;
      }
      final tooShort = WavUtils.analyzeVoicePrompt(
        DecodedWav(samples: shortSamples, sampleRate: sr),
      );
      expect(tooShort.isAcceptable, isFalse);

      // Clean 6.5s clip -> accepted with no warning
      final cleanSamples = Float32List((sr * 6.5).round());
      for (var i = 0; i < cleanSamples.length; i++) {
        cleanSamples[i] = i.isEven ? 0.35 : -0.35;
      }
      final good = WavUtils.analyzeVoicePrompt(
        DecodedWav(samples: cleanSamples, sampleRate: sr),
      );
      expect(good.isAcceptable, isTrue);
      expect(good.warningMessage, isNull);
    });

    test('preparePocketUtterances strips quotes and splits long dialogue into short stable chunks', () {
      const text =
          'The fleet chief said, "Please recite the entirety of your conversation , '
          'Don\'t omit any details that you can recall. Every word may be important". '
          'Then the members of the special team left the room one by one.';
      final utterances = LocalPocketTtsService.preparePocketUtterances(text);
      expect(utterances.length, greaterThanOrEqualTo(2));
      for (final u in utterances) {
        expect(u.contains('"'), isFalse);
        expect(u.length, lessThanOrEqualTo(145));
      }
    });

    test('PocketModelVariant.fromId and effectiveVariantFor route ES to multilingual while keeping EN choice', () {
      expect(
        PocketModelVariant.fromId('sherpa_fp32_en'),
        PocketModelVariant.sherpaFp32En,
      );
      expect(
        PocketModelVariant.fromId('sherpa_int8_en'),
        PocketModelVariant.sherpaInt8En,
      );
      expect(
        PocketModelVariant.fromId('haex_int8_multi'),
        PocketModelVariant.haexInt8Multi,
      );
      expect(
        PocketModelVariant.fromId('kevin_fp32_es'),
        PocketModelVariant.kevinFp32Es,
      );
      expect(
        PocketModelVariant.fromId('unknown_id'),
        PocketModelVariant.sherpaFp32En,
      );

      // EN respects user-chosen official FP32 or INT8 checkpoint
      expect(
        PocketModelManager.effectiveVariantFor('en', PocketModelVariant.sherpaFp32En),
        PocketModelVariant.sherpaFp32En,
      );
      expect(
        PocketModelManager.effectiveVariantFor('en', PocketModelVariant.sherpaInt8En),
        PocketModelVariant.sherpaInt8En,
      );
      // ES-only FP32 routes EN books cleanly to Official FP32 EN
      expect(
        PocketModelManager.effectiveVariantFor('en', PocketModelVariant.kevinFp32Es),
        PocketModelVariant.sherpaFp32En,
      );
      // ES uses kevinFp32Es when selected, or routes EN-only variants to haexInt8Multi
      expect(
        PocketModelManager.effectiveVariantFor('es', PocketModelVariant.kevinFp32Es),
        PocketModelVariant.kevinFp32Es,
      );
      expect(
        PocketModelManager.effectiveVariantFor('es', PocketModelVariant.sherpaFp32En),
        PocketModelVariant.haexInt8Multi,
      );
      expect(
        PocketModelManager.effectiveVariantFor('es', PocketModelVariant.sherpaInt8En),
        PocketModelVariant.haexInt8Multi,
      );
    });

    test('TtsEngineOption.pocketPreset bundles valid 24kHz PCM WAV assets for every voice', () {
      const engine = TtsEngineOption.pocketPreset;
      expect(engine.isLocal, isTrue);
      expect(engine.supportsVoiceCloning, isFalse);
      expect(engine.voices.length, 4);
      for (final v in engine.voices) {
        final f = File('assets/pocket_voices/${v.id}.wav');
        expect(f.existsSync(), isTrue, reason: 'Missing preset WAV: ${f.path}');
        final decoded = WavUtils.decodePcm16Wav(f.readAsBytesSync());
        expect(decoded.sampleRate, 24000);
        expect(decoded.durationSec, greaterThanOrEqualTo(5.0));
      }
    });
  });

  group('AudioPlayerService.computeSkipTarget (Cross-Batch ±10s)', () {
    AudioBatchRecord batchWithDur(int idx, double sec) => AudioBatchRecord(
      bookId: 'b1',
      batchIndex: idx,
      chapterIndex: 0,
      chapterTitle: 'Cap 1',
      localAudioPath: '/tmp/b_$idx.wav',
      durationSec: sec,
      status: 'done',
    );

    test('+10s crosses multiple short batches seamlessly', () {
      final batches = [
        batchWithDur(0, 4.0),
        batchWithDur(1, 3.5),
        batchWithDur(2, 5.0),
        batchWithDur(3, 6.0),
      ];
      final target = AudioPlayerService.computeSkipTarget(
        currentIndex: 0,
        currentPosition: const Duration(milliseconds: 1000),
        currentDuration: const Duration(milliseconds: 4000),
        loadedBatches: batches,
        delta: const Duration(seconds: 10),
      );
      expect(target.index, 2);
      expect(target.position.inMilliseconds, 3500);
    });

    test('-10s crosses backward into earlier batches and clamps at start', () {
      final batches = [
        batchWithDur(0, 4.0),
        batchWithDur(1, 3.5),
        batchWithDur(2, 5.0),
      ];
      final clamped = AudioPlayerService.computeSkipTarget(
        currentIndex: 2,
        currentPosition: const Duration(milliseconds: 2000),
        currentDuration: const Duration(milliseconds: 5000),
        loadedBatches: batches,
        delta: const Duration(seconds: -10),
      );
      expect(clamped.index, 0);
      expect(clamped.position, Duration.zero);

      final mid = AudioPlayerService.computeSkipTarget(
        currentIndex: 2,
        currentPosition: const Duration(milliseconds: 4000),
        currentDuration: const Duration(milliseconds: 5000),
        loadedBatches: batches,
        delta: const Duration(seconds: -10),
      );
      expect(mid.index, 0);
      expect(mid.position.inMilliseconds, 1500);
    });
  });

  group('LocalPdfProcessor — v2 Slicing Invariants & Surgical Chapter Splice', () {
    test('never splits abbreviations, initials, decimals, or short quoted dialogue', () {
      const sample =
          'Dr. Smith and J. R. R. Tolkien checked Fig. 2 at 3.14 p.m. '
          'She shouted, "Wait! Stop!" and ran toward Sr. García. '
          'Next sentence begins cleanly.';
      final sentences = LocalPdfProcessor.splitIntoSentences(sample);
      expect(sentences.length, 3);
      expect(sentences[0], contains('Dr. Smith'));
      expect(sentences[0], contains('J. R. R. Tolkien'));
      expect(sentences[0], contains('3.14'));
      expect(sentences[1], 'She shouted, "Wait! Stop!" and ran toward Sr. García.');
      expect(sentences[2], 'Next sentence begins cleanly.');
    });

    test('heals fake mid-sentence paragraph breaks and bridges PDF page breaks', () {
      const brokenPara =
          'When she opened the heavy wooden door\n\n'
          'the entire hall was completely silent.\n\n'
          'Then a bell rang.';
      final cleaned = LocalPdfProcessor.cleanTextForTts(brokenPara);
      expect(cleaned.split('\n\n').length, 2);
      expect(
        cleaned.split('\n\n').first,
        'When she opened the heavy wooden door the entire hall was completely silent.',
      );

      final bridged = LocalPdfProcessor.mergePageBreakSentences(const [
        (pageNumber: 4, text: 'The expedition crossed the river while'),
        (
          pageNumber: 5,
          text: 'the stars vanished behind the ridge. Dawn broke over the valley.',
        ),
      ]);
      expect(bridged.length, 2);
      expect(bridged[0].pageNumber, 4);
      expect(
        bridged[0].text,
        'The expedition crossed the river while the stars vanished behind the ridge.',
      );
      expect(bridged[1].pageNumber, 5);
      expect(bridged[1].text, 'Dawn broke over the valley.');
    });

    test('never chops words mid-token when splitting very long sentences', () {
      final longSentence = List.generate(35, (i) => 'word$i').join(' ');
      final chunks = LocalPdfProcessor.splitIntoTtsChunks(
        longSentence,
        maxChars: 80,
      );
      expect(chunks.length, greaterThan(1));
      // Rejoining all chunks must match the exact original word sequence.
      expect(chunks.join(' '), longSentence);
    });

    test('maximizes cohesion, eliminates tiny leftovers, and prefers punctuation marks', () {
      // 3 sentences where greedy packing at maxChars=140 would produce
      // [100] + [100] + [28 leftover], whereas cohesive DP balances them cleanly!
      const para =
          'The observatory stood high above the silent valley where stars burned cold. '
          'Every night the astronomers recorded faint signals from distant galaxies. '
          'Tonight was different.';
      final chunks = LocalPdfProcessor.splitIntoTtsChunks(
        para,
        maxChars: 150,
        minChars: 65,
      );
      expect(chunks.length, 2);
      // Neither chunk is a tiny leftover stub, and both end on terminal punctuation.
      for (final c in chunks) {
        expect(c.length, greaterThanOrEqualTo(65));
        expect(c.endsWith('.'), isTrue);
      }

      // Long sentence with a clear semicolon near the middle: must split right on `;`!
      const longClause =
          'The ancient library held thousands of forgotten manuscripts from every corner of the empire; '
          'yet only a handful of scholars still knew how to decipher the oldest astronomical charts.';
      final clauseChunks = LocalPdfProcessor.splitIntoTtsChunks(
        longClause,
        maxChars: 130,
        minChars: 55,
      );
      expect(clauseChunks.length, 2);
      expect(clauseChunks.first.endsWith(';'), isTrue);
      expect(clauseChunks.last.length, greaterThanOrEqualTo(60));
    });

    test('spliceChapterBatches replaces ONLY target chapter and preserves other chapters untouched', () {
      final existing = [
        const AudioBatchRecord(
          bookId: 'b1',
          batchIndex: 0,
          chapterIndex: 0,
          chapterTitle: 'Cap 1',
          localAudioPath: '/tmp/c0_b0.wav',
          durationSec: 5.0,
          status: 'done',
          previewText: 'Cap 1 old',
          slicingVersion: 'v1-legacy',
        ),
        const AudioBatchRecord(
          bookId: 'b1',
          batchIndex: 1,
          chapterIndex: 1,
          chapterTitle: 'Cap 2',
          localAudioPath: '/tmp/c1_b1.wav',
          durationSec: 4.0,
          status: 'done',
          previewText: 'Cap 2 old broken',
          slicingVersion: 'v1-legacy',
        ),
        const AudioBatchRecord(
          bookId: 'b1',
          batchIndex: 2,
          chapterIndex: 2,
          chapterTitle: 'Cap 3',
          localAudioPath: '/tmp/c2_b2.wav',
          durationSec: 6.0,
          status: 'done',
          previewText: 'Cap 3 kept',
          slicingVersion: 'v1-legacy',
        ),
      ];
      const toc = [
        TocEntry(title: 'Cap 1', level: 0, pageNumber: 1, startBatchIndex: 0, endBatchIndex: 0, source: 'headings'),
        TocEntry(title: 'Cap 2', level: 0, pageNumber: 2, startBatchIndex: 1, endBatchIndex: 1, source: 'headings'),
        TocEntry(title: 'Cap 3', level: 0, pageNumber: 3, startBatchIndex: 2, endBatchIndex: 2, source: 'headings'),
      ];
      final replacementCap2 = [
        const LocalBatch(
          batchIndex: 0,
          chapterIndex: 1,
          chapterTitle: 'Cap 2',
          pageNumber: 2,
          chunks: [LocalTextChunk(chunkIndex: 0, chapterIndex: 1, text: 'Cap 2 new A.', pageNumber: 2)],
        ),
        const LocalBatch(
          batchIndex: 1,
          chapterIndex: 1,
          chapterTitle: 'Cap 2',
          pageNumber: 2,
          chunks: [LocalTextChunk(chunkIndex: 1, chapterIndex: 1, text: 'Cap 2 new B.', pageNumber: 2)],
        ),
      ];

      final res = LocalPdfProcessor.spliceChapterBatches(
        bookId: 'b1',
        existingBatches: existing,
        existingToc: toc,
        chapterIndex: 1,
        replacementChapterBatches: replacementCap2,
      );

      expect(res.batches.length, 4);
      // Cap 1 and Cap 3 remain done with their original audio untouched!
      expect(res.batches[0].isDone, isTrue);
      expect(res.batches[0].localAudioPath, '/tmp/c0_b0.wav');
      expect(res.batches[3].isDone, isTrue);
      expect(res.batches[3].localAudioPath, '/tmp/c2_b2.wav');
      expect(res.batches[3].batchIndex, 3);
      // Cap 2 is newly pending with latest slicingVersion
      expect(res.batches[1].isDone, isFalse);
      expect(res.batches[1].slicingVersion, LocalPdfProcessor.slicingVersion);
      expect(res.batches[2].slicingVersion, LocalPdfProcessor.slicingVersion);
      expect(res.staleAudioPaths, ['/tmp/c1_b1.wav']);
      expect(res.tocEntries[1].startBatchIndex, 1);
      expect(res.tocEntries[1].endBatchIndex, 2);
      expect(res.tocEntries[2].startBatchIndex, 3);
    });
  });

  group('ZipVoice ONNX integration', () {
    test('converts Misaki IPA to space-separated ZipVoice tokens.txt IPA', () {
      const valid = {
        'e', 'ɪ', 'a', 'o', 'ʊ', 'ɔ', 'ə', 'ɾ', 'd', 'ʒ', 't', 'ʃ', 'ɡ',
        'ˈ', 'ˌ', 'ː', 'h', 'n', 'k', 's', 'f', 'l', 'i',
      };
      // Diphthongs + stress + affricates + flap + ASCII g -> IPA ɡ
      expect(
        ZipVoiceLexiconBuilder.convertMisakiToZipVoiceTokens('təˈdA', valid),
        't ə ˈ d e ɪ',
      );
      expect(
        ZipVoiceLexiconBuilder.convertMisakiToZipVoiceTokens('ʧˈif', valid),
        't ʃ ˈ i f',
      );
      expect(
        ZipVoiceLexiconBuilder.convertMisakiToZipVoiceTokens('gˈOɪŋ', valid),
        'ɡ ˈ o ʊ ɪ', // ŋ filtered out because not in `valid`
      );
      expect(
        ZipVoiceLexiconBuilder.convertMisakiToZipVoiceTokens('lˈATᵊ', valid),
        'l ˈ e ɪ ɾ ə',
      );
    });

    test('builds ZipVoice lexicon file with core contractions', () {
      final tmpDir = Directory.systemTemp.createTempSync('zipvoice_lex_test_');
      try {
        final tokensFile = File('${tmpDir.path}/tokens.txt')
          ..writeAsStringSync(
            '_\t0\na\t1\nd\t2\ne\t3\nf\t4\nh\t5\ni\t6\nk\t7\nl\t8\nm\t9\n'
            'n\t10\no\t11\ns\t12\nt\t13\nv\t14\nw\t15\nz\t16\næ\t17\nð\t18\n'
            'ɑ\t19\nɔ\t20\nə\t21\nɛ\t22\nɜ\t23\nɡ\t24\nɪ\t25\nɹ\t26\nʃ\t27\n'
            'ʊ\t28\nʌ\t29\nˈ\t30\n',
          );
        final misakiFile = File('${tmpDir.path}/lexicon-us-en.txt')
          ..writeAsStringSync('today tədˈA\nchief ʧˈif\n');
        final outFile = File('${tmpDir.path}/lexicon_en.txt');

        final count = ZipVoiceLexiconBuilder.buildLexiconFile(
          tokensPath: tokensFile.path,
          sourceMisakiLexiconPath: misakiFile.path,
          outputLexiconPath: outFile.path,
        );

        expect(count, greaterThanOrEqualTo(30));
        final content = outFile.readAsStringSync();
        expect(content, contains('today t ə d ˈ e ɪ'));
        expect(content, contains('chief t ʃ ˈ i f'));
        expect(content, contains("don't d ˈ o ʊ n t"));
        expect(content, contains("isn't ˈ ɪ z ə n t"));
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('normalizes text and splits utterances for ZipVoice', () {
      final prepared = ZipVoiceLexiconBuilder.prepareZipVoiceText(
        'Dr. Smith said, "Pay \$50 in 2025!"',
      );
      expect(prepared, 'doctor smith said, pay fifty dollars in twenty twenty five!');

      final utterances = LocalZipVoiceTtsService.prepareZipVoiceUtterances(
        'The fleet chief said, "Please recite the entirety of your conversation. '
        'Do not omit any details that you can recall. Every word may be important."',
      );
      expect(utterances, isNotEmpty);
      expect(utterances.every((u) => !u.contains('"') && u == u.toLowerCase()), isTrue);
    });

    test('PocketModelVariant scopes ZipVoice strictly to English profiles', () {
      final enVariants = PocketModelVariant.variantsForLanguage('en');
      final esVariants = PocketModelVariant.variantsForLanguage('es');

      expect(enVariants, contains(PocketModelVariant.zipvoiceDistillInt8En));
      expect(esVariants, isNot(contains(PocketModelVariant.zipvoiceDistillInt8En)));
      expect(
        PocketModelVariant.resolveForLanguage('zipvoice_distill_int8_en', 'en'),
        PocketModelVariant.zipvoiceDistillInt8En,
      );
      expect(
        PocketModelVariant.resolveForLanguage('zipvoice_distill_int8_en', 'es'),
        PocketModelVariant.kevinFp32Es,
      );
    });
  });
}
