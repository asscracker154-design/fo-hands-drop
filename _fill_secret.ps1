# _fill_secret.ps1 v5 - DPI-aware full-screen capture + local agent /read
# (object-shaped lines). Finds the App-secret line, tight-crops it (2x retry),
# validates 32 hex, DPAPI-encrypts like SecureStore, writes settings.json.
# The secret value is never printed. Dec 7 2026.
$ErrorActionPreference = 'Stop'
$settingsPath = Join-Path $env:APPDATA 'SocialMgr\settings.json'
$readerPs1 = 'C:\Users\naohm\tools\fo_read.ps1'
$appId = '1906305490539950'
$hwnd  = 2099154

$code = @'
using System;
using System.Runtime.InteropServices;
public class W32D { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }
'@
Add-Type -TypeDefinition $code -ErrorAction Stop
[void][W32D]::SetProcessDPIAware()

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

if (-not $secret) {
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
  $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $full = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
  $g = [System.Drawing.Graphics]::FromImage($full)
  $g.CopyFromScreen(0, 0, 0, 0, $full.Size)
  $png = Join-Path $env:TEMP '_full_screen.png'
  $full.Save($png)
  Write-Output ('DIAG screen=' + $bounds.Width + 'x' + $bounds.Height)

  # 2) read via the local laptop agent (physical-pixel coords, object lines)
  $hdr = @{ Authorization = 'Bearer jon-hands-2026' }
  $rd = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/read' -Method Post -Headers $hdr -ContentType 'application/json' -Body ('{"hwnd":' + $hwnd + '}')
  $arr = $rd.lines
  if (-not $arr) {
    Write-Output ('DIAG keys=' + (($rd.PSObject.Properties.Name) -join ','))
    exit 1
  }
  $hexLines = @(); $labelYs = @()
  foreach ($ln in $arr) {
    $txt = [string]$ln.text
    if ($txt -match 'facebook\.com') { continue }
    if ($txt -match '(?i)secret') { $labelYs += [int]$ln.y1 }
    foreach ($m in [regex]::Matches($txt, '[0-9a-fA-F]{24,}')) {
      $hexLines += [pscustomobject]@{ x1=[int]$ln.x1; y1=[int]$ln.y1; x2=[int]$ln.x2; y2=[int]$ln.y2; val=$m.Value }
    }
  }
  Write-Output ('DIAG labels=' + $labelYs.Count + ' hexlines=' + $hexLines.Count + ' ocrlines=' + $arr.Count)

  $secret = Find-Secret (($hexLines | ForEach-Object { $_.val }) -join ' ')
  if (-not $secret) {
    $best = $null
    foreach ($h in $hexLines) {
      $near = $false
      foreach ($ly in $labelYs) { if ($ly -le $h.y2 -and ($h.y1 - $ly) -lt 60) { $near = $true } }
      if ($near) { $best = $h; break }
    }
    if ($null -eq $best -and $hexLines.Count -gt 0) {
      $best = $hexLines | Sort-Object { $_.x2 - $_.x1 } -Descending | Select-Object -First 1
    }
    if ($null -eq $best) { Write-Output 'NO_CANDIDATE_LINE'; exit 1 }
    Write-Output ('DIAG line y1=' + $best.y1 + ' y2=' + $best.y2 + ' x1=' + $best.x1 + ' x2=' + $best.x2 + ' runlen=' + $best.val.Length)

    foreach ($scale in @(1, 2)) {
      $sx = [Math]::Max(0, $best.x1 - 30); $sy = [Math]::Max(0, $best.y1 - 12)
      $cw = [Math]::Min($bounds.Width - $sx, ($best.x2 - $best.x1) + 90)
      $ch = [Math]::Min($bounds.Height - $sy, ($best.y2 - $best.y1) + 24)
      $crop = $full.Clone([System.Drawing.Rectangle]::new($sx, $sy, $cw, $ch), $full.PixelFormat)
      if ($scale -eq 2) {
        $big = New-Object System.Drawing.Bitmap(($crop.Width * 2), ($crop.Height * 2))
        $g2 = [System.Drawing.Graphics]::FromImage($big)
        $g2.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g2.DrawImage($crop, 0, 0, $big.Width, $big.Height)
        $crop = $big
      }
      $cpng = Join-Path $env:TEMP ('_secret_line_' + $scale + '.png')
      $crop.Save($cpng)
      $cocr = & $readerPs1 -Image $cpng
      $secret = Find-Secret ($cocr -join ' ')
      if ($secret) { Write-Output ('DIAG crop scale=' + $scale + ' hit'); break }
    }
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
