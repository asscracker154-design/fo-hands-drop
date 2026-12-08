# _fill_secret.ps1 v7 - fixed function-output capture (Write-Host diagnostics,
# clean return values). Locate line via local agent /read, then OCR ladder:
# 1x, 2x invert, 3x invert, token-concat, then temporary Chrome page zoom.
# Validates exactly 32 hex chars before writing. Secret never printed.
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
  if (-not $text) { return $null }
  $tok = ([regex]::Matches($text, '[0-9a-fA-F]{4,}') | ForEach-Object { $_.Value }) -join ''
  if ($tok -match '^[0-9a-f]{32}$') { return $tok }
  return $null
}

function Prep([System.Drawing.Bitmap]$src, [int]$scale, [bool]$invert) {
  $w = $src.Width * $scale; $h = $src.Height * $scale
  $sc = New-Object System.Drawing.Bitmap($w, $h)
  $g = [System.Drawing.Graphics]::FromImage($sc)
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.DrawImage($src, 0, 0, $w, $h)
  if (-not $invert) { return $sc }
  $out = New-Object System.Drawing.Bitmap($w, $h)
  $cm = New-Object System.Drawing.Imaging.ColorMatrix
  $cm.Matrix00 = -1.0; $cm.Matrix11 = -1.0; $cm.Matrix22 = -1.0; $cm.Matrix33 = 1.0; $cm.Matrix44 = 1.0
  $ia = New-Object System.Drawing.Imaging.ImageAttributes
  $ia.SetColorMatrix($cm)
  $g2 = [System.Drawing.Graphics]::FromImage($out)
  $g2.DrawImage($sc, [System.Drawing.Rectangle]::new(0, 0, $w, $h), 0, 0, $w, $h, [System.Drawing.GraphicsUnit]::Pixel, $ia)
  return $out
}

function Try-Ocr([System.Drawing.Bitmap]$img, [string]$tag) {
  $p = Join-Path $env:TEMP ('_sec_' + $tag + '.png')
  $img.Save($p)
  $o = @(& $readerPs1 -Image $p)
  $joined = ($o | Where-Object { $_ -is [string] }) -join ' '
  $s = Find-Secret $joined
  if ($s) { Write-Host ('DIAG hit ' + $tag); return ,$s }
  $rl = 0
  foreach ($m in [regex]::Matches($joined, '[0-9a-fA-F]{8,}')) { if ($m.Value.Length -gt $rl) { $rl = $m.Value.Length } }
  Write-Host ('DIAG miss ' + $tag + ' maxrun=' + $rl)
  return
}

function Locate([object]$rd) {
  $hexLines = @(); $labelYs = @()
  foreach ($ln in $rd.lines) {
    $txt = [string]$ln.text
    if ($txt -match 'facebook\.com') { continue }
    if ($txt -match '(?i)secret') { $labelYs += [int]$ln.y1 }
    foreach ($m in [regex]::Matches($txt, '[0-9a-fA-F]{24,}')) {
      $hexLines += [pscustomobject]@{ x1=[int]$ln.x1; y1=[int]$ln.y1; x2=[int]$ln.x2; y2=[int]$ln.y2; val=$m.Value; line=$txt }
    }
  }
  $best = $null
  foreach ($h in $hexLines) {
    $near = $false
    foreach ($ly in $labelYs) { if ($ly -le $h.y2 -and ($h.y1 - $ly) -lt 60) { $near = $true } }
    if ($near) { $best = $h; break }
  }
  if ($null -eq $best -and $hexLines.Count -gt 0) {
    $best = $hexLines | Sort-Object { $_.x2 - $_.x1 } -Descending | Select-Object -First 1
  }
  return ,$best
}

$hdr = @{ Authorization = 'Bearer jon-hands-2026' }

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
  Write-Host ('DIAG screen=' + $bounds.Width + 'x' + $bounds.Height)

  $rd = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/read' -Method Post -Headers $hdr -ContentType 'application/json' -Body ('{"hwnd":' + $hwnd + '}')
  $best = Locate $rd
  if ($null -eq $best) { Write-Host 'NO_CANDIDATE_LINE'; exit 1 }
  Write-Host ('DIAG line y1=' + $best.y1 + ' x1=' + $best.x1 + ' x2=' + $best.x2 + ' runlen=' + $best.val.Length)

  $secret = Tokens-To32 $best.line
  if ($secret) { Write-Host 'DIAG hit tokenconcat' }

  if (-not $secret) {
    $sx = [Math]::Max(0, $best.x1 - 30); $sy = [Math]::Max(0, $best.y1 - 12)
    $cw = [Math]::Min($bounds.Width - $sx, ($best.x2 - $best.x1) + 110)
    $ch = [Math]::Min($bounds.Height - $sy, ($best.y2 - $best.y1) + 26)
    $crop = $full.Clone([System.Drawing.Rectangle]::new($sx, $sy, $cw, $ch), $full.PixelFormat)
    foreach ($scale in 1,2,3) {
      $img = Prep $crop $scale ($scale -ge 2)
      $found = Try-Ocr $img ('s' + $scale)
      if ($found) { $secret = $found; break }
    }
  }

  # page-zoom pass: bigger text on screen, read again, zoom back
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
        $b2 = Locate $rd2
        Write-Host ('DIAG zoom best=' + ($null -ne $b2))
        if ($null -ne $b2) {
          $secret = Tokens-To32 $b2.line
          if (-not $secret) {
            $sx2 = [Math]::Max(0, $b2.x1 - 40); $sy2 = [Math]::Max(0, $b2.y1 - 14)
            $cw2 = [Math]::Min($bounds.Width - $sx2, ($b2.x2 - $b2.x1) + 140)
            $ch2 = [Math]::Min($bounds.Height - $sy2, ($b2.y2 - $b2.y1) + 30)
            $crop2 = $full2.Clone([System.Drawing.Rectangle]::new($sx2, $sy2, $cw2, $ch2), $full2.PixelFormat)
            foreach ($scale in 1,2) {
              $img = Prep $crop2 $scale ($scale -ge 2)
              $found = Try-Ocr $img ('z' + $scale)
              if ($found) { $secret = $found; break }
            }
          }
        }
      } finally {
        Start-Sleep -Milliseconds 400
        try { $ws.SendKeys('^0') } catch {}
        Start-Sleep -Milliseconds 500
      }
    } else { Write-Host 'DIAG zoom skipped (no front)' }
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
