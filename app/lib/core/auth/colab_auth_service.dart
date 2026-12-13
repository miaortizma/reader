import 'dart:convert';

import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Official Google Colab OAuth scope for creating, executing on, and deleting runtimes.
const String kColabScope = 'https://www.googleapis.com/auth/colaboratory';
const String kGoogleIssuer = 'https://accounts.google.com';

class ColabReauthRequiredException implements Exception {
  ColabReauthRequiredException(this.message);
  final String message;

  @override
  String toString() => 'ColabReauthRequiredException: $message';
}

class ColabAuthConfig {
  const ColabAuthConfig({
    required this.clientId,
    required this.redirectUrl,
    this.quotaProject = '',
  });

  /// Android OAuth Client ID (must match packageName + keystore SHA-1 in GCP).
  final String clientId;

  /// Reversed client ID scheme required by Google Android OAuth, e.g.
  /// `com.googleusercontent.apps.<CLIENT_ID_PREFIX>:/oauth2redirect`.
  final String redirectUrl;

  /// Optional GCP project ID sent as `x-goog-user-project` (required for ADC/CLI tokens).
  final String quotaProject;

  bool get isOAuthConfigured =>
      clientId.trim().isNotEmpty && redirectUrl.trim().isNotEmpty;

  static const List<String> scopes = <String>[
    'openid',
    'email',
    'profile',
    kColabScope,
  ];
}

class ColabCredentials {
  const ColabCredentials({
    required this.accessToken,
    this.refreshToken,
    this.expiresAt,
    this.email,
    this.quotaProject = '',
    this.isManualToken = false,
  });

  final String accessToken;
  final String? refreshToken;
  final DateTime? expiresAt;
  final String? email;
  final String quotaProject;
  final bool isManualToken;

  bool get isExpired {
    if (expiresAt == null) return false;
    return DateTime.now().toUtc().isAfter(
      expiresAt!.toUtc().subtract(const Duration(minutes: 2)),
    );
  }

  Map<String, dynamic> toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt?.toUtc().toIso8601String(),
    'email': email,
    'quotaProject': quotaProject,
    'isManualToken': isManualToken,
  };

  factory ColabCredentials.fromJson(Map<String, dynamic> json) {
    return ColabCredentials(
      accessToken: json['accessToken'] as String? ?? '',
      refreshToken: json['refreshToken'] as String?,
      expiresAt: json['expiresAt'] != null
          ? DateTime.tryParse(json['expiresAt'] as String)
          : null,
      email: json['email'] as String?,
      quotaProject: json['quotaProject'] as String? ?? '',
      isManualToken: json['isManualToken'] as bool? ?? false,
    );
  }
}

/// Interface consumed by [ColabMcpClient] so authentication can be mocked cleanly in tests.
abstract class AuthTokenProvider {
  Future<String> getValidAccessToken();
  Future<Map<String, String>> getAuthHeaders();
}

/// Manages Google OAuth 2.0 (PKCE) via [FlutterAppAuth] plus a development-friendly
/// manual bearer token mode (e.g. from `colab --auth oauth2 sessions`) persisted in
/// Android Keystore via [FlutterSecureStorage].
class ColabAuthService implements AuthTokenProvider {
  ColabAuthService({
    FlutterAppAuth? appAuth,
    FlutterSecureStorage? storage,
    http.Client? httpClient,
  }) : _appAuth = appAuth ?? const FlutterAppAuth(),
       _storage = storage ?? const FlutterSecureStorage(),
       _httpClient = httpClient ?? http.Client();

  static const _kCredentialsKey = 'reader_colab_credentials_v1';
  static const _kConfigKey = 'reader_colab_auth_config_v1';

  /// Compile-time OAuth configuration injected via `--dart-define` in CI / dev builds.
  static const ColabAuthConfig compileTimeDefaults = ColabAuthConfig(
    clientId: String.fromEnvironment('COLAB_OAUTH_CLIENT_ID'),
    redirectUrl: String.fromEnvironment('COLAB_OAUTH_REDIRECT_URL'),
    quotaProject: String.fromEnvironment('COLAB_QUOTA_PROJECT'),
  );

  final FlutterAppAuth _appAuth;
  final FlutterSecureStorage _storage;
  final http.Client _httpClient;

  ColabCredentials? _cachedCredentials;
  ColabAuthConfig? _cachedConfig;

  Future<ColabAuthConfig> loadConfig() async {
    if (_cachedConfig != null) return _cachedConfig!;
    final raw = await _storage.read(key: _kConfigKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        final savedClientId = (map['clientId'] as String? ?? '').trim();
        final savedRedirect = (map['redirectUrl'] as String? ?? '').trim();
        final savedQuota = (map['quotaProject'] as String? ?? '').trim();
        _cachedConfig = ColabAuthConfig(
          clientId: savedClientId.isNotEmpty
              ? savedClientId
              : compileTimeDefaults.clientId,
          redirectUrl: savedRedirect.isNotEmpty
              ? savedRedirect
              : compileTimeDefaults.redirectUrl,
          quotaProject: savedQuota.isNotEmpty
              ? savedQuota
              : compileTimeDefaults.quotaProject,
        );
        return _cachedConfig!;
      } catch (_) {
        // Fall through to compile-time defaults.
      }
    }

    _cachedConfig = compileTimeDefaults;
    return _cachedConfig!;
  }

  Future<void> saveConfig(ColabAuthConfig config) async {
    final merged = ColabAuthConfig(
      clientId: config.clientId.trim().isNotEmpty
          ? config.clientId.trim()
          : compileTimeDefaults.clientId,
      redirectUrl: config.redirectUrl.trim().isNotEmpty
          ? config.redirectUrl.trim()
          : compileTimeDefaults.redirectUrl,
      quotaProject: config.quotaProject.trim().isNotEmpty
          ? config.quotaProject.trim()
          : compileTimeDefaults.quotaProject,
    );
    _cachedConfig = merged;
    await _storage.write(
      key: _kConfigKey,
      value: jsonEncode({
        'clientId': merged.clientId,
        'redirectUrl': merged.redirectUrl,
        'quotaProject': merged.quotaProject,
      }),
    );
  }

  Future<ColabCredentials?> loadCredentials() async {
    if (_cachedCredentials != null) return _cachedCredentials;
    final raw = await _storage.read(key: _kCredentialsKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      _cachedCredentials = ColabCredentials.fromJson(map);
      return _cachedCredentials;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCredentials(ColabCredentials creds) async {
    _cachedCredentials = creds;
    await _storage.write(
      key: _kCredentialsKey,
      value: jsonEncode(creds.toJson()),
    );
  }

  /// Launches Google OAuth 2.0 with PKCE (`access_type=offline`, `prompt=consent`)
  /// to obtain an access token and refresh token carrying the `colaboratory` scope.
  Future<ColabCredentials> signInWithGoogle() async {
    final config = await loadConfig();
    if (!config.isOAuthConfigured) {
      throw ColabReauthRequiredException(
        'Configura el Android OAuth Client ID y Redirect URL en Ajustes antes de iniciar sesión.',
      );
    }

    final result = await _appAuth.authorizeAndExchangeCode(
      AuthorizationTokenRequest(
        config.clientId,
        config.redirectUrl,
        issuer: kGoogleIssuer,
        scopes: ColabAuthConfig.scopes,
        promptValues: const ['consent'],
        additionalParameters: const {
          'access_type': 'offline',
        },
      ),
    );

    if (result.accessToken == null || result.accessToken!.isEmpty) {
      throw ColabReauthRequiredException(
        'Google no devolvió un access token válido.',
      );
    }

    final email = await _fetchUserEmail(result.accessToken!);
    final creds = ColabCredentials(
      accessToken: result.accessToken!,
      refreshToken: result.refreshToken,
      expiresAt: result.accessTokenExpirationDateTime,
      email: email,
      quotaProject: config.quotaProject,
      isManualToken: false,
    );
    await _saveCredentials(creds);
    return creds;
  }

  /// Stores a manually pasted bearer token (e.g. from `colab --auth oauth2 sessions`)
  /// so developers can test the Colab MCP pipeline before setting up Android OAuth.
  Future<ColabCredentials> saveManualToken({
    required String accessToken,
    required String quotaProject,
  }) async {
    final trimmedToken = accessToken.trim();
    if (trimmedToken.isEmpty) {
      throw ArgumentError('El access token no puede estar vacío.');
    }
    final email = await _fetchUserEmail(trimmedToken);
    final creds = ColabCredentials(
      accessToken: trimmedToken,
      expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 55)),
      email: email,
      quotaProject: quotaProject.trim(),
      isManualToken: true,
    );
    await _saveCredentials(creds);
    return creds;
  }

  Future<void> signOut() async {
    _cachedCredentials = null;
    await _storage.delete(key: _kCredentialsKey);
  }

  @override
  Future<String> getValidAccessToken() async {
    final creds = await loadCredentials();
    if (creds == null || creds.accessToken.isEmpty) {
      throw ColabReauthRequiredException(
        'No hay sesión activa de Google Colab. Inicia sesión en Ajustes.',
      );
    }

    if (!creds.isExpired) {
      return creds.accessToken;
    }

    if (creds.isManualToken ||
        creds.refreshToken == null ||
        creds.refreshToken!.isEmpty) {
      throw ColabReauthRequiredException(
        'El token de acceso expiró. Renueva tu sesión en Ajustes.',
      );
    }

    final config = await loadConfig();
    if (!config.isOAuthConfigured) {
      throw ColabReauthRequiredException(
        'Falta la configuración OAuth para refrescar el token.',
      );
    }

    try {
      final tokenResponse = await _appAuth.token(
        TokenRequest(
          config.clientId,
          config.redirectUrl,
          issuer: kGoogleIssuer,
          refreshToken: creds.refreshToken,
          scopes: ColabAuthConfig.scopes,
        ),
      );
      if (tokenResponse.accessToken == null ||
          tokenResponse.accessToken!.isEmpty) {
        throw ColabReauthRequiredException(
          'No se pudo refrescar el access token. Vuelve a iniciar sesión.',
        );
      }

      final updated = ColabCredentials(
        accessToken: tokenResponse.accessToken!,
        refreshToken: tokenResponse.refreshToken ?? creds.refreshToken,
        expiresAt: tokenResponse.accessTokenExpirationDateTime,
        email: creds.email,
        quotaProject: config.quotaProject.isNotEmpty
            ? config.quotaProject
            : creds.quotaProject,
        isManualToken: false,
      );
      await _saveCredentials(updated);
      return updated.accessToken;
    } catch (e) {
      // In GCP Testing mode, Google refresh tokens expire after 7 days (`invalid_grant`).
      if (e.toString().toLowerCase().contains('invalid_grant')) {
        await signOut();
        throw ColabReauthRequiredException(
          'La sesión de Google expiró (límite de 7 días en modo Testing). Vuelve a iniciar sesión.',
        );
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, String>> getAuthHeaders() async {
    final token = await getValidAccessToken();
    final config = await loadConfig();
    final creds = await loadCredentials();
    final quotaProject = config.quotaProject.isNotEmpty
        ? config.quotaProject
        : (creds?.quotaProject ?? '');

    return {
      'Authorization': 'Bearer $token',
      if (quotaProject.isNotEmpty) 'x-goog-user-project': quotaProject,
    };
  }

  Future<String?> _fetchUserEmail(String accessToken) async {
    try {
      final res = await _httpClient.get(
        Uri.parse('https://www.googleapis.com/oauth2/v3/userinfo'),
        headers: {'Authorization': 'Bearer $accessToken'},
      );
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        return data['email'] as String?;
      }
    } catch (_) {
      // Non-fatal: email is informational only.
    }
    return null;
  }
}
