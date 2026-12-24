import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Deterministic architectural guardrails ("turn every recurring bug or
/// boundary violation into an automated check, never just a prose note").
void main() {
  final repoRoot = Directory.current.path.endsWith('app')
      ? Directory.current.parent
      : Directory.current;
  final libDir = Directory('${repoRoot.path}/app/lib');
  final workflowsDir = Directory('${repoRoot.path}/.github/workflows');

  List<File> dartFilesUnder(String relativeSubdir) {
    final dir = Directory('${libDir.path}/$relativeSubdir');
    if (!dir.existsSync()) return const [];
    return dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
  }

  group('Architecture & Repo Guardrails', () {
    test('core/ and data/ never import UI layers (features/ or material_ui)', () {
      final violations = <String>[];
      for (final folder in const ['core', 'data']) {
        for (final file in dartFilesUnder(folder)) {
          final content = file.readAsStringSync();
          if (content.contains('package:material_ui/') ||
              content.contains('package:flutter/material.dart') ||
              content.contains('/features/')) {
            violations.add(file.path);
          }
        }
      }
      expect(
        violations,
        isEmpty,
        reason:
            'Domain/data/engine layers must remain UI-agnostic. Violations: $violations',
      );
    });

    test(
      'ConversionService never calls db.upsertBook() (must preserve playback checkpoints)',
      () {
        final file = File('${libDir.path}/services/conversion_service.dart');
        expect(file.existsSync(), isTrue);
        final content = file.readAsStringSync();
        expect(
          content.contains('db.upsertBook('),
          isFalse,
          reason:
              'Use db.updateBookMetadataPreservingCheckpoint() in ConversionService so background synthesis never wipes playback progress.',
        );
      },
    );

    test(
      'PlayerScreen uses RenderBox viewport math instead of Scrollable.ensureVisible',
      () {
        final file = File('${libDir.path}/features/player/player_screen.dart');
        expect(file.existsSync(), isTrue);
        final content = file.readAsStringSync();
        expect(
          content.contains('Scrollable.ensureVisible('),
          isFalse,
          reason:
              'Scrollable.ensureVisible misbehaves across the reverse sliver of a centered CustomScrollView; use _animateKeyToViewportAlignment.',
        );
      },
    );

    test(
      'GitHub Actions workflows never use actions/checkout (SHA-256 git repo)',
      () {
        if (!workflowsDir.existsSync()) return;
        final violations = <String>[];
        for (final file in workflowsDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.yml') || f.path.endsWith('.yaml'))) {
          final content = file.readAsStringSync();
          if (content.contains('actions/checkout@')) {
            violations.add(file.path);
          }
        }
        expect(
          violations,
          isEmpty,
          reason:
              'This repository uses Git SHA-256 object format; workflows must use `git clone`, not actions/checkout. Violations: $violations',
        );
      },
    );
  });
}
