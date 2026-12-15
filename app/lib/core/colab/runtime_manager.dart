import 'colab_models.dart';
import 'mcp_client.dart';

/// Persistence interface tracking ONLY runtimes created by Reader, so we never
/// reuse or terminate unrelated Colab notebooks the user may have open.
abstract class OwnedRuntimeStore {
  Future<Set<String>> getOwnedRuntimeNames();
  Future<void> markRuntimeOwned(String runtimeName, {String? accelerator});
  Future<void> removeOwnedRuntime(String runtimeName);
}

class InMemoryOwnedRuntimeStore implements OwnedRuntimeStore {
  final Set<String> _owned = <String>{};

  @override
  Future<Set<String>> getOwnedRuntimeNames() async => Set.of(_owned);

  @override
  Future<void> markRuntimeOwned(String runtimeName, {String? accelerator}) async {
    _owned.add(runtimeName);
  }

  @override
  Future<void> removeOwnedRuntime(String runtimeName) async {
    _owned.remove(runtimeName);
  }
}

/// Manages provisioning, safe reuse, hardware fallback, and teardown of Colab GPU runtimes.
class ColabRuntimeManager {
  ColabRuntimeManager({
    required ColabMcpClient mcpClient,
    required this._ownedStore,
  }) : _mcp = mcpClient;

  static const String defaultSessionId = 'reader-worker';

  /// Default hardware preference order optimized for TTS throughput vs compute-unit cost.
  static const List<String> defaultAcceleratorPriority = [
    'L4',
    'T4',
    'A100',
    'G4',
  ];

  final ColabMcpClient _mcp;
  final OwnedRuntimeStore _ownedStore;

  /// Returns active runtimes that belong strictly to Reader (safe for kill-switch / reuse).
  Future<List<ColabRuntime>> findActiveOwnedRuntimes() async {
    final ownedNames = await _ownedStore.getOwnedRuntimeNames();
    if (ownedNames.isEmpty) return const [];

    final remoteRuntimes = await _mcp.listRuntimes();
    final activeRemoteNames = remoteRuntimes.map((r) => r.name).toSet();

    // Clean up local records for runtimes already reclaimed by Google.
    for (final name in ownedNames) {
      if (!activeRemoteNames.contains(name)) {
        await _ownedStore.removeOwnedRuntime(name);
      }
    }

    return remoteRuntimes.where((r) => ownedNames.contains(r.name)).toList();
  }

  /// Acquires an owned GPU runtime: reuses an active owned GPU runtime if available,
  /// otherwise provisions a new one using eligible specs with automatic capacity fallback.
  Future<ColabRuntime> acquireGpuRuntime({
    List<String> preferredAccelerators = defaultAcceleratorPriority,
    bool allowCpuFallback = false,
  }) async {
    final activeOwned = await findActiveOwnedRuntimes();
    for (final rt in activeOwned) {
      if (rt.runtimeSpec == null || rt.runtimeSpec!.isGpu) {
        return _mcp.getRuntime(rt.name);
      }
    }

    final specs = await _mcp.listRuntimeSpecs();
    final candidates = selectOrderedCandidateSpecs(
      specs,
      preferredAccelerators: preferredAccelerators,
      allowCpuFallback: allowCpuFallback,
    );

    if (candidates.isEmpty) {
      throw ColabMcpException(
        'No hay GPUs elegibles en tu cuenta de Colab en este momento.',
      );
    }

    ColabMcpException? lastCapacityError;
    for (final spec in candidates) {
      try {
        final created = await _mcp.createRuntime(spec);
        await _ownedStore.markRuntimeOwned(
          created.name,
          accelerator: spec.accelerator,
        );
        if (created.connectionInfo == null) {
          return await _mcp.getRuntime(created.name);
        }
        return created;
      } on ColabMcpException catch (e) {
        if (e.isCapacityError || e.isPermissionError) {
          lastCapacityError = e;
          continue;
        }
        rethrow;
      }
    }

    throw lastCapacityError ??
        ColabMcpException(
          'Sin capacidad de GPU disponible en Colab para las especificaciones elegibles.',
        );
  }

  /// Safely deletes a runtime ONLY if Reader created and owns it.
  Future<bool> releaseOwnedRuntime(String runtimeName) async {
    final owned = await _ownedStore.getOwnedRuntimeNames();
    if (!owned.contains(runtimeName)) {
      return false;
    }
    await _mcp.deleteRuntime(runtimeName, allowMissing: true);
    await _ownedStore.removeOwnedRuntime(runtimeName);
    return true;
  }

  /// Releases all currently active runtimes owned by Reader (kill-switch in Settings).
  Future<int> releaseAllOwnedRuntimes() async {
    final active = await findActiveOwnedRuntimes();
    var count = 0;
    for (final rt in active) {
      await _mcp.deleteRuntime(rt.name, allowMissing: true);
      await _ownedStore.removeOwnedRuntime(rt.name);
      count++;
    }
    return count;
  }

  String sessionNameFor(String runtimeName) =>
      '$runtimeName/sessions/$defaultSessionId';

  static List<RuntimeSpec> selectOrderedCandidateSpecs(
    List<RuntimeSpec> specs, {
    List<String> preferredAccelerators = defaultAcceleratorPriority,
    bool allowCpuFallback = false,
  }) {
    final eligible = specs.where((s) => s.eligible).toList();
    final ordered = <RuntimeSpec>[];
    final seen = <String>{};

    for (final accel in preferredAccelerators) {
      final matches = eligible.where(
        (s) => s.isGpu && s.accelerator.toUpperCase() == accel.toUpperCase(),
      );
      // Prefer SHAPE_STANDARD first to conserve compute units unless only HIGHMEM exists.
      final sortedMatches = matches.toList()
        ..sort((a, b) {
          final aStd = a.shape.contains('STANDARD') ? 0 : 1;
          final bStd = b.shape.contains('STANDARD') ? 0 : 1;
          return aStd.compareTo(bStd);
        });
      for (final m in sortedMatches) {
        final key = '${m.variant}:${m.accelerator}:${m.shape}';
        if (seen.add(key)) ordered.add(m);
      }
    }

    // Include any other eligible GPUs not listed in preferredAccelerators.
    for (final s in eligible.where((s) => s.isGpu)) {
      final key = '${s.variant}:${s.accelerator}:${s.shape}';
      if (seen.add(key)) ordered.add(s);
    }

    if (allowCpuFallback) {
      for (final s in eligible.where((s) => !s.isGpu)) {
        final key = '${s.variant}:${s.accelerator}:${s.shape}';
        if (seen.add(key)) ordered.add(s);
      }
    }
    return ordered;
  }
}
