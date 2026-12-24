# Compatibility shim — delegates to the standard scripts/verify.ps1 quality gate.
& (Join-Path $PSScriptRoot "verify.ps1") @args
exit $LASTEXITCODE
