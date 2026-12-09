#requires -version 5.1
<#
.SYNOPSIS
    Обновление pi и сборки Pi Pharnes DaVinci — вызывается командой "pi update".
.DESCRIPTION
    0) сверяет версию сборки с репозиторием и сообщает, если вышла новая;
    1) ставит новую версию pi (npm install -g {installSpec});
    2) заново применяет русское меню слэш-команд;
    3) обновляет расширение веб-поиска из репозитория сборки;
    4) обновляет движок управления компьютером (расширение, скрипты, навык);
    5) обновляет пункты "Скопировать полный/относительный путь" в меню Проводника;
    6) записывает установленную версию сборки в build-version.json.

    Параметры подставляет сам pi:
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

# --- 2. Русский интерфейс --------------------------------------------------
Write-Host ''
Write-Host '== 2. Русский интерфейс ==' -ForegroundColor Cyan
$ru = Join-Path $agentDir 'scripts\pi-ru-commands.mjs'
if (Test-Path $ru) {
    & node $ru
    if ($LASTEXITCODE -eq 0) {
        Write-Ok 'меню по / переведено'
    } else {
        Write-Warn2 ('русификация меню не применилась — запустите вручную: node "' + $ru + '"')
    }
} else {
    Write-Warn2 ('не найден ' + $ru)
}
$ruUi = Join-Path $agentDir 'scripts\pi-ru-ui.mjs'
if (Test-Path $ruUi) {
    & node $ruUi
    if ($LASTEXITCODE -eq 0) {
        Write-Ok 'интерфейс переведён, в шапке — версия сборки'
    } else {
        Write-Warn2 ('русификация интерфейса не применилась — запустите вручную: node "' + $ruUi + '"')
    }
} else {
    Write-Warn2 ('не найден ' + $ruUi + ' — интерфейс останется английским')
}

# --- 3. Расширение веб-поиска ----------------------------------------------
Write-Host ''
Write-Host '== 3. Веб-поиск ==' -ForegroundColor Cyan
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

# --- 3b. Расширение браузера (CDP) ------------------------------------------
Write-Host ''
Write-Host '== 3b. Браузер через CDP ==' -ForegroundColor Cyan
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

# --- 3c. Оформление интерфейса (ui-pro) -------------------------------------
# Расширение-каталог: три файла кладём в extensions\ui-pro.
Write-Host ''
Write-Host '== 3c. Оформление интерфейса ==' -ForegroundColor Cyan
$uiProFiles = @('index.ts', 'lib.mjs', 'package.json')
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

# --- 4. Управление компьютером ---------------------------------------------
Write-Host ''
Write-Host '== 4. Управление компьютером ==' -ForegroundColor Cyan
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

# --- 6. Запись версии сборки ------------------------------------------------
# Пишем без BOM: этот файл читает Node, а JSON.parse спотыкается на BOM.
Write-Host ''
Write-Host '== 6. Версия сборки ==' -ForegroundColor Cyan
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
