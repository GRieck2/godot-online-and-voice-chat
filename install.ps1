param(
    [Parameter(Mandatory = $true)]
    [string]$TargetProject
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$target = (Resolve-Path $TargetProject).Path

if (-not (Test-Path (Join-Path $target "project.godot"))) {
    throw "No se encontro project.godot en: $target"
}

$targetAddons = Join-Path $target "addons"
New-Item -ItemType Directory -Force -Path $targetAddons | Out-Null

foreach ($addon in "dg_multiplayer", "dg_voice", "godotsteam", "twovoip") {
    $srcAddon = Join-Path $repoRoot "addons\$addon"
    $dstAddon = Join-Path $targetAddons $addon
    if (Test-Path $dstAddon) {
        Remove-Item -Recurse -Force $dstAddon
    }
    Copy-Item -Recurse -Force $srcAddon $dstAddon
    Write-Host "[OK] Copiado addons/$addon"
}

foreach ($rootFile in "default_bus_layout.tres", "steam_appid.txt") {
    $dstFile = Join-Path $target $rootFile
    if (-not (Test-Path $dstFile)) {
        Copy-Item -Force (Join-Path $repoRoot $rootFile) $dstFile
        Write-Host "[OK] Copiado $rootFile"
    } else {
        Write-Host "[SKIP] $rootFile ya existe en el proyecto destino"
    }
}

Write-Host ""
Write-Host "Instalacion completa en: $target"
Write-Host "Siguientes pasos en Godot:"
Write-Host "  1. Abrir el proyecto en Godot 4.6+ / 4.7+ (reiniciar si ya estaba abierto)."
Write-Host "  2. Ir a Proyecto -> Ajustes del Proyecto -> Plugins y habilitar:"
Write-Host "     - DG Steam Multiplayer (registra autoload NetSession)"
Write-Host "     - DG WebRTC Voice Chat (registra autoload VoiceManager y activa audio/driver/enable_input)"
Write-Host "  3. Verificar que Audio -> Buses -> Default Bus Layout apunte a res://default_bus_layout.tres"
Write-Host "  4. (Opcional) Reemplazar steam_appid.txt (480) con tu App ID real antes de publicar."
