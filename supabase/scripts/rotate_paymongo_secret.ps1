<#
.SYNOPSIS
  Safely validates a PayMongo secret key against PayMongo and stores it as the
  PAYMONGO_SECRET_KEY Supabase Edge Function secret.

.DESCRIPTION
  - Prompts for the key with masked input (never echoed, never written to history).
  - Calls PayMongo's read-only capabilities endpoint to prove the key authenticates
    and to report whether QR Ph is enabled on the account.
  - Only if PayMongo accepts the key, writes it to a temp env file, runs
    `supabase secrets set --env-file`, and deletes the temp file immediately.
  - Never prints the key, its prefix beyond sk_live_/sk_test_, or the auth header.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File supabase\scripts\rotate_paymongo_secret.ps1
#>
param(
  [string]$ProjectRef = "zakorrcmmswwzfihmcji"
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$secure = Read-Host "Paste the PayMongo SECRET key (sk_live_... or sk_test_...)" -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try {
  $key = ([Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)).Trim().Trim('"').Trim("'")
} finally {
  [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
}

if ($key -match '^pk_') { Write-Host "That is a PUBLIC key (pk_). A SECRET key (sk_) is required." -ForegroundColor Red; exit 1 }
if ($key -notmatch '^sk_(live|test)_[A-Za-z0-9]+$') { Write-Host "Key does not look like a PayMongo secret key (expected sk_live_/sk_test_ with no spaces)." -ForegroundColor Red; exit 1 }
$mode = $Matches[1]
Write-Host "Key mode: $mode (length $($key.Length))"

$auth = "Basic " + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${key}:"))
$status = 0
$body = ""
try {
  $res = Invoke-WebRequest -UseBasicParsing -Method Get `
    -Uri "https://api.paymongo.com/v1/merchants/capabilities/payment_methods" `
    -Headers @{ Authorization = $auth; Accept = "application/json" }
  $status = [int]$res.StatusCode
  $body = $res.Content
} catch {
  if ($_.Exception.Response) {
    $status = [int]$_.Exception.Response.StatusCode
    $reader = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())
    $body = $reader.ReadToEnd()
  } else {
    Write-Host "Could not reach PayMongo: $($_.Exception.Message)" -ForegroundColor Red; exit 1
  }
}
$auth = $null

if ($status -ne 200) {
  $safe = ($body -replace '(sk|pk)_(live|test)_[A-Za-z0-9]+', '[REDACTED]')
  if ($safe.Length -gt 300) { $safe = $safe.Substring(0, 300) }
  Write-Host "PayMongo REJECTED this key (HTTP $status). Not saving it." -ForegroundColor Red
  Write-Host "Provider response: $safe"
  exit 1
}

$qrph = $body -match '"qrph"'
Write-Host "PayMongo accepted the key (HTTP 200)." -ForegroundColor Green
Write-Host ("QR Ph enabled on this account: " + $(if ($qrph) { "YES" } else { "NO - enable QR Ph in the PayMongo dashboard" }))

$confirm = Read-Host "Save as PAYMONGO_SECRET_KEY on Supabase project $ProjectRef ? (y/N)"
if ($confirm -ne "y") { Write-Host "Aborted. Nothing saved."; exit 0 }

$tmp = Join-Path $env:TEMP ("pm_" + [Guid]::NewGuid().ToString("N") + ".env")
try {
  [IO.File]::WriteAllText($tmp, "PAYMONGO_SECRET_KEY=$key`n", (New-Object Text.UTF8Encoding($false)))
  supabase secrets set --env-file $tmp --project-ref $ProjectRef
  if ($LASTEXITCODE -ne 0) { throw "supabase secrets set failed (exit $LASTEXITCODE)" }
} finally {
  if (Test-Path $tmp) { Remove-Item $tmp -Force }
  $key = $null
}

Write-Host "Saved. Edge Functions pick up the new secret on their next cold start (no redeploy needed)." -ForegroundColor Green
if ($mode -eq "test") {
  Write-Host "NOTE: test-mode key. PayMongo webhooks for test mode use a different webhook secret than live." -ForegroundColor Yellow
}
