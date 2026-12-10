# tests/install/node-windows.ps1 — живая проверка автоустановки Node (Windows).
#
# Установщик должен доводить чистую машину до рабочего pi: если Node нет или он
# старее 22.19, Node 22 LTS скачивается с nodejs.org в %LOCALAPPDATA%\pi\node.
# Тест качает ~30 МБ, поэтому запускается только с PI_TEST_NODE_INSTALL=1.
#
# Запуск: powershell -ExecutionPolicy Bypass -File tests/install/node-windows.ps1
$ErrorActionPreference = 'Stop'

if ($env:PI_TEST_NODE_INSTALL -ne '1') {
    Write-Host '  SKIP живая установка Node (нужен PI_TEST_NODE_INSTALL=1 — качает ~30 МБ)'
    exit 0
}

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$installer = Join-Path $root 'install.ps1'
$text = [System.IO.File]::ReadAllText($installer, [System.Text.Encoding]::UTF8)

$startMark = '# >>> pi-node-functions >>>'
$endMark = '# <<< pi-node-functions <<<'
$start = $text.IndexOf($startMark)
$end = $text.IndexOf($endMark)
if ($start -lt 0 -or $end -lt 0 -or $end -le $start) {
    Write-Host '  FAIL не найдены маркеры pi-node-functions в install.ps1'
    exit 1
}
$block = $text.Substring($start + $startMark.Length, $end - $start - $startMark.Length)

$work = Join-Path $env:TEMP ('pi-node-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null
$oldNodeHome = $env:PI_NODE_HOME
$env:PI_NODE_HOME = Join-Path $work 'node'

# Заглушки для функций вывода, которые определяет сам установщик.
function Write-Note([string]$Text) { Write-Host ('       ' + $Text) }
function Write-Warn2([string]$Text) { Write-Host ('   !   ' + $Text) }

try {
    Invoke-Expression $block

    if (-not (Install-NodeRuntime)) {
        Write-Host '  FAIL Install-NodeRuntime вернул false'
        exit 1
    }
    Write-Host '  OK   Node скачан и распакован'

    $nodeExe = Join-Path $env:PI_NODE_HOME 'node.exe'
    if (-not (Test-Path -LiteralPath $nodeExe)) {
        Write-Host ('  FAIL нет ' + $nodeExe)
        exit 1
    }
    Write-Host '  OK   Node лежит в PI_NODE_HOME'

    $version = (& $nodeExe --version 2>$null | Out-String).Trim()
    if (-not (Test-NodeVersionOk $version)) {
        Write-Host ('  FAIL версия Node ' + $version + ' старее 22.19')
        exit 1
    }
    Write-Host ('  OK   версия Node: ' + $version)
}
finally {
    $env:PI_NODE_HOME = $oldNodeHome
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host '  Все проверки пройдены'
