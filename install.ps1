#requires -version 5.1
<#
.SYNOPSIS
    Pi Pharnes DaVinci — установка pi с русским меню, веб-поиском, Context7 и управлением компьютером.
.DESCRIPTION
    Установка в два слоя, чтобы обновления не ломали друг друга:

      слой 0 — официальный pi. Если pi нет (или он стоит старой npm-установкой),
               запускается официальный установщик с pi.dev: он сам ставит
               управляемую установку в ~/.pi/agent/install и сам удаляет
               npm-копию. Если pi уже стоит — обновляем только когда вышла
               новая версия (или с -Force).
      слой 1 — наша надстройка: расширения web_search/web_fetch, browser_*,
               computer_* (управление компьютером через UI Automation), ui-pro,
               инструменты сборки в ~/.pi/agent, MCP-сервер context7, модели,
               перевод меню и интерфейса на русский.

    Надстройка не подменяет обновление pi: `pi update` обновляет официальный
    pi сам, а перевод накатывается поверх автоматически.

    Команда pi после установки работает СРАЗУ, в том же окне: кроме записи
    ~/.pi/agent/bin в PATH пользователя установщик кладёт маленький pi.cmd в
    каталог, который уже есть в PATH (обычно ~/.local/bin). Windows не умеет
    передать изменённый PATH обратно в открытое окно, поэтому без шима pi в нём
    не находился бы до перезапуска терминала.
.PARAMETER SourceDir
    Каталог с исходниками (там, где лежат payload/ и install.ps1). Если не задан —
    скрипт ищет файлы рядом с собой, а если их нет — скачивает архив с GitHub.
.PARAMETER Force
    Переустановить официальный pi заново и перезаписать расширение без бэкапа.
.PARAMETER SkipPi
    Не устанавливать pi (только расширения, конфиги и русификация).
.PARAMETER NoConfig
    Не трогать mcp.json, system-prompt.md и AGENTS.md.
.PARAMETER NoHook
    Не прописывать selfUpdateCommand в settings.json.
.PARAMETER NoCopyPath
    Не добавлять в контекстное меню Проводника пункты
    "Скопировать полный путь" / "Скопировать относительный путь".
.PARAMETER NoComputerUse
    Не устанавливать расширение управления компьютером (computer_*): просмотр
    окон, нажатия по элементам, ввод текста, снимки экрана. Только Windows.
.PARAMETER NoModels
    Не создавать models.json из шаблона. Нужно, если конфигурация моделей готовится отдельно.
.PARAMETER DryRun
    Показать шаги без изменений.
.EXAMPLE
    irm https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.ps1 | iex
    Установка одной командой в текущем окне PowerShell: после неё pi работает сразу.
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
    [switch]$DryRun,
    [switch]$NoConfig,
    [switch]$NoHook,
    [switch]$NoCopyPath,
    [switch]$NoComputerUse,
    [switch]$NoModels
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

$Repo   = 'Ydjin1984/Pi_Pharnes_DaVinci'
$Branch = 'main'
$DryRun = [bool]$DryRun -or ($env:PI_SETUP_DRYRUN -eq '1')

function Get-Sha256([string]$Path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            return ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '')
        } finally { $stream.Dispose() }
    } finally { $sha.Dispose() }
}

function Write-Step([int]$Number, [string]$Text) {
    Write-Host ''
    Write-Host ("== {0}. {1}" -f $Number, $Text) -ForegroundColor Cyan
}
function Write-Ok([string]$Text)    { Write-Host ("   OK  " + $Text) -ForegroundColor Green }
function Write-Warn2([string]$Text) { Write-Host ("   !   " + $Text) -ForegroundColor Yellow }
function Write-Note([string]$Text)  { Write-Host ("       " + $Text) -ForegroundColor DarkGray }
function Write-Dry([string]$Text)   { Write-Host ("   [dry-run] " + $Text) -ForegroundColor DarkYellow }

# --- Раскладка установки pi ------------------------------------------------
# pi 1.9+ официальный установщик ставит «управляемо»:
#   ~/.pi/agent/install/managed-install.json   маркер
#   ~/.pi/agent/install/current-version        активный релиз
#   ~/.pi/agent/install/releases/<версия>/     сам релиз
#   ~/.pi/agent/bin/pi.cmd                     команда pi (её и запускает PATH)
# Старая установка — глобальный npm-пакет. Наша надстройка обязана понимать
# обе раскладки; те же правила продублированы в payload/scripts/pi-layout.mjs
# (этот файл должен работать и сам по себе, до скачивания payload).
function Get-PiAgentDir {
    if ($env:PI_AGENT_DIR) { return [System.IO.Path]::GetFullPath($env:PI_AGENT_DIR) }
    return Join-Path $env:USERPROFILE '.pi\agent'
}

function Get-PiManagedRoot {
    if ($env:PI_MANAGED_INSTALL_ROOT) { return [System.IO.Path]::GetFullPath($env:PI_MANAGED_INSTALL_ROOT) }
    return Join-Path (Get-PiAgentDir) 'install'
}

function Get-ManagedPiVersion {
    param([string]$Root)
    if (-not $Root) { $Root = Get-PiManagedRoot }
    $marker = Join-Path $Root 'managed-install.json'
    if (-not (Test-Path -LiteralPath $marker)) { return '' }
    try {
        $m = [System.IO.File]::ReadAllText($marker, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($m.kind -ne 'pi-managed-install' -or $m.schemaVersion -ne 1 -or $m.layout -ne 'releases-v1') { return '' }
    } catch { return '' }
    $cur = Join-Path $Root 'current-version'
    if (Test-Path -LiteralPath $cur) {
        $v = ([System.IO.File]::ReadAllText($cur, [System.Text.Encoding]::UTF8)).Trim()
        if ($v) {
            $pkg = Join-Path $Root ('releases\' + $v + '\node_modules\@earendil-works\pi-coding-agent\package.json')
            if (Test-Path -LiteralPath $pkg) { return $v }
        }
    }
    $releases = Join-Path $Root 'releases'
    if (Test-Path -LiteralPath $releases) {
        foreach ($d in (Get-ChildItem -LiteralPath $releases -Directory | Sort-Object Name -Descending)) {
            $pkg = Join-Path $d.FullName 'node_modules\@earendil-works\pi-coding-agent\package.json'
            if (Test-Path -LiteralPath $pkg) { return $d.Name }
        }
    }
    return ''
}

function Get-NpmGlobalRoot {
    if ($env:PI_NPM_ROOT) { return $env:PI_NPM_ROOT }
    if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
        if ($env:APPDATA) { return (Join-Path $env:APPDATA 'npm\node_modules') }
        return ''
    }
    $root = & npm root -g 2>$null
    if ($LASTEXITCODE -eq 0 -and $root) { return ([string]$root).Trim() }
    if ($env:APPDATA) { return (Join-Path $env:APPDATA 'npm\node_modules') }
    return ''
}

function Get-LegacyPiVersion {
    $root = Get-NpmGlobalRoot
    if (-not $root) { return '' }
    $pkg = Join-Path $root '@earendil-works\pi-coding-agent\package.json'
    if (-not (Test-Path -LiteralPath $pkg)) { return '' }
    try { return [string](Get-Content -LiteralPath $pkg -Raw | ConvertFrom-Json).version } catch { return '' }
}

function Get-LatestOfficialPiVersion {
    try {
        $meta = Invoke-RestMethod -Uri 'https://pi.dev/api/installer/releases/latest' -UseBasicParsing -TimeoutSec 20
        if ($meta -and $meta.version) { return [string]$meta.version }
    } catch { }
    return ''
}

# Сравнение версий вида 1.9.0: >0 — первая новее, <0 — вторая новее, 0 — равны.
function Compare-PiVersion([string]$Left, [string]$Right) {
    if (-not $Left) { return -1 }
    if (-not $Right) { return 1 }
    $a = $Left.Split('.')
    $b = $Right.Split('.')
    for ($i = 0; $i -lt 3; $i++) {
        $x = 0
        $y = 0
        if ($i -lt $a.Count) { [void][int]::TryParse($a[$i], [ref]$x) }
        if ($i -lt $b.Count) { [void][int]::TryParse($b[$i], [ref]$y) }
        if ($x -gt $y) { return 1 }
        if ($x -lt $y) { return -1 }
    }
    return 0
}

function Add-PiBinToProcessPath {
    $bin = Join-Path (Get-PiAgentDir) 'bin'
    if (-not (Test-Path -LiteralPath $bin)) { return }
    $parts = $env:Path -split ';'
    if ($parts -notcontains $bin) { $env:Path = $bin + ';' + $env:Path }
}

# Два Node на машине — ловушка. Лаунчер pi (bin\pi.cmd) всегда предпочитает
# отдельный Node, который официальный установщик когда-то положил в
# %LOCALAPPDATA%\pi-node\current. Если там остался Node 20, pi 1.9 падает на
# импорте node:module, хотя в PATH уже Node 22. Откладываем старый каталог.
function Test-NodeVersionOk {
    param([string]$Version)
    if (-not $Version) { return $false }
    $parts = $Version.TrimStart('v').Split('.')
    $major = 0
    $minor = 0
    [void][int]::TryParse($parts[0], [ref]$major)
    if ($parts.Count -gt 1) { [void][int]::TryParse($parts[1], [ref]$minor) }
    return ($major -gt 22 -or ($major -eq 22 -and $minor -ge 19))
}

function Repair-StaleStandaloneNode {
    if (-not $env:LOCALAPPDATA) { return }
    $root = Join-Path $env:LOCALAPPDATA 'pi-node'
    $current = Join-Path $root 'current'
    $exe = Join-Path $current 'node.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return }
    $v = ''
    try { $v = ((& $exe --version 2>$null | Out-String).Trim()).TrimStart('v') } catch { return }
    if (-not $v) { return }
    if (Test-NodeVersionOk $v) { return }

    Write-Warn2 "найден отдельный Node $v от прежней установки pi: $current"
    Write-Note 'лаунчер pi всегда предпочитает его, поэтому pi 1.9 на нём не запускается.'

    $pathVersion = ''
    if (Get-Command node -ErrorAction SilentlyContinue) {
        try { $pathVersion = ((& node --version 2>$null | Out-String).Trim()) } catch { $pathVersion = '' }
    }
    if (Test-NodeVersionOk $pathVersion) {
        $bak = Join-Path $root ('old-' + $v)
        if (Test-Path -LiteralPath $bak) { $bak = $bak + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss') }
        try {
            Move-Item -LiteralPath $current -Destination $bak -Force
            Write-Ok ('старый Node ' + $v + ' отложен в ' + $bak + ' — pi возьмёт Node из PATH')
        }
        catch {
            Write-Warn2 ('не удалось отложить ' + $current + ': ' + $_.Exception.Message)
            Write-Note 'закройте запущенные pi и повторите установку'
        }
    }
    else {
        Write-Warn2 ('в PATH нет Node 22.19+ — обновите Node или уберите ' + $current)
    }
}

function Assert-PiBinInUserPath {
    $bin = Join-Path (Get-PiAgentDir) 'bin'
    if (-not (Test-Path -LiteralPath $bin)) { return }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not $userPath) { $userPath = '' }
    if (($userPath -split ';') -contains $bin) { return }
    $newPath = if ($userPath) { $bin + ';' + $userPath } else { $bin }
    [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    Write-Note ('добавлено в PATH пользователя: ' + $bin)
}

# --- Node.js: ставим или обновляем автоматически ---------------------------
# Одна команда должна доводить до рабочего pi на чистой машине. Если Node нет
# или он старее 22.19, скачиваем официальный Node 22 LTS с nodejs.org в
# %LOCALAPPDATA%\pi\node: без администратора, без winget и без зависимости от
# того, что уже установлено. Официальный установщик pi в неинтерактивном режиме
# Node не ставит вовсе, поэтому это делаем мы.
# >>> pi-node-functions >>>
# Маркер нужен tests/install/node-windows.ps1: тест вырезает этот блок и
# проверяет автоустановку Node на настоящем коде установщика.
$script:NodeMinMajor = 22
$script:NodeMinMinor = 19
$script:NodeDistBase = 'https://nodejs.org/dist/latest-v22.x'

function Get-NodeInstallDir {
    if ($env:PI_NODE_HOME) { return [System.IO.Path]::GetFullPath($env:PI_NODE_HOME) }
    return (Join-Path $env:LOCALAPPDATA 'pi\node')
}

function Test-NodeVersionOk {
    param([string]$Version)
    if (-not $Version) { return $false }
    $clean = $Version.TrimStart('v')
    $parts = $clean.Split('.')
    $major = 0; $minor = 0
    [void][int]::TryParse($parts[0], [ref]$major)
    if ($parts.Count -gt 1) { [void][int]::TryParse($parts[1], [ref]$minor) }
    if ($major -gt $script:NodeMinMajor) { return $true }
    if ($major -eq $script:NodeMinMajor -and $minor -ge $script:NodeMinMinor) { return $true }
    return $false
}

function Install-NodeRuntime {
    $arch = if ([Environment]::Is64BitOperatingSystem) { 'x64' } else { 'x86' }
    $target = Get-NodeInstallDir
    $tmp = Join-Path $env:TEMP ('pi-node-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        Write-Note 'определяю актуальную версию Node 22 LTS...'
        $sumsPath = Join-Path $tmp 'SHASUMS256.txt'
        Invoke-WebRequest -Uri ($script:NodeDistBase + '/SHASUMS256.txt') -OutFile $sumsPath -UseBasicParsing -TimeoutSec 60

        $file = ''
        $expected = ''
        $pattern = '^([0-9a-fA-F]{64})\s+(node-v[\d.]+-win-' + $arch + '\.zip)$'
        foreach ($line in [System.IO.File]::ReadAllLines($sumsPath)) {
            $m = [regex]::Match($line, $pattern)
            if ($m.Success) {
                $expected = $m.Groups[1].Value.ToLower()
                $file = $m.Groups[2].Value
                break
            }
        }
        if (-not $file) { Write-Warn2 ('для win-' + $arch + ' нет сборки Node 22'); return $false }

        Write-Note ('скачиваю ' + $file + ' (около 30 МБ)...')
        $zip = Join-Path $tmp $file
        Invoke-WebRequest -Uri ($script:NodeDistBase + '/' + $file) -OutFile $zip -UseBasicParsing -TimeoutSec 300

        $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLower()
        if ($actual -ne $expected) {
            Write-Warn2 'контрольная сумма Node не совпала — установка остановлена'
            return $false
        }

        Write-Note ('распаковываю в ' + $target)
        Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
        $extracted = Join-Path $tmp ([System.IO.Path]::GetFileNameWithoutExtension($file))
        if (-not (Test-Path -LiteralPath (Join-Path $extracted 'node.exe'))) {
            Write-Warn2 'в архиве Node нет node.exe'
            return $false
        }
        if (Test-Path -LiteralPath $target) {
            try { Remove-Item -LiteralPath $target -Recurse -Force }
            catch {
                Write-Warn2 ('не удалось заменить ' + $target + ': ' + $_.Exception.Message)
                Write-Note 'закройте запущенные pi и повторите установку'
                return $false
            }
        }
        New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
        Move-Item -LiteralPath $extracted -Destination $target
        return $true
    }
    catch {
        Write-Warn2 ('автоустановка Node: ' + $_.Exception.Message)
        return $false
    }
    finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Add-NodeDirToPath {
    $dir = Get-NodeInstallDir
    if (-not (Test-Path -LiteralPath (Join-Path $dir 'node.exe'))) { return }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not $userPath) { $userPath = '' }
    if (($userPath -split ';') -notcontains $dir) {
        [Environment]::SetEnvironmentVariable('Path', $dir + ';' + $userPath, 'User')
    }
    if (($env:Path -split ';') -notcontains $dir) { $env:Path = $dir + ';' + $env:Path }
}
# <<< pi-node-functions <<<

# --- Команда pi должна работать СРАЗУ после установки -----------------------
# Windows не передаёт изменённый PATH обратно в уже открытое окно: установщик
# меняет только своё окружение и реестр для будущих окон. Поэтому одной записи
# в PATH мало — если установщик запущен отдельным процессом (например,
# «powershell -c "... & install.ps1"»), в том же окне pi всё равно не найдётся,
# хотя всё установлено. Решение — маленький шим в каталоге, который в PATH
# УЖЕ есть: он виден текущему окну без перезапуска.
$script:PiShimMarker = 'Pi Pharnes DaVinci shim'

function Get-PiShimCandidates {
    # Порядок важен: сначала личные каталоги пользователя, затем npm, и только
    # потом системный WindowsApps (там лежат алиасы Store и мешать им не надо).
    $list = @()
    if ($env:USERPROFILE) { $list += (Join-Path $env:USERPROFILE '.local\bin') }
    if ($env:APPDATA)     { $list += (Join-Path $env:APPDATA 'npm') }
    if ($env:LOCALAPPDATA) { $list += (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps') }
    return $list
}

function Get-PiShimDir {
    # Возвращает первый каталог, который одновременно: уже есть в PATH текущего
    # процесса, существует и доступен на запись. Иначе шим бесполезен.
    $pathParts = @($env:Path -split ';' | Where-Object { $_ })
    foreach ($candidate in (Get-PiShimCandidates)) {
        if (-not $candidate) { continue }
        $full = ''
        try { $full = [System.IO.Path]::GetFullPath($candidate).TrimEnd('\') } catch { continue }
        $inPath = $false
        foreach ($p in $pathParts) {
            $q = $p.Trim().Trim('"').TrimEnd('\')
            if ($q -ieq $full) { $inPath = $true; break }
        }
        if (-not $inPath) { continue }
        if (-not (Test-Path -LiteralPath $full)) { continue }
        try {
            $probe = Join-Path $full ('.pi-shim-probe-' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($probe, '')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        } catch { continue }
        return $full
    }
    return ''
}

function Install-PiShim {
    # Кладёт pi.cmd в каталог, который уже в PATH. Сам pi.cmd официального
    # установщика трогать нельзя: его перезаписывает «pi update». Наш шим только
    # передаёт управление ему (и поэтому переживает обновления pi).
    $bin = Join-Path (Get-PiAgentDir) 'bin'
    $launcher = Join-Path $bin 'pi.cmd'
    if (-not (Test-Path -LiteralPath $launcher)) { return '' }
    $dir = Get-PiShimDir
    if (-not $dir) { return '' }
    $shim = Join-Path $dir 'pi.cmd'
    # Внутри .cmd — только ASCII: консоль Windows читает его в OEM-кодировке,
    # и кириллица превратилась бы в мусор.
    $body = @(
        '@ECHO off',
        ('REM ' + $script:PiShimMarker + ': pi works in this terminal right after install.'),
        'SETLOCAL',
        'REM Node installed by the setup (LOCALAPPDATA\pi\node) may not be in PATH yet',
        'REM in this window: the shim adds it before calling pi.',
        'IF EXIST "%LOCALAPPDATA%\pi\node\node.exe" SET "PATH=%LOCALAPPDATA%\pi\node;%PATH%"',
        ('IF NOT EXIST "' + $launcher + '" GOTO missing'),
        ('CALL "' + $launcher + '" %*'),
        'EXIT /B %ERRORLEVEL%',
        ':missing',
        ('ECHO pi is not installed: "' + $launcher + '" 1>&2'),
        'ECHO Reinstall it with: https://pi.dev 1>&2',
        'EXIT /B 127',
        ''
    ) -join "`r`n"
    if (Test-Path -LiteralPath $shim) {
        $existing = ''
        try { $existing = [System.IO.File]::ReadAllText($shim) } catch { $existing = '' }
        if ($existing.IndexOf($script:PiShimMarker) -lt 0) {
            Write-Note ('в ' + $dir + ' своя команда pi — шим не трогаю')
            return ''
        }
        if ($existing -eq $body) { return $shim }
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($shim, $body, $utf8)
    return $shim
}

function Get-PiCurrentWindowHint {
    # Команда для УЖЕ открытого окна: пользователю не нужно искать новый терминал.
    $bin = Join-Path (Get-PiAgentDir) 'bin'
    return ('$env:Path = "' + $bin + ';" + $env:Path')
}

# Слой 0: официальный установщик pi. Запускаем его НЕинтерактивно: при
# перенаправленном вводе он сам выбирает действие по умолчанию —
#   нет pi          → install
#   npm-копия       → migrate (ставит управляемую и удаляет npm-копию)
#   уже управляемый → reinstall (то есть обновление до последней версии)
# Так «сначала официальное» делает сам официальный установщик, а не наши
# домыслы о том, как правильно раскладывать файлы.
function Invoke-OfficialPiInstaller {
    $tmpDir = Join-Path $env:TEMP ('pi-official-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
    $scriptFile = Join-Path $tmpDir 'install.ps1'
    $emptyInput = Join-Path $tmpDir 'empty.txt'
    $outLog = Join-Path $tmpDir 'stdout.log'
    $errLog = Join-Path $tmpDir 'stderr.log'
    [System.IO.File]::WriteAllText($emptyInput, '')
    try {
        Write-Note 'скачиваю официальный установщик: https://pi.dev/install.ps1'
        Invoke-WebRequest -Uri 'https://pi.dev/install.ps1' -OutFile $scriptFile -UseBasicParsing -TimeoutSec 60
        if (-not (Test-Path -LiteralPath $scriptFile) -or (Get-Item -LiteralPath $scriptFile).Length -lt 5000) {
            throw 'установщик не скачался'
        }
        # Запускаем тем же хостом PowerShell, что и мы: у 5.1 и 7 разные
        # PSModulePath, и дочерний powershell.exe из-под pwsh 7 не может
        # автозагрузить Microsoft.PowerShell.Security (Get-ExecutionPolicy).
        $exe = (Get-Process -Id $PID).Path
        # Официальному установщику нужен pi в PATH, иначе он считает, что pi нет,
        # и выбирает «install» вместо «reinstall»/«migrate».
        Add-PiBinToProcessPath
        Write-Note 'официальный установщик: ставит/обновляет pi (может занять несколько минут)'
        $oldTerm = $env:TERM
        $env:TERM = 'dumb'
        try {
            $proc = Start-Process -FilePath $exe `
                -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptFile) `
                -RedirectStandardInput $emptyInput -RedirectStandardOutput $outLog -RedirectStandardError $errLog `
                -WindowStyle Hidden -PassThru -Wait
        }
        finally { $env:TERM = $oldTerm }

        if (Test-Path -LiteralPath $outLog) {
            foreach ($line in (Get-Content -LiteralPath $outLog -Tail 8)) {
                if ($line -and $line.Trim()) { Write-Note $line.Trim() }
            }
        }
        if ($proc.ExitCode -ne 0) {
            if (Test-Path -LiteralPath $errLog) {
                foreach ($line in (Get-Content -LiteralPath $errLog -Tail 8)) {
                    if ($line -and $line.Trim()) { Write-Note $line.Trim() }
                }
            }
            Write-Warn2 ('официальный установщик завершился с кодом ' + $proc.ExitCode)
            return $false
        }
        return $true
    }
    catch {
        Write-Warn2 ('официальный установщик: ' + $_.Exception.Message)
        return $false
    }
    finally {
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


Write-Host ''
Write-Host '  Pi Pharnes DaVinci' -ForegroundColor Magenta
Write-Host '  pi + веб-поиск + Context7 + управление компьютером + русское меню' -ForegroundColor DarkGray

# --- 1. Node.js -----------------------------------------------------------
Write-Step 1 'Проверка Node.js'
$nodeVersion = ''
$nodeReady = $false
if (Get-Command node -ErrorAction SilentlyContinue) {
    $nodeVersion = (& node --version 2>$null | Out-String).Trim()
    if (Test-NodeVersionOk $nodeVersion) {
        $nodeReady = $true
        Write-Ok "Node.js $nodeVersion"
    } else {
        Write-Warn2 "Node.js $nodeVersion старее 22.19 — обновляю до Node 22 LTS"
    }
} else {
    Write-Warn2 'Node.js не найден — ставлю Node 22 LTS автоматически'
}

if (-not $nodeReady) {
    Write-Note ('это официальная сборка с nodejs.org в ' + (Get-NodeInstallDir) + ', права администратора не нужны')
    if ($DryRun) {
        Write-Dry ('скачать Node 22 LTS с nodejs.org и распаковать в ' + (Get-NodeInstallDir))
    }
    elseif (Install-NodeRuntime) {
        Add-NodeDirToPath
        $nodeExe = Join-Path (Get-NodeInstallDir) 'node.exe'
        $nodeVersion = (& $nodeExe --version 2>$null | Out-String).Trim()
        if (Test-NodeVersionOk $nodeVersion) {
            Write-Ok ('Node.js ' + $nodeVersion + ' установлен в ' + (Get-NodeInstallDir))
        } else {
            Write-Warn2 'Node.js установлен, но не запускается — проверьте ' + $nodeExe
        }
    }
    else {
        Write-Warn2 'автоматически поставить Node не удалось'
        Write-Note 'поставьте Node.js 22.19+ сами: https://nodejs.org/en/download'
        Write-Note 'или: winget install OpenJS.NodeJS.LTS'
        if ($SkipPi) {
            Write-Note 'продолжаю без установки pi, потому что указан -SkipPi'
        } else {
            Write-Host ''
            exit 1
        }
    }
}
# npm/node из нашего каталога должны находиться и дальше (шаги 2 и 10).
Add-NodeDirToPath

# --- 2. Официальный pi (слой 0) --------------------------------------------
Write-Step 2 'Официальный pi'

$managedVer = Get-ManagedPiVersion
$legacyVer  = Get-LegacyPiVersion

if ($SkipPi) {
    Write-Ok 'пропущено (-SkipPi): официальный pi не трогаю'
}
elseif ($managedVer) {
    Write-Ok ('управляемая установка pi ' + $managedVer)
    $latestVer = if ($DryRun) { '' } else { Get-LatestOfficialPiVersion }
    $outdated = [bool]($latestVer -and ((Compare-PiVersion $latestVer $managedVer) -gt 0))

    if ($DryRun) {
        if ($Force) { Write-Dry 'переустановить официальный pi (официальный установщик, reinstall)' }
        elseif ($outdated) { Write-Dry ('обновить официальный pi ' + $managedVer + ' -> ' + $latestVer) }
        else { Write-Dry ('официальный pi ' + $managedVer + ' — обновление командой pi update') }
    }
    elseif ($Force -or $outdated) {
        if ($outdated) { Write-Note ('вышла новая версия официального pi: ' + $managedVer + ' -> ' + $latestVer) }
        if (Invoke-OfficialPiInstaller) {
            $nowVer = Get-ManagedPiVersion
            if ($nowVer) { Write-Ok ('официальный pi: ' + $nowVer) } else { Write-Ok 'официальный pi обновлён' }
        }
        else {
            Write-Warn2 'не удалось обновить официальный pi — продолжаю с текущей версией'
        }
    }
    else {
        Write-Note 'обновляется командой: pi update (это делает сам pi, без нашей сборки)'
    }
}
elseif ($legacyVer) {
    if ($DryRun) {
        Write-Dry ('pi ' + $legacyVer + ' установлен через npm; официальный установщик переведёт его на управляемую установку')
    }
    else {
        Write-Note ('pi ' + $legacyVer + ' установлен через npm — перевожу на официальную управляемую установку')
        if (-not (Invoke-OfficialPiInstaller)) {
            Write-Warn2 'официальный установщик не отработал — остаётся прежняя npm-установка'
        }
    }
}
else {
    if ($DryRun) {
        Write-Dry 'официальный установщик pi.dev: install (pi не найден)'
    }
    else {
        Write-Note 'pi не найден — ставлю официальный'
        if (-not (Invoke-OfficialPiInstaller)) {
            if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
                throw 'pi не установлен, npm недоступен. Установите Node.js 22.19+ с https://nodejs.org и повторите.'
            }
            Write-Warn2 'официальный установщик не сработал — ставлю npm-пакет как резервный вариант'
            & npm install -g '@earendil-works/pi-coding-agent'
            if ($LASTEXITCODE -ne 0) { throw "npm install завершился с кодом $LASTEXITCODE" }
        }
    }
}

if (-not $DryRun) {
    Add-PiBinToProcessPath
    Assert-PiBinInUserPath
    # Шим в каталоге, который уже в PATH: команда pi работает в том же окне,
    # даже если установщик запущен отдельным процессом.
    $piShim = Install-PiShim
    if ($piShim) { Write-Ok ('команда pi доступна в этом окне: ' + $piShim) }
    # Лишняя npm-копия рядом с управляемой установкой — источник путаницы:
    # запускается не она, а перевод раньше уходил именно в неё. Убираем.
    $managedVer = Get-ManagedPiVersion
    $legacyVer = Get-LegacyPiVersion
    if ($managedVer -and $legacyVer) {
        Write-Note 'убираю лишнюю npm-копию pi (она затенена управляемой установкой)'
        & npm uninstall -g '@earendil-works/pi-coding-agent' 2>$null | Out-Null
        if (Get-LegacyPiVersion) {
            Write-Warn2 'npm-копия осталась: удалите вручную (npm uninstall -g @earendil-works/pi-coding-agent)'
        }
        else { Write-Ok 'npm-копия удалена' }
    }
    Repair-StaleStandaloneNode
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

$agentDir = $env:PI_AGENT_DIR
if (-not $agentDir) { $agentDir = Join-Path $env:USERPROFILE '.pi\agent' }
$extDir = Join-Path $agentDir 'extensions'
$scriptsDir = Join-Path $agentDir 'scripts'

if ($DryRun) {
    Write-Step 4 'Расширения pi'
    if ($src) { Write-Dry ("скопировать " + (Join-Path $src 'payload\extensions\websearch.ts') + " -> " + (Join-Path $extDir 'websearch.ts')) }
    else      { Write-Dry 'скопировать payload/extensions/websearch.ts в ~/.pi/agent/extensions/' }
    if ($src) { Write-Dry ("скопировать " + (Join-Path $src 'payload\extensions\build-info.ts') + " -> " + (Join-Path $extDir 'build-info.ts')) }
    else      { Write-Dry 'скопировать payload/extensions/build-info.ts в ~/.pi/agent/extensions/' }
    if ($src) { Write-Dry ("скопировать " + (Join-Path $src 'payload\extensions\browser-cdp.ts') + " -> " + (Join-Path $extDir 'browser-cdp.ts')) }
    else      { Write-Dry 'скопировать payload/extensions/browser-cdp.ts в ~/.pi/agent/extensions/' }
    if ($src) { Write-Dry ("скопировать каталог " + (Join-Path $src 'payload\extensions\ui-pro') + " -> " + (Join-Path $extDir 'ui-pro')) }
    else      { Write-Dry 'скопировать каталог payload/extensions/ui-pro в ~/.pi/agent/extensions/' }
    if (-not $NoComputerUse -and $env:OS -eq 'Windows_NT') {
        if ($src) { Write-Dry ("скопировать " + (Join-Path $src 'payload\extensions\computer-use.ts') + " -> " + (Join-Path $extDir 'computer-use.ts')) }
        else      { Write-Dry 'скопировать payload/extensions/computer-use.ts в ~/.pi/agent/extensions/' }
    }
    Write-Step 5 'Инструменты сборки'
    Write-Dry 'скопировать pi-layout.mjs, pi-ru-commands.mjs, pi-ru-ui.mjs, ru-ui.json, pi-overlay-sync.mjs, pi-self-update.ps1, check-integrity.mjs, skills-lazy.mjs и win-uia*.ps1 в ~/.pi/agent/scripts/'
    if (-not $NoComputerUse -and $env:OS -eq 'Windows_NT') {
        Write-Dry 'скопировать навык computer-use в ~/.pi/agent/skills/computer-use/'
    }
    Write-Step 6 'Конфигурация'
    if ($src) { Write-Dry ("node " + (Join-Path $src 'payload\scripts\pi-configure.mjs') + " --templates " + (Join-Path $src 'payload\config')) }
    else      { Write-Dry 'node payload/scripts/pi-configure.mjs --templates payload/config' }
    Write-Step 7 'Русский интерфейс и надстройка'
    Write-Dry 'node ~/.pi/agent/scripts/pi-overlay-sync.mjs --force (меню и интерфейс поверх активного pi)'
    Write-Step 8 'Копирование пути в меню Проводника'
    if ($src) { Write-Dry ("powershell -File " + (Join-Path $src 'payload\extras\copy-path\install-copy-path.ps1')) }
    else      { Write-Dry 'install-copy-path.ps1 из архива GitHub' }
    Write-Note 'пункты меню пишутся в HKCU, права администратора не нужны'
    Write-Dry 'положить pi.cmd в каталог из PATH (команда pi заработает сразу, без нового окна)'
    Write-Host ''
    Write-Host '  Режим -DryRun: ничего не изменено.' -ForegroundColor Yellow
    return
}

# --- 4. Расширения ----------------------------------------------------------
Write-Step 4 'Расширения pi'
if (-not (Test-Path $extDir)) { New-Item -ItemType Directory -Path $extDir -Force | Out-Null }

$extensions = @(
    @{ Name = 'websearch.ts'; Src = 'payload\extensions\websearch.ts'; Title = 'веб-поиск' },
    @{ Name = 'build-info.ts'; Src = 'payload\extensions\build-info.ts'; Title = 'версия сборки, команда /build' },
    @{ Name = 'browser-cdp.ts'; Src = 'payload\extensions\browser-cdp.ts'; Title = 'браузер через CDP' }
)
if (-not $NoComputerUse -and $env:OS -eq 'Windows_NT') {
    $extensions += @{ Name = 'computer-use.ts'; Src = 'payload\extensions\computer-use.ts'; Title = 'управление компьютером' }
}

foreach ($ext in $extensions) {
    $srcExt = Join-Path $src $ext.Src
    $dstExt = Join-Path $extDir $ext.Name
    if (-not (Test-Path $srcExt)) { throw "Не найден файл $srcExt" }

    if (Test-Path $dstExt) {
        $same = ((Get-Sha256 $dstExt) -eq (Get-Sha256 $srcExt))
        if ($same -and -not $Force) {
            Write-Ok ($ext.Name + ' уже установлен (без изменений)')
        } else {
            $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            Copy-Item $dstExt ($dstExt + '.bak-' + $stamp)
            Copy-Item $srcExt $dstExt -Force
            Write-Ok ($ext.Name + ' обновлён')
            Write-Note ("старый файл: " + $ext.Name + '.bak-' + $stamp)
        }
    } else {
        Copy-Item $srcExt $dstExt -Force
        Write-Ok ($ext.Name + ' установлен (' + $ext.Title + ')')
    }
}

# Оформление интерфейса: расширение-каталог (три файла рядом).
# Markdown-блоки кода, полоса контекста и анимация имени модели.
$uiProSrc = Join-Path $src 'payload\extensions\ui-pro'
$uiProDst = Join-Path $extDir 'ui-pro'
$uiProFiles = @('index.ts', 'lib.mjs', 'package.json', 'activity.mjs', 'panel.ts')
if (Test-Path $uiProSrc) {
    $uiProSame = $true
    foreach ($name in $uiProFiles) {
        $fromFile = Join-Path $uiProSrc $name
        $toFile = Join-Path $uiProDst $name
        if (-not (Test-Path $fromFile)) { $uiProSame = $false; continue }
        if (-not (Test-Path $toFile) -or ((Get-Sha256 $toFile) -ne (Get-Sha256 $fromFile))) { $uiProSame = $false }
    }
    if ($uiProSame -and -not $Force) {
        Write-Ok 'ui-pro уже установлен (без изменений)'
    } else {
        # Бэкап каталога — ВНЕ extensions/: pi загружает каждый подкаталог
        # extensions как расширение, и ui-pro.bak-... ломал запуск
        # («Cannot load extension … Cannot find module ./activity.mjs»).
        $backupRoot = Join-Path $agentDir 'backups'
        if (-not (Test-Path $backupRoot)) { New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null }
        Get-ChildItem $extDir -Directory -Filter 'ui-pro.bak-*' -ErrorAction SilentlyContinue | ForEach-Object {
            Move-Item -LiteralPath $_.FullName -Destination (Join-Path $backupRoot $_.Name) -Force -ErrorAction SilentlyContinue
            Write-Note ('убрано из extensions: ' + $_.Name)
        }
        if (Test-Path $uiProDst) {
            $uiStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            Move-Item -LiteralPath $uiProDst -Destination (Join-Path $backupRoot ('ui-pro.bak-' + $uiStamp)) -Force
            Write-Note ('старый каталог убран в backups\ui-pro.bak-' + $uiStamp)
        }
        New-Item -ItemType Directory -Path $uiProDst -Force | Out-Null
        foreach ($name in $uiProFiles) {
            Copy-Item (Join-Path $uiProSrc $name) (Join-Path $uiProDst $name) -Force
        }
        Write-Ok 'ui-pro установлен (markdown в сообщениях, полоса контекста, анимация имени)'
    }
} else {
    Write-Warn2 'не найден payload\extensions\ui-pro — оформление интерфейса пропущено'
}

if ($NoComputerUse) { Write-Note 'computer-use: пропущено (-NoComputerUse)' }
elseif ($env:OS -ne 'Windows_NT') { Write-Note 'computer-use: только Windows — пропущено' }

# --- 5. Инструменты сборки -------------------------------------------------
Write-Step 5 'Инструменты сборки'
if (-not (Test-Path $scriptsDir)) { New-Item -ItemType Directory -Path $scriptsDir -Force | Out-Null }

# pi 1.8+ объединил hooks и tools в extensions и предупреждает о посторонних файлах в tools/.
# Если на машине осталась старая раскладка — переносим наши скрипты в scripts/.
$legacyToolsDir = Join-Path $agentDir 'tools'
if (Test-Path $legacyToolsDir) {
    $legacy = @(Get-ChildItem $legacyToolsDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'pi-*' })
    if ($legacy.Count -gt 0) {
        foreach ($f in $legacy) {
            Copy-Item $f.FullName (Join-Path $scriptsDir $f.Name) -Force
            Remove-Item $f.FullName -Force
            Write-Ok ('перенесено из старого tools/: ' + $f.Name)
        }
    }
    if (@(Get-ChildItem $legacyToolsDir -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        Remove-Item $legacyToolsDir -Force -ErrorAction SilentlyContinue
    }
}

foreach ($item in @(
    @{ Name = 'pi-layout.mjs'; Src = 'payload\scripts\pi-layout.mjs' },
    @{ Name = 'pi-ru-commands.mjs'; Src = 'payload\scripts\pi-ru-commands.mjs' },
    @{ Name = 'pi-ru-ui.mjs'; Src = 'payload\scripts\pi-ru-ui.mjs' },
    @{ Name = 'ru-ui.json'; Src = 'payload\scripts\ru-ui.json' },
    @{ Name = 'pi-overlay-sync.mjs'; Src = 'payload\scripts\pi-overlay-sync.mjs' },
    @{ Name = 'pi-self-update.ps1'; Src = 'payload\scripts\pi-self-update.ps1' },
    @{ Name = 'check-integrity.mjs'; Src = 'payload\scripts\check-integrity.mjs' },
    @{ Name = 'skills-lazy.mjs'; Src = 'payload\scripts\skills-lazy.mjs' },
    @{ Name = 'win-uia.ps1'; Src = 'payload\scripts\win-uia.ps1' },
    @{ Name = 'win-uia-hotkey.ps1'; Src = 'payload\scripts\win-uia-hotkey.ps1' },
    @{ Name = 'win-uia-selftest.ps1'; Src = 'payload\scripts\win-uia-selftest.ps1' }
)) {
    $from = Join-Path $src $item.Src
    $to = Join-Path $scriptsDir $item.Name
    if (-not (Test-Path $from)) { Write-Warn2 ("не найден " + $item.Name + " — пропущено"); continue }
    if ((Test-Path $to) -and ((Get-Sha256 $to) -eq (Get-Sha256 $from))) {
        Write-Ok ($item.Name + ' уже установлен')
    } else {
        Copy-Item $from $to -Force
        Write-Ok ($item.Name + ' установлен')
    }
}

# Навык: подробные инструкции по управлению компьютером. pi показывает модели
# только название и описание, а полный текст загружает по необходимости.
if (-not $NoComputerUse -and $env:OS -eq 'Windows_NT') {
    $skillSrc = Join-Path $src 'payload\skills\computer-use\SKILL.md'
    if (Test-Path $skillSrc) {
        $skillDir = Join-Path $agentDir 'skills\computer-use'
        if (-not (Test-Path $skillDir)) { New-Item -ItemType Directory -Path $skillDir -Force | Out-Null }
        $skillDst = Join-Path $skillDir 'SKILL.md'
        if ((Test-Path $skillDst) -and ((Get-Sha256 $skillDst) -eq (Get-Sha256 $skillSrc))) {
            Write-Ok 'навык computer-use уже установлен'
        } else {
            Copy-Item $skillSrc $skillDst -Force
            Write-Ok 'навык computer-use установлен'
        }
    } else {
        Write-Warn2 'не найден payload\skills\computer-use\SKILL.md'
    }
}

# Версия сборки: без неё команда /build не сможет сказать, устарела ли установка,
# а пользователь не увидит, что обновление вообще приехало.
$versionFile = Join-Path $src 'VERSION'
if (Test-Path $versionFile) {
    $buildVersion = ([System.IO.File]::ReadAllText($versionFile, [System.Text.Encoding]::UTF8)).Trim()
    if ($buildVersion) {
        $meta = [ordered]@{
            version     = $buildVersion
            installedAt = (Get-Date).ToString('o')
            channel     = $Branch
            repository  = $Repo
        }
        $json = ($meta | ConvertTo-Json) + "`n"
        [System.IO.File]::WriteAllText((Join-Path $agentDir 'build-version.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
        Write-Ok ('версия сборки: ' + $buildVersion)
    }
} else {
    Write-Warn2 'не найден файл VERSION — команда /build не сможет проверять обновления'
}

# --- 6. Конфигурация: MCP, промпт, AGENTS, selfUpdateCommand ---------------
Write-Step 6 'Конфигурация'
$confTool = Join-Path $src 'payload\scripts\pi-configure.mjs'
$confTpl = Join-Path $src 'payload\config'
if (-not (Test-Path $confTool)) { throw "Не найден файл $confTool" }
$confArgs = @($confTool, '--templates', $confTpl)
if ($NoConfig) { $confArgs += @('--no-mcp', '--no-context') }
if ($NoHook) { $confArgs += '--no-hook' }
if ($NoModels) { $confArgs += '--no-models' }
& node @confArgs
if ($LASTEXITCODE -ne 0) { Write-Warn2 'настройка конфигурации завершилась с ошибкой' }

# --- 7. Слой 1: надстройка поверх официального pi --------------------------
# Перевод (меню и интерфейс) применяется к АКТИВНОМУ экземпляру pi — управляемой
# установке или npm-пакету — и запоминается в overlay-state.json, чтобы /build и
# старт pi знали, накатана ли надстройка.
Write-Step 7 'Русский интерфейс и надстройка'
$overlayTool = Join-Path $scriptsDir 'pi-overlay-sync.mjs'
if (Test-Path $overlayTool) {
    & node $overlayTool --force
    if ($LASTEXITCODE -ne 0) {
        Write-Warn2 'надстройка не накаталась — меню и интерфейс останутся английскими'
        Write-Note ("проверьте вручную: node """ + $overlayTool + """")
    }
} else {
    $dstTool = Join-Path $scriptsDir 'pi-ru-commands.mjs'
    & node $dstTool
    if ($LASTEXITCODE -ne 0) {
        Write-Warn2 'русификация меню не применилась — меню останется английским'
        Write-Note "запустите вручную: node $dstTool"
    } else {
        Write-Ok 'меню по / переведено'
    }
    $dstUi = Join-Path $scriptsDir 'pi-ru-ui.mjs'
    if (Test-Path $dstUi) {
        & node $dstUi
        if ($LASTEXITCODE -ne 0) {
            Write-Warn2 'русификация интерфейса не применилась — подписи останутся английскими'
            Write-Note "запустите вручную: node $dstUi"
        } else {
            Write-Ok 'интерфейс переведён, в шапке — версия сборки'
        }
    } else {
        Write-Warn2 'не найден pi-ru-ui.mjs — интерфейс останется английским'
    }
}

# --- 8. Копирование пути в контекстное меню --------------------------------
Write-Step 8 'Копирование пути в меню Проводника'
if ($NoCopyPath) {
    Write-Ok 'пропущено (-NoCopyPath)'
}
elseif ($env:OS -ne 'Windows_NT') {
    Write-Ok 'пропущено (только Windows)'
}
else {
    $cpDir = Join-Path $src 'payload\extras\copy-path'
    $cpInstaller = Join-Path $cpDir 'install-copy-path.ps1'
    if (-not (Test-Path $cpInstaller)) {
        Write-Warn2 'не найден payload\extras\copy-path — пропущено'
    }
    else {
        try {
            & $cpInstaller -Quiet
            Write-Ok 'два пункта добавлены в меню файлов'
            Write-Note 'ПКМ по файлу: "Скопировать полный путь" / "Скопировать относительный путь"'
        }
        catch {
            Write-Warn2 ('не удалось добавить пункты меню: ' + $_.Exception.Message)
            Write-Note ('запустите вручную: powershell -ExecutionPolicy Bypass -File "' + $cpInstaller + '"')
        }
    }
}

# --- 9. Подсказка по модели ------------------------------------------------
Write-Step 9 'Модель'
$modelsFile = Join-Path $agentDir 'models.json'
if (-not (Test-Path $modelsFile)) {
    Write-Warn2 'models.json не создан — проверьте payload\config\models.template.json'
} else {
    $modelsText = ''
    try { $modelsText = [System.IO.File]::ReadAllText($modelsFile, [System.Text.Encoding]::UTF8) } catch { }
    if ($modelsText -match 'Апикей') {
        Write-Warn2 'впишите свои API-ключи вместо «Апикей»'
        Write-Note ('файл: ' + $modelsFile)
        Write-Note 'после правки проверьте: pi --list-models'
    } else {
        Write-Ok 'models.json уже есть — не трогаю'
    }
}

# --- 10. Проверка ----------------------------------------------------------
Write-Step 10 'Проверка'
$managedNow = Get-ManagedPiVersion
$legacyNow = Get-LegacyPiVersion
if ($managedNow) { Write-Ok ('официальный pi ' + $managedNow + ' — управляемая установка') }
elseif ($legacyNow) { Write-Ok ('официальный pi ' + $legacyNow + ' — глобальный npm-пакет') }
else { Write-Warn2 'pi не найден — повторите установку (официальный установщик pi.dev)' }

# Команда pi должна работать в ЭТОМ окне, а не «в следующем». Шим кладётся в
# каталог, который уже есть в PATH, поэтому проверяем именно его — установщик
# добавил ~/.pi/agent/bin в своё окружение в любом случае, и такая проверка
# ничего бы не сказала о реальном окне пользователя.
if ($piShim -and (Test-Path -LiteralPath $piShim)) {
    Write-Ok ('команда pi видна в текущем окне: ' + $piShim)
}
elseif (-not $DryRun) {
    Write-Warn2 'в этом окне команда pi ещё не видна — выполните одну строку:'
    Write-Note (Get-PiCurrentWindowHint)
    Write-Note 'в новых окнах pi будет доступен сам: PATH пользователя уже обновлён'
}
try {
    $finalVersion = ((& pi --version) 2>$null | Out-String).Trim()
    if ($finalVersion) {
        Write-Ok "pi запускается: $finalVersion"
    }
    else {
        Write-Warn2 'pi установлен, но не запускается.'
        $standalone = Join-Path $env:LOCALAPPDATA 'pi-node\current'
        Write-Note ('частая причина — старый отдельный Node: ' + $standalone)
        Write-Note ('проверьте: ' + (Join-Path $standalone 'node.exe') + ' --version (нужен 22.19+)')
        Write-Note ('лечение: переименуйте ' + $standalone + ' и запустите установщик снова')
    }
}
catch {
    Write-Warn2 'не удалось запустить pi — откройте новое окно или выполните:'
    Write-Note (Get-PiCurrentWindowHint)
}

# Целостность активного пакета pi: обновление пишет файлы пофайлово и при обрыве
# оставляет бандл со ссылкой на недописанный чанк ("Cannot find module ./runtime-...js").
$integrity = Join-Path $scriptsDir 'check-integrity.mjs'
if (Test-Path $integrity) { & node $integrity }

Write-Host ''
Write-Host '  Готово!' -ForegroundColor Green
if ($piShim -and (Test-Path -LiteralPath $piShim)) {
    Write-Host '  Запустите: pi' -ForegroundColor White
} else {
    Write-Host '  Запустите pi — для ЭТОГО окна сначала одна строка:' -ForegroundColor White
    Write-Host ('  ' + (Get-PiCurrentWindowHint)) -ForegroundColor Yellow
}
Write-Host '  В pi нажмите "/" — меню на русском.' -ForegroundColor DarkGray
Write-Host '  Обновление pi: pi update — официальный pi обновляется сам, наша надстройка' -ForegroundColor DarkGray
Write-Host '  накатывается поверх автоматически (при старте pi).' -ForegroundColor DarkGray
Write-Host '  Обновление сборки: /build update внутри pi.' -ForegroundColor DarkGray
if (-not $NoCopyPath -and $env:OS -eq 'Windows_NT') {
    Write-Host '  ПКМ по файлу — "Скопировать полный путь" и "Скопировать относительный путь".' -ForegroundColor DarkGray
}
if (-not $NoComputerUse -and $env:OS -eq 'Windows_NT') {
    Write-Host '  Управление компьютером: спросите "какие окна открыты?" — агент увидит окна и их элементы.' -ForegroundColor DarkGray
    Write-Host '  Забрать управление в любой момент: Ctrl+Alt+Shift+Backspace (или /computer revoke).' -ForegroundColor DarkGray
}
Write-Host ''
