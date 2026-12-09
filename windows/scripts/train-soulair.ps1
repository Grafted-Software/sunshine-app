<#
Trains the soulair-vision add-on (a small head on Marqo) and measures it, in one run (scripts\train-suggestive\README.md
has the details):
  1. Python environment (once: a Python 3.12 .venv with PyTorch for CUDA, made with uv when it's installed)    5. Features (Marqo on the GPU)
  2. GPU check                                                   6. Train the add-on
  3. Pick the training photos (label files, once)                 7. Export models\marqo-soulair-384.onnx
  4. Fetch the photos (carries on where it stopped)               8. Blind eval of the new model on the GPU, with and
                                                                     without the add-on
Each step says what it's doing and how long it took. A step that's already done is skipped (-Fresh redoes them all).
Nothing opens or shows an image; the steps print counts and metrics only.

Usage:
  powershell -File scripts\train-soulair.ps1 [-HfToken hf_...] [-PixabayKey ...] [-PerClass 50] [-SkipEval] [-Fresh] [-DataDir D:\soulair-train]
  -HfToken   for the eval's explicit tier (UnsafeBench's AI images); without it the eval scores Open Images only
  -PixabayKey adds Pixabay's sets to the eval (cooking frames, men's swimwear, people; default: $env:PIXABAY_KEY)
  -NoExplicit leaves the eval's explicit tier out (while Hugging Face's dataset viewer is down)
  -PerClass  eval images per class (default 50)
  -SkipEval  stop after the export
  -Fresh     pick, fetch, extract and train again even if earlier results are there
  -DataDir   where labels, photos and features go (about 15 GB; default %LOCALAPPDATA%\Soulair\train)
Afterwards, send the agent the eval tables and head.pt from the data folder (a few kilobytes of numbers).
#>
[CmdletBinding()]
param(
  [string]$HfToken = $env:HF_TOKEN,
  [string]$PixabayKey = $env:PIXABAY_KEY,
  [switch]$NoExplicit,
  [int]$PerClass = 50,
  [switch]$SkipEval,
  [switch]$Fresh,
  [string]$DataDir
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$train = Join-Path $PSScriptRoot "train-suggestive"
if ($DataDir) { $env:SOULAIR_TRAIN_DIR = $DataDir }
$data = if ($env:SOULAIR_TRAIN_DIR) { $env:SOULAIR_TRAIN_DIR } else { Join-Path $env:LOCALAPPDATA "Soulair\train" }
New-Item -ItemType Directory -Force $data | Out-Null
# The eval's explicit tier reads UnsafeBench's files from the Hub (blind-eval.ps1, eval-sets\unsafebench-serve.py), not
# the dataset viewer, so there's no viewer check up front any more (it failed for days in Nov 2026).
$steps = @("Python environment", "GPU check", "Pick", "Fetch", "Features", "Train", "Export", "Blind eval")
$total = if ($SkipEval) { 7 } else { 8 }
$started = Get-Date
# Everything this run prints, Python's output included, also goes to a log in the data folder.
$log = Join-Path $data ("train-soulair-{0:yyyyMMdd-HHmmss}.log" -f $started)
Start-Transcript -Path $log | Out-Null

function Step([int]$n, [scriptblock]$work) {
  $name = $steps[$n - 1]
  Write-Progress -Activity "Sunshine model" -Status "Step $n of ${total}: $name" -PercentComplete (100 * ($n - 1) / $total)
  Write-Host ""
  Write-Host ("== Step {0} of {1}: {2}  ({3:HH:mm:ss})" -f $n, $total, $name, (Get-Date)) -ForegroundColor Cyan
  $t = Get-Date
  & $work
  Write-Host ("   done in {0:mm\:ss}" -f ((Get-Date) - $t)) -ForegroundColor DarkGray
}

function Done([string]$file, [string]$after) {
  # A step's output that's there and newer than what it was made from (unless -Fresh).
  if ($Fresh) { return $false }
  $f = Join-Path $data $file
  if (-not (Test-Path $f)) { return $false }
  if ($after -and (Test-Path (Join-Path $data $after))) {
    return (Get-Item $f).LastWriteTime -ge (Get-Item (Join-Path $data $after)).LastWriteTime
  }
  return $true
}

$venv = Join-Path $train ".venv"
$py = Join-Path $venv "Scripts\python.exe"
# Not named "Py": PowerShell names are case-insensitive and a function wins over a program, so `py` (the Python
# launcher) would call it instead.
function Invoke-Python([string]$script) {
  # -u: unbuffered, so each step's progress lines appear as they're printed. Through Out-Host, so the log gets them
  # too; warnings on stderr are just lines here, not errors that stop the run.
  $ErrorActionPreference = "Continue"
  & $py -u (Join-Path $train $script) @args 2>&1 | ForEach-Object { "$_" } | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "$script failed (exit $LASTEXITCODE)" }
}

Push-Location $train
try {
  Step 1 {
    $requirements = Join-Path $train "requirements.txt"
    $stamp = Join-Path $venv "requirements.sha256"
    $want = (Get-FileHash $requirements -Algorithm SHA256).Hash
    if ((Test-Path $py) -and (Test-Path $stamp) -and ((Get-Content $stamp -Raw).Trim() -eq $want)) {
      Write-Host "   ready (.venv matches requirements.txt)"
      return
    }
    # Python 3.12 (numpy 2.5 needs 3.12 or later): uv when it's there (it fetches Python itself if needed), else the
    # py launcher and pip.
    $uv = Get-Command uv.exe -CommandType Application -ErrorAction SilentlyContinue
    if (-not (Test-Path $py)) {
      if (Test-Path $venv) { Remove-Item $venv -Recurse -Force }
      if ($uv) {
        & $uv.Source venv --python 3.12 $venv
      } else {
        $launcher = Get-Command py.exe -CommandType Application -ErrorAction SilentlyContinue
        if ($launcher) { & $launcher.Source -3.12 -m venv $venv } else { & python.exe -m venv $venv }
      }
      if ($LASTEXITCODE -ne 0 -or -not (Test-Path $py)) {
        throw "couldn't make a Python 3.12 environment: install uv (astral.sh/uv) or Python 3.12 from python.org"
      }
    }
    Write-Host "   installing PyTorch for CUDA and the rest (about 3 GB, once)"
    if ($uv) {
      # uv takes a package only from the first index that has it; PyTorch's index also carries numpy and pillow, so
      # let it pick the pinned version from either.
      & $uv.Source pip install --python $py --index-strategy unsafe-best-match -r $requirements
    } else {
      & $py -m pip install --upgrade pip --quiet
      & $py -m pip install -r $requirements
    }
    if ($LASTEXITCODE -ne 0) { throw "installing the requirements failed" }
    Set-Content $stamp $want
  }
  Step 2 { Invoke-Python "check-gpu.py" }
  Step 3 {
    if (Done "candidates.tsv") { Write-Host "   already picked (candidates.tsv); -Fresh to pick again"; return }
    Invoke-Python "pick.py"
  }
  Step 4 { Invoke-Python "fetch.py" }
  Step 5 {
    if (Done "features.npz" "picks.tsv") { Write-Host "   already extracted (features.npz); -Fresh to extract again"; return }
    Invoke-Python "features.py"
  }
  Step 6 {
    if (Done "head.pt" "features.npz") { Write-Host "   already trained (head.pt); -Fresh to train again"; return }
    Invoke-Python "train.py"
  }
  Step 7 {
    # The model this replaces is kept beside it, to compare against (blind-eval.ps1 -Marqo) or go back to.
    $current = Join-Path $root "models\marqo-soulair-384.onnx"
    $previous = Join-Path $root "models\marqo-soulair-384.previous.onnx"
    if ((Test-Path $current) -and -not (Test-Path $previous)) {
      Copy-Item $current $previous
      Write-Host "   kept the current model as models\marqo-soulair-384.previous.onnx"
    }
    Invoke-Python "export.py"
  }
} finally {
  Pop-Location
}

if (-not $SkipEval) {
  Step 8 {
    $model = Join-Path $root "models\marqo-soulair-384.onnx"
    $evalArgs = @{ List = (Join-Path $PSScriptRoot "eval-sets\openimages-seed1.tsv"); PerClass = $PerClass; Gpu = $true; Marqo = $model }
    if ($HfToken -and -not $NoExplicit) { $evalArgs.HfToken = $HfToken } else { $evalArgs.NoExplicit = $true; Write-Host "   no explicit tier (no Hugging Face token, or -NoExplicit)" }
    if ($PixabayKey) { $evalArgs.PixabayKey = $PixabayKey }
    & (Join-Path $PSScriptRoot "blind-eval.ps1") @evalArgs
    $results = Get-ChildItem (Join-Path $root "eval") -Filter "*.jsonl" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    Write-Host ""
    Write-Host "== The same results without the soulair-vision add-on, for comparison" -ForegroundColor Cyan
    & (Join-Path $root "target\release\examples\eval_summary.exe") $results.FullName --no-vision |
      Tee-Object -FilePath ($results.FullName -replace '\.jsonl$', '-no-vision-summary.md')
  }
}
Write-Progress -Activity "Sunshine model" -Completed
Write-Host ""
Write-Host ("All done in {0:hh\:mm\:ss}." -f ((Get-Date) - $started)) -ForegroundColor Green
Write-Host "Send the agent:"
Write-Host "  $(Join-Path $data 'head.pt') and $(Join-Path $data 'head-report.json')"
if (-not $SkipEval) { Write-Host "  the newest windows\eval\*.jsonl (the tables are next to it, as -summary.md and -no-vision-summary.md)" }
Write-Host "This run's log: $log"
Stop-Transcript | Out-Null
