import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/auth/colab_auth_service.dart';
import 'voice_profiles_sheet.dart';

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
  String? _authError;
  bool _fieldsInitialized = false;

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_onAppStateChanged);
    _syncFieldsIfNeeded();
  }

  void _onAppStateChanged() {
    _syncFieldsIfNeeded();
  }

  void _syncFieldsIfNeeded() {
    if (_fieldsInitialized) return;
    final cfg = widget.appState.authConfig;
    if (cfg.isOAuthConfigured || !widget.appState.isLoading) {
      _clientIdController.text = cfg.clientId;
      _redirectUrlController.text = cfg.redirectUrl;
      _quotaProjectController.text = cfg.quotaProject;
      _fieldsInitialized = true;
    }
  }

  @override
  void dispose() {
    widget.appState.removeListener(_onAppStateChanged);
    _clientIdController.dispose();
    _redirectUrlController.dispose();
    _quotaProjectController.dispose();
    super.dispose();
  }

  Future<void> _saveDevConfig() async {
    await widget.appState.authService.saveConfig(
      ColabAuthConfig(
        clientId: _clientIdController.text,
        redirectUrl: _redirectUrlController.text,
        quotaProject: _quotaProjectController.text,
      ),
    );
    await widget.appState.refreshAuth();
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(content: Text('Configuración de desarrollo guardada.')),
        );
    }
  }

  Future<void> _signInWithGoogle() async {
    setState(() => _authError = null);
    try {
      await widget.appState.signInWithGoogle();
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            const SnackBar(content: Text('Conectado a Google Colab.')),
          );
      }
    } catch (e) {
      final message = e.toString().toLowerCase().contains('cancel')
          ? 'Inicio de sesión cancelado.'
          : 'No se pudo conectar con Google: $e';
      if (mounted) {
        setState(() => _authError = message);
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(message)));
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
      await widget.appState.authService.saveManualToken(
        accessToken: tokenController.text,
        quotaProject: _quotaProjectController.text.trim().isNotEmpty
            ? _quotaProjectController.text
            : widget.appState.authConfig.quotaProject,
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
        final isSigningIn = widget.appState.isSigningIn;
        final activeRuntimes = widget.appState.activeOwnedRuntimes;
        final colorScheme = Theme.of(context).colorScheme;

        return Scaffold(
          appBar: AppBar(title: const Text('Ajustes')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            widget.appState.localKokoroReady
                                ? Icons.offline_pin
                                : Icons.download_for_offline_outlined,
                            color: widget.appState.localKokoroReady
                                ? colorScheme.primary
                                : colorScheme.outline,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Voz Offline (Kokoro)',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        widget.appState.localKokoroReady
                            ? 'Paquete de voz descargado (~132 MB). Tus PDFs se convierten 100% en tu teléfono sin internet.'
                            : 'Descarga el paquete de voz offline (~132 MB) una sola vez para convertir tus PDFs sin internet ni cuentas externas.',
                      ),
                      if (widget.appState.isDownloadingLocalModel) ...[
                        const SizedBox(height: 12),
                        LinearProgressIndicator(
                          value: widget.appState.localModelProgress,
                        ),
                        if (widget.appState.localModelStatus != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            widget.appState.localModelStatus!,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ],
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (!widget.appState.localKokoroReady)
                            FilledButton.icon(
                              onPressed: widget.appState.isDownloadingLocalModel
                                  ? null
                                  : () async {
                                      try {
                                        await widget.appState
                                            .downloadLocalKokoroModel();
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context)
                                            ..clearSnackBars()
                                            ..showSnackBar(
                                              const SnackBar(
                                                content: Text(
                                                  'Paquete de voz offline listo.',
                                                ),
                                              ),
                                            );
                                        }
                                      } catch (e) {
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context)
                                            ..clearSnackBars()
                                            ..showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  'Error descargando voz: $e',
                                                ),
                                              ),
                                            );
                                        }
                                      }
                                    },
                              icon: const Icon(Icons.download),
                              label: const Text('Descargar (132 MB)'),
                            )
                          else
                            OutlinedButton.icon(
                              onPressed: widget.appState.isDownloadingLocalModel
                                  ? null
                                  : () async {
                                      final confirm = await showDialog<bool>(
                                        context: context,
                                        builder: (ctx) => AlertDialog(
                                          title: const Text(
                                            '¿Eliminar paquete de voz?',
                                          ),
                                          content: const Text(
                                            'Se borrarán ~132 MB del paquete de voz offline. Tendrás que volver a descargarlo para sintetizar nuevos fragmentos.',
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.of(ctx).pop(false),
                                              child: const Text('Cancelar'),
                                            ),
                                            FilledButton(
                                              style: FilledButton.styleFrom(
                                                backgroundColor:
                                                    colorScheme.error,
                                                foregroundColor:
                                                    colorScheme.onError,
                                              ),
                                              onPressed: () =>
                                                  Navigator.of(ctx).pop(true),
                                              child: const Text('Eliminar'),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (confirm != true) return;
                                      await widget.appState
                                          .deleteLocalKokoroModel();
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(context)
                                          ..clearSnackBars()
                                          ..showSnackBar(
                                            const SnackBar(
                                              content: Text(
                                                'Paquete de voz eliminado.',
                                              ),
                                            ),
                                          );
                                      }
                                    },
                              icon: const Icon(Icons.delete_outline),
                              label: const Text('Eliminar voz'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _buildVoiceCloningCard(context, colorScheme),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.palette_outlined,
                            color: colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Apariencia',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final option in AppThemeOption.values)
                            ChoiceChip(
                              label: Text(option.label),
                              selected: widget.appState.appTheme == option,
                              onSelected: (_) =>
                                  widget.appState.setAppTheme(option),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: SwitchListTile(
                  title: const Text('Mostrar monitor de CPU y RAM'),
                  subtitle: const Text(
                    'Muestra el consumo del teléfono en la barra superior.',
                  ),
                  value: widget.appState.showResourceMonitor,
                  onChanged: widget.appState.setShowResourceMonitor,
                ),
              ),
              const SizedBox(height: 12),
              Card(
                clipBehavior: Clip.antiAlias,
                child: ExpansionTile(
                  initiallyExpanded: creds != null,
                  leading: Icon(
                    creds == null
                        ? Icons.cloud_outlined
                        : Icons.cloud_done_outlined,
                    color: creds == null
                        ? colorScheme.outline
                        : colorScheme.primary,
                  ),
                  title: const Text('Google Colab GPU (Opcional)'),
                  subtitle: Text(
                    creds == null
                        ? 'Avanzado • Usa tu propia GPU en la nube'
                        : 'Conectado: ${creds.email ?? "Cuenta Google"}',
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            creds == null
                                ? 'Opcional: conecta tu cuenta de Google para sintetizar con modelos más pesados (Qwen3 / Chatterbox) usando tu propia GPU de Colab.'
                                : 'Conectado: ${creds.email ?? (creds.isManualToken ? "Token manual (Dev)" : "Cuenta Google")}',
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (creds == null)
                                FilledButton.icon(
                                  onPressed:
                                      isSigningIn ? null : _signInWithGoogle,
                                  icon: isSigningIn
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.login),
                                  label: Text(
                                    isSigningIn
                                        ? 'Conectando...'
                                        : 'Conectar Google',
                                  ),
                                )
                              else ...[
                                FilledButton.tonalIcon(
                                  onPressed: _testingConnection
                                      ? null
                                      : _testColabConnection,
                                  icon: _testingConnection
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.cloud_done_outlined),
                                  label: const Text('Probar'),
                                ),
                                OutlinedButton.icon(
                                  onPressed:
                                      isSigningIn ? null : _signInWithGoogle,
                                  icon: const Icon(Icons.refresh),
                                  label: const Text('Cambiar'),
                                ),
                                TextButton(
                                  onPressed: () async {
                                    await widget.appState.authService.signOut();
                                    await widget.appState.refreshAuth();
                                    if (mounted) {
                                      setState(() {
                                        _connectionReport = null;
                                        _authError = null;
                                      });
                                    }
                                  },
                                  child: const Text('Desconectar'),
                                ),
                              ],
                            ],
                          ),
                          if (_authError != null) ...[
                            const SizedBox(height: 12),
                            SelectableText(
                              _authError!,
                              style: TextStyle(
                                color: colorScheme.error,
                                fontSize: 13,
                              ),
                            ),
                          ],
                          if (_connectionReport != null) ...[
                            const SizedBox(height: 12),
                            SelectableText(_connectionReport!),
                          ],
                          if (creds != null) ...[
                            const Divider(height: 24),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'Apagar GPU al terminar cada libro',
                              ),
                              subtitle: const Text(
                                'Solo apaga sesiones creadas por Reader.',
                              ),
                              value: widget.appState.autoShutdownGpu,
                              onChanged: (v) {
                                setState(
                                  () => widget.appState.autoShutdownGpu = v,
                                );
                              },
                            ),
                            Text('Sesiones GPU activas: ${activeRuntimes.length}'),
                            if (activeRuntimes.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: colorScheme.error,
                                  foregroundColor: colorScheme.onError,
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
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (kDebugMode) ...[
                const SizedBox(height: 12),
                Card(
                  child: ExpansionTile(
                    title: const Text('Opciones de desarrollador (Debug)'),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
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
                          hintText:
                              'com.googleusercontent.apps.123456-xxxx:/oauth2redirect',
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
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.tonal(
                            onPressed: _saveDevConfig,
                            child: const Text('Guardar config'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _showManualTokenDialog,
                            icon: const Icon(Icons.key),
                            label: const Text('Token Dev'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildVoiceCloningCard(BuildContext context, ColorScheme colorScheme) {
    final profiles = widget.appState.voiceProfiles;
    final esReady = widget.appState.pocketModelReady['es'] ?? false;
    final enReady = widget.appState.pocketModelReady['en'] ?? false;
    final downloadingLang = widget.appState.downloadingPocketLang;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.record_voice_over_outlined,
                  color: profiles.isNotEmpty
                      ? colorScheme.primary
                      : colorScheme.outline,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Mi Voz (Clonación Offline)',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              profiles.isEmpty
                  ? 'Graba 10 segundos de tu voz o importa un archivo WAV. Nunca sale de tu teléfono y funciona 100% offline con Pocket TTS (ES/EN).'
                  : '${profiles.length} perfil(es) guardado(s) localmente: ${profiles.map((p) => p.name).join(', ')}.',
            ),
            if (downloadingLang != null) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: widget.appState.pocketModelProgress,
              ),
              if (widget.appState.pocketModelStatus != null) ...[
                const SizedBox(height: 6),
                Text(
                  widget.appState.pocketModelStatus!,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            VoiceProfilesScreen(appState: widget.appState),
                      ),
                    );
                  },
                  icon: const Icon(Icons.mic_none),
                  label: Text(
                    profiles.isEmpty ? 'Grabar mi voz' : 'Gestionar mis voces',
                  ),
                ),
                _buildPocketPackButton(
                  context: context,
                  lang: 'es',
                  label: 'Pack ES',
                  ready: esReady,
                  downloadingLang: downloadingLang,
                ),
                _buildPocketPackButton(
                  context: context,
                  lang: 'en',
                  label: 'Pack EN',
                  ready: enReady,
                  downloadingLang: downloadingLang,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPocketPackButton({
    required BuildContext context,
    required String lang,
    required String label,
    required bool ready,
    required String? downloadingLang,
  }) {
    final busy = downloadingLang != null;
    if (!ready) {
      return OutlinedButton.icon(
        onPressed: busy
            ? null
            : () async {
                try {
                  await widget.appState.downloadPocketModel(lang);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                      ..clearSnackBars()
                      ..showSnackBar(
                        SnackBar(
                          content: Text(
                            'Modelo Pocket TTS (${lang.toUpperCase()}) listo.',
                          ),
                        ),
                      );
                  }
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                      ..clearSnackBars()
                      ..showSnackBar(
                        SnackBar(
                          content: Text('Error descargando $label: $e'),
                        ),
                      );
                  }
                }
              },
        icon: const Icon(Icons.download, size: 18),
        label: Text(label),
      );
    }

    return OutlinedButton.icon(
      onPressed: busy
          ? null
          : () async {
              await widget.appState.deletePocketModel(lang);
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(content: Text('$label eliminado.')),
                  );
              }
            },
      icon: const Icon(Icons.check_circle_outline, size: 18),
      label: Text('$label ✓'),
    );
  }
}
