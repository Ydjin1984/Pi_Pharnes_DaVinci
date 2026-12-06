#Requires -Version 5.1
<#
.SYNOPSIS
    Добавляет в контекстное меню Проводника пункты
    "Скопировать полный путь" и "Скопировать относительный путь".
.DESCRIPTION
    Копирует рабочие скрипты в %LOCALAPPDATA%\CopyPath и регистрирует два
    пункта для файлов в HKEY_CURRENT_USER\Software\Classes\*\shell.
    Права администратора не нужны: системные ключи не трогаются.

    Работа с реестром идёт через .NET API: имя ключа "*" в путях
    PowerShell-провайдера трактуется как wildcard и ломает установку.
.PARAMETER InstallDir
    Куда положить рабочие скрипты. По умолчанию %LOCALAPPDATA%\CopyPath.
.PARAMETER SourceDir
    Откуда брать файлы. По умолчанию — каталог этого скрипта.
.PARAMETER Quiet
    Не печатать отчёт об установке.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install-copy-path.ps1
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'CopyPath'),
    [string]$SourceDir = $PSScriptRoot,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') {
    throw 'CopyPath работает только в Windows.'
}
if ([string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
    throw 'Переменная LOCALAPPDATA не задана.'
}

$wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
if (-not (Test-Path -LiteralPath $wscript)) {
    throw ('Не найден Windows Script Host: ' + $wscript)
}

if (-not (Test-Path -LiteralPath $SourceDir)) {
    throw ('Не найден каталог с исходниками: ' + $SourceDir)
}

$files = @(
    @{ From = 'copy-path.ps1';         To = 'copy-path.ps1' },
    @{ From = 'launch.vbs';            To = 'launch.vbs' },
    @{ From = 'uninstall-copy-path.ps1'; To = 'uninstall.ps1' }
)

foreach ($f in $files) {
    $from = Join-Path $SourceDir $f.From
    if (-not (Test-Path -LiteralPath $from)) {
        throw ('Не найден файл ' + $from)
    }
}

New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
foreach ($f in $files) {
    Copy-Item -LiteralPath (Join-Path $SourceDir $f.From) -Destination (Join-Path $InstallDir $f.To) -Force
}

# PowerShell 5.1 читает .ps1 без BOM как ANSI и портит кириллицу.
$mainScript = Join-Path $InstallDir 'copy-path.ps1'
$bytes = [System.IO.File]::ReadAllBytes($mainScript)
$hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
if (-not $hasBom -and -not $Quiet) {
    Write-Warning ('Файл ' + $mainScript + ' сохранён без BOM — кириллица может копироваться неверно.')
}

$vbsPath = Join-Path $InstallDir 'launch.vbs'

$verbs = @(
    @{ Key = 'CopyFullPath';      Label = 'Скопировать полный путь';        Mode = 'Full';     Icon = 'shell32.dll,3' },
    @{ Key = 'CopyRelativePath';  Label = 'Скопировать относительный путь'; Mode = 'Relative'; Icon = 'shell32.dll,4' }
)

foreach ($verb in $verbs) {
    $subKey = 'Software\Classes\*\shell\' + $verb.Key
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($subKey, $true)
    try {
        $key.SetValue('MUIVerb', $verb.Label, [Microsoft.Win32.RegistryValueKind]::String)
        $key.SetValue('Icon', $verb.Icon, [Microsoft.Win32.RegistryValueKind]::String)
        $key.SetValue('MultiSelectModel', 'Document', [Microsoft.Win32.RegistryValueKind]::String)
        $commandKey = $key.CreateSubKey('command', $true)
        try {
            $command = 'wscript.exe "{0}" {1} "%1"' -f $vbsPath, $verb.Mode
            $commandKey.SetValue('', $command, [Microsoft.Win32.RegistryValueKind]::String)
        }
        finally { $commandKey.Close() }
    }
    finally { $key.Close() }
}

if (-not $Quiet) {
    Write-Host ('Установлено в: {0}' -f $InstallDir)
    foreach ($verb in $verbs) {
        $subKey = 'Software\Classes\*\shell\' + $verb.Key
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($subKey)
        if ($null -eq $key) { continue }
        try {
            Write-Host ('  ' + $verb.Label)
            Write-Host ('     -> ' + $key.OpenSubKey('command').GetValue(''))
        }
        finally { $key.Close() }
    }
}
