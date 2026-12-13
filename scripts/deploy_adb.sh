#!/usr/bin/env bash
set -euo pipefail

# Helper script for local development (Hot Reload via ADB) and release APK installs.
# Usage:
#   ./scripts/deploy_adb.sh dev [IP:PORT]      -> Connects Wireless ADB (optional) & runs `flutter run` (Hot Reload)
#   ./scripts/deploy_adb.sh release [IP:PORT]  -> Builds signed release APK & runs `adb install -r` (preserves app data)

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${ROOT_DIR}/app"
MODE="${1:-dev}"
ADB_TARGET="${2:-}"

if [[ -n "${ADB_TARGET}" ]]; then
  echo "==> Conectando por ADB a ${ADB_TARGET}..."
  adb connect "${ADB_TARGET}"
fi

echo "==> Dispositivos ADB detectados:"
adb devices

cd "${APP_DIR}"

case "${MODE}" in
  dev)
    echo "==> Iniciando Flutter con Hot Reload (Reader Dev)..."
    flutter run \
      ${COLAB_OAUTH_CLIENT_ID:+--dart-define=COLAB_OAUTH_CLIENT_ID="${COLAB_OAUTH_CLIENT_ID}"} \
      ${COLAB_OAUTH_REDIRECT_URL:+--dart-define=COLAB_OAUTH_REDIRECT_URL="${COLAB_OAUTH_REDIRECT_URL}"} \
      ${COLAB_QUOTA_PROJECT:+--dart-define=COLAB_QUOTA_PROJECT="${COLAB_QUOTA_PROJECT}"}
    ;;
  release)
    echo "==> Compilando APK release..."
    flutter build apk --release \
      ${COLAB_OAUTH_CLIENT_ID:+--dart-define=COLAB_OAUTH_CLIENT_ID="${COLAB_OAUTH_CLIENT_ID}"} \
      ${COLAB_OAUTH_REDIRECT_URL:+--dart-define=COLAB_OAUTH_REDIRECT_URL="${COLAB_OAUTH_REDIRECT_URL}"} \
      ${COLAB_QUOTA_PROJECT:+--dart-define=COLAB_QUOTA_PROJECT="${COLAB_QUOTA_PROJECT}"}

    APK_PATH="${APP_DIR}/build/app/outputs/flutter-apk/app-release.apk"
    echo "==> Instalando APK en Android conservando datos (-r)..."
    adb install -r "${APK_PATH}"
    echo "==> Listo: ${APK_PATH}"
    ;;
  *)
    echo "Uso: $0 [dev|release] [IP:PUERTO_ADB_OPCIONAL]" >&2
    exit 1
    ;;
esac
