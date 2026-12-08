# _prep_window.ps1 - maximize Chrome (SW_MAXIMIZE=3) and bring it forward,
# so the Meta app page fills the screen for the secret grab.
Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow); public static extern bool SetForegroundWindow(IntPtr hWnd);' -Name W32 | Out-Null
[W32]::ShowWindow([IntPtr]2099154, 3) | Out-Null
[W32]::SetForegroundWindow([IntPtr]2099154) | Out-Null
Start-Sleep -Milliseconds 900
Write-Output 'WINDOW_PREPPED'
