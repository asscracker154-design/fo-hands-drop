# _fill_secret.ps1 - writes Meta OAuth client id + DPAPI-encrypted client secret
# into SocialMgr settings.json, matching SecureStore.encryptToText exactly.
# The secret value is never printed. Dec 7 2026, part of the Fo eyes upgrade work.
$ErrorActionPreference = 'Stop'
$settingsPath = Join-Path $env:APPDATA 'SocialMgr\settings.json'
$readerPs1    = 'C:\Users\naohm\tools\fo_read.ps1'
$appId        = '1906305490539950'

function Find-Secret([string]$text) {
  if (-not $text) { return $null }
  $m = [regex]::Match($text, '(?<![0-9a-zA-Z])[0-9a-f]{32}(?![0-9a-zA-Z])')
  if ($m.Success) { return $m.Value }
  return $null
}

# 1) find the secret: clipboard first, then screen OCR of the app-secret line
$clip = ''
try { $clip = [string](Get-Clipboard -Raw) } catch { $clip = '' }
$secret = Find-Secret $clip
$source = 'clipboard'
if (-not $secret) {
  Add-Type -AssemblyName System.Drawing
  $bmp = New-Object System.Drawing.Bitmap(800, 65)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen(1100, 395, 0, 0, $bmp.Size)
  $png = Join-Path $env:TEMP '_secret_region.png'
  $bmp.Save($png)
  $ocr = & $readerPs1 -Image $png
  $secret = Find-Secret ($ocr -join ' ')
  $source = 'screen'
}
if (-not $secret) { Write-Output 'NO_32HEX_FOUND'; exit 1 }

# 2) encrypt exactly like SecureStore: DPAPI CurrentUser scope, base64 text
[void][System.Reflection.Assembly]::LoadWithPartialName('System.Security')
$plain  = [Text.Encoding]::UTF8.GetBytes($secret)
$enc    = [System.Security.Cryptography.ProtectedData]::Protect($plain, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
$encB64 = [Convert]::ToBase64String($enc)

# 3) round-trip: decrypt our own ciphertext, must equal the captured secret
$rt = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($encB64), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
if ([Text.Encoding]::UTF8.GetString($rt) -cne $secret) { Write-Output 'ROUNDTRIP_FAIL'; exit 1 }

# 4) write settings.json, preserving existing keys, backup first
Copy-Item $settingsPath ($settingsPath + '.bak-prescret') -ErrorAction SilentlyContinue
$s = Get-Content $settingsPath -Raw | ConvertFrom-Json
$s | Add-Member -NotePropertyName metaOAuthClientId    -NotePropertyValue $appId  -Force
$s | Add-Member -NotePropertyName metaOAuthClientSecret -NotePropertyValue $encB64 -Force
[IO.File]::WriteAllText($settingsPath, ($s | ConvertTo-Json -Depth 5))

# 5) verify: read the file back, decrypt, confirm shape. Nothing sensitive printed.
$v = Get-Content $settingsPath -Raw | ConvertFrom-Json
$back = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($v.metaOAuthClientSecret), $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
$backText = [Text.Encoding]::UTF8.GetString($back)
Write-Output ('WRITTEN source=' + $source + ' len=' + $backText.Length + ' hexOk=' + ($backText -match '^[0-9a-f]{32}$') + ' roundtrip=' + ($backText -ceq $secret))
Write-Output ('ID_WRITTEN=' + ($v.metaOAuthClientId -eq $appId))
