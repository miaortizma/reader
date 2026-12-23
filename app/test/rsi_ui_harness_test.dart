import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader/app_state.dart';
import 'package:reader/data/models/book_models.dart';
import 'package:reader/main.dart';

class _RsiStubAppState extends ReaderAppState {
  _RsiStubAppState({
    List<BookRecord> initialBooks = const [],
    bool kokoroReady = true,
  }) {
    books = initialBooks;
    localKokoroReady = kokoroReady;
    isLoading = false;
  }

  @override
  Future<void> initialize() async {
    isLoading = false;
    notifyListeners();
  }

  @override
  Future<void> refreshBooks() async {
    notifyListeners();
  }

  @override
  Future<void> refreshActiveOwnedRuntimes() async {
    notifyListeners();
  }
}

void main() {
  BookRecord sampleBook() {
    final now = DateTime.utc(2026, 12, 17);
    return BookRecord(
      id: 'book-3bp',
      title: 'The Three-Body Problem',
      pdfLocalPath: '/tmp/3bp.pdf',
      language: 'en',
      ttsEngine: TtsEngineOption.kokoroLocal.id,
      voice: 'af_heart',
      status: BookStatus.queued,
      totalBatches: 120,
      completedBatches: 0,
      tocEntries: const [
        TocEntry(
          title: 'PROLOGUE',
          level: 0,
          pageNumber: 1,
          startBatchIndex: 0,
          endBatchIndex: 14,
          source: 'headings',
        ),
        TocEntry(
          title: 'Chapter 1: The Madness Years',
          level: 0,
          pageNumber: 5,
          startBatchIndex: 15,
          endBatchIndex: 60,
          source: 'headings',
        ),
      ],
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<void> capturePng(
    WidgetTester tester,
    GlobalKey boundaryKey,
    String fileName,
  ) async {
    await tester.runAsync(() async {
      final boundary =
          boundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) return;
      final outDir = Directory('../build/rsi_screenshots');
      outDir.createSync(recursive: true);
      final file = File('${outDir.path}/$fileName');
      file.writeAsBytesSync(byteData.buffer.asUint8List());
    });
  }

  group('RSI UI Harness — Layout, Overflow & Interaction Checks', () {
    for (final entry in const [
      ('S25 Ultra (412x915)', 's25', Size(412, 915)),
      ('Compact Android (360x780)', 'compact', Size(360, 780)),
    ]) {
      testWidgets('renders cleanly at ${entry.$1} with zero overflow', (
        tester,
      ) async {
        tester.view.physicalSize = entry.$3;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final captureKey = GlobalKey();
        final state = _RsiStubAppState(
          initialBooks: [sampleBook()],
          kokoroReady: true,
        );
        addTearDown(state.dispose);

        await tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: ReaderApp(appState: state),
          ),
        );
        await tester.pumpAndSettle();

        // Persistent Offline Status Bar is always visible at the top.
        expect(find.text('MODO OFFLINE'), findsOneWidget);
        expect(find.text('The Three-Body Problem'), findsOneWidget);
        expect(find.text('Abrir'), findsOneWidget);
        await capturePng(tester, captureKey, 'library_${entry.$2}.png');

        // Open book contextual menu and verify Configurar lectura + Estadísticas técnicas + Eliminar.
        await tester.tap(find.byType(PopupMenuButton<String>).first);
        await tester.pumpAndSettle();
        expect(find.text('Configurar lectura'), findsOneWidget);
        expect(find.text('Estadísticas técnicas'), findsOneWidget);
        expect(find.text('Eliminar'), findsOneWidget);

        // Dismiss popup menu barrier inside Navigator, then switch to Settings tab.
        await tester.tapAt(const Offset(20, 400));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ajustes'));
        await tester.pumpAndSettle();
        expect(find.text('Voz Offline (Kokoro)'), findsOneWidget);
        await capturePng(tester, captureKey, 'settings_${entry.$2}.png');
      });
    }

    testWidgets('OfflineStatusBar reflects pending vs ready local Kokoro model', (
      tester,
    ) async {
      final state = _RsiStubAppState(kokoroReady: false);
      addTearDown(state.dispose);

      await tester.pumpWidget(ReaderApp(appState: state));
      await tester.pumpAndSettle();
      expect(find.text('OFFLINE • Toca para descargar voz'), findsOneWidget);

      state.localKokoroReady = true;
      state.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('MODO OFFLINE'), findsOneWidget);
    });
  });
}
