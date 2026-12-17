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

  group('RSI UI Harness — Layout, Overflow & Interaction Checks', () {
    for (final entry in const [
      ('S25 Ultra (412x915)', Size(412, 915)),
      ('Compact Android (360x780)', Size(360, 780)),
    ]) {
      testWidgets('renders cleanly at ${entry.$1} with zero overflow', (
        tester,
      ) async {
        tester.view.physicalSize = entry.$2;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final state = _RsiStubAppState(
          initialBooks: [sampleBook()],
          kokoroReady: true,
        );
        addTearDown(state.dispose);

        await tester.pumpWidget(ReaderApp(appState: state));
        await tester.pumpAndSettle();

        // Persistent Offline Status Bar is always visible at the top.
        expect(find.text('MODO OFFLINE'), findsOneWidget);
        expect(find.text('The Three-Body Problem'), findsOneWidget);
        expect(find.text('Contenido'), findsOneWidget);

        // Open book contextual menu and verify Configurar lectura + Eliminar.
        await tester.tap(find.byType(PopupMenuButton<String>).first);
        await tester.pumpAndSettle();
        expect(find.text('Configurar lectura'), findsOneWidget);
        expect(find.text('Eliminar'), findsOneWidget);

        // Dismiss popup menu barrier inside Navigator, then switch to Settings tab.
        await tester.tapAt(const Offset(20, 400));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Colab GPU'));
        await tester.pumpAndSettle();
        expect(find.text('Ajustes de Motores TTS'), findsOneWidget);
      });
    }

    testWidgets('OfflineStatusBar reflects pending vs ready local Kokoro model', (
      tester,
    ) async {
      final state = _RsiStubAppState(kokoroReady: false);
      addTearDown(state.dispose);

      await tester.pumpWidget(ReaderApp(appState: state));
      await tester.pumpAndSettle();
      expect(find.text('OFFLINE • Modelo pendiente'), findsOneWidget);

      state.localKokoroReady = true;
      state.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('MODO OFFLINE'), findsOneWidget);
    });
  });
}
