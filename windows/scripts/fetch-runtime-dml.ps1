# Downloads ONNX Runtime 1.24.4's DirectML build and DirectML 1.15.4 (Microsoft's official NuGet packages, MIT) into
# onnxruntime-dml\, checking their hashes, for running the blind evaluation on the GPU (scripts\blind-eval.ps1 -Gpu).
# The app itself runs on the CPU build (scripts\fetch-runtime.ps1). Usage: powershell -File scripts\fetch-runtime-dml.ps1
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root "onnxruntime-dml"
$packages = @(
  @{ url = "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime.directml/1.24.4/microsoft.ml.onnxruntime.directml.1.24.4.nupkg"
     sha = "57e9f11b73437bef7a309496135d4c1f96b1a8e9ddba60013fa27bfc1d788681"
     files = @("runtimes/win-x64/native/onnxruntime.dll", "runtimes/win-x64/native/onnxruntime_providers_shared.dll", "LICENSE") },
  @{ url = "https://api.nuget.org/v3-flatcontainer/microsoft.ai.directml/1.15.4/microsoft.ai.directml.1.15.4.nupkg"
     sha = "4e7cb7ddce8cf837a7a75dc029209b520ca0101470fcdf275c1f49736a3615b9"
     files = @("bin/x64-win/DirectML.dll", "LICENSE.txt") }
)

New-Item -ItemType Directory -Force $out | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
foreach ($p in $packages) {
  $zipPath = Join-Path $out "package.zip"
  Invoke-WebRequest -Uri $p.url -OutFile $zipPath -UseBasicParsing
  if ((Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower() -ne $p.sha) { throw "package hash mismatch: $($p.url)" }
  $zip = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
  try {
    foreach ($name in $p.files) {
      $entry = $zip.Entries | Where-Object { $_.FullName -eq $name }
      if (-not $entry) { throw "$name not found in $($p.url)" }
      $leaf = Split-Path $name -Leaf
      if ($leaf -like "LICENSE*") { $leaf = ([IO.Path]::GetFileNameWithoutExtension($p.url.Split("/")[-1])) + "-" + $leaf }
      [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $out $leaf), $true)
    }
  } finally {
    $zip.Dispose()
    Remove-Item $zipPath
  }
}
Write-Host "ONNX Runtime (DirectML) ready in $out"
