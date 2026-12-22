import 'package:flutter_test/flutter_test.dart';
import 'package:reader/core/local_tts/english_phonemizer.dart';
import 'package:reader/core/local_tts/local_pdf_processor.dart';
import 'package:reader/core/local_tts/spanish_phonemizer.dart';
import 'package:reader/data/models/book_models.dart';
import 'package:reader/features/player/player_screen.dart';
import 'package:reader/services/audio_player_service.dart';

/// Automated RSI (Recursive Self-Improvement) regression & quality eval suite.
///
/// Acts as the deterministic "ear & editor" for autonomous coding agents:
/// catches skipped English words, PDF kerning splits, broken TOC hierarchies,
/// Spanish phonemizer regressions, and out-of-order playlist desyncs in <3s.
void main() {
  group('RSI Eval — PDF Cleaning & Kerning Healing', () {
    test('heals novel kerning-split capitals across English names and prose', () {
      const cases = <(String input, String expected)>[
        ('Y ang Dong stood by the window.', 'Yang Dong stood by the window.'),
        ('Y e W enjie looked at the radar.', 'Ye Wenjie looked at the radar.'),
        ('T he T hree-B ody P roblem', 'The Three-Body Problem'),
        ('I n 1967, A nd I am reading A book.', 'In 1967, And I am reading A book.'),
        ('See Appendix B and C for details.', 'See Appendix B and C for details.'),
        ("That' s why it’ s true, don’ t worry, you’ re fine.", "That's why it's true, don't worry, you're fine."),
        ("I’ m sure we’ ve seen he’ ll know humanity’ s fate.", "I'm sure we've seen he'll know humanity's fate."),
      ];

      for (final (input, expected) in cases) {
        expect(
          LocalPdfProcessor.healKerningSplitWords(input, language: 'en'),
          expected,
          reason: 'Failed kerning heal on: "$input"',
        );
      }
    });

    test('extracts clean hierarchical TOC from untagged multi-chapter books', () {
      final manifest = LocalPdfProcessor.preparePagesToManifest(
        rawPages: const [
          'Title Header\nPROLOGUE\nIn the beginning there was silence across the stars and deep space.\n1',
          'Title Header\nChapter 1: The Madness Years\nY e W enjie watched the banners wave in Beijing during 1967.\n2',
          'Title Header\n1.1 Red Coast Base\nThe giant antenna pointed toward the sun waiting for a reply.\n3',
          'Title Header\nChapter 2: Silent Spring\nY ang Dong discovered anomalies in the particle accelerator data.\n4',
        ],
      );

      expect(manifest.language, 'en');
      expect(manifest.tocEntries.length, 4);
      expect(manifest.tocEntries.map((e) => e.title).toList(), [
        'PROLOGUE',
        'Chapter 1: The Madness Years',
        '1.1 Red Coast Base',
        'Chapter 2: Silent Spring',
      ]);
      expect(manifest.tocEntries[2].level, 1);
      // Verify kerning healing ran inside full manifest pipeline.
      final allText = manifest.batches
          .expand((b) => b.chunks)
          .map((c) => c.text)
          .join(' ');
      expect(allText, contains('Ye Wenjie'));
      expect(allText, contains('Yang Dong'));
      expect(allText, isNot(contains('Title Header')));
    });
  });

  group('RSI Eval — Zero-Skip English & Spanish Phonemization', () {
    const sampleLexicon = {
      'humanity': 'hjumˈænɪti',
      'tendency': 'tˈɛndənsi',
      'to': 'tu',
      'focus': 'fˈOkəs',
      'on': 'ɑn',
      'the': 'ðə',
      'and': 'ænd',
      'for': 'fɔɹ',
      'example': 'ɪɡzˈæmpəl',
      'that': 'ðæt',
      'is': 'ɪz',
      'doctor': 'dˈɑktəɹ',
      'professor': 'pɹəfˈɛsəɹ',
      'twenty': 'twˈɛnti',
      'six': 'sˈɪks',
      'percent': 'pəɹsˈɛnt',
      'dollars': 'dˈɑləɹz',
      'fifty': 'fˈɪfti',
      'in': 'ɪn',
      'two': 'tu',
      'thousand': 'θˈWzənd',
      'what': 'wˈʌt',
      'it': 'ɪt',
      'not': 'nˈɑt',
    };

    test('heals apostrophe-split contractions like "that\' s" into proper IPA', () {
      final ipa = EnglishPhonemizer.phonemize(
        "That' s what it’ s about, don’ t doubt it.",
        lexicon: sampleLexicon,
      );
      // "that's" -> ðæts (single merged token, NOT "ðæt ɛs")
      expect(ipa, contains('ðæts'));
      expect(ipa, isNot(contains('ðæt ɛs')));
      expect(ipa, contains('ɪts'));
    });

    test('produces non-empty IPA for every word (0% drop rate on tricky prose)', () {
      const trickySentences = [
        'Humanity’s tendency to focus on AI and PDFs in 2026.',
        'Dr. Ye Wenjie and Prof. Yang Dong checked the GPU (e.g. 50% faster, \$50).',
        'Real-time TTS works offline, i.e. zero cloud latency.',
      ];

      for (final sentence in trickySentences) {
        final ipa = EnglishPhonemizer.phonemize(
          sentence,
          lexicon: sampleLexicon,
        );
        expect(ipa.trim(), isNotEmpty, reason: 'Empty IPA for: "$sentence"');
        // Heuristic: IPA token count should be >= word count (proves no dropped words).
        final inputWordCount =
            RegExp(r'[A-Za-z0-9]+').allMatches(sentence).length;
        final ipaTokens = ipa.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).length;
        expect(
          ipaTokens,
          greaterThanOrEqualTo(inputWordCount),
          reason:
              'Dropped word detected in "$sentence" (words=$inputWordCount, ipaTokens=$ipaTokens, ipa="$ipa")',
        );
      }
    });

    test('Spanish phonemizer preserves all words and stress/digraph rules', () {
      const sentence =
          'El científico español estudió la lluvia, la guitarra y el niño rápido.';
      final ipa = SpanishPhonemizer.phonemize(sentence);
      final inWords = sentence.split(RegExp(r'\s+')).length;
      final outTokens = ipa.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).length;
      expect(outTokens, greaterThanOrEqualTo(inWords));
      expect(ipa, contains('ɲ'));
      expect(ipa, contains('ʝ'));
    });
  });

  group('RSI Eval — Out-of-Order Playlist & TOC Alignment', () {
    AudioBatchRecord done(int idx) => AudioBatchRecord(
      bookId: 'book-rsi',
      batchIndex: idx,
      chapterIndex: idx ~/ 10,
      chapterTitle: 'Chapter ${idx ~/ 10 + 1}',
      localAudioPath: '/tmp/batch_$idx.wav',
      durationSec: 4.2,
      status: 'done',
      previewText: 'Sentence $idx.',
    );

    test('maintains strict ascending 1:1 alignment across chaotic jump sequence', () {
      final jumpOrder = [42, 3, 99, 17, 0, 41, 43, 18, 1];
      final simulated = <AudioBatchRecord>[];
      final dbDone = <AudioBatchRecord>[];

      for (final idx in jumpOrder) {
        dbDone.add(done(idx));
        final plan = AudioPlayerService.computeInsertions(simulated, dbDone);
        for (final (insertAt, batch) in plan) {
          simulated.insert(insertAt, batch);
        }
        final expectedSorted = dbDone.map((b) => b.batchIndex).toList()..sort();
        expect(
          simulated.map((b) => b.batchIndex).toList(),
          expectedSorted,
          reason: 'Playlist drifted after jumping to batch $idx',
        );
      }
    });
  });

  group('RSI Eval — Weighted Karaoke Word Timing', () {
    test('allocates proportionally more time to long words and punctuation pauses', () {
      final words = ['A', 'in', 'electroencephalography,', 'and', 'extraordinary.'];
      // At 50% of audio duration, uniform indexing would already be on word 2/3,
      // while weighted timing stays on the long word "electroencephalography," (idx 2).
      expect(PlayerScreen.computeActiveKaraokeWordIndex(words, 0.02), 0);
      expect(PlayerScreen.computeActiveKaraokeWordIndex(words, 0.35), 2);
      expect(PlayerScreen.computeActiveKaraokeWordIndex(words, 0.55), 2);
      expect(PlayerScreen.computeActiveKaraokeWordIndex(words, 0.90), 4);
    });
  });
}
