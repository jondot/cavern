# Cavern launcher for Windows (mirrors run.sh's play path): fetches a pinned Godot into .tools
# on first run, re-imports the project when sources changed, then plays.
#
#   .\run.bat                      menu   (run.bat just calls this script, so double-click works)
#   .\run.bat local [N] [map]      straight into an N-pilot local match
#   .\run.bat host | join <ip> | demo [map] | editor
#   .\run.bat -- <godot args>      anything else after -- goes to the game (e.g. -- --style=umbra)
#
# Override the engine with $env:GODOT = "C:\path\to\godot.exe"
# Uses only what ships with Windows 10/11: PowerShell 5.1 (Invoke-WebRequest, Expand-Archive).
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

$GodotVersion = "4.7.2"
$Tools = Join-Path ".tools" $GodotVersion            # same layout as run.sh
$Base = "https://github.com/godotengine/godot/releases/download/$GodotVersion-stable"

function Find-Godot {
    if ($env:GODOT) { return $env:GODOT }
    $exe = Join-Path $Tools "Godot_v$GodotVersion-stable_win64.exe"
    if (-not (Test-Path $exe)) {
        New-Item -ItemType Directory -Force $Tools | Out-Null
        $zip = Join-Path $Tools "godot.zip"
        Write-Host "Downloading Godot $GodotVersion ..."
        $ProgressPreference = "SilentlyContinue"         # the progress bar makes 5.1 downloads crawl
        Invoke-WebRequest "$Base/Godot_v$GodotVersion-stable_win64.exe.zip" -OutFile $zip -UseBasicParsing
        Expand-Archive $zip -DestinationPath $Tools -Force
        Remove-Item $zip
    }
    return (Resolve-Path $exe).Path
}

$G = Find-Godot

# (re)import on first run, after a `git pull` that touched the project, or when the engine changes
$Stamp = ".godot\.cavern-import-stamp"
$need = -not (Test-Path $Stamp)
if (-not $need) { $need = (Get-Content $Stamp -Raw).Trim() -ne "$G $GodotVersion" }
if (-not $need) {
    $t = (Get-Item $Stamp).LastWriteTime
    $src = @("project.godot", "scenes", "scripts", "shaders", "styles", "maps", "audio", "fonts") | Where-Object { Test-Path $_ }
    $need = [bool](Get-ChildItem $src -Recurse -File | Where-Object { $_.LastWriteTime -gt $t } | Select-Object -First 1)
}
if ($need) {
    Write-Host "Importing project ..."
    & $G --headless --path . --import --quit *> $null
    New-Item -ItemType Directory -Force ".godot" | Out-Null
    Set-Content $Stamp "$G $GodotVersion"
}

function Play([string[]]$GameArgs) {
    & $G --path . '--' @GameArgs   # quoted: Windows PowerShell 5.1 drops a bare -- for native commands
    exit $LASTEXITCODE
}

$cmd = if ($args.Count -gt 0) { $args[0] } else { "menu" }
$rest = if ($args.Count -gt 1) { $args[1..($args.Count - 1)] } else { @() }
switch ($cmd) {
    "menu"   { Play @() }
    "local"  { $n = if ($rest.Count -gt 0) { $rest[0] } else { "2" }
               $m = if ($rest.Count -gt 1) { $rest[1] } else { "twin-caverns" }
               Play @("--autostart", "--players=$n", "--map=$m") }
    "host"   { Play @("--host") }
    "join"   { if ($rest.Count -lt 1) { Write-Host "usage: run.bat join <ip>"; exit 1 }
               Play @("--join=$($rest[0])") }
    "demo"   { $m = if ($rest.Count -gt 0) { $rest[0] } else { "crossroads" }
               Play @("--autostart", "--demo", "--players=4", "--map=$m") }
    "editor" { & $G --path . --editor; exit $LASTEXITCODE }
    "--"     { Play $rest }
    default  { Get-Content $PSCommandPath -TotalCount 8 | Select-Object -Skip 2; exit 1 }
}
