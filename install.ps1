#requires -version 5.1
<#
.SYNOPSIS
    Pi Pharnes DaVinci — установка pi с русским меню и веб-поиском.
.DESCRIPTION
    Ставит pi (npm), копирует расширение web_search/web_fetch в ~/.pi/agent/extensions
    и применяет перевод меню слэш-команд на русский.
.PARAMETER SourceDir
    Каталог с исходниками (там, где лежат payload/ и install.ps1). Если не задан —
    скрипт ищет файлы рядом с собой, а если их нет — скачивает архив с GitHub.
.PARAMETER Force
    Переустановить pi и перезаписать расширение без бэкапа.
.PARAMETER SkipPi
    Не устанавливать pi (только расширение и русификация).
.PARAMETER DryRun
    Показать шаги без изменений.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [string]$SourceDir,
    [switch]$Force,
    [switch]$SkipPi,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

$Repo   = 'Ydjin1984/Pi_Pharnes_DaVinci'
$Branch = 'main'
$DryRun = [bool]$DryRun -or ($env:PI_SETUP_DRYRUN -eq '1')

function Write-Step([int]$Number, [string]$Text) {
    Write-Host ''
    Write-Host ("== {0}. {1}" -f $Number, $Text) -ForegroundColor Cyan
}
function Write-Ok([string]$Text)    { Write-Host ("   OK  " + $Text) -ForegroundColor Green }
function Write-Warn2([string]$Text) { Write-Host ("   !   " + $Text) -ForegroundColor Yellow }
function Write-Note([string]$Text)  { Write-Host ("       " + $Text) -ForegroundColor DarkGray }
function Write-Dry([string]$Text)   { Write-Host ("   [dry-run] " + $Text) -ForegroundColor DarkYellow }

Write-Host ''
Write-Host '  Pi Pharnes DaVinci' -ForegroundColor Magenta
Write-Host '  pi + веб-поиск + русское меню' -ForegroundColor DarkGray

# --- 1. Node.js -----------------------------------------------------------
Write-Step 1 'Проверка Node.js'
if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
    throw 'Node.js не найден. Установите Node.js 22.19+ с https://nodejs.org и запустите установку снова.'
}
$nodeVersion = (& node --version).Trim()
$nodeMajor = 0
try { $nodeMajor = [int]($nodeVersion.TrimStart('v').Split('.')[0]) } catch { }
if ($nodeMajor -lt 22) {
    Write-Warn2 "Node.js $nodeVersion старше 22 — pi может не запуститься"
} else {
    Write-Ok "Node.js $nodeVersion"
}

# --- 2. pi -----------------------------------------------------------------
Write-Step 2 'Установка pi'
$piInstalled = $null -ne (Get-Command pi -ErrorAction SilentlyContinue)
if ($SkipPi) {
    Write-Ok 'пропущено (-SkipPi)'
} elseif ($piInstalled -and -not $Force) {
    $pv = ''
    try { $pv = ((& pi --version) 2>$null | Out-String).Trim() } catch { }
    if ($pv) { Write-Ok "pi уже установлен ($pv)" } else { Write-Ok 'pi уже установлен' }
} else {
    if ($DryRun) {
        Write-Dry 'npm install -g @earendil-works/pi-coding-agent'
    } else {
        & npm install -g '@earendil-works/pi-coding-agent'
        if ($LASTEXITCODE -ne 0) { throw "npm install завершился с кодом $LASTEXITCODE" }
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $env:Path = $userPath + ';' + $machinePath
        Write-Ok 'pi установлен'
    }
}

# --- 3. Исходники ----------------------------------------------------------
Write-Step 3 'Исходники'
$src = $null
if ($SourceDir) {
    if (-not (Test-Path (Join-Path $SourceDir 'payload'))) { throw "В каталоге $SourceDir нет папки payload" }
    $src = (Resolve-Path $SourceDir).Path
    Write-Ok "локальные файлы: $src"
} elseif ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot 'payload'))) {
    $src = $PSScriptRoot
    Write-Ok "локальные файлы: $src"
} elseif ($DryRun) {
    Write-Dry "скачать https://github.com/$Repo/archive/refs/heads/$Branch.zip"
} else {
    $zip = Join-Path $env:TEMP ('pi-pharnes-' + [guid]::NewGuid().ToString('N') + '.zip')
    $tmp = Join-Path $env:TEMP ('pi-pharnes-src-' + [guid]::NewGuid().ToString('N'))
    Write-Note 'скачиваю архив с GitHub...'
    Invoke-WebRequest -Uri "https://github.com/$Repo/archive/refs/heads/$Branch.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    Remove-Item $zip -Force -ErrorAction SilentlyContinue
    $src = (Get-ChildItem $tmp -Directory | Select-Object -First 1).FullName
    Write-Ok 'архив распакован'
}

if ($DryRun -and -not $src) {
    Write-Step 4 'Расширение веб-поиска'
    Write-Dry 'скопировать payload/extensions/websearch.ts в ~/.pi/agent/extensions/'
    Write-Step 5 'Русское меню'
    Write-Dry 'node ~/.pi/agent/tools/pi-ru-commands.mjs'
    Write-Host ''
    Write-Host '  Режим -DryRun: ничего не изменено.' -ForegroundColor Yellow
    return
}

# --- 4. Расширение веб-поиска ----------------------------------------------
Write-Step 4 'Расширение веб-поиска'
$agentDir = $env:PI_AGENT_DIR
if (-not $agentDir) { $agentDir = Join-Path $env:USERPROFILE '.pi\agent' }
$extDir = Join-Path $agentDir 'extensions'
$srcExt = Join-Path $src 'payload\extensions\websearch.ts'
$dstExt = Join-Path $extDir 'websearch.ts'

if (-not (Test-Path $srcExt)) { throw "Не найден файл $srcExt" }

if ($DryRun) {
    Write-Dry "скопировать $srcExt -> $dstExt"
} else {
if (-not (Test-Path $extDir)) { New-Item -ItemType Directory -Path $extDir -Force | Out-Null }

if (Test-Path $dstExt) {
    $same = ((Get-FileHash $dstExt).Hash -eq (Get-FileHash $srcExt).Hash)
    if ($same -and -not $Force) {
        Write-Ok 'websearch.ts уже установлен (без изменений)'
    } else {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        Copy-Item $dstExt ($dstExt + '.bak-' + $stamp)
        Copy-Item $srcExt $dstExt -Force
        Write-Ok 'websearch.ts обновлён'
        Write-Note ("старый файл: websearch.ts.bak-" + $stamp)
    }
} else {
    Copy-Item $srcExt $dstExt -Force
    Write-Ok 'websearch.ts установлен'
}
}

# --- 5. Русское меню -------------------------------------------------------
Write-Step 5 'Русское меню команд'
$toolsDir = Join-Path $agentDir 'tools'
$srcTool = Join-Path $src 'payload\tools\pi-ru-commands.mjs'
$dstTool = Join-Path $toolsDir 'pi-ru-commands.mjs'
if (-not (Test-Path $toolsDir)) { New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null }
if (-not $DryRun) { Copy-Item $srcTool $dstTool -Force }

if ($DryRun) {
    Write-Dry "node $dstTool"
} else {
    & node $dstTool
    if ($LASTEXITCODE -ne 0) {
        Write-Warn2 'русификация не применилась — меню останется английским'
        Write-Note "запустите вручную: node $dstTool"
    } else {
        Write-Ok 'меню по / переведено'
    }
}

# --- 6. Подсказка по модели ------------------------------------------------
Write-Step 6 'Модель'
$modelsFile = Join-Path $agentDir 'models.json'
if (Test-Path $modelsFile) {
    Write-Ok 'models.json уже есть — не трогаю'
} else {
    Write-Note 'models.json не найден: настройте провайдера в pi командой /model'
    Write-Note 'пример локального провайдера: config/models.example.json'
}

# --- 7. Проверка -----------------------------------------------------------
Write-Step 7 'Проверка'
try {
    $finalVersion = ((& pi --version) 2>$null | Out-String).Trim()
    if ($finalVersion) { Write-Ok "pi $finalVersion" } else { Write-Warn2 'pi не отвечает на --version' }
} catch {
    Write-Warn2 'не удалось запустить pi — откройте новый терминал'
}

Write-Host ''
Write-Host '  Готово!' -ForegroundColor Green
Write-Host '  Запустите: pi' -ForegroundColor White
Write-Host '  В pi нажмите "/" — меню на русском.' -ForegroundColor DarkGray
Write-Host ''
