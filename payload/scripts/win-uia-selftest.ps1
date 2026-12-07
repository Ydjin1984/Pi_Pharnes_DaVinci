#requires -version 5.1
<#
    win-uia-selftest.ps1 — самопроверка управления компьютером.

    Запускает движок win-uia.ps1 и прогоняет полный цикл на Калькуляторе:
    список окон → дерево элементов → нажатие кнопки → чтение результата →
    снимок экрана → закрытие программы.

    Калькулятор выбран потому, что проверка ничего не портит: в нём нет
    пользовательских документов, и его всегда можно закрыть.

    Код возврата: 0 — всё работает, 1 — есть ошибки.
#>
[CmdletBinding()]
param(
    [string]$EnginePath = ''
)

$ErrorActionPreference = 'Stop'

if (-not $EnginePath) {
    $candidate = Join-Path $PSScriptRoot 'win-uia.ps1'
    if (Test-Path $candidate) { $EnginePath = $candidate }
    else {
        $candidate = Join-Path $env:USERPROFILE '.pi\agent\scripts\win-uia.ps1'
        if (Test-Path $candidate) { $EnginePath = $candidate }
    }
}

$good = 0
$bad = 0

function Write-Head([string]$t) { Write-Host ('== ' + $t) -ForegroundColor Cyan }
function Write-Pass([string]$t) { Write-Host ('   OK  ' + $t) -ForegroundColor Green; $script:good++ }
function Write-Fail([string]$t) { Write-Host ('   !   ' + $t) -ForegroundColor Red; $script:bad++ }
function Write-Note([string]$t) { Write-Host ('       ' + $t) -ForegroundColor DarkGray }

Write-Host ''
Write-Host '  Pi Pharnes DaVinci — самопроверка управления компьютером' -ForegroundColor Magenta
Write-Host ''

if (-not $EnginePath -or -not (Test-Path $EnginePath)) {
    Write-Fail 'движок win-uia.ps1 не найден'
    Write-Note 'ожидался рядом со скриптом или в ~/.pi/agent/scripts/'
    exit 1
}
Write-Pass ('движок найден: ' + $EnginePath)

# --- запуск движка ----------------------------------------------------------

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = 'powershell.exe'
$psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -STA -File "' + $EnginePath + '"'
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.CreateNoWindow = $true
$psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8

$proc = [System.Diagnostics.Process]::Start($psi)
$script:reqId = 0

function Invoke-Engine([string]$Op, $Params) {
    $script:reqId++
    $payload = [ordered]@{ id = $script:reqId; op = $Op }
    if ($null -ne $Params) {
        foreach ($k in $Params.Keys) { $payload[$k] = $Params[$k] }
    }

    # Пишем байты UTF-8 прямо в поток: StandardInput использует кодировку
    # консоли (на русской Windows это cp866), и кириллица ломается.
    $json = ($payload | ConvertTo-Json -Compress -Depth 6) + "`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $proc.StandardInput.BaseStream.Flush()

    $line = $proc.StandardOutput.ReadLine()
    if ($null -eq $line) { throw 'движок закрыл поток вывода' }
    $msg = $line | ConvertFrom-Json
    if (-not $msg.ok) {
        throw ('[' + $msg.error.code + '] ' + $msg.error.message)
    }
    return $msg.result
}

try {
    # 1. Связь
    Write-Head 'Связь с движком'
    $ping = Invoke-Engine 'ping' $null
    Write-Pass ('PowerShell ' + $ping.powershell + ', процесс ' + $ping.pid)

    # 2. Возможности
    $state = Invoke-Engine 'state' $null
    if ($state.capability.uia) { Write-Pass 'UI Automation доступен' } else { Write-Fail 'UI Automation недоступен' }
    if ($state.capability.printwindow) { Write-Pass 'захват фона окна (PrintWindow) доступен' } else { Write-Fail 'PrintWindow недоступен' }
    Write-Pass ('открытых окон сейчас: ' + $state.windows)

    # 3. Список окон
    Write-Head 'Список окон'
    $wins = Invoke-Engine 'windows' $null
    if ($wins.count -gt 0) { Write-Pass ('получено окон: ' + $wins.count) }
    else { Write-Fail 'не удалось получить список окон' }

    # 4. Запуск Калькулятора
    Write-Head 'Запуск программы'
    $launch = Invoke-Engine 'app' ([ordered]@{ action = 'launch'; target = 'calc' })
    if ($launch.launched) { Write-Pass 'Калькулятор запущен' } else { Write-Fail 'не удалось запустить Калькулятор' }
    Start-Sleep -Milliseconds 1500

    # 5. Дерево элементов
    Write-Head 'Дерево элементов'
    $snap = $null
    $attempts = 0
    while ($attempts -lt 12 -and $null -eq $snap) {
        try { $snap = Invoke-Engine 'snapshot' ([ordered]@{ window = 'Калькулятор'; max_nodes = 80 }) } catch { Start-Sleep -Milliseconds 400 }
        $attempts++
    }
    if ($null -eq $snap) { throw 'окно Калькулятора не появилось' }
    Write-Pass ('режим обхода: ' + $snap.mode + ', элементов: ' + $snap.shown + ' из ' + $snap.nodes)

    # 6. Поиск кнопки
    Write-Head 'Поиск элемента'
    $found = Invoke-Engine 'find' ([ordered]@{ window = 'Калькулятор'; text = 'емь' })
    if ($found.count -gt 0) {
        Write-Pass ('найдено элементов: ' + $found.count + ' — например «' + $found.hits[0].name + '»')
    } else {
        Write-Fail 'кнопка «Семь» не найдена'
    }

    # 7. Нажатие по паттерну (мышь не двигается)
    Write-Head 'Нажатие кнопки'
    $click = Invoke-Engine 'click' ([ordered]@{ window = 'Калькулятор'; name = 'Семь' })
    Write-Pass ('нажато «Семь» через ' + $click.how)
    [void](Invoke-Engine 'click' ([ordered]@{ window = 'Калькулятор'; name = 'Семь' }))

    # 8. Чтение результата
    Write-Head 'Чтение результата'
    Start-Sleep -Milliseconds 300
    $read = Invoke-Engine 'read' ([ordered]@{ window = 'Калькулятор'; max_nodes = 30 })
    if ($read.text -match '77') {
        Write-Pass 'на дисплее 77 — нажатия и чтение работают'
    } else {
        Write-Fail ('на дисплее не 77. Прочитано: ' + ($read.lines -join ' | '))
    }

    # 9. Распознавание текста
    Write-Head 'Распознавание текста'
    if ($state.capability.ocr) {
        $ocr = Invoke-Engine 'ocr' ([ordered]@{ window = 'Калькулятор'; max_words = 60 })
        if ($ocr.words -gt 0) {
            Write-Pass ('распознано слов: ' + $ocr.words + ', движок: ' + $ocr.engine + ', захват: ' + $ocr.capture)
            Write-Note 'у Калькулятора разреженные одиночные цифры — худший случай для OCR; текст и подписи читаются'
        } else {
            Write-Fail 'распознавание не вернуло ни одного слова'
        }
    } else {
        Write-Fail 'в системе нет языкового пакета OCR (Параметры → Время и язык → Язык)'
    }

    # 10. Маскировка паролей
    Write-Head 'Маскировка паролей'
    $formScript = @'
Add-Type -AssemblyName System.Windows.Forms
$f = New-Object System.Windows.Forms.Form
$f.Text = "PiSelfTestPassword"
$f.Width = 460
$f.Height = 180
$f.StartPosition = 'Manual'
$f.Left = 100
$f.Top = 100
$l = New-Object System.Windows.Forms.Label
$l.Text = "Пароль:"
$l.Left = 20
$l.Top = 20
$l.Width = 90
$t = New-Object System.Windows.Forms.TextBox
$t.Left = 110
$t.Top = 18
$t.Width = 280
$t.UseSystemPasswordChar = $true
$t.Text = "ТестПароль123"
$f.Controls.Add($l)
$f.Controls.Add($t)
[System.Windows.Forms.Application]::Run($f)
'@
    $formPath = Join-Path $env:TEMP ('pi-selftest-pw-' + [guid]::NewGuid().ToString('N') + '.ps1')
    [System.IO.File]::WriteAllText($formPath, $formScript, (New-Object System.Text.UTF8Encoding($true)))
    $formProc = Start-Process -FilePath 'powershell.exe' -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', $formPath -PassThru
    try {
        Start-Sleep -Milliseconds 1800
        $pwSnap = Invoke-Engine 'snapshot' ([ordered]@{ window = 'PiSelfTestPassword'; max_nodes = 40; interactive_only = $false })
        $pwJson = ($pwSnap | ConvertTo-Json -Depth 8 -Compress)
        $masked = @($pwSnap.elements | Where-Object { $_.password })
        if ($pwJson -match 'ТестПароль123') {
            Write-Fail 'пароль попал в выдачу снимка — утечка'
        } elseif ($masked.Count -gt 0) {
            Write-Pass ('поле пароля скрыто: ' + $masked[0].eid + ' -> «' + $masked[0].name + '»')
        } else {
            Write-Fail 'поле пароля не найдено или не замаскировано'
        }
    } finally {
        try { if (-not $formProc.HasExited) { $formProc.Kill() } } catch { }
        Remove-Item -LiteralPath $formPath -Force -ErrorAction SilentlyContinue
    }

    # 11. Снимок экрана
    Write-Head 'Снимок экрана'
    $shot = Invoke-Engine 'screenshot' ([ordered]@{ window = 'Калькулятор'; annotate = $true; max_width = 600 })
    if ($shot.bytes -gt 1000 -and $shot.image.Length -gt 1000) {
        Write-Pass ('картинка ' + $shot.width + 'x' + $shot.height + ', ' + [int]($shot.bytes / 1024) + ' КБ, нарисовано подписей: ' + $shot.annotated)
    } else {
        Write-Fail 'снимок экрана пустой'
    }

    # 10. Ожидание стабильности
    Write-Head 'Ожидание интерфейса'
    $wait = Invoke-Engine 'wait' ([ordered]@{ window = 'Калькулятор'; until = 'idle'; timeout_ms = 4000 })
    Write-Pass ('интерфейс стабилен за ' + $wait.ms + ' мс')

    # 11. Закрытие
    Write-Head 'Закрытие программы'
    $null = Invoke-Engine 'app' ([ordered]@{ action = 'close'; window = 'Калькулятор' })
    Write-Pass 'Калькулятор закрыт'
}
catch {
    Write-Fail $_.Exception.Message
}
finally {
    try { $proc.StandardInput.Close() } catch { }
    try { if (-not $proc.HasExited) { $proc.Kill() } } catch { }
}

Write-Host ''
if ($bad -eq 0) {
    Write-Host ('  Всё работает. Проверок пройдено: ' + $good) -ForegroundColor Green
    exit 0
} else {
    Write-Host ('  Проверок пройдено: ' + $good + ', ошибок: ' + $bad) -ForegroundColor Red
    Write-Host '  Что делать: pi update --force, затем повторить проверку.' -ForegroundColor DarkGray
    exit 1
}
