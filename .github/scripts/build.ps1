$ErrorActionPreference = "Stop"

$root = "C:\tools\freepascal"
if (-not (Test-Path $root)) { throw "No existe $root" }

$fpc = Get-ChildItem $root -Recurse -Filter fpc.exe | Select-Object -First 1
if (-not $fpc) { throw "No se encuentra fpc.exe" }

$ppu = Get-ChildItem $root -Recurse -Filter strutils.ppu | Select-Object -First 1
if (-not $ppu) {
    Write-Host "== Contenido de $root =="
    Get-ChildItem $root -Recurse -Depth 3 | Select-Object FullName
    throw "No se encuentra strutils.ppu: instalacion de FPC incompleta"
}

# Carpeta padre de rtl, rtl-objpas, fcl-base, ...
$units = Split-Path $ppu.DirectoryName -Parent
Write-Host "FPC   : $($fpc.FullName)"
Write-Host "Units : $units"

$dpr = Get-ChildItem -Recurse -Filter ExtraerSysmac.dpr | Select-Object -First 1
if (-not $dpr) { throw "No se encuentra ExtraerSysmac.dpr" }

New-Item -ItemType Directory -Force -Path build | Out-Null

& $fpc.FullName -Mdelphi "-Fu$units\*" "-FEbuild" $dpr.FullName
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Get-ChildItem build
