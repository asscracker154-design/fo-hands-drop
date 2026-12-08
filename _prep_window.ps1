# _prep_window.ps1 v2 - maximize Chrome and bring it to the front so the
# Meta app page fills the screen for the secret grab. Dec 7 2026.
Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);' -Name W32A | Out-Null
Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);' -Name W32B | Out-Null
$mx = [W32A]::ShowWindow([IntPtr]2099154, 3)
$ok = $false
try { $ok = (New-Object -ComObject WScript.Shell).AppActivate(19736) } catch { $ok = $false }
Start-Sleep -Milliseconds 1200
Write-Output ('SHOWWINDOW=' + $mx + ' APPACTIVATE=' + $ok)
if (-not $mx) { exit 1 }
