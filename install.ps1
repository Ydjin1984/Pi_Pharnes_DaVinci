#requires -version 5.1
<#
.SYNOPSIS
    Pi Pharnes DaVinci — установка pi с русским меню, веб-поиском, Context7 и управлением компьютером.
.DESCRIPTION
    Ставит pi (npm), копирует расширения web_search/web_fetch и computer_*
    (управление компьютером через UI Automation), инструменты сборки в ~/.pi/agent,
    настраивает MCP-сервер context7 и команду "pi update",
    затем применяет перевод меню слэш-команд на русский.
.PARAMETER SourceDir
    Каталог с исходниками (там, где лежат payload/ и install.ps1). Если не задан —
    скрипт ищет файлы рядом с собой, а если их нет — скачивает архив с GitHub.
.PARAMETER Force
    Переустановить pi и перезаписать расширение без бэкапа.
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

Write-Host ''
Write-Host '  Pi Pharnes DaVinci' -ForegroundColor Magenta
Write-Host '  pi + веб-поиск + Context7 + управление компьютером + русское меню' -ForegroundColor DarkGray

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
    Write-Dry 'скопировать pi-ru-commands.mjs, pi-ru-ui.mjs, ru-ui.json, pi-self-update.ps1, check-integrity.mjs, win-uia.ps1, win-uia-hotkey.ps1 и win-uia-selftest.ps1 в ~/.pi/agent/scripts/'
    if (-not $NoComputerUse -and $env:OS -eq 'Windows_NT') {
        Write-Dry 'скопировать навык computer-use в ~/.pi/agent/skills/computer-use/'
    }
    Write-Step 6 'Конфигурация'
    if ($src) { Write-Dry ("node " + (Join-Path $src 'payload\scripts\pi-configure.mjs') + " --templates " + (Join-Path $src 'payload\config')) }
    else      { Write-Dry 'node payload/scripts/pi-configure.mjs --templates payload/config' }
    Write-Step 7 'Русский интерфейс'
    Write-Dry 'node ~/.pi/agent/scripts/pi-ru-commands.mjs && node ~/.pi/agent/scripts/pi-ru-ui.mjs'
    Write-Step 8 'Копирование пути в меню Проводника'
    if ($src) { Write-Dry ("powershell -File " + (Join-Path $src 'payload\extras\copy-path\install-copy-path.ps1')) }
    else      { Write-Dry 'install-copy-path.ps1 из архива GitHub' }
    Write-Note 'пункты меню пишутся в HKCU, права администратора не нужны'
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
$uiProFiles = @('index.ts', 'lib.mjs', 'package.json')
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
        if (Test-Path $uiProDst) {
            $uiStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            Copy-Item $uiProDst ($uiProDst + '.bak-' + $uiStamp) -Recurse -Force
            Write-Note ('старый каталог: ui-pro.bak-' + $uiStamp)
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
    @{ Name = 'pi-ru-commands.mjs'; Src = 'payload\scripts\pi-ru-commands.mjs' },
    @{ Name = 'pi-ru-ui.mjs'; Src = 'payload\scripts\pi-ru-ui.mjs' },
    @{ Name = 'ru-ui.json'; Src = 'payload\scripts\ru-ui.json' },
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

# --- 7. Русский интерфейс --------------------------------------------------
Write-Step 7 'Русский интерфейс'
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
try {
    $finalVersion = ((& pi --version) 2>$null | Out-String).Trim()
    if ($finalVersion) { Write-Ok "pi $finalVersion" } else { Write-Warn2 'pi не отвечает на --version' }
} catch {
    Write-Warn2 'не удалось запустить pi — откройте новый терминал'
}

# Целостность пакета: npm пишет файлы пофайлово и при обрыве оставляет бандл
# со ссылкой на недописанный чанк ("Cannot find module ./runtime-...js").
$integrity = Join-Path $scriptsDir 'check-integrity.mjs'
if (Test-Path $integrity) { & node $integrity }

Write-Host ''
Write-Host '  Готово!' -ForegroundColor Green
Write-Host '  Запустите: pi' -ForegroundColor White
Write-Host '  В pi нажмите "/" — меню на русском.' -ForegroundColor DarkGray
Write-Host '  Обновление: pi update  (или pi update --force)' -ForegroundColor DarkGray
if (-not $NoCopyPath -and $env:OS -eq 'Windows_NT') {
    Write-Host '  ПКМ по файлу — "Скопировать полный путь" и "Скопировать относительный путь".' -ForegroundColor DarkGray
}
if (-not $NoComputerUse -and $env:OS -eq 'Windows_NT') {
    Write-Host '  Управление компьютером: спросите "какие окна открыты?" — агент увидит окна и их элементы.' -ForegroundColor DarkGray
    Write-Host '  Забрать управление в любой момент: Ctrl+Alt+Shift+Backspace (или /computer revoke).' -ForegroundColor DarkGray
}
Write-Host ''
