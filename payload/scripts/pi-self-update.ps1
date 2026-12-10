#requires -version 5.1
<#
.SYNOPSIS
    Обновление pi и сборки Pi Pharnes DaVinci — вызывается командой "pi update".
.DESCRIPTION
    Установка в два слоя: официальный pi и наша надстройка поверх него.

    0) сверяет версию сборки с репозиторием и сообщает, если вышла новая;
    1) официальный pi:
         - управляемая установка pi 1.9+ (~/.pi/agent/install) — НЕ трогаем:
           её обновляет сам pi командой `pi update` (selfUpdateCommand для неё
           не ставится, иначе pi перестаёт обновлять себя и рядом появляется
           лишняя npm-копия);
         - глобальный npm-пакет — ставим новую версию (npm install -g {installSpec});
    2) обновляет наши скрипты из репозитория сборки;
    3) накатывает надстройку поверх активного pi: русское меню слэш-команд и
       русский интерфейс (pi-overlay-sync.mjs);
    4) обновляет расширение веб-поиска;
    4b) обновляет расширение браузера (browser_*);
    4c) обновляет оформление интерфейса (ui-pro) и раскладку навыков;
    5) обновляет движок управления компьютером (расширение, скрипты, навык);
    6) обновляет пункты "Скопировать полный/относительный путь" в меню Проводника;
    7) записывает установленную версию сборки в build-version.json.

    Параметры подставляет сам pi (только для npm-установки):
      {installSpec} = @earendil-works/pi-coding-agent@<версия>
      {version}     = <версия>
.PARAMETER InstallSpec
    Что ставить через npm. По умолчанию — последняя версия.
.PARAMETER Version
    Версия pi, которую сообщил pi update (для отчёта).
.PARAMETER SkipNpm
    Не трогать npm: обновить только сборку. Этот же режим запускает команда /build.
.PARAMETER BuildOnly
    Синоним -SkipNpm, читается понятнее при ручном запуске.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File pi-self-update.ps1 "@earendil-works/pi-coding-agent@1.8.0" "1.8.0"
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File pi-self-update.ps1 -BuildOnly
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$InstallSpec = '@earendil-works/pi-coding-agent@latest',
    [Parameter(Position = 1)][string]$Version = '',
    # Только расширения и перевод, без npm install — для проверки и для /build.
    [switch]$SkipNpm,
    [switch]$BuildOnly
)

if ($BuildOnly) { $SkipNpm = $true }

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Repo   = 'Ydjin1984/Pi_Pharnes_DaVinci'
$Branch = 'main'

# GitHub raw кеширует файлы на несколько минут, поэтому свежий коммит может
# быть не виден сразу. Уникальный параметр в адресе заставляет отдать свежую копию.
$NoCache = '?t=' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()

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

# Сравнение версий вида 2.1.0: >0 — первая новее, <0 — вторая новее, 0 — равны.
function Compare-Version([string]$Left, [string]$Right) {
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

# --- Раскладка установки pi -------------------------------------------------
# pi 1.9+ ставится «управляемо»: релиз в ~/.pi/agent/install/releases/<версия>,
# команда pi — в ~/.pi/agent/bin. Старая установка — глобальный npm-пакет.
# Те же правила продублированы в payload/scripts/pi-layout.mjs.
function Get-PiManagedRoot {
    if ($env:PI_MANAGED_INSTALL_ROOT) { return [System.IO.Path]::GetFullPath($env:PI_MANAGED_INSTALL_ROOT) }
    return Join-Path $agentDir 'install'
}

function Get-ManagedPiVersion {
    $root = Get-PiManagedRoot
    $marker = Join-Path $root 'managed-install.json'
    if (-not (Test-Path -LiteralPath $marker)) { return '' }
    try {
        $m = [System.IO.File]::ReadAllText($marker, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($m.kind -ne 'pi-managed-install' -or $m.schemaVersion -ne 1 -or $m.layout -ne 'releases-v1') { return '' }
    } catch { return '' }
    $cur = Join-Path $root 'current-version'
    if (Test-Path -LiteralPath $cur) {
        $v = ([System.IO.File]::ReadAllText($cur, [System.Text.Encoding]::UTF8)).Trim()
        if ($v) {
            $pkg = Join-Path $root ('releases\' + $v + '\node_modules\@earendil-works\pi-coding-agent\package.json')
            if (Test-Path -LiteralPath $pkg) { return $v }
        }
    }
    $releases = Join-Path $root 'releases'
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

# Загрузка файла из репозитория сборки.
# Сначала GitHub API: он отдаёт актуальное состояние ветки сразу.
# Если API исчерпал лимит запросов (403) — откатываемся на raw, который
# кешируется на 5 минут, зато без ограничений.
$script:GitHubApi = 'https://api.github.com/repos/' + $Repo + '/contents/'
$script:GitHubHeaders = @{ 'User-Agent' = 'PiPharnesDaVinci'; 'Accept' = 'application/vnd.github.raw' }

$script:LastFetchSource = ''
function Save-RepoFile([string]$RelPath, [string]$OutFile) {
    $script:LastFetchSource = ''
    try {
        $apiUrl = $script:GitHubApi + $RelPath + '?ref=' + $Branch
        Invoke-WebRequest -Uri $apiUrl -Headers $script:GitHubHeaders -OutFile $OutFile -UseBasicParsing -TimeoutSec 30
        if ((Get-Item -LiteralPath $OutFile).Length -gt 0) { $script:LastFetchSource = 'api'; return $true }
    } catch { }
    try {
        $rawUrl = 'https://raw.githubusercontent.com/' + $Repo + '/' + $Branch + '/' + $RelPath + $NoCache
        Invoke-WebRequest -Uri $rawUrl -OutFile $OutFile -UseBasicParsing -TimeoutSec 30
        if ((Get-Item -LiteralPath $OutFile).Length -gt 0) { $script:LastFetchSource = 'raw'; return $true }
    } catch { }
    return $false
}

Write-Host ''
Write-Host '  Pi Pharnes DaVinci — обновление' -ForegroundColor Magenta
if ($Version) { Write-Host ('  версия pi: ' + $Version) -ForegroundColor DarkGray }

# --- 0. Версия сборки -------------------------------------------------------
# Версия pi и версия сборки — разные вещи. pi может быть свежим, а сборка
# устаревшей: именно поэтому раньше изменения не приезжали.
Write-Host ''
Write-Host '== 0. Версия сборки ==' -ForegroundColor Cyan
$buildMetaFile = Join-Path $agentDir 'build-version.json'
$localBuildVersion = ''
if (Test-Path $buildMetaFile) {
    try {
        $raw = [System.IO.File]::ReadAllText($buildMetaFile, [System.Text.Encoding]::UTF8)
        $localBuildVersion = "$(($raw | ConvertFrom-Json).version)".Trim()
    } catch { $localBuildVersion = '' }
}

$remoteBuildVersion = ''
$remoteBuildSource = ''
$verTmp = Join-Path $env:TEMP ('pi-ver-' + [guid]::NewGuid().ToString('N'))
try {
    if (Save-RepoFile 'VERSION' $verTmp) {
        $remoteBuildVersion = ([System.IO.File]::ReadAllText($verTmp, [System.Text.Encoding]::UTF8)).Trim()
        $remoteBuildSource = $script:LastFetchSource
    }
} catch { }
Remove-Item -LiteralPath $verTmp -Force -ErrorAction SilentlyContinue
if (-not $remoteBuildVersion) {
    Write-Warn2 'не удалось узнать версию в репозитории (нет сети или GitHub недоступен)'
}

if ($remoteBuildVersion) {
    if (-not $localBuildVersion) {
        Write-Ok ('установлена сборка без версии -> ' + $remoteBuildVersion)
    } elseif ($localBuildVersion -eq $remoteBuildVersion) {
        Write-Ok ('сборка ' + $localBuildVersion + ' — уже последняя')
        if ($remoteBuildSource -eq 'raw') {
            Write-Note 'версия прочитана резервным каналом (API исчерпал лимит): GitHub кеширует до 5 минут'
        } else {
            Write-Note 'если обновление вышло только что, повторите через минуту'
        }
    } elseif ((Compare-Version $remoteBuildVersion $localBuildVersion) -lt 0) {
        # GitHub отдаёт raw с кешем: сразу после публикации может вернуться
        # старая версия. Понижать версию из-за кеша нельзя.
        Write-Warn2 ('в репозитории видится более старая версия (' + $remoteBuildVersion + '), чем установлена (' + $localBuildVersion + ')')
        Write-Note 'похоже, GitHub отдаёт кеш: повторите обновление через пару минут'
        Write-Host ''
        exit 1
    } else {
        Write-Ok ('сборка ' + $localBuildVersion + ' -> ' + $remoteBuildVersion)
    }
}

# --- 1. Официальный pi ------------------------------------------------------
Write-Host ''
Write-Host '== 1. Официальный pi ==' -ForegroundColor Cyan
$managedVersion = Get-ManagedPiVersion
$legacyVersion = Get-LegacyPiVersion
if ($managedVersion) {
    Write-Ok ('управляемая установка pi ' + $managedVersion + ' — обновляется командой pi update')
    Write-Note 'официальный pi обновляет сам себя; наша сборка его файлы не подменяет'
}
elseif ($SkipNpm) {
    Write-Ok 'пропущено (-SkipNpm)'
}
else {
    if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
        throw 'npm не найден: установите Node.js 22.19+ с https://nodejs.org'
    }
    if ($legacyVersion) { Write-Note ('npm-установка pi ' + $legacyVersion) }
    & npm install -g $InstallSpec
    if ($LASTEXITCODE -ne 0) { throw ('npm install завершился с кодом ' + $LASTEXITCODE) }
    Write-Ok 'пакет pi обновлён'
}

# Проверка целостности активного экземпляра pi (управляемого или npm).
# Установка пишет пакет пофайлово: при обрыве бандл ссылается на ещё не
# записанный чанк — отсюда 'Cannot find module .../runtime-XXXX.js'.
$integrity = Join-Path $agentDir 'scripts\check-integrity.mjs'
if (Test-Path $integrity) {
    & node $integrity
    if ($LASTEXITCODE -ne 0) {
        if (-not $SkipNpm -and -not $managedVersion) {
            Write-Warn2 'пакет pi неполный — повторяю установку'
            & npm install -g $InstallSpec
            & node $integrity
        }
        if ($LASTEXITCODE -ne 0) {
            if ($managedVersion) {
                Write-Warn2 'пакет pi неполный: переустановите его официальным установщиком с https://pi.dev'
            }
            else {
                Write-Warn2 ('пакет pi неполный: выполните npm install -g ' + $InstallSpec + ' --force')
            }
        }
    }
}

# --- 2. Инструменты сборки --------------------------------------------------
# Сначала обновляем свои скрипты, потом ими же накатываем надстройку: иначе
# перевод делался бы старой версией скриптов, которая не умеет искать
# управляемую установку pi 1.9+.
Write-Host ''
Write-Host '== 2. Инструменты сборки ==' -ForegroundColor Cyan
$toolFiles = @(
    @{ Rel = 'payload/scripts/pi-layout.mjs';       Name = 'pi-layout.mjs' },
    @{ Rel = 'payload/scripts/pi-ru-commands.mjs';  Name = 'pi-ru-commands.mjs' },
    @{ Rel = 'payload/scripts/pi-ru-ui.mjs';        Name = 'pi-ru-ui.mjs' },
    @{ Rel = 'payload/scripts/ru-ui.json';          Name = 'ru-ui.json' },
    @{ Rel = 'payload/scripts/pi-overlay-sync.mjs'; Name = 'pi-overlay-sync.mjs' },
    @{ Rel = 'payload/scripts/check-integrity.mjs'; Name = 'check-integrity.mjs' }
)
foreach ($tool in $toolFiles) {
    $tmp = $null
    $target = Join-Path $agentDir ('scripts\' + $tool.Name)
    try {
        $tmp = Join-Path $env:TEMP ('pi-tool-' + [guid]::NewGuid().ToString('N'))
        if (-not (Save-RepoFile $tool.Rel $tmp)) { throw 'не удалось скачать файл' }
        if ((Get-Item -LiteralPath $tmp).Length -lt 200) { throw 'файл подозрительно мал' }
        if ((Test-Path -LiteralPath $target) -and ((Get-Sha256 $target) -eq (Get-Sha256 $tmp))) {
            Write-Ok ($tool.Name + ' уже актуален')
        }
        else {
            Copy-Item $tmp $target -Force
            Write-Ok ($tool.Name + ' обновлён')
        }
    }
    catch {
        Write-Warn2 ('не удалось обновить ' + $tool.Name + ': ' + $_.Exception.Message)
    }
    finally {
        if ($tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

# --- 3. Надстройка: меню и интерфейс ----------------------------------------
# Перевод применяем к АКТИВНОМУ pi и запоминаем результат в overlay-state.json.
Write-Host ''
Write-Host '== 3. Надстройка: меню и интерфейс ==' -ForegroundColor Cyan
$overlay = Join-Path $agentDir 'scripts\pi-overlay-sync.mjs'
if (Test-Path -LiteralPath $overlay) {
    & node $overlay --force
    if ($LASTEXITCODE -eq 0) {
        Write-Ok 'надстройка накатана поверх pi'
    }
    else {
        Write-Warn2 ('надстройка не накаталась — запустите вручную: node "' + $overlay + '" --force')
    }
}
else {
    $ru = Join-Path $agentDir 'scripts\pi-ru-commands.mjs'
    if (Test-Path -LiteralPath $ru) {
        & node $ru
        if ($LASTEXITCODE -eq 0) { Write-Ok 'меню по / переведено' }
        else { Write-Warn2 ('русификация не применилась — запустите вручную: node "' + $ru + '"') }
    }
    else {
        Write-Warn2 ('не найден ' + $ru)
    }
}

# --- 4. Расширение веб-поиска ----------------------------------------------
Write-Host ''
Write-Host '== 4. Веб-поиск ==' -ForegroundColor Cyan
$dst = Join-Path $agentDir 'extensions\websearch.ts'
try {
    $tmp = Join-Path $env:TEMP ('pi-websearch-' + [guid]::NewGuid().ToString('N') + '.ts')
    if (-not (Save-RepoFile 'payload/extensions/websearch.ts' $tmp)) { throw 'не удалось скачать файл' }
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

# --- 4b. Расширение браузера (CDP) ------------------------------------------
Write-Host ''
Write-Host '== 4b. Браузер через CDP ==' -ForegroundColor Cyan
$dstCdp = Join-Path $agentDir 'extensions\browser-cdp.ts'
try {
    $tmpCdp = Join-Path $env:TEMP ('pi-browser-cdp-' + [guid]::NewGuid().ToString('N') + '.ts')
    if (-not (Save-RepoFile 'payload/extensions/browser-cdp.ts' $tmpCdp)) { throw 'не удалось скачать файл' }
    if ((Get-Item $tmpCdp).Length -lt 5000) { throw 'файл подозрительно мал' }
    if ((Test-Path $dstCdp) -and ((Get-Sha256 $dstCdp) -eq (Get-Sha256 $tmpCdp))) {
        Write-Ok 'browser-cdp.ts уже актуален'
    } else {
        if (Test-Path $dstCdp) {
            $stampCdp = Get-Date -Format 'yyyyMMdd-HHmmss'
            Copy-Item $dstCdp ($dstCdp + '.bak-' + $stampCdp)
            Write-Note ('старый файл: browser-cdp.ts.bak-' + $stampCdp)
        }
        $dirCdp = Split-Path $dstCdp -Parent
        if (-not (Test-Path $dirCdp)) { New-Item -ItemType Directory -Path $dirCdp -Force | Out-Null }
        Copy-Item $tmpCdp $dstCdp -Force
        Write-Ok 'browser-cdp.ts обновлён'
    }
    Remove-Item $tmpCdp -Force -ErrorAction SilentlyContinue
} catch {
    Write-Warn2 ('не удалось обновить browser-cdp.ts: ' + $_.Exception.Message)
    Write-Note 'оставлен текущий файл'
}

# --- 4c. Оформление интерфейса (ui-pro) -------------------------------------
# Расширение-каталог: три файла кладём в extensions\ui-pro.
Write-Host ''
Write-Host '== 4c. Оформление интерфейса ==' -ForegroundColor Cyan
$uiProFiles = @('index.ts', 'lib.mjs', 'package.json', 'activity.mjs', 'panel.ts')
$uiProDir = Join-Path $agentDir 'extensions\ui-pro'
foreach ($name in $uiProFiles) {
    $tmp = $null
    $target = Join-Path $uiProDir $name
    try {
        $tmp = Join-Path $env:TEMP ('pi-ui-pro-' + [guid]::NewGuid().ToString('N'))
        if (-not (Save-RepoFile ('payload/extensions/ui-pro/' + $name) $tmp)) { throw 'не удалось скачать файл' }
        if ((Get-Item $tmp).Length -lt 200) { throw 'файл подозрительно мал' }
        if ((Test-Path $target) -and ((Get-Sha256 $target) -eq (Get-Sha256 $tmp))) {
            Write-Ok ($name + ' уже актуален')
        } else {
            if (-not (Test-Path $uiProDir)) { New-Item -ItemType Directory -Path $uiProDir -Force | Out-Null }
            Copy-Item $tmp $target -Force
            Write-Ok ($name + ' обновлён')
        }
    } catch {
        Write-Warn2 ('не удалось обновить ui-pro/' + $name + ': ' + $_.Exception.Message)
        Write-Note 'оформление интерфейса осталось прежним'
    } finally {
        if ($tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

# skills-lazy.mjs — раскладка навыков: базовые в контексте, остальные по требованию.
$slTmp = $null
try {
    $slTmp = Join-Path $env:TEMP ('pi-skills-lazy-' + [guid]::NewGuid().ToString('N') + '.mjs')
    $slDst = Join-Path $agentDir 'scripts\skills-lazy.mjs'
    if (-not (Save-RepoFile 'payload/scripts/skills-lazy.mjs' $slTmp)) { throw 'не удалось скачать файл' }
    if ((Test-Path $slDst) -and ((Get-Sha256 $slDst) -eq (Get-Sha256 $slTmp))) {
        Write-Ok 'skills-lazy.mjs уже актуален'
    } else {
        $slDir = Split-Path $slDst -Parent
        if (-not (Test-Path $slDir)) { New-Item -ItemType Directory -Path $slDir -Force | Out-Null }
        Copy-Item $slTmp $slDst -Force
        Write-Ok 'skills-lazy.mjs обновлён'
    }
} catch {
    Write-Warn2 ('не удалось обновить skills-lazy.mjs: ' + $_.Exception.Message)
} finally {
    if ($slTmp) { Remove-Item -LiteralPath $slTmp -Force -ErrorAction SilentlyContinue }
}

# --- 5. Управление компьютером ---------------------------------------------
Write-Host ''
Write-Host '== 5. Управление компьютером ==' -ForegroundColor Cyan
if ($env:OS -ne 'Windows_NT') {
    Write-Ok 'пропущено (только Windows)'
}
else {
    $cuFiles = @(
        @{ Rel = 'payload/extensions/computer-use.ts';   Dir = 'extensions';         Name = 'computer-use.ts' },
        @{ Rel = 'payload/extensions/build-info.ts';     Dir = 'extensions';         Name = 'build-info.ts' },
        @{ Rel = 'payload/scripts/win-uia.ps1';          Dir = 'scripts';            Name = 'win-uia.ps1' },
        @{ Rel = 'payload/scripts/win-uia-hotkey.ps1';   Dir = 'scripts';            Name = 'win-uia-hotkey.ps1' },
        @{ Rel = 'payload/scripts/win-uia-selftest.ps1'; Dir = 'scripts';            Name = 'win-uia-selftest.ps1' },
        @{ Rel = 'payload/skills/computer-use/SKILL.md'; Dir = 'skills/computer-use'; Name = 'SKILL.md' }
    )
    foreach ($f in $cuFiles) {
        $tmp = $null
        $target = Join-Path $agentDir ($f.Dir + '\' + $f.Name)
        try {
            $tmp = Join-Path $env:TEMP ('pi-cu-' + [guid]::NewGuid().ToString('N'))
            if (-not (Save-RepoFile $f.Rel $tmp)) { throw 'не удалось скачать файл' }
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

# --- 6. Копирование пути ---------------------------------------------------
Write-Host ''
Write-Host '== 6. Копирование пути ==' -ForegroundColor Cyan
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
            if (-not (Save-RepoFile ('payload/extras/copy-path/' + $name) (Join-Path $cpTemp $name))) {
                throw ('не удалось скачать ' + $name)
            }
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

# --- 7. Запись версии сборки ------------------------------------------------
# Пишем без BOM: этот файл читает Node, а JSON.parse спотыкается на BOM.
Write-Host ''
Write-Host '== 7. Версия сборки ==' -ForegroundColor Cyan
if ($remoteBuildVersion) {
    try {
        $meta = [ordered]@{
            version     = $remoteBuildVersion
            installedAt = (Get-Date).ToString('o')
            channel     = $Branch
            repository  = $Repo
        }
        $json = ($meta | ConvertTo-Json) + "`n"
        [System.IO.File]::WriteAllText($buildMetaFile, $json, (New-Object System.Text.UTF8Encoding($false)))
        Write-Ok ('записана версия сборки ' + $remoteBuildVersion)
    } catch {
        Write-Warn2 ('не удалось записать версию сборки: ' + $_.Exception.Message)
    }
} else {
    Write-Warn2 'версия не записана — не удалось прочитать её из репозитория'
}

Write-Host ''
Write-Host '  Готово. Перезапустите pi.' -ForegroundColor Green
Write-Host ''
