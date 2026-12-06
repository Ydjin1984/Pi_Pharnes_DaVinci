#Requires -Version 5.1
<#
.SYNOPSIS
    Удаляет пункты "Скопировать полный путь" / "Скопировать относительный путь"
    из контекстного меню Проводника.
.PARAMETER InstallDir
    Каталог с рабочими скриптами.
.PARAMETER KeepFiles
    Оставить файлы, удалить только пункты меню.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File uninstall.ps1
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'CopyPath'),
    [switch]$KeepFiles
)

$ErrorActionPreference = 'Stop'

foreach ($name in @('CopyFullPath', 'CopyRelativePath')) {
    $subKey = 'Software\Classes\*\shell\' + $name
    try {
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($subKey, $false)
        Write-Host ('Удалён пункт меню: ' + $name)
    }
    catch [System.ArgumentException] {
        Write-Host ('Пункт уже отсутствует: ' + $name)
    }
}

if (-not $KeepFiles -and (Test-Path -LiteralPath $InstallDir)) {
    Remove-Item -LiteralPath $InstallDir -Recurse -Force
    Write-Host ('Удалён каталог: ' + $InstallDir)
}
