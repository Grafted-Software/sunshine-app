<#
Builds Sunshine for Windows and its installer, on Windows 10/11 x64.

  cd windows
  powershell -ExecutionPolicy Bypass -File scripts\build-installer.ps1

Output:
  dist\SunshineSetup-<version>.exe   the installer
  dist\Sunshine\                     the same files, unpacked (runs as is)

Prerequisites (once): Rust with the MSVC build tools, Python 3.12, Inno Setup 6. See README.md, "Build the installer".
The first run takes a while: it downloads PyTorch to export the two image models (later runs reuse them).

  -Python <exe>   Python 3.12 to use for the model export (default: "py -3.12", else "python")
  -RebuildModels  export the models again even if models\*.onnx exist
  -SkipTests      skip cargo test
#>
param(
    [string]$Python = "",
    [switch]$RebuildModels,
    [switch]$SkipTests
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

function Check($what) {
    if ($LASTEXITCODE -ne 0) { throw "$what failed (exit code $LASTEXITCODE)" }
}

function Step($text) { Write-Host "`n== $text" -ForegroundColor Yellow }

# --- Prerequisites ---------------------------------------------------------------------------------------------------
Step "Checking prerequisites"
if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
    throw "cargo not found. Install Rust: winget install Rustlang.Rustup (then open a new terminal)."
}

$pyCmd = @()
if ($Python) { $pyCmd = @($Python) }
elseif (Get-Command py -ErrorAction SilentlyContinue) { $pyCmd = @("py", "-3.12") }
elseif (Get-Command python -ErrorAction SilentlyContinue) { $pyCmd = @("python") }
else { throw "Python not found. Install it: winget install Python.Python.3.12" }

$iscc = $null
$isccCandidates = @(
    (Join-Path ${env:ProgramFiles(x86)} "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:ProgramFiles "Inno Setup 6\ISCC.exe"),
    (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6\ISCC.exe")
)
foreach ($c in $isccCandidates) { if (Test-Path $c) { $iscc = $c; break } }
if (-not $iscc) {
    $found = Get-Command iscc -ErrorAction SilentlyContinue
    if ($found) { $iscc = $found.Source }
}
if (-not $iscc) { throw "Inno Setup 6 not found. Install it: winget install JRSoftware.InnoSetup" }

$vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) {
    throw "Visual Studio Build Tools not found. See README.md, ""Build the installer"", for the winget command."
}

$version = (Select-String -Path Cargo.toml -Pattern '^version = "(.+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
$numeric = (($version -split '-')[0] -split '\.') + @("0", "0", "0", "0")
$numericVersion = ($numeric[0..3]) -join '.'
Write-Host "Sunshine $version ($numericVersion)"

# --- Models ----------------------------------------------------------------------------------------------------------
$models = @("models\marqo-nsfw-384.onnx", "models\freepik-nsfw-448-int8.onnx")
$haveModels = ($models | Where-Object { -not (Test-Path $_) }).Count -eq 0
$venvPy = Join-Path $root ".venv-models\Scripts\python.exe"
if (-not (Test-Path $venvPy)) {
    Step "Creating the Python environment for the models (.venv-models)"
    $pyExe = $pyCmd[0]
    $pyArgs = @($pyCmd | Select-Object -Skip 1) + @("-m", "venv", ".venv-models")
    & $pyExe @pyArgs; Check "python -m venv"
}
if ($RebuildModels -or -not $haveModels) {
    Step "Installing the model tools (PyTorch, timm, ONNX; ~1 GB the first time)"
    & $venvPy -m pip install --upgrade pip --quiet; Check "pip upgrade"
    & $venvPy -m pip install -r scripts\requirements-models.txt; Check "pip install"
    Step "Exporting the image models from pinned revisions (checked against PyTorch)"
    & $venvPy scripts\export-models.py; Check "export-models.py"
} else {
    Write-Host "Models already built (use -RebuildModels to export them again)."
}

# --- ONNX Runtime ----------------------------------------------------------------------------------------------------
if (-not (Test-Path "onnxruntime\onnxruntime.dll")) {
    Step "Downloading ONNX Runtime 1.31.0 (hash-checked)"
    & (Join-Path $PSScriptRoot "fetch-runtime.ps1")
}

# --- Build -----------------------------------------------------------------------------------------------------------
if (-not $SkipTests) {
    Step "cargo test"
    cargo test; Check "cargo test"
}
Step "cargo build --release"
cargo build --release; Check "cargo build"

# --- Visual C++ runtime (onnxruntime.dll needs it; shipped next to the exe, no admin install) -----------------------
Step "Finding the Visual C++ runtime DLLs"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$crt = $null
if ($vs) {
    $crt = Get-ChildItem -Path (Join-Path $vs "VC\Redist\MSVC") -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d+\.\d+' } |
        Sort-Object { [version]($_.Name -replace '[^\d\.].*$', '') } -Descending |
        ForEach-Object { Get-ChildItem -Path (Join-Path $_.FullName "x64") -Directory -Filter "Microsoft.VC*.CRT" -ErrorAction SilentlyContinue } |
        Select-Object -First 1
}
$crtFiles = @("msvcp140.dll", "msvcp140_1.dll", "vcruntime140.dll", "vcruntime140_1.dll")
if (-not $crt) {
    throw "Visual C++ redistributable files not found under the Build Tools. Add the 'MSVC v14x - VS 20xx C++ x64/x86 build tools' and 'C++ Redistributable Update' components (README.md, ""Build the installer"")."
}
Write-Host "Using $($crt.FullName)"

# --- Stage dist\Sunshine ----------------------------------------------------------------------------------------------
Step "Staging dist\Sunshine"
$dist = Join-Path $root "dist"
$stage = Join-Path $dist "Sunshine"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force (Join-Path $stage "models"), (Join-Path $stage "licenses") | Out-Null
Copy-Item "target\release\sunshine.exe" (Join-Path $stage "Sunshine.exe")
Copy-Item "onnxruntime\onnxruntime.dll" $stage
foreach ($f in $crtFiles) { Copy-Item (Join-Path $crt.FullName $f) $stage }
Copy-Item $models (Join-Path $stage "models")
Copy-Item "models\NOTICE.md" (Join-Path $stage "licenses\models.md")
Copy-Item "onnxruntime\LICENSE" (Join-Path $stage "licenses\onnxruntime-LICENSE.txt")
Copy-Item "onnxruntime\ThirdPartyNotices.txt" (Join-Path $stage "licenses\onnxruntime-ThirdPartyNotices.txt")
# The app icon, for the installer, Start menu and Apps list: the owner's Shield mark on the cream page (Dec 18;
# assets\app-icon.svg is its source, rendered to the PNG).
$iconSrc = Join-Path $root "assets\app-icon.png"
& $venvPy -m pip install pillow --quiet; Check "pip install pillow"
& $venvPy -c "import sys; from PIL import Image; Image.open(sys.argv[1]).convert('RGBA').save(sys.argv[2], sizes=[(16,16),(24,24),(32,32),(48,48),(64,64),(128,128),(256,256)])" $iconSrc (Join-Path $stage "sunshine.ico")
Check "icon"

# --- Installer -------------------------------------------------------------------------------------------------------
Step "Building the installer"
& $iscc /Q "/DAppVersion=$version" "/DNumericVersion=$numericVersion" "/DSourceDir=$stage" "/DOutputDir=$dist" installer\sunshine.iss
Check "ISCC"

$setup = Join-Path $dist "SunshineSetup-$version.exe"
Write-Host "`nDone:" -ForegroundColor Green
Write-Host "  $setup"
Write-Host "  $stage (unpacked)"
