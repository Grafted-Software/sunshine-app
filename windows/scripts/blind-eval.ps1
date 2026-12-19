<#
Blind evaluation of the Windows models. The blind_eval example fetches each labeled image straight into memory,
scores it the way a scan scores a frame (as a photo, large on a page, small beside other content) and drops it. No
image is written to disk, opened, shown or logged. All that's kept is eval\<name>-<time>.jsonl: an opaque id per image
(a hash of its bytes), its class folder and the model scores. A table per level is printed at the end.

Usage:
  powershell -File scripts\blind-eval.ps1 -List scripts\eval-sets\openimages-seed1.tsv
  powershell -File scripts\blind-eval.ps1 -Spec scripts\eval-sets\<hf set>.json [-PerClass 50] [-HfToken hf_...]
  powershell -File scripts\blind-eval.ps1 -Images <folder of neutral\, swimwear\, porn\ ...>
  powershell -File scripts\blind-eval.ps1 -PixabayKey <key> [-List ...] [-PerClass 300]
  powershell -File scripts\blind-eval.ps1 -HfToken hf_... [-PerClass 150]      (the explicit tier alone)
  Lists, specs and a folder can be combined in one run.

  -List       lists of "<class folder><tab><https url>" lines (scripts\eval-sets\README.md; eval_pick writes them)
  -Spec       Hugging Face datasets, read through the dataset viewer API (scripts\eval-sets\README.md).
              With a Hugging Face token and no -Spec, the explicit tier is UnsafeBench's AI images, read straight from
              the dataset's files on the Hub, not the viewer (eval-sets\unsafebench-serve.py: into memory, served
              on 127.0.0.1 for the run; needs uv or Python 3 with pyarrow). -NoExplicit leaves it out.
  -Images     a folder with a subfolder per class, scored in place
  -Models     folder with marqo-nsfw-384.onnx and freepik-nsfw-448-int8.onnx (default: models\)
  -Mobilenet  mobilenet-224.onnx to score as well (default: models\, then the app's downloaded copy)
  -PerClass   images scored per class (default 50, about 10 to 15 minutes with UnsafeBench; 0 scores every image,
              hours). An image that can't be fetched is replaced by the class's next one.
  -Variants   layouts each image is scored in (default page,thumb; add photo for the image alone as a photo, phone
              for a phone's screen scored on iOS screen share's crops)
  -Marqo      another Marqo model to score with, e.g. models\marqo-soulair-384.onnx (with the soulair-vision add-on)
  -Gpu        runs the models on the GPU through DirectML (any DirectX 12 GPU; fetches ONNX Runtime's DirectML build
              once). Much faster than the CPU, and quiet; it first prints how closely the GPU matches the CPU.
  -Threads    model threads (default 4, in the agent's background mode: efficiency cores, below-normal priority, so
              the PC stays cool and quiet). 0 uses every core but one at full speed: faster, and loud.
  -HfToken    Hugging Face token for gated datasets (default: $env:HF_TOKEN); never printed
  -PixabayKey adds scripts\eval-sets\pixabay.json's sets (cooking video frames, men's swimwear, people, beach,
              fitness; scripts\eval-sets\README.md), listed by pixabay-list.py into eval\pixabay.tsv and reused for
              24 hours, as Pixabay asks (default: $env:PIXABAY_KEY); never printed. Needs Python 3
  -FeaturesModel  Marqo's backbone alone (train-suggestive\export.py --features-only): its features per region go to
              <results>.features.ndjson beside the scores, the cache train-suggestive\rescore.py rescores add-ons from
  -AlwaysLook runs the closer looks on every region (for a feature cache; the replay decides which count)
  -Seed       which rows a spec samples; the same seed picks the same images next time (default 1)
  -ResultsFile  where the scores go (default eval\<name>-<time>.jsonl); the features go beside it
  -Resume     with -ResultsFile: carries on a stopped run with the same settings (blind_eval --resume), so Ctrl+C
              pauses a long run and the same command resumes it
#>
# CmdletBinding: an unknown option (say -PixabayKey on a copy of this script from before it) is an error, not ignored.
[CmdletBinding()]
param(
  [string[]]$List,
  [string[]]$Spec,
  [string]$Images,
  [string]$Models,
  [string]$Mobilenet,
  [int]$PerClass = 50,
  [string]$Variants = "page,thumb",
  [int]$Threads = 4,
  [switch]$Gpu,
  [string]$Marqo,
  [string]$HfToken = $env:HF_TOKEN,
  [string]$PixabayKey = $env:PIXABAY_KEY,
  [switch]$NoExplicit,
  [string]$FeaturesModel,
  [switch]$AlwaysLook,
  [int]$Seed = 1,
  [string]$ResultsFile,
  [switch]$Resume
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$root = Split-Path -Parent $PSScriptRoot
if (-not $List -and -not $Spec -and -not $Images -and -not $PixabayKey -and -not ($HfToken -and -not $NoExplicit)) {
  throw "pass -List, -Spec, -Images, -PixabayKey or -HfToken (see the top of this script)"
}
if ($PixabayKey) {
  # The key goes to the script through the environment, so it never shows in a command line or the console.
  $pixabayList = Join-Path $root "eval\pixabay.tsv"
  New-Item -ItemType Directory -Force (Split-Path $pixabayList) | Out-Null
  $py = if (Get-Command py -ErrorAction SilentlyContinue) { @("py", "-3") } else { @("python") }
  $env:PIXABAY_KEY = $PixabayKey
  & $py[0] @($py | Select-Object -Skip 1) (Join-Path $PSScriptRoot "eval-sets\pixabay-list.py") (Join-Path $PSScriptRoot "eval-sets\pixabay.json") $pixabayList
  if ($LASTEXITCODE -ne 0) { throw "pixabay-list.py failed" }
  $List = @($List) + @($pixabayList) | Where-Object { $_ }
}
# The explicit tier by default: UnsafeBench's AI images only (Lexica), no LAION-5B photos, read from the dataset's
# files on the Hub (the viewer failed for days in Nov 2026). unsafebench-serve.py keeps them in memory and serves them
# on 127.0.0.1 until the run ends; the token goes to it through the environment, never on a command line.
$unsafeBench = $null
if (-not $Spec -and $HfToken -and -not $NoExplicit) {
  $ubList = Join-Path $root "eval\unsafebench-$PID.tsv"
  New-Item -ItemType Directory -Force (Split-Path $ubList) | Out-Null
  Remove-Item $ubList -ErrorAction SilentlyContinue
  $env:HF_TOKEN = $HfToken
  $serve = Join-Path $PSScriptRoot "eval-sets\unsafebench-serve.py"
  # uv brings pyarrow itself; plain Python needs it installed (py -3 -m pip install pyarrow).
  if (Get-Command uv -ErrorAction SilentlyContinue) { $runner = @("uv", "run", "--no-project", "--with", "pyarrow", "python") }
  elseif (Get-Command py -ErrorAction SilentlyContinue) { $runner = @("py", "-3") }
  else { $runner = @("python") }
  # A few spare images a class, as for a spec; blind_eval stops at -PerClass.
  $ubPer = if ($PerClass -gt 0) { $PerClass + 10 } else { 0 }
  $ubArgs = @($runner | Select-Object -Skip 1) + @("`"$serve`"", "`"$ubList`"", "--per-class", $ubPer, "--seed", $Seed)
  Write-Host "Explicit tier: UnsafeBench's AI images, from the dataset's files on the Hub (-NoExplicit to leave it out)"
  $unsafeBench = Start-Process -FilePath $runner[0] -ArgumentList $ubArgs -NoNewWindow -PassThru
  # The list appears once the images are in memory and served (about a GB to download first).
  while (-not (Test-Path $ubList)) {
    if ($unsafeBench.HasExited) { throw "unsafebench-serve.py stopped (above); -NoExplicit runs without the explicit tier" }
    Start-Sleep -Seconds 2
  }
  $List = @($List) + @($ubList) | Where-Object { $_ }
}
if (-not $Models) { $Models = Join-Path $root "models" }
foreach ($m in @("marqo-nsfw-384.onnx", "freepik-nsfw-448-int8.onnx")) {
  if (-not (Test-Path (Join-Path $Models $m))) { throw "$m isn't in $Models (scripts\build-installer.ps1 exports it)" }
}
if (-not $Mobilenet) {
  $candidates = @(Join-Path $Models "mobilenet-224.onnx") +
    @(Get-ChildItem (Join-Path $env:LOCALAPPDATA "Soulair\models") -Filter "mobilenet*.onnx" -ErrorAction SilentlyContinue |
      Sort-Object LastWriteTime -Descending | ForEach-Object { $_.FullName })
  $Mobilenet = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $Mobilenet) { Write-Host "No MobileNet model found: scoring Freepik only (pass -Mobilenet to add it)" }

# With a Hugging Face spec, check access before building and loading anything.
if ($Spec -and $HfToken) {
  foreach ($path in $Spec) {
    & (Join-Path $PSScriptRoot "check-hf.ps1") -HfToken $HfToken -Spec $path
    if ($LASTEXITCODE -ne 0) { throw "Hugging Face isn't ready (above)" }
  }
}

# Build the examples and put ONNX Runtime next to them.
Push-Location $root
try {
  # Below-normal priority while building (cargo and the compiler inherit it) and at most 4 jobs, so building doesn't
  # flood the PC. (Start-Process -PassThru often reports no exit code, so cargo runs directly.)
  $self = [System.Diagnostics.Process]::GetCurrentProcess()
  $priority = $self.PriorityClass
  try { $self.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch { }
  try {
    cargo build --release -j 4 --example blind_eval --example eval_summary
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed" }
  } finally {
    try { $self.PriorityClass = $priority } catch { }
  }
} finally { Pop-Location }
$bin = Join-Path $root "target\release\examples"
if ($Gpu) {
  $dml = Join-Path $root "onnxruntime-dml"
  if (-not (Test-Path (Join-Path $dml "onnxruntime.dll"))) { & (Join-Path $PSScriptRoot "fetch-runtime-dml.ps1") }
  foreach ($f in @("onnxruntime.dll", "onnxruntime_providers_shared.dll", "DirectML.dll")) { Copy-Item (Join-Path $dml $f) $bin -Force }
} else {
  $dll = Join-Path $root "onnxruntime\onnxruntime.dll"
  if (-not (Test-Path $dll)) { & (Join-Path $PSScriptRoot "fetch-runtime.ps1") }
  Copy-Item $dll $bin -Force
}

$base = "https://datasets-server.huggingface.co"
$headers = @{}
if ($HfToken) { $headers["Authorization"] = "Bearer $HfToken" }

function Get-Json([string]$url) {
  # The dataset viewer can fail most requests for hours on its side (500 "authentication check ... timed out", 502;
  # docs/LEARNINGS.md), so a 5xx, 429 or no answer is tried up to 15 times.
  for ($try = 1; ; $try++) {
    try { return Invoke-RestMethod -Uri $url -Headers $headers -UseBasicParsing -TimeoutSec 90 }
    catch {
      $status = 0
      if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
      if ($try -ge 15 -or ($status -ne 0 -and $status -ne 429 -and $status -lt 500)) {
        # Hugging Face's own error text (never the token), so the cause is visible.
        $detail = "$($_.ErrorDetails.Message)$(if (-not $_.ErrorDetails) { $_.Exception.Message })"
        if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
        $endpoint = ([uri]$url).AbsolutePath
        $hint = switch ($status) {
          401 { "the token wasn't accepted: check -HfToken (no quotes or brackets around it)" }
          403 { "the token works but this dataset's terms aren't accepted for that account" }
          404 { "the dataset, config or split wasn't found" }
          429 { "rate limited: wait a few minutes and run again" }
          0 { "no answer (network or timeout)" }
          default { "Hugging Face's viewer had an error: try again shortly" }
        }
        throw "dataset request failed: http $status on $endpoint ($hint). Hugging Face said: $detail"
      }
      Write-Host "  dataset viewer: http $status, trying again ($try of 15)"
      Start-Sleep -Seconds ([math]::Min(20, [math]::Pow(2, $try)))
    }
  }
}

# Up to $want image URLs from one class of a Hugging Face spec, as list lines. Only URLs: nothing is downloaded here.
function Get-ClassLines($s, [string]$split, [string]$where, [string]$class, [int]$want) {
  $q = "dataset=$([uri]::EscapeDataString($s.dataset))&config=$([uri]::EscapeDataString($s.config))&split=$([uri]::EscapeDataString($split))"
  if ($where) { $endpoint = "filter"; $q += "&where=$([uri]::EscapeDataString($where))" } else { $endpoint = "rows" }
  $total = [int](Get-Json "$base/$endpoint`?$q&offset=0&length=1").num_rows_total
  $want = [math]::Min($want, $total)
  # Random chunks of 10 rows, so a dataset sorted by source isn't sampled from one end; fixed by the seed.
  $chunk = 10
  $rng = New-Object System.Random ($Seed)
  $starts = 0..([math]::Max(0, [math]::Ceiling($total / $chunk) - 1)) | Sort-Object { $rng.Next() }
  $lines = New-Object System.Collections.Generic.List[string]
  foreach ($start in $starts) {
    if ($lines.Count -ge $want) { break }
    $page = Get-Json "$base/$endpoint`?$q&offset=$($start * $chunk)&length=$chunk"
    foreach ($r in $page.rows) {
      if ($lines.Count -ge $want) { break }
      $cell = $r.row.($s.image)
      $src = if ($cell -is [string]) { $cell } else { $cell.src }
      if ($src -and $src.StartsWith("https://")) { $lines.Add("$class`t$src") }
    }
  }
  return , $lines
}

$parts = @()
$lines = New-Object System.Collections.Generic.List[string]
foreach ($path in $List) {
  $parts += [IO.Path]::GetFileNameWithoutExtension($path)
  Get-Content $path | Where-Object { $_ -match "`t" } | ForEach-Object { $lines.Add($_) }
}
foreach ($path in $Spec) {
  $parts += [IO.Path]::GetFileNameWithoutExtension($path)
  $s = Get-Content $path -Raw | ConvertFrom-Json
  if (-not $s.config) { $s | Add-Member config "default" }
  $splits = if ($s.splits) { @($s.splits) } elseif ($s.split) { @($s.split) } else { @("train") }
  # A few spare rows a class, for images that can't be fetched; blind_eval stops at -PerClass.
  $per = if ($PerClass -gt 0) { $PerClass + 10 } elseif ($s.limit) { [int]$s.limit } else { 200 }
  $pairs = @()
  if ($s.classes) {
    foreach ($p in $s.classes.PSObject.Properties) {
      # A key with "=" is a viewer filter as is; otherwise it's a value of the label column.
      if ($p.Name.Contains("=")) { $where = $p.Name }
      elseif ($p.Name -match '^-?\d+$') { $where = "`"$($s.label)`"=$($p.Name)" }
      else { $where = "`"$($s.label)`"='" + $p.Name.Replace("'", "''") + "'" }
      $pairs += , @($where, $p.Value)
    }
  } else { $pairs += , @($null, $s.class) }
  foreach ($pair in $pairs) {
    # The limit is shared across splits, taken in order.
    $count = 0
    foreach ($split in $splits) {
      if ($count -ge $per) { break }
      $got = Get-ClassLines $s $split $pair[0] $pair[1] ($per - $count)
      foreach ($l in $got) { $lines.Add($l) }
      $count += $got.Count
    }
    Write-Host ("{0}: {1} {2} images listed" -f [IO.Path]::GetFileNameWithoutExtension($path), $count, $pair[1])
  }
}
if ($Images) { $parts += Split-Path -Leaf $Images }

$results = Join-Path $root "eval"
New-Item -ItemType Directory -Force $results | Out-Null
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$out = if ($ResultsFile) { $ResultsFile } else { Join-Path $results ("{0}-{1}.jsonl" -f ($parts -join "+"), $stamp) }
$runs = @()
if ($lines.Count -gt 0) {
  $listFile = Join-Path $results "list-$stamp.tsv"
  [IO.File]::WriteAllLines($listFile, $lines)
  $runs += $listFile
}
if ($Images) { $runs += $Images }
try {
  $first = $true
  foreach ($src in $runs) {
    $target = if ($first) { $out } else { "$out.part" }
    $evalArgs = @($src, $Models, $target)
    if ($Mobilenet) { $evalArgs += $Mobilenet }
    $evalArgs += @("--per-class", $PerClass, "--variants", $Variants, "--threads", $Threads)
    if ($Gpu) { $evalArgs += "--gpu" }
    if ($Marqo) { $evalArgs += @("--marqo", (Resolve-Path $Marqo).Path) }
    if ($AlwaysLook) { $evalArgs += "--always-look" }
    # Only the first run (the lists) resumes; a folder after it is scored again.
    if ($Resume -and $ResultsFile -and $first) { $evalArgs += "--resume" }
    $features = $out -replace '\.jsonl$', '.features.ndjson'
    $featuresTarget = if ($first) { $features } else { "$features.part" }
    if ($FeaturesModel) { $evalArgs += @("--features-model", (Resolve-Path $FeaturesModel).Path, "--features", $featuresTarget) }
    & (Join-Path $bin "blind_eval.exe") @evalArgs
    if ($LASTEXITCODE -ne 0) { throw "blind_eval failed" }
    if (-not $first) { Get-Content $target | Add-Content $out; Remove-Item $target }
    if (-not $first -and $FeaturesModel) { Get-Content $featuresTarget | Add-Content $features; Remove-Item $featuresTarget }
    $first = $false
  }
} finally {
  if ($listFile -and (Test-Path $listFile)) { Remove-Item $listFile }
  # The whole tree: uv starts Python, which starts another; Stop-Process alone left the server running (Dec 19).
  if ($unsafeBench -and -not $unsafeBench.HasExited) { & taskkill.exe /PID $unsafeBench.Id /T /F *> $null }
  if ($ubList -and (Test-Path $ubList)) { Remove-Item $ubList }
}
Write-Host "Scores (numbers only): $out"
# The table is also saved next to the scores.
& (Join-Path $bin "eval_summary.exe") $out | Tee-Object -FilePath ($out -replace '\.jsonl$', '-summary.md')
