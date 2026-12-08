' Runs the BOSE login watcher completely hidden (no window).
' Keep this file in the same folder as BOSE-Login.ps1
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
folder = fso.GetParentFolderName(WScript.ScriptFullName)
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & folder & "\BOSE-Login.ps1"" -Watch", 0, False
