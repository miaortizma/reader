import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/auth/colab_auth_service.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.appState});

  final ReaderAppState appState;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _clientIdController = TextEditingController();
  final _redirectUrlController = TextEditingController();
  final _quotaProjectController = TextEditingController();

  bool _testingConnection = false;
  String? _connectionReport;

  @override
  void initState() {
    super.initState();
    _syncFields();
  }

  void _syncFields() {
    final cfg = widget.appState.authConfig;
    _clientIdController.text = cfg.clientId;
    _redirectUrlController.text = cfg.redirectUrl;
    _quotaProjectController.text = cfg.quotaProject;
  }

  @override
  void dispose() {
    _clientIdController.dispose();
    _redirectUrlController.dispose();
    _quotaProjectController.dispose();
    super.dispose();
  }

  Future<void> _saveConfig() async {
    await widget.appState.authService.saveConfig(
      ColabAuthConfig(
        clientId: _clientIdController.text,
        redirectUrl: _redirectUrlController.text,
        quotaProject: _quotaProjectController.text,
      ),
    );
    await widget.appState.refreshAuth();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Configuración guardada.')),
      );
    }
  }

  Future<void> _signInWithGoogle() async {
    await _saveConfig();
    try {
      await widget.appState.authService.signInWithGoogle();
      await widget.appState.refreshAuth();
      await widget.appState.refreshActiveOwnedRuntimes();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Conectado a Google Colab.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error OAuth: $e')),
        );
      }
    }
  }

  Future<void> _showManualTokenDialog() async {
    final tokenController = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pegar Token Dev (Colab CLI)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Útil para probar el endpoint MCP de inmediato usando un access token con scope colaboratory.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: tokenController,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Bearer Access Token',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );
    if (ok == true && tokenController.text.trim().isNotEmpty) {
      await _saveConfig();
      await widget.appState.authService.saveManualToken(
        accessToken: tokenController.text,
        quotaProject: _quotaProjectController.text,
      );
      await widget.appState.refreshAuth();
    }
    tokenController.dispose();
  }

  Future<void> _testColabConnection() async {
    setState(() {
      _testingConnection = true;
      _connectionReport = null;
    });
    try {
      final sub = await widget.appState.mcpClient.getSubscription();
      final specs = await widget.appState.mcpClient.listRuntimeSpecs();
      final eligibleGpus = specs
          .where((s) => s.eligible && s.isGpu)
          .map((s) => s.label)
          .toList();
      await widget.appState.refreshActiveOwnedRuntimes();
      setState(() {
        _connectionReport =
            'Plan: ${sub.displayName}\nGPUs elegibles: ${eligibleGpus.isEmpty ? "Ninguna" : eligibleGpus.join(", ")}';
      });
    } catch (e) {
      setState(() => _connectionReport = 'Error: $e');
    } finally {
      if (mounted) setState(() => _testingConnection = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.appState,
      builder: (context, _) {
        final creds = widget.appState.credentials;
        final activeRuntimes = widget.appState.activeOwnedRuntimes;

        return Scaffold(
          appBar: AppBar(title: const Text('Ajustes de Google Colab')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Estado de Sesión',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        creds == null
                            ? 'Desconectado'
                            : 'Conectado: ${creds.email ?? (creds.isManualToken ? "Token manual (Dev)" : "Cuenta Google")}',
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: _signInWithGoogle,
                            icon: const Icon(Icons.login),
                            label: const Text('Conectar con Google'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _showManualTokenDialog,
                            icon: const Icon(Icons.key),
                            label: const Text('Token Dev'),
                          ),
                          if (creds != null)
                            TextButton(
                              onPressed: () async {
                                await widget.appState.authService.signOut();
                                await widget.appState.refreshAuth();
                              },
                              child: const Text('Cerrar sesión'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Credenciales GCP / OAuth Android',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Ver docs/SETUP_COLAB_OAUTH.md para obtener tu Client ID y habilitar colaboratory.googleapis.com (gratis).',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _clientIdController,
                        decoration: const InputDecoration(
                          labelText: 'Android OAuth Client ID',
                          hintText: '123456-xxxx.apps.googleusercontent.com',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _redirectUrlController,
                        decoration: const InputDecoration(
                          labelText: 'Redirect URL (Client ID invertido)',
                          hintText: 'com.googleusercontent.apps.123456-xxxx:/oauth2redirect',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _quotaProjectController,
                        decoration: const InputDecoration(
                          labelText: 'GCP Quota Project ID',
                          hintText: 'mi-proyecto-colab',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          FilledButton.tonal(
                            onPressed: _saveConfig,
                            child: const Text('Guardar'),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _testingConnection
                                ? null
                                : _testColabConnection,
                            icon: _testingConnection
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.cloud_done_outlined),
                            label: const Text('Probar MCP'),
                          ),
                        ],
                      ),
                      if (_connectionReport != null) ...[
                        const SizedBox(height: 12),
                        SelectableText(_connectionReport!),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Control de GPUs de Reader',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Apagar GPU al terminar cada libro'),
                        subtitle: const Text(
                          'Solo apaga runtimes creados por Reader; nunca toca tus otros notebooks.',
                        ),
                        value: widget.appState.autoShutdownGpu,
                        onChanged: (v) {
                          setState(() => widget.appState.autoShutdownGpu = v);
                        },
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Runtimes propios activos: ${activeRuntimes.length}',
                      ),
                      if (activeRuntimes.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                Theme.of(context).colorScheme.error,
                            foregroundColor:
                                Theme.of(context).colorScheme.onError,
                          ),
                          onPressed: () async {
                            final count = await widget.appState
                                .shutdownAllOwnedRuntimes();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('$count GPU(s) apagada(s).'),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.power_settings_new),
                          label: const Text('Apagar GPUs ahora'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
