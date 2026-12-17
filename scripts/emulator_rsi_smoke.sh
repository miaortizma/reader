#!/usr/bin/env bash
set -euo pipefail

APP_PKG="${1:-com.miaortizma.reader.debug}"
ACTIVITY="${2:-com.miaortizma.reader.MainActivity}"
APK_PATH="${3:-app/build/app/outputs/flutter-apk/app-debug.apk}"
OUT_DIR="build/emulator_rsi"

mkdir -p "$OUT_DIR"

echo "=== [1/5] Installing $APK_PATH ==="
adb wait-for-device
adb install -r "$APK_PATH"
adb logcat -c

echo "=== [2/5] Launching $APP_PKG/$ACTIVITY ==="
adb shell am start -W -n "$APP_PKG/$ACTIVITY"
sleep 6

echo "=== [3/5] Capturing Library screen & verifying Reader is in foreground ==="
adb exec-out screencap -p > "$OUT_DIR/01_library.png"
adb shell uiautomator dump /sdcard/ui_01.xml >/dev/null
adb pull /sdcard/ui_01.xml "$OUT_DIR/01_library.xml" >/dev/null

if ! grep -q "Reader" "$OUT_DIR/01_library.xml"; then
  echo "RSI_EMULATOR_STATUS: FAILED_NOT_IN_FOREGROUND"
  exit 1
fi

echo "=== [4/5] Navigating to Colab GPU / Settings tab ==="
adb shell input tap 810 2260
sleep 3
adb exec-out screencap -p > "$OUT_DIR/02_settings.png"
adb shell uiautomator dump /sdcard/ui_02.xml >/dev/null
adb pull /sdcard/ui_02.xml "$OUT_DIR/02_settings.xml" >/dev/null

echo "=== [5/5] Scanning logcat for crashes or Flutter layout overflows ==="
adb logcat -d -t 500 > "$OUT_DIR/logcat.txt"
if grep -E "FATAL EXCEPTION|FlutterError|RenderFlex overflowed|Unhandled Exception" "$OUT_DIR/logcat.txt"; then
  echo "RSI_EMULATOR_STATUS: FAILED_LOGCAT"
  exit 1
fi

echo "RSI_EMULATOR_STATUS: PASSED"
