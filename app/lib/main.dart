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
  const ReaderApp({super.key, this.appState, this.homeOverride});

  final ReaderAppState? appState;
  final Widget? homeOverride;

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

  static ThemeData _buildLightTheme() {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2B4C7E),
      brightness: Brightness.light,
    );
    return _finalizeTheme(
      colorScheme: colorScheme,
      scaffoldBg: const Color(0xFFFAF8F5),
      navBarBg: const Color(0xFFF3EFEA),
    );
  }

  static ThemeData _buildSepiaTheme() {
    final base = ColorScheme.fromSeed(
      seedColor: const Color(0xFF8B5A2B),
      brightness: Brightness.light,
    );
    final colorScheme = base.copyWith(
      primary: const Color(0xFF7A4B22),
      onPrimary: const Color(0xFFFFFBF2),
      primaryContainer: const Color(0xFFE7D3B1),
      onPrimaryContainer: const Color(0xFF2E1B0B),
      secondary: const Color(0xFF6B533B),
      secondaryContainer: const Color(0xFFE9DEC5),
      onSecondaryContainer: const Color(0xFF33261A),
      surface: const Color(0xFFF4ECD8),
      onSurface: const Color(0xFF2C2219),
      onSurfaceVariant: const Color(0xFF5D4D3C),
      surfaceContainerLowest: const Color(0xFFFAF4E6),
      surfaceContainerLow: const Color(0xFFEDE2C8),
      surfaceContainer: const Color(0xFFE7D9B9),
      surfaceContainerHigh: const Color(0xFFE0CFA8),
      surfaceContainerHighest: const Color(0xFFD8C49B),
      outline: const Color(0xFF9C886C),
      outlineVariant: const Color(0xFFD2C1A0),
    );
    return _finalizeTheme(
      colorScheme: colorScheme,
      scaffoldBg: const Color(0xFFF4ECD8),
      navBarBg: const Color(0xFFEBE0C5),
    );
  }

  static ThemeData _buildDarkTheme() {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2B4C7E),
      brightness: Brightness.dark,
    );
    return _finalizeTheme(
      colorScheme: colorScheme,
      scaffoldBg: const Color(0xFF0E1014),
      navBarBg: const Color(0xFF14171D),
    );
  }

  static ThemeData _buildAmoledTheme() {
    final base = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4D7EC8),
      brightness: Brightness.dark,
    );
    final colorScheme = base.copyWith(
      surface: const Color(0xFF000000),
      onSurface: const Color(0xFFEAEAEA),
      onSurfaceVariant: const Color(0xFFA6AAB3),
      surfaceContainerLowest: const Color(0xFF000000),
      surfaceContainerLow: const Color(0xFF0A0B0E),
      surfaceContainer: const Color(0xFF111318),
      surfaceContainerHigh: const Color(0xFF171A21),
      surfaceContainerHighest: const Color(0xFF1E222B),
      outlineVariant: const Color(0xFF262A34),
    );
    return _finalizeTheme(
      colorScheme: colorScheme,
      scaffoldBg: const Color(0xFF000000),
      navBarBg: const Color(0xFF000000),
    );
  }

  static ThemeData _finalizeTheme({
    required ColorScheme colorScheme,
    required Color scaffoldBg,
    required Color navBarBg,
  }) {
    final isDark = colorScheme.brightness == Brightness.dark;
    return ThemeData(
      colorScheme: colorScheme,
      useMaterial3: true,
      scaffoldBackgroundColor: scaffoldBg,
      canvasColor: scaffoldBg,
      appBarTheme: AppBarTheme(
        backgroundColor: scaffoldBg,
        foregroundColor: colorScheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: colorScheme.outlineVariant.withAlpha(isDark ? 110 : 140),
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colorScheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colorScheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
      ),
      navigationBarTheme: NavigationBarThemeData(
        elevation: 0,
        height: 64,
        backgroundColor: navBarBg,
        surfaceTintColor: Colors.transparent,
        indicatorColor: colorScheme.primaryContainer,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _appState,
      builder: (context, _) {
        final (themeMode, lightTheme, darkTheme) = switch (_appState.appTheme) {
          AppThemeOption.system => (
            ThemeMode.system,
            _buildLightTheme(),
            _buildDarkTheme(),
          ),
          AppThemeOption.light => (
            ThemeMode.light,
            _buildLightTheme(),
            _buildDarkTheme(),
          ),
          AppThemeOption.sepia => (
            ThemeMode.light,
            _buildSepiaTheme(),
            _buildDarkTheme(),
          ),
          AppThemeOption.dark => (
            ThemeMode.dark,
            _buildLightTheme(),
            _buildDarkTheme(),
          ),
          AppThemeOption.amoled => (
            ThemeMode.dark,
            _buildLightTheme(),
            _buildAmoledTheme(),
          ),
        };

        return MaterialApp(
          title: 'Reader',
          debugShowCheckedModeBanner: false,
          themeMode: themeMode,
          theme: lightTheme,
          darkTheme: darkTheme,
          home: widget.homeOverride ?? Scaffold(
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
      },
    );
  }
}
