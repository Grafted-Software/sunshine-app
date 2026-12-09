<#
Checks, in a few seconds, that the blind eval will be able to list UnsafeBench through Hugging Face, so a problem
shows up before a long run instead of at its end. Three requests, none of them downloading an image:
  1. the token is accepted (huggingface.co/api/whoami-v2);
  2. the token can see the gated dataset (the dataset viewer's is-valid for yiting/UnsafeBench);
  3. the eval's own filter returns rows (one row of eval-sets\unsafebench-sexual-lexica.json's first class).
The token is never printed. Exits 1 with the failing check's HTTP status and what usually causes it.

Usage: powershell -File scripts\check-hf.ps1 [-HfToken hf_...] [-Spec scripts\eval-sets\unsafebench-sexual-lexica.json]
#>
param(
  [string]$HfToken = $env:HF_TOKEN,
  [string]$Spec = (Join-Path (Join-Path $PSScriptRoot "eval-sets") "unsafebench-sexual-lexica.json")
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
if (-not $HfToken) {
  Write-Host "Hugging Face: no token given (-HfToken or HF_TOKEN), so the eval would skip UnsafeBench" -ForegroundColor Yellow
  exit 1
}
$headers = @{ Authorization = "Bearer $HfToken" }
$s = Get-Content $Spec -Raw | ConvertFrom-Json

function Check([string]$name, [string]$url, [hashtable]$hints) {
  # The dataset viewer answers 500 for a while after it has been idle ("the dataset index is loading", or "the
  # authentication check failed or timed out"), so a 5xx or no answer is retried before it counts as a failure.
  for ($try = 1; ; $try++) {
    try {
      $r = Invoke-RestMethod -Uri $url -Headers $headers -UseBasicParsing -TimeoutSec 60
      return $r
    } catch {
      $status = 0
      if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
      if ($try -lt 10 -and ($status -eq 0 -or $status -ge 500)) {
        Write-Host "  $name`: http $status, trying again (the dataset viewer may be warming up)"
        Start-Sleep -Seconds ([math]::Min(20, 5 * $try))
        continue
      }
      $hint = $hints[$status]
      if (-not $hint) {
        $hint = if ($status -ge 500) { "Hugging Face is having trouble: try again later (status.huggingface.co)" }
                elseif ($status -eq 0) { "no answer: check the network" }
                else { "unexpected answer" }
      }
      $detail = "$($_.ErrorDetails.Message)"
      if ($detail.Length -gt 200) { $detail = $detail.Substring(0, 200) }
      Write-Host "Hugging Face check failed at: $name (http $status)" -ForegroundColor Red
      Write-Host "  $hint"
      if ($detail) { Write-Host "  Hugging Face said: $detail" }
      exit 1
    }
  }
}

$me = Check "the token" "https://huggingface.co/api/whoami-v2" @{
  401 = "the token isn't valid: copy it again from huggingface.co -> Settings -> Access Tokens (no quotes or brackets)"
}
Write-Host "  token accepted (account $($me.name))"

$q = "dataset=$([uri]::EscapeDataString($s.dataset))"
$valid = Check "access to $($s.dataset)" "https://datasets-server.huggingface.co/is-valid?$q" @{
  401 = "the token can't see this gated dataset. A fine-grained token needs 'Read access to contents of all public gated repos you can access'; or accept the dataset's terms on its page with this account"
  403 = "this account hasn't been granted the dataset: accept its terms on huggingface.co/datasets/$($s.dataset)"
  404 = "the dataset isn't visible to this token (same causes as 401)"
}
if (-not $valid.filter) { Write-Host "Hugging Face check failed: the dataset viewer can't filter $($s.dataset) right now; try again later" -ForegroundColor Red; exit 1 }
Write-Host "  $($s.dataset) is accessible"

$split = if ($s.splits) { @($s.splits)[0] } else { "train" }
$where = @($s.classes.PSObject.Properties)[0].Name
$rows = Check "the eval's filter" "https://datasets-server.huggingface.co/filter?$q&config=default&split=$split&where=$([uri]::EscapeDataString($where))&offset=0&length=1" @{
  422 = "the dataset viewer rejected the eval's filter; tell the agent (the spec's filter may need fixing)"
}
if ([int]$rows.num_rows_total -eq 0) {
  Write-Host "Hugging Face check failed: the eval's filter matched no rows (the spec's values may not match the dataset); tell the agent" -ForegroundColor Red
  exit 1
}
Write-Host "  the eval's filter matches $($rows.num_rows_total) rows in $split"
Write-Host "Hugging Face is ready for the eval" -ForegroundColor Green
# Callers run this with & and read $LASTEXITCODE, which a script that ends without exit leaves as it was ($null in a
# new shell, and $null -ne 0).
exit 0
