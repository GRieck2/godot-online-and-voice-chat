param(
    [Parameter(Mandatory = $true)]
    [string]$TargetProject
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$target = (Resolve-Path $TargetProject).Path

if (-not (Test-Path (Join-Path $target "project.godot"))) {
    throw "project.godot not found in: $target"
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
    Write-Host "[OK] Copied addons/$addon"
}

foreach ($rootFile in "default_bus_layout.tres", "steam_appid.txt") {
    $dstFile = Join-Path $target $rootFile
    if (-not (Test-Path $dstFile)) {
        Copy-Item -Force (Join-Path $repoRoot $rootFile) $dstFile
        Write-Host "[OK] Copied $rootFile"
    } else {
        Write-Host "[SKIP] $rootFile already exists in target project"
    }
}

Write-Host ""
Write-Host "Installation complete in: $target"
Write-Host "Next steps in Godot:"
Write-Host "  1. Open the project in Godot 4.6+ / 4.7+ (restart if it was already open)."
Write-Host "  2. Go to Project -> Project Settings -> Plugins and enable:"
Write-Host "     - DG Steam Multiplayer (registers NetSession autoload)"
Write-Host "     - DG WebRTC Voice Chat (registers VoiceManager autoload and enables audio/driver/enable_input)"
Write-Host "  3. Confirm Audio -> Buses -> Default Bus Layout points to res://default_bus_layout.tres"
Write-Host "  4. (Optional) Replace steam_appid.txt (480) with your real Steamworks App ID before shipping."
