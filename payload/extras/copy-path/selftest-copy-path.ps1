#Requires -Version 5.1
<#
.SYNOPSIS
    Сквозная проверка пунктов "Скопировать полный путь" и
    "Скопировать относительный путь".
.DESCRIPTION
    Вызывает launch.vbs тем же способом, что и Проводник. Результат сверяется
    по журналу CopyPath: там записано, что именно положил в буфер наш процесс.
    Сам буфер обмена проверяется отдельно и только как справка — его может
    перезаписать любой другой клик пользователя.

    Проверяются: пути с пробелами и кириллицей, относительный путь от корня
    git-репозитория, поведение вне git, наличие обоих пунктов в меню файла.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File selftest-copy-path.ps1
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'CopyPath')
)

$ErrorActionPreference = 'Stop'
$sep = [System.IO.Path]::DirectorySeparatorChar
$vbs = Join-Path $InstallDir 'launch.vbs'
$mainScript = Join-Path $InstallDir 'copy-path.ps1'
$logFile = Join-Path $InstallDir 'copy-path.log'

if (-not (Test-Path -LiteralPath $vbs)) {
    throw ('CopyPath не установлен: не найден ' + $vbs)
}

$script:pass = 0
$script:fail = 0

function Get-LogCount {
    if (-not (Test-Path -LiteralPath $logFile)) { return 0 }
    return @(Get-Content -LiteralPath $logFile -ErrorAction SilentlyContinue).Count
}

# Запускает launch.vbs и ждёт, пока в журнале появится запись именно с
# ожидаемым результатом. Возвращает $true, если запись найдена.
function Invoke-Copy {
    param([string]$Mode, [string]$Target, [string]$Expected)
    $before = Get-LogCount
    Start-Process -FilePath 'wscript.exe' -ArgumentList @(('"' + $vbs + '"'), $Mode, ('"' + $Target + '"')) -Wait
    $tail = 'mode=' + $Mode + ' copied=' + $Expected
    $deadline = (Get-Date).AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 250
        $lines = @(Get-Content -LiteralPath $logFile -ErrorAction SilentlyContinue | Select-Object -Skip $before)
        foreach ($line in $lines) {
            if ($line.EndsWith($tail)) { return $true }
        }
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Assert-True {
    param([string]$Name, [bool]$Condition, [string]$Detail)
    if ($Condition) {
        Write-Host ('PASS  ' + $Name) -ForegroundColor Green
        $script:pass++
    }
    else {
        Write-Host ('FAIL  ' + $Name) -ForegroundColor Red
        if ($Detail) { Write-Host ('      ' + $Detail) }
        $script:fail++
    }
}

# 0. BOM: без него PowerShell 5.1 читает кириллицу как ANSI.
$bytes = [System.IO.File]::ReadAllBytes($mainScript)
$hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
Assert-True 'UTF-8 BOM у copy-path.ps1' $hasBom ('нет BOM: ' + $mainScript)

$root = Join-Path $env:TEMP ('copypath_' + [guid]::NewGuid().ToString('N'))
try {
    # 1. Пробелы и кириллица, без git
    $plainDir = Join-Path $root 'папка с пробелом'
    New-Item -ItemType Directory -Path $plainDir -Force | Out-Null
    $plain = Join-Path $plainDir 'файл — копия.txt'
    Set-Content -LiteralPath $plain -Value 'test' -Encoding UTF8
    Assert-True 'Full: пробелы и кириллица' (Invoke-Copy 'Full' $plain $plain) ('журнал: ' + $logFile)

    # 2. Внутри git: относительный путь от корня репозитория
    $repo = Join-Path $root 'repo'
    $deepDir = Join-Path (Join-Path $repo 'src') 'deep'
    New-Item -ItemType Directory -Path $deepDir -Force | Out-Null
    git -C $repo init -q 2>$null
    $repoFile = Join-Path $deepDir 'app.ts'
    Set-Content -LiteralPath $repoFile -Value 'x' -Encoding UTF8
    $expectedRel = 'src' + $sep + 'deep' + $sep + 'app.ts'
    Assert-True 'Relative: git-корень' (Invoke-Copy 'Relative' $repoFile $expectedRel) ('ожидалось: ' + $expectedRel)
    Assert-True 'Full: файл внутри git' (Invoke-Copy 'Full' $repoFile $repoFile) ('ожидалось: ' + $repoFile)

    # 3. Без git: относительный путь от профиля пользователя
    $tmpProfileDir = Join-Path $env:USERPROFILE 'copypath_tmp_test'
    New-Item -ItemType Directory -Path $tmpProfileDir -Force | Out-Null
    $profileFile = Join-Path $tmpProfileDir 'note.md'
    Set-Content -LiteralPath $profileFile -Value 'x' -Encoding UTF8
    $expectedProfile = 'copypath_tmp_test' + $sep + 'note.md'
    Assert-True 'Relative: без git (от USERPROFILE)' (Invoke-Copy 'Relative' $profileFile $expectedProfile) ('ожидалось: ' + $expectedProfile)

    # 4. Оба пункта видны в контекстном меню файла
    $shell = New-Object -ComObject Shell.Application
    $folder = $shell.Namespace($deepDir)
    $item = $folder.ParseName('app.ts')
    $verbNames = @($item.Verbs() | ForEach-Object { $_.Name -replace '&', '' })
    $hasFull = $verbNames -contains 'Скопировать полный путь'
    $hasRel = $verbNames -contains 'Скопировать относительный путь'
    Assert-True 'оба пункта в меню файла' ($hasFull -and $hasRel) ('есть: ' + ($verbNames -join ' | '))

    Write-Host ('Итого: PASS=' + $script:pass + ' FAIL=' + $script:fail)
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $env:USERPROFILE 'copypath_tmp_test') -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:fail -gt 0) { exit 1 }
