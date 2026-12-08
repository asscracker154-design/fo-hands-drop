# _fill_secret.ps1 v2 - self-locating: finds the App-secret line on screen,
# OCRs it tight, validates 32 hex chars, DPAPI-encrypts like SecureStore,
# writes settings.json. Secret value never printed. Dec 7 2026.
$ErrorActionPreference = 'Stop'
$settingsPath = Join-Path $env:APPDATA 'SocialMgr\settings.json'
$readPs1   = 'C:\Users\naohm\tools\readscreen.ps1'
$readerPs1 = 'C:\Users\naohm\tools\fo_read.ps1'
$appId     = '1906305490539950'
$chromePid = 19736

function Find-Secret([string]$text) {
  if (-not $text) { return $null }
  $m = [regex]::Match($text, '(?<![0-9a-zA-Z])[0-9a-f]{32}(?![0-9a-zA-Z])')
  if ($m.Success) { return $m.Value }
  return $null
}

# 1) clipboard first
$clip = ''
try { $clip = [string](Get-Clipboard -Raw) } catch { $clip = '' }
$secret = Find-Secret $clip
$source = 'clipboard'

# 2) else: locate on screen. Full-window OCR, find hex-looking lines that sit
#    near an App-secret label, then tight-crop and re-OCR that one line.
if (-not $secret) {
  $lines = & $readPs1 -AppPid $chromePid
  $wx = 0; $wy = 0
  $wr = [regex]::Match(($lines -join ' '), 'WINRECT (-?\d+),(-?\d+) \d+x\d+')
  if ($wr.Success) { $wx = [int]$wr.Groups[1].Value; $wy = [int]$wr.Groups[2].Value }

  $hexLines  = @()
  $labelYs   = @()
  foreach ($ln in $lines) {
    $b = [regex]::Match($ln, 'box=(-?\d+),(-?\d+),(-?\d+),(-?\d+)')
    if (-not $b.Success) { continue }
    $x1 = [int]$b.Groups[1].Value; $y1 = [int]$b.Groups[2].Value
    $x2 = [int]$b.Groups[3].Value; $y2 = [int]$b.Groups[4].Value
    $txt = ($ln -replace '^.*?\d+ \s*', '')
    if ($txt -match 'facebook\.com') { continue }
    if ($txt -match '(?i)secret') { $labelYs += $y1 }
    foreach ($m in [regex]::Matches($txt, '[0-9a-fA-F]{24,}')) {
      $hexLines += [pscustomobject]@{ x1=$x1; y1=$y1; x2=$x2; y2=$y2; val=$m.Value }
    }
  }
  Write-Output ('DIAG labels=' + $labelYs.Count + ' hexlines=' + $hexLines.Count)

  $best = $null
  foreach ($h in $hexLines) {
    $near = $false
    foreach ($ly in $labelYs) { if ([Math]::Abs($ly - $h.y1) -lt 150) { $near = $true } }
    if ($near -and ($null -eq $best -or $h.x2 - $h.x1 -gt $best.x2 - $best.x1)) { $best = $h }
  }
  if ($null -eq $best) {
    # no label nearby: try hex lines anyway, widest first
    if ($hexLines.Count -gt 0) { $best = $hexLines | Sort-Object { $_.x2 - $_.x1 } -Descending | Select-Object -First 1 }
  }
  if ($null -eq $best) { Write-Output 'NO_CANDIDATE_LINE'; exit 1 }
  Write-Output ('DIAG line y1=' + $best.y1 + ' y2=' + $best.y2 + ' x1=' + $best.x1 + ' x2=' + $best.x2 + ' runlen=' + $best.val.Length)

  Add-Type -AssemblyName System.Drawing
  $mx1 = [Math]::Max(0, $best.x1 + $wx - 25)
  $my1 = [Math]::Max(0, $best.y1 + $wy - 8)
  $mw  = [Math]::Min(1900, ($best.x2 - $best.x1) + 70)
  $mh  = [Math]::Min(1000, ($best.y2 - $best.y1) + 20)
  $bmp = New-Object System.Drawing.Bitmap($mw, $mh)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($mx1, $my1, 0, 0, $bmp.Size)
  $png = Join-Path $env:TEMP '_secret_line.png'
  $bmp.Save($png)
  $ocr = & $readerPs1 -Image $png
  $secret = Find-Secret ($ocr -join ' ')
  if (-not $secret) {
    # fallback: the full-window OCR text itself
    $secret = Find-Secret (($hexLines | ForEach-Object { $_.val }) -join ' ')
    if ($secret) { Write-Output 'DIAG used fullwindow fallback' }
  }
  $source = 'screen'
}

if (-not $secret) { Write-Output 'NO_32HEX_FOUND'; exit 1 }
Write-Output ('DIAG captured len=' + $secret.Length + ' hexOk=' + ($secret -match '^[0-9a-f]{32}$'))
if ($secret -notmatch '^[0-9a-f]{32}$') { Write-Output 'NOT_32HEX'; exit 1 }

# 3) encrypt exactly like SecureStore: DPAPI CurrentUser scope, base64
[void][System.Reflection.Assembly]::LoadWithPartialName('System.Security')
$plain  = [Text.Encoding]::UTF8.GetBytes($secret)
$enc    = [System.Security.Cryptography.ProtectedData]::Protect($plain, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
$encB64 = [Convert]::ToBase64String($enc)
$rt = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($encB64), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
if ([Text.Encoding]::UTF8.GetString($rt) -cne $secret) { Write-Output 'ROUNDTRIP_FAIL'; exit 1 }

# 4) write settings.json, preserving existing keys, backup first
Copy-Item $settingsPath ($settingsPath + '.bak-prescret') -ErrorAction SilentlyContinue
$s = Get-Content $settingsPath -Raw | ConvertFrom-Json
$s | Add-Member -NotePropertyName metaOAuthClientId    -NotePropertyValue $appId  -Force
$s | Add-Member -NotePropertyName metaOAuthClientSecret -NotePropertyValue $encB64 -Force
[IO.File]::WriteAllText($settingsPath, ($s | ConvertTo-Json -Depth 5))

# 5) verify: read back, decrypt, confirm. Nothing sensitive printed.
$v = Get-Content $settingsPath -Raw | ConvertFrom-Json
$back = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($v.metaOAuthClientSecret), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
$backText = [Text.Encoding]::UTF8.GetString($back)
Write-Output ('WRITTEN source=' + $source + ' len=' + $backText.Length + ' hexOk=' + ($backText -match '^[0-9a-f]{32}$') + ' roundtrip=' + ($backText -ceq $secret))
Write-Output ('ID_WRITTEN=' + ($v.metaOAuthClientId -eq $appId))
