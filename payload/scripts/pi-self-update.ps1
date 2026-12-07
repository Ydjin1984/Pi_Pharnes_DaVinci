#requires -version 5.1
<#
.SYNOPSIS
    Обновление pi и сборки Pi Pharnes DaVinci — вызывается командой "pi update".
.DESCRIPTION
    1) ставит новую версию pi (npm install -g {installSpec});
    2) заново применяет русское меню слэш-команд;
    3) обновляет расширение веб-поиска из репозитория сборки;
    4) обновляет движок управления компьютером (расширение и скрипты);
    5) обновляет пункты "Скопировать полный/относительный путь" в меню Проводника.

    Параметры подставляет сам pi:
      {installSpec} = @earendil-works/pi-coding-agent@<версия>
      {version}     = <версия>
.PARAMETER InstallSpec
    Что ставить через npm. По умолчанию — последняя версия.
.PARAMETER Version
    Версия pi, которую сообщил pi update (для отчёта).
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File pi-self-update.ps1 "@earendil-works/pi-coding-agent@1.8.0" "1.8.0"
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$InstallSpec = '@earendil-works/pi-coding-agent@latest',
    [Parameter(Position = 1)][string]$Version = '',
    # Только перевод и расширение, без npm install — для проверки.
    [switch]$SkipNpm
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Repo   = 'Ydjin1984/Pi_Pharnes_DaVinci'
$Branch = 'main'

$agentDir = $env:PI_AGENT_DIR
if (-not $agentDir) { $agentDir = Join-Path $env:USERPROFILE '.pi\agent' }

function Get-Sha256([string]$Path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            return ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '')
        } finally { $stream.Dispose() }
    } finally { $sha.Dispose() }
}

function Write-Ok([string]$Text)    { Write-Host ('   OK  ' + $Text) -ForegroundColor Green }
function Write-Warn2([string]$Text) { Write-Host ('   !   ' + $Text) -ForegroundColor Yellow }
function Write-Note([string]$Text)  { Write-Host ('       ' + $Text) -ForegroundColor DarkGray }

Write-Host ''
Write-Host '  Pi Pharnes DaVinci — обновление' -ForegroundColor Magenta
if ($Version) { Write-Host ('  версия: ' + $Version) -ForegroundColor DarkGray }

# --- 1. pi -----------------------------------------------------------------
Write-Host ''
Write-Host '== 1. pi ==' -ForegroundColor Cyan
if ($SkipNpm) {
    Write-Ok 'пропущено (-SkipNpm)'
} else {
    if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
        throw 'npm не найден: установите Node.js 22.19+ с https://nodejs.org'
    }
    & npm install -g $InstallSpec
    if ($LASTEXITCODE -ne 0) { throw ('npm install завершился с кодом ' + $LASTEXITCODE) }
    Write-Ok 'пакет pi обновлён'
}

# Проверка целостности: npm пишет пакет пофайлово. Если установка оборвалась
# (или pi запущен, пока идёт обновление), бандл ссылается на ещё не записанный
# чанк — отсюда 'Cannot find module .../runtime-XXXX.js imported from .../chunk-YYYY.js'.
$integrity = Join-Path $agentDir 'scripts\check-integrity.mjs'
if (Test-Path $integrity) {
    & node $integrity
    if ($LASTEXITCODE -ne 0) {
        if (-not $SkipNpm) {
            Write-Warn2 'пакет pi неполный — повторяю установку'
            & npm install -g $InstallSpec
            & node $integrity
        }
        if ($LASTEXITCODE -ne 0) {
            Write-Warn2 ('пакет pi неполный: выполните npm install -g ' + $InstallSpec + ' --force')
        }
    }
}

# --- 2. Русское меню -------------------------------------------------------
Write-Host ''
Write-Host '== 2. Русское меню ==' -ForegroundColor Cyan
$ru = Join-Path $agentDir 'scripts\pi-ru-commands.mjs'
if (Test-Path $ru) {
    & node $ru
    if ($LASTEXITCODE -eq 0) {
        Write-Ok 'меню по / переведено'
    } else {
        Write-Warn2 ('русификация не применилась — запустите вручную: node "' + $ru + '"')
    }
} else {
    Write-Warn2 ('не найден ' + $ru)
}

# --- 3. Расширение веб-поиска ----------------------------------------------
Write-Host ''
Write-Host '== 3. Веб-поиск ==' -ForegroundColor Cyan
$dst = Join-Path $agentDir 'extensions\websearch.ts'
$url = 'https://raw.githubusercontent.com/' + $Repo + '/' + $Branch + '/payload/extensions/websearch.ts'
try {
    $tmp = Join-Path $env:TEMP ('pi-websearch-' + [guid]::NewGuid().ToString('N') + '.ts')
    Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing
    if ((Get-Item $tmp).Length -lt 1000) { throw 'файл подозрительно мал' }
    if ((Test-Path $dst) -and ((Get-Sha256 $dst) -eq (Get-Sha256 $tmp))) {
        Write-Ok 'websearch.ts уже актуален'
    } else {
        if (Test-Path $dst) {
            $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            Copy-Item $dst ($dst + '.bak-' + $stamp)
            Write-Note ('старый файл: websearch.ts.bak-' + $stamp)
        }
        $extDir = Split-Path $dst -Parent
        if (-not (Test-Path $extDir)) { New-Item -ItemType Directory -Path $extDir -Force | Out-Null }
        Copy-Item $tmp $dst -Force
        Write-Ok 'websearch.ts обновлён'
    }
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
} catch {
    Write-Warn2 ('не удалось обновить websearch.ts: ' + $_.Exception.Message)
    Write-Note 'оставлен текущий файл'
}

# --- 4. Управление компьютером ---------------------------------------------
Write-Host ''
Write-Host '== 4. Управление компьютером ==' -ForegroundColor Cyan
if ($env:OS -ne 'Windows_NT') {
    Write-Ok 'пропущено (только Windows)'
}
else {
    $cuFiles = @(
        @{ Rel = 'payload/extensions/computer-use.ts';   Dir = 'extensions';         Name = 'computer-use.ts' },
        @{ Rel = 'payload/scripts/win-uia.ps1';          Dir = 'scripts';            Name = 'win-uia.ps1' },
        @{ Rel = 'payload/scripts/win-uia-hotkey.ps1';   Dir = 'scripts';            Name = 'win-uia-hotkey.ps1' },
        @{ Rel = 'payload/scripts/win-uia-selftest.ps1'; Dir = 'scripts';            Name = 'win-uia-selftest.ps1' },
        @{ Rel = 'payload/skills/computer-use/SKILL.md'; Dir = 'skills/computer-use'; Name = 'SKILL.md' }
    )
    foreach ($f in $cuFiles) {
        $tmp = $null
        $target = Join-Path $agentDir ($f.Dir + '\' + $f.Name)
        $source = 'https://raw.githubusercontent.com/' + $Repo + '/' + $Branch + '/' + $f.Rel
        try {
            $tmp = Join-Path $env:TEMP ('pi-cu-' + [guid]::NewGuid().ToString('N'))
            Invoke-WebRequest -Uri $source -OutFile $tmp -UseBasicParsing
            if ((Get-Item $tmp).Length -lt 500) { throw 'файл подозрительно мал' }
            if ((Test-Path $target) -and ((Get-Sha256 $target) -eq (Get-Sha256 $tmp))) {
                Write-Ok ($f.Name + ' уже актуален')
            } else {
                $dir = Split-Path $target -Parent
                if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
                Copy-Item $tmp $target -Force
                Write-Ok ($f.Name + ' обновлён')
            }
        }
        catch {
            Write-Warn2 ('не удалось обновить ' + $f.Name + ': ' + $_.Exception.Message)
        }
        finally {
            if ($tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }
    }
}

# --- 5. Копирование пути ---------------------------------------------------
Write-Host ''
Write-Host '== 5. Копирование пути ==' -ForegroundColor Cyan
if ($env:OS -ne 'Windows_NT') {
    Write-Ok 'пропущено (только Windows)'
}
else {
    $cpDir = Join-Path $env:LOCALAPPDATA 'CopyPath'
    $cpTemp = Join-Path $env:TEMP ('pi-copypath-' + [guid]::NewGuid().ToString('N'))
    $cpFiles = @('copy-path.ps1', 'launch.vbs', 'install-copy-path.ps1', 'uninstall-copy-path.ps1')
    try {
        New-Item -ItemType Directory -Path $cpTemp -Force | Out-Null
        foreach ($name in $cpFiles) {
            $url = 'https://raw.githubusercontent.com/' + $Repo + '/' + $Branch + '/payload/extras/copy-path/' + $name
            Invoke-WebRequest -Uri $url -OutFile (Join-Path $cpTemp $name) -UseBasicParsing
        }
        & (Join-Path $cpTemp 'install-copy-path.ps1') -Quiet
        if (Test-Path -LiteralPath $cpDir) {
            Write-Ok 'пункты меню обновлены'
        } else {
            Write-Warn2 ('каталог не создан: ' + $cpDir)
        }
    }
    catch {
        Write-Warn2 ('не удалось обновить пункты меню: ' + $_.Exception.Message)
        Write-Note 'оставлена текущая версия; повторная установка: install-copy-path.ps1'
    }
    finally {
        Remove-Item -LiteralPath $cpTemp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host '  Готово. Перезапустите pi.' -ForegroundColor Green
Write-Host ''
