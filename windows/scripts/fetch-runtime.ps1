# Downloads ONNX Runtime 1.31.0 for Windows x64 (Microsoft's official NuGet package, MIT) into onnxruntime\, checking
# its hash. The app loads onnxruntime.dll from next to Sunshine.exe. Usage: powershell -File scripts\fetch-runtime.ps1
# (The GitHub release zip, onnxruntime-win-x64-1.31.0.zip, answered 404 on Dec 6 2026; the NuGet package carries the
# same CPU build.)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root "onnxruntime"
$url = "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/1.31.0/microsoft.ml.onnxruntime.1.31.0.nupkg"
$sha = "7e35fdb4f5adb62f01e60798e2e5ed05108f5fbbe1cca03fbcc37903cf7c5e3b"

New-Item -ItemType Directory -Force $out | Out-Null
$zipPath = Join-Path $out "onnxruntime.zip"
Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing
if ((Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower() -ne $sha) { throw "onnxruntime package hash mismatch" }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
try {
  foreach ($name in @("runtimes/win-x64/native/onnxruntime.dll", "LICENSE", "ThirdPartyNotices.txt")) {
    $entry = $zip.Entries | Where-Object { $_.FullName -eq $name }
    if (-not $entry) { throw "$name not found in the package" }
    $target = Join-Path $out (Split-Path $name -Leaf)
    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
  }
} finally {
  $zip.Dispose()
  Remove-Item $zipPath
}
Write-Host "onnxruntime ready in $out"
