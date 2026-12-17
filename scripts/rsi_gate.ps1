param(
    [switch]$Device,
    [switch]$Emulator,
    [string]$AvdName = "",
    [string]$ScreenshotDir = "build\rsi_screenshots"
)

$ErrorActionPreference = "Stop"
$flutter = "C:\src\flutter\bin\flutter.bat"
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
$emulatorBin = "$env:LOCALAPPDATA\Android\Sdk\emulator\emulator.exe"
$repoRoot = Split-Path -Parent $PSScriptRoot
$appDir = Join-Path $repoRoot "app"

Write-Output "=== [RSI GATE 1/3] Static Analysis (flutter analyze) ==="
Push-Location $appDir
try {
    & $flutter analyze --no-pub
    if ($LASTEXITCODE -ne 0) {
        Write-Output "RSI_STATUS: FAILED_ANALYZE"
        exit $LASTEXITCODE
    }

    Write-Output "=== [RSI GATE 2/3] Unit + Eval + Headless UI Tests ==="
    & $flutter test --no-pub -r expanded
    if ($LASTEXITCODE -ne 0) {
        Write-Output "RSI_STATUS: FAILED_TESTS"
        exit $LASTEXITCODE
    }
} finally {
    Pop-Location
}

if ($Device -or $Emulator) {
    Write-Output "=== [RSI GATE 3/3] Live Android Device / Emulator Smoke, Screenshot & Logcat Scan ==="
    & $adb start-server | Out-Null
    $serial = $null
    foreach ($line in (& $adb devices)) {
        if ($line -match '^(\S+)\s+device$') {
            $serial = $Matches[1]
            break
        }
    }

    if (-not $serial -and $Emulator) {
        if (Test-Path $emulatorBin) {
            $avds = & $emulatorBin -list-avds
            $targetAvd = if ($AvdName) { $AvdName } elseif ($avds) { $avds[0] } else { $null }
            if ($targetAvd) {
                Write-Output "BOOTING_LOCAL_AVD: $targetAvd"
                Start-Process -FilePath $emulatorBin -ArgumentList @("-avd", $targetAvd, "-no-window", "-no-audio", "-gpu", "swiftshader_indirect", "-no-boot-anim") -WindowStyle Hidden
                & $adb wait-for-device
                for ($i = 0; $i -lt 30; $i++) {
                    $boot = (& $adb shell getprop sys.boot_completed 2>$null).Trim()
                    if ($boot -eq "1") { break }
                    Start-Sleep -Seconds 2
                }
                foreach ($line in (& $adb devices)) {
                    if ($line -match '^(\S+)\s+device$') { $serial = $Matches[1]; break }
                }
            } else {
                Write-Output "RSI_EMULATOR: NO_LOCAL_AVD_CONFIGURED (use GitHub Actions workflow rsi-emulator.yml for cloud KVM emulator)"
            }
        } else {
            Write-Output "RSI_EMULATOR: NO_LOCAL_EMULATOR_BINARY (use GitHub Actions workflow rsi-emulator.yml for cloud KVM emulator)"
        }
    }

    if (-not $serial) {
        Write-Output "RSI_DEVICE: NO_DEVICE_CONNECTED"
        exit 0
    }

    Write-Output "RSI_DEVICE: $serial"
    & $adb -s $serial logcat -c
    & $adb -s $serial shell am start -n com.miaortizma.reader/.MainActivity | Out-Null
    Start-Sleep -Seconds 3

    $outDir = Join-Path $repoRoot $ScreenshotDir
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $shotPath = Join-Path $outDir "screen_$stamp.png"
    $uiXmlPath = Join-Path $outDir "ui_$stamp.xml"

    cmd /c "`"$adb`" -s $serial exec-out screencap -p > `"$shotPath`""
    & $adb -s $serial shell uiautomator dump /sdcard/rsi_ui.xml | Out-Null
    & $adb -s $serial pull /sdcard/rsi_ui.xml $uiXmlPath | Out-Null

    $fatalLogs = & $adb -s $serial logcat -d -t 150 | Select-String -Pattern "FATAL EXCEPTION|FlutterError|RenderFlex overflowed|Unhandled Exception"
    Write-Output "RSI_SCREENSHOT: $shotPath"
    Write-Output "RSI_UI_TREE: $uiXmlPath"
    if ($fatalLogs) {
        Write-Output "RSI_LOGCAT_ERRORS_FOUND:"
        $fatalLogs | ForEach-Object { Write-Output $_.Line }
        Write-Output "RSI_STATUS: FAILED_DEVICE_LOGCAT"
        exit 2
    }
    Write-Output "RSI_LOGCAT: CLEAN (0 fatal/overflow errors)"
}

Write-Output "RSI_STATUS: PASSED"
exit 0
