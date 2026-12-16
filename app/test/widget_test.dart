import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reader/app_state.dart';
import 'package:reader/main.dart';

class _StubAppState extends ReaderAppState {
  @override
  Future<void> initialize() async {
    isLoading = false;
    notifyListeners();
  }
}

void main() {
  testWidgets('ReaderApp renders Library and Colab tabs', (tester) async {
    final stubState = _StubAppState();
    addTearDown(stubState.dispose);

    await tester.pumpWidget(ReaderApp(appState: stubState));
    await tester.pumpAndSettle();

    expect(find.text('Reader — Audiolibros'), findsOneWidget);
    expect(find.text('Tu biblioteca está vacía'), findsOneWidget);
    expect(find.text('Subir PDF'), findsOneWidget);

    await tester.tap(find.text('Colab GPU'));
    await tester.pumpAndSettle();

    expect(find.text('Ajustes de Motores TTS'), findsOneWidget);
    expect(find.text('Kokoro-82M Local (Offline)'), findsOneWidget);
    expect(find.byType(FilledButton), findsWidgets);
  });
}
