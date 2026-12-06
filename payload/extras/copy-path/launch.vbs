' Hidden launcher for copy-path.ps1 from the Explorer context menu.
' Arguments: mode (Full|Relative) and the target file path.
' ASCII only: WSH reads .vbs as ANSI unless it carries a UTF-16 BOM.
Option Explicit

Dim args, mode, target, shell, fso, script, command

Set args = WScript.Arguments
If args.Count < 2 Then WScript.Quit 2

mode = args(0)
target = args(1)

Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

script = fso.BuildPath(shell.ExpandEnvironmentStrings("%LOCALAPPDATA%"), "CopyPath\copy-path.ps1")

command = "powershell.exe -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass" & _
          " -WindowStyle Hidden -File """ & script & """" & _
          " -Mode " & mode & " -Path """ & target & """"

shell.Run command, 0, False
