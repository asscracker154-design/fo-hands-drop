# _fill_secret.ps1 v6 - v5 plus much stronger OCR recovery on the secret line:
# 1x crop, 2x grayscale+invert, 3x grayscale+invert+contrast, then a temporary
# Chrome page-zoom pass. Validates exactly 32 hex chars before writing.
# Secret value never printed. Dec 7 2026.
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
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Find-Secret([string]$text) {
  if (-not $text) { return $null }
  $m = [regex]::Match($text, '(?<![0-9a-zA-Z])[0-9a-f]{32}(?![0-9a-zA-Z])')
  if ($m.Success) { return $m.Value }
  return $null
}

function Tokens-To32([string]$text) {
  # last resort: concatenate hex-looking tokens found in one known secret line
  if (-not $text) { return $null }
  $tok = ([regex]::Matches($text, '[0-9a-fA-F]{4,}') | ForEach-Object { $_.Value }) -join ''
  if ($tok -match '^[0-9a-f]{32}$') { return $tok }
  return $null
}

function Prep([System.Drawing.Bitmap]$b, [int]$scale, [bool]$invert) {
  $w = $b.Width * $scale; $h = $b.Height * $scale
  $out = New-Object System.Drawing.Bitmap($w, $h)
  $g = [System.Drawing.Graphics]::FromImage($out)
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.DrawImage($b, 0, 0, $w, $h)
  if ($invert) {
    $cm = New-Object System.Drawing.Imaging.ColorMatrix
    $cm.Matrix00 = -1.0; $cm.Matrix11 = -1.0; $cm.Matrix22 = -1.0; $cm.Matrix33 = 1.0; $cm.Matrix44 = 1.0
    $ia = New-Object System.Drawing.Imaging.ImageAttributes
    $ia.SetColorMatrix($cm)
    $r = [System.Drawing.Rectangle]::new(0, 0, $w, $h)
    $g2 = [System.Drawing.Graphics]::FromImage($out)
    $g2.DrawImage($out, $r, 0, 0, $w, $h, [System.Drawing.GraphicsUnit]::Pixel, $ia)
  }
  return $out
}

function Try-Ocr([System.Drawing.Bitmap]$img, [string]$tag) {
  $p = Join-Path $env:TEMP ('_sec_' + $tag + '.png')
  $img.Save($p)
  $o = & $readerPs1 -Image $p
  $s = Find-Secret ($o -join ' ')
  if ($s) { Write-Output ('DIAG hit ' + $tag); return $s }
  $rl = 0
  foreach ($m in [regex]::Matches(($o -join ' '), '[0-9a-fA-F]{8,}')) { if ($m.Value.Length -gt $rl) { $rl = $m.Value.Length } }
  Write-Output ('DIAG miss ' + $tag + ' maxrun=' + $rl)
  return $null
}

# 1) clipboard first
$clip = ''
try { $clip = [string](Get-Clipboard -Raw) } catch { $clip = '' }
$secret = Find-Secret $clip
$source = 'clipboard'

if (-not $secret) {
  $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $full = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
  $g = [System.Drawing.Graphics]::FromImage($full)
  $g.CopyFromScreen(0, 0, 0, 0, $full.Size)
  $full.Save((Join-Path $env:TEMP '_full_screen.png'))

  # locate via the local laptop agent (physical-pixel coords)
  $hdr = @{ Authorization = 'Bearer jon-hands-2026' }
  $rd = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/read' -Method Post -Headers $hdr -ContentType 'application/json' -Body ('{"hwnd":' + $hwnd + '}')
  $arr = $rd.lines
  if (-not $arr) { Write-Output ('DIAG keys=' + (($rd.PSObject.Properties.Name) -join ',')); exit 1 }

  $hexLines = @(); $labelYs = @()
  foreach ($ln in $arr) {
    $txt = [string]$ln.text
    if ($txt -match 'facebook\.com') { continue }
    if ($txt -match '(?i)secret') { $labelYs += [int]$ln.y1 }
    foreach ($m in [regex]::Matches($txt, '[0-9a-fA-F]{24,}')) {
      $hexLines += [pscustomobject]@{ x1=[int]$ln.x1; y1=[int]$ln.y1; x2=[int]$ln.x2; y2=[int]$ln.y2; val=$m.Value; line=$txt }
    }
  }
  Write-Output ('DIAG labels=' + $labelYs.Count + ' hexlines=' + $hexLines.Count + ' ocrlines=' + $arr.Count)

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
  Write-Output ('DIAG line y1=' + $best.y1 + ' x1=' + $best.x1 + ' x2=' + $best.x2 + ' runlen=' + $best.val.Length)

  # token-concat rescue from the full-window OCR of that exact line
  $secret = Tokens-To32 $best.line
  if ($secret) { Write-Output 'DIAG hit tokenconcat'; }

  if (-not $secret) {
    $sx = [Math]::Max(0, $best.x1 - 30); $sy = [Math]::Max(0, $best.y1 - 12)
    $cw = [Math]::Min($bounds.Width - $sx, ($best.x2 - $best.x1) + 110)
    $ch = [Math]::Min($bounds.Height - $sy, ($best.y2 - $best.y1) + 26)
    $crop = $full.Clone([System.Drawing.Rectangle]::new($sx, $sy, $cw, $ch), $full.PixelFormat)
    foreach ($spec in @(@(1,$false,'a'), @(2,$true,'b'), @(3,$true,'c'))) {
      $img = Prep $crop $spec[0] $spec[1]
      $secret = Try-Ocr $img $spec[2]
      if ($secret) { break }
    }
  }

  # page-zoom pass: make the text bigger on screen, read again, zoom back
  if (-not $secret) {
    $okFront = $false
    try { $okFront = (New-Object -ComObject WScript.Shell).AppActivate(19736) } catch { $okFront = $false }
    if ($okFront) {
      $ws = New-Object -ComObject WScript.Shell
      try {
        for ($i = 0; $i -lt 4; $i++) { $ws.SendKeys('^='); Start-Sleep -Milliseconds 250 }
        Start-Sleep -Milliseconds 1200
        $full2 = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
        $g2 = [System.Drawing.Graphics]::FromImage($full2)
        $g2.CopyFromScreen(0, 0, 0, 0, $full2.Size)
        $rd2 = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/read' -Method Post -Headers $hdr -ContentType 'application/json' -Body ('{"hwnd":' + $hwnd + '}')
        $arr2 = $rd2.lines
        $hexLines2 = @()
        foreach ($ln in $arr2) {
          $txt = [string]$ln.text
          if ($txt -match 'facebook\.com') { continue }
          foreach ($m in [regex]::Matches($txt, '[0-9a-fA-F]{24,}')) {
            $hexLines2 += [pscustomobject]@{ x1=[int]$ln.x1; y1=[int]$ln.y1; x2=[int]$ln.x2; y2=[int]$ln.y2; val=$m.Value; line=$txt }
          }
        }
        Write-Output ('DIAG zoom hexlines=' + $hexLines2.Count)
        $secret = Find-Secret (($hexLines2 | ForEach-Object { $_.val }) -join ' ')
        if (-not $secret -and $hexLines2.Count -gt 0) {
          $b2 = $hexLines2 | Sort-Object { $_.x2 - $_.x1 } -Descending | Select-Object -First 1
          $secret = Tokens-To32 $b2.line
          if (-not $secret) {
            $sx2 = [Math]::Max(0, $b2.x1 - 40); $sy2 = [Math]::Max(0, $b2.y1 - 14)
            $cw2 = [Math]::Min($bounds.Width - $sx2, ($b2.x2 - $b2.x1) + 140)
            $ch2 = [Math]::Min($bounds.Height - $sy2, ($b2.y2 - $b2.y1) + 30)
            $crop2 = $full2.Clone([System.Drawing.Rectangle]::new($sx2, $sy2, $cw2, $ch2), $full2.PixelFormat)
            foreach ($spec in @(@(1,$false,'z1'), @(2,$true,'z2'))) {
              $img = Prep $crop2 $spec[0] $spec[1]
              $secret = Try-Ocr $img $spec[2]
              if ($secret) { break }
            }
          }
        }
      } finally {
        Start-Sleep -Milliseconds 400
        try { $ws.SendKeys('^0') } catch {}
        Start-Sleep -Milliseconds 500
      }
    } else { Write-Output 'DIAG zoom skipped (no front)' }
  }
  $source = 'screen'
}

if (-not $secret) { Write-Output 'NO_32HEX_FOUND'; exit 1 }
Write-Output ('DIAG captured len=' + $secret.Length + ' hexOk=' + ($secret -match '^[0-9a-f]{32}$'))
if ($secret -notmatch '^[0-9a-f]{32}$') { Write-Output 'NOT_32HEX'; exit 1 }

# 2) encrypt exactly like SecureStore: DPAPI CurrentUser scope, base64
[void][System.Reflection.Assembly]::LoadWithPartialName('System.Security')
$plain  = [Text.Encoding]::UTF8.GetBytes($secret)
$enc    = [System.Security.Cryptography.ProtectedData]::Protect($plain, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
$encB64 = [Convert]::ToBase64String($enc)
$rt = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($encB64), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
if ([Text.Encoding]::UTF8.GetString($rt) -cne $secret) { Write-Output 'ROUNDTRIP_FAIL'; exit 1 }

# 3) write settings.json, preserving existing keys, backup first
Copy-Item $settingsPath ($settingsPath + '.bak-prescret') -ErrorAction SilentlyContinue
$s = Get-Content $settingsPath -Raw | ConvertFrom-Json
$s | Add-Member -NotePropertyName metaOAuthClientId    -NotePropertyValue $appId  -Force
$s | Add-Member -NotePropertyName metaOAuthClientSecret -NotePropertyValue $encB64 -Force
[IO.File]::WriteAllText($settingsPath, ($s | ConvertTo-Json -Depth 5))

# 4) verify: read back, decrypt, confirm. Nothing sensitive printed.
$v = Get-Content $settingsPath -Raw | ConvertFrom-Json
$back = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($v.metaOAuthClientSecret), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
$backText = [Text.Encoding]::UTF8.GetString($back)
Write-Output ('WRITTEN source=' + $source + ' len=' + $backText.Length + ' hexOk=' + ($backText -match '^[0-9a-f]{32}$') + ' roundtrip=' + ($backText -ceq $secret))
Write-Output ('ID_WRITTEN=' + ($v.metaOAuthClientId -eq $appId))
