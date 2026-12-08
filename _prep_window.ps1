# _prep_window.ps1 v3 - maximize Chrome and bring it to the front so the
# Meta app page fills the screen for the secret grab. Dec 7 2026.
$code = @'
using System;
using System.Runtime.InteropServices;
public class W32P {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
'@
Add-Type -TypeDefinition $code -ErrorAction Stop
$mx = [W32P]::ShowWindow([IntPtr]2099154, 3)
$ok = $false
try { $ok = (New-Object -ComObject WScript.Shell).AppActivate(19736) } catch { $ok = $false }
Start-Sleep -Milliseconds 1200
Write-Output ('SHOWWINDOW=' + $mx + ' APPACTIVATE=' + $ok)
if (-not $mx) { exit 1 }
