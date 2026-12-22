import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'features/library/library_screen.dart';
import 'features/settings/settings_screen.dart';
import 'widgets/offline_status_bar.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ReaderApp());
}

class ReaderApp extends StatefulWidget {
  const ReaderApp({super.key, this.appState});

  final ReaderAppState? appState;

  @override
  State<ReaderApp> createState() => _ReaderAppState();
}

class _ReaderAppState extends State<ReaderApp> {
  late final ReaderAppState _appState;
  late final bool _ownsAppState;
  int _tabIndex = 0;

  @override
  void initState() {
    super.initState();
    _ownsAppState = widget.appState == null;
    _appState = widget.appState ?? ReaderAppState();
    _appState.initialize();
  }

  @override
  void dispose() {
    if (_ownsAppState) {
      _appState.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Reader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF3F51B5),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF7986CB),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: Column(
          children: [
            OfflineStatusBar(
              appState: _appState,
              onPendingModelTap: () => setState(() => _tabIndex = 1),
            ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: IndexedStack(
                  index: _tabIndex,
                  children: [
                    LibraryScreen(appState: _appState),
                    SettingsScreen(appState: _appState),
                  ],
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tabIndex,
          onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.library_books_outlined),
              selectedIcon: Icon(Icons.library_books),
              label: 'Biblioteca',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: 'Ajustes',
            ),
          ],
        ),
      ),
    );
  }
}
