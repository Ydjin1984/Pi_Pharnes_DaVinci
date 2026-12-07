#requires -version 5.1
<#
    win-uia.ps1 — движок управления компьютером для Pi Pharnes DaVinci.

    Работает как долгоживущий процесс: читает по одной JSON-строке из stdin,
    отвечает одной JSON-строкой в stdout. Так один и тот же экземпляр держит
    дерево UI Automation между шагами агента — иначе каждый клик стоил бы
    300–400 мс на запуск PowerShell.

    Запрос:  {"id":1,"op":"snapshot","window":"w1","max_nodes":120}
    Ответ:   {"id":1,"ok":true,"result":{...}}
             {"id":1,"ok":false,"error":{"code":"...","message":"..."}}

    Три способа увидеть интерфейс, от точного к грубому:
      1. Дерево UI Automation — кнопки, поля, списки, меню, вкладки, таблицы.
      2. Сетка точек (FromPoint) — для приложений, которые держат содержимое
         в отдельном провайдере доступности (WinUI3, XAML-острова, часть UWP).
         Дерево у них пустое, но по точке элемент отдаётся нормально.
      3. Снимок экрана — когда не работает ни то, ни другое (игры, Citrix).

    Действия тоже упорядочены по надёжности:
      паттерны UIA (Invoke/Value/Toggle/Select) → клик по координатам →
      сочетания клавиш.
#>
[CmdletBinding()]
param(
    [string]$LogPath = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing

Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public class W32 {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);

    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc p, IntPtr l);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint f);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, UIntPtr e);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr e);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X, Y; }
}
'@

# --- ввод/вывод: UTF-8 без BOM, строки разделены \n -------------------------

$script:In = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), (New-Object System.Text.UTF8Encoding($false)))
$script:Out = New-Object System.IO.StreamWriter([Console]::OpenStandardOutput(), (New-Object System.Text.UTF8Encoding($false)))
$script:Out.AutoFlush = $true

[void][W32]::SetProcessDPIAware()

# --- состояние между запросами ---------------------------------------------

$script:Windows = @{}          # w1 -> @{ hwnd; title; process; ... }
$script:WinElements = @{}      # hwnd -> @{ e1 -> @{ path; rid; aid; name; type; rect; from } }
$script:LogPath = $LogPath
$script:StartTime = Get-Date

# Подпись последнего текстового элемента для каждого родителя — нужна, чтобы
# понять, что поле ввода справа от «Пароль:» является полем пароля.
$script:LabelByParent = @{}

# Распознавание текста грузится лениво: если им не пользуются, WinRT не трогаем.
$script:OcrTried = $false
$script:OcrEngine = $null
$script:OcrAsTask = $null

function Write-Log([string]$Op, [bool]$Ok, [int]$Ms, [string]$Note) {
    if (-not $script:LogPath) { return }
    try {
        $rec = [ordered]@{ t = (Get-Date).ToString('o'); op = $Op; ok = $Ok; ms = $Ms; note = $Note }
        Add-Content -Path $script:LogPath -Value ($rec | ConvertTo-Json -Compress) -Encoding UTF8
    } catch { }
}

function Write-Resp($Id, $Payload) {
    $Payload.id = $Id
    $script:Out.WriteLine(($Payload | ConvertTo-Json -Depth 10 -Compress))
}

function Fail([string]$Code, [string]$Message) {
    throw (New-Object System.Exception ("[" + $Code + "] " + $Message))
}

function Get-ErrCode([string]$Message) {
    if ($Message -match '^\[([A-Z_]+)\]') { return $Matches[1] }
    return 'INTERNAL'
}

# --- окна -------------------------------------------------------------------

function Get-TopWindows {
    $found = New-Object System.Collections.ArrayList
    $fg = [W32]::GetForegroundWindow()

    $callback = [W32+EnumProc] {
        param([IntPtr]$hwnd, [IntPtr]$lparam)

        if (-not [W32]::IsWindowVisible($hwnd)) { return $true }

        $sb = New-Object System.Text.StringBuilder 1024
        [void][W32]::GetWindowTextW($hwnd, $sb, 1024)
        $title = $sb.ToString()
        if ([string]::IsNullOrWhiteSpace($title)) { return $true }

        $cb = New-Object System.Text.StringBuilder 512
        [void][W32]::GetClassNameW($hwnd, $cb, 512)

        [uint32]$procId = 0
        [void][W32]::GetWindowThreadProcessId($hwnd, [ref]$procId)

        $name = '?'
        try { $name = (Get-Process -Id $procId -ErrorAction Stop).ProcessName } catch { }

        $r = New-Object W32+RECT
        [void][W32]::GetWindowRect($hwnd, [ref]$r)

        [void]$found.Add([pscustomobject]@{
            hwnd       = [int64]$hwnd.ToInt64()
            title      = $title
            cls        = $cb.ToString()
            process    = $name
            pid        = [int]$procId
            left       = $r.Left
            top        = $r.Top
            width      = ($r.Right - $r.Left)
            height     = ($r.Bottom - $r.Top)
            minimized  = [W32]::IsIconic($hwnd)
            maximized  = [W32]::IsZoomed($hwnd)
            foreground = ($hwnd -eq $fg)
        })
        return $true
    }

    [void][W32]::EnumWindows($callback, [IntPtr]::Zero)
    return $found
}

function Update-WindowList {
    $list = Get-TopWindows
    $map = @{}
    $arr = New-Object System.Collections.ArrayList
    $n = 0
    foreach ($w in $list) {
        $n++
        $id = 'w' + $n
        $w | Add-Member -NotePropertyName id -NotePropertyValue $id
        $map[$id] = $w
        [void]$arr.Add($w)
    }
    $script:Windows = $map
    return $arr
}

function Resolve-Window($Spec) {
    if ($null -eq $Spec -or "$Spec".Trim() -eq '') {
        $fg = [W32]::GetForegroundWindow()
        if ($script:Windows.Count -eq 0) { [void](Update-WindowList) }
        foreach ($k in $script:Windows.Keys) {
            if ($script:Windows[$k].hwnd -eq [int64]$fg.ToInt64()) { return $script:Windows[$k] }
        }
        [void](Update-WindowList)
        foreach ($k in $script:Windows.Keys) {
            if ($script:Windows[$k].hwnd -eq [int64]$fg.ToInt64()) { return $script:Windows[$k] }
        }
        Fail 'NO_WINDOW' 'не удалось определить активное окно — укажите window'
    }

    $s = "$Spec".Trim()

    if ($s -match '^w\d+$') {
        if (-not $script:Windows.ContainsKey($s)) { [void](Update-WindowList) }
        if ($script:Windows.ContainsKey($s)) { return $script:Windows[$s] }
        Fail 'WINDOW_CLOSED' ("окно " + $s + " больше не открыто — запросите список окон заново")
    }

    if ($s -match '^\d+$') {
        $h = [IntPtr][int64]$s
        if (-not [W32]::IsWindow($h)) { Fail 'WINDOW_CLOSED' ("окно с handle " + $s + " закрыто") }
        $all = Update-WindowList
        foreach ($w in $all) { if ($w.hwnd -eq [int64]$s) { return $w } }
        return [pscustomobject]@{ id = 'h' + $s; hwnd = [int64]$s; title = ''; cls = ''; process = ''; pid = 0; left = 0; top = 0; width = 0; height = 0; minimized = $false; maximized = $false; foreground = $false }
    }

    $all = Update-WindowList
    $needle = $s.ToLower()
    $exact = $null
    $partial = $null
    foreach ($w in $all) {
        if ($w.title.ToLower().Contains($needle) -or $w.process.ToLower() -eq $needle) {
            if ($w.title.ToLower() -eq $needle) { $exact = $w; break }
            if ($null -eq $partial -and -not $w.minimized) { $partial = $w }
        }
    }
    if ($exact) { return $exact }
    if ($partial) { return $partial }
    Fail 'NO_WINDOW' ("окно не найдено по запросу '" + $s + "'")
}

# --- описание элементов -----------------------------------------------------

function Get-ShortType($ct) {
    try { return $ct.ProgrammaticName.Replace('ControlType.', '') } catch { return 'Unknown' }
}

# Действия выводим из типа контрола, а если тип неинформативен (Pane/Unknown) —
# из класса Win32. У нового Блокнота поле ввода приходит как Pane с классом Edit:
# без второй проверки агент решил бы, что в него нельзя писать.
function Get-InferredActions([string]$Type, [string]$Class) {
    switch ($Type) {
        'Button' { return @('invoke') }
        'SplitButton' { return @('invoke', 'expand') }
        'Hyperlink' { return @('invoke') }
        'CheckBox' { return @('toggle') }
        'RadioButton' { return @('select') }
        'MenuItem' { return @('invoke', 'select') }
        'TabItem' { return @('select') }
        'ListItem' { return @('select') }
        'TreeItem' { return @('select', 'expand') }
        'DataItem' { return @('select') }
        'Edit' { return @('value', 'text') }
        'Document' { return @('value', 'text') }
        'ComboBox' { return @('expand', 'value') }
        'Slider' { return @('range') }
        'Spinner' { return @('range') }
        'ScrollBar' { return @('scroll') }
    }

    $c = "$Class".ToLower()
    if ($c -match 'richedit|edit|textbox') { return @('value', 'text') }
    if ($c -match 'trackbar|slider') { return @('range') }
    if ($c -match 'combobox') { return @('expand', 'value') }
    if ($c -match 'treeview') { return @('select', 'expand') }
    if ($c -match 'listview|listbox') { return @('select') }
    if ($c -match 'tabctrl|sysTab') { return @('select') }
    if ($c -match 'button|btn') { return @('invoke') }
    if ($c -match 'statusbar|toolbar|msctls_') { return @() }
    return @()
}

# Признаки поля, содержимое которого нельзя показывать модели.
# IsPassword выставляют не все приложения: классический WinForms-TextBox с
# UseSystemPasswordChar отдаёт пароль обычным Name, а IsPassword = false.
function Test-IsSecretLabel([string]$Text) {
    if (-not $Text) { return $false }
    return ($Text -match '(?i)парол|passw|\bpwd\b|\bпин\b|\bpin\b|секрет|secret|\btoken\b|токен|ключ доступа|api[- ]?key')
}

function Test-IsEditLike($Rec) {
    if ($Rec.type -eq 'Edit' -or $Rec.type -eq 'Document') { return $true }
    if ($Rec.actions -contains 'value') { return $true }
    $c = "$($Rec.cls)".ToLower()
    return ($c -match 'edit|textbox|richedit')
}

function Set-SecretMask($Rec) {
    $Rec.password = $true
    $Rec.name = '***'
    $Rec.value = '***'
    return $Rec
}

function Format-ElementLine($rec) {
    $indent = ('  ' * [int]$rec.level)
    $line = $indent + $rec.eid + ' ' + $rec.type + ' "' + $rec.name + '"'
    if ($rec.aid) { $line = $line + ' #' + $rec.aid }
    if ($rec.cls -and ($rec.type -eq 'Pane' -or $rec.type -eq 'Unknown')) { $line = $line + ' [' + $rec.cls + ']' }
    if ($null -ne $rec.value -and '' -ne "$($rec.value)") { $line = $line + ' = ' + $rec.value }
    if ($rec.checked) { $line = $line + ' (отмечен)' }
    if ($rec.expanded) { $line = $line + ' (раскрыт)' }
    if (-not $rec.enabled) { $line = $line + ' (недоступен)' }
    if ($rec.offscreen) { $line = $line + ' (вне экрана)' }
    return $line
}

function New-ElementRecord($el, [int]$Level, [string]$Eid, [string]$Path, [string]$From) {
    $c = $el.Current
    $type = Get-ShortType $c.ControlType
    $name = "$($c.Name)"
    $aid = "$($c.AutomationId)"
    $cls = "$($c.ClassName)"

    $rect = @(0, 0, 0, 0)
    try {
        $r = $c.BoundingRectangle
        if (-not [double]::IsInfinity($r.Width) -and -not [double]::IsInfinity($r.Height)) {
            $rect = @([int]$r.Left, [int]$r.Top, [int]$r.Width, [int]$r.Height)
        }
    } catch { }

    $isPassword = $false
    try { $isPassword = [bool]$c.IsPassword } catch { }
    # Поле, целиком состоящее из точек-маркеров, тоже скрываем: так выглядят
    # пароли в приложениях, которые не выставляют IsPassword.
    if (-not $isPassword -and $name -match '^[\u2022\u25CF\u25CB\*\u00B7]+$') { $isPassword = $true }

    # @(...) обязателен: PowerShell разворачивает одноэлементный массив и
    # превращает "нет действий" в $null, а $null в JSON становится {} вместо [].
    $actions = @(Get-InferredActions $type $cls)

    $value = $null
    if (-not $isPassword -and ($actions -contains 'value')) {
        try {
            $obj = $null
            if ($el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$obj)) {
                $value = "$($obj.Current.Value)"
                if ($value.Length -gt 120) { $value = $value.Substring(0, 120) + '…' }
            }
        } catch { }
    }
    if ($isPassword) { $value = '***' }

    $checked = $false
    if ($type -eq 'CheckBox' -or $type -eq 'RadioButton') {
        try {
            $obj = $null
            if ($el.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$obj)) {
                $checked = ("$($obj.Current.ToggleState)" -eq 'On')
            }
        } catch { }
    }

    $expanded = $false
    if ($type -eq 'MenuItem' -or $type -eq 'ComboBox' -or $type -eq 'TreeItem') {
        try {
            $obj = $null
            if ($el.TryGetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$obj)) {
                $expanded = ("$($obj.Current.ExpandCollapseState)" -eq 'Expanded')
            }
        } catch { }
    }

    $rid = ''
    try { $rid = ($el.GetRuntimeId() -join '.') } catch { }

    $displayName = $name
    if ($displayName.Length -gt 80) { $displayName = $displayName.Substring(0, 80) + '…' }
    if ($isPassword) {
        # В WinForms пароль лежит именно в Name, поэтому маскируем и его.
        $displayName = '***'
        $value = '***'
    }

    $rec = [pscustomobject]@{
        eid       = $Eid
        type      = $type
        name      = $displayName
        aid       = $aid
        cls       = $cls
        level     = $Level
        rect      = $rect
        enabled   = [bool]$c.IsEnabled
        offscreen = [bool]$c.IsOffscreen
        password  = $isPassword
        value     = $value
        checked   = $checked
        expanded  = $expanded
        actions   = $actions
    }

    $store = [pscustomobject]@{
        path = $Path
        rid  = $rid
        aid  = $aid
        name = $name
        type = $type
        cls  = $cls
        rect = $rect
        from = $From
    }

    return @{ Record = $rec; Store = $store }
}

# --- два способа собрать элементы окна --------------------------------------

function Get-WindowRoot([IntPtr]$Hwnd) {
    $el = $null
    try { $el = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd) } catch { }
    if ($null -eq $el) { Fail 'WINDOW_CLOSED' 'окно не отвечает на запросы UI Automation' }
    return $el
}

function Get-TreeElements($Root, [int]$MaxNodes, [bool]$InteractiveOnly, [int]$MaxDepth) {
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue([pscustomobject]@{ El = $Root; Depth = 0; Path = '' })
    $elements = New-Object System.Collections.ArrayList
    $store = @{}
    $lines = New-Object System.Collections.ArrayList
    $visited = 0
    $shown = 0
    $truncated = $false
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    while ($queue.Count -gt 0) {
        $node = $queue.Dequeue()
        $visited++
        $eid = 'e' + $visited

        $pack = $null
        try { $pack = New-ElementRecord $node.El $node.Depth $eid $node.Path 'tree' } catch { }
        if ($null -ne $pack) {
            $rec = $pack.Record

            # Защита от утечки пароля. IsPassword выставляют не все приложения,
            # поэтому смотрим на подпись поля слева: если предыдущий элемент того
            # же уровня назывался «Пароль», содержимое маскируем.
            $parentPath = ''
            if ($node.Path -match '^(.*)\.[^.]+$') { $parentPath = $Matches[1] }
            $label = ''
            if ($script:LabelByParent.ContainsKey($parentPath)) { $label = $script:LabelByParent[$parentPath] }

            if (-not $rec.password) {
                if ($rec.name -match '^[\u2022\u25CF\u25CB\*\u00B7]+$') {
                    $rec = Set-SecretMask $rec
                } elseif ((Test-IsEditLike $rec) -and (Test-IsSecretLabel $label)) {
                    $rec = Set-SecretMask $rec
                }
            }

            if (-not (Test-IsEditLike $rec) -and -not $rec.password -and $rec.name -ne '') {
                $script:LabelByParent[$parentPath] = $rec.name
            }

            $keep = $true
            if ($InteractiveOnly) {
                $hasActions = ($rec.actions.Count -gt 0)
                $isNamedContainer = ($rec.level -le 2 -and $rec.name -ne '')
                $isUsefulText = ($rec.type -eq 'Text' -and $rec.name -ne '' -and $rec.level -le 6)
                $keep = ($hasActions -or $isNamedContainer -or $isUsefulText)
            }
            if ($keep -and ($rec.name -ne '' -or $rec.actions.Count -gt 0)) {
                if ($shown -lt $MaxNodes) {
                    [void]$elements.Add($rec)
                    [void]$lines.Add((Format-ElementLine $rec))
                    $store[$eid] = $pack.Store
                    $shown++
                } else { $truncated = $true }
            }
        }

        if ($node.Depth -lt $MaxDepth) {
            try {
                $child = $walker.GetFirstChild($node.El)
                $idx = 0
                while ($null -ne $child) {
                    $cp = if ($node.Path -eq '') { "$idx" } else { $node.Path + '.' + $idx }
                    $queue.Enqueue([pscustomobject]@{ El = $child; Depth = ($node.Depth + 1); Path = $cp })
                    $child = $walker.GetNextSibling($child)
                    $idx++
                    if ($idx -gt 5000) { break }
                }
            } catch { }
        }

        if ($sw.ElapsedMilliseconds -gt 4000) { $truncated = $true; $queue.Clear() }
    }

    return @{ Elements = $elements; Store = $store; Lines = $lines; Visited = $visited; Truncated = $truncated }
}

# Опрос сеткой точек: единственный способ увидеть содержимое WinUI3/XAML-приложений,
# у которых дерево верхнего окна пустое, а элементы по точке отдаются нормально.
function Get-PointElements([IntPtr]$Hwnd, [int]$MaxNodes) {
    $r = New-Object W32+RECT
    [void][W32]::GetWindowRect($Hwnd, [ref]$r)
    $w = $r.Right - $r.Left
    $h = $r.Bottom - $r.Top
    if ($w -le 0 -or $h -le 0) { return $null }

    $step = 70
    $byWidth = [int]($w / 14)
    if ($byWidth -lt 70) { $step = $byWidth }
    if ($step -lt 28) { $step = 28 }

    $elements = New-Object System.Collections.ArrayList
    $store = @{}
    $lines = New-Object System.Collections.ArrayList
    $seen = @{}
    $calls = 0
    $idx = 0

    for ($y = $r.Top + 8; $y -lt $r.Bottom; $y += $step) {
        for ($x = $r.Left + 8; $x -lt $r.Right; $x += $step) {
            $calls++
            if ($calls -gt 900) { break }
            $el = $null
            try { $el = [System.Windows.Automation.AutomationElement]::FromPoint((New-Object System.Windows.Point($x, $y))) } catch { }
            if ($null -eq $el) { continue }

            $rid = ''
            try { $rid = ($el.GetRuntimeId() -join '.') } catch { }
            if ($rid -eq '') { continue }
            if ($seen.ContainsKey($rid)) { continue }
            $seen[$rid] = $true

            $idx++
            $eid = 'e' + $idx
            $pack = $null
            try { $pack = New-ElementRecord $el 0 $eid '' 'point' } catch { }
            if ($null -eq $pack) { continue }
            $rec = $pack.Record
            if ($rec.name -eq '' -and $rec.actions.Count -eq 0) { continue }

            [void]$elements.Add($rec)
            [void]$lines.Add((Format-ElementLine $rec))
            $store[$eid] = $pack.Store
            if ($elements.Count -ge $MaxNodes) { break }
        }
        if ($calls -gt 900 -or $elements.Count -ge $MaxNodes) { break }
    }

    return @{ Elements = $elements; Store = $store; Lines = $lines; Calls = $calls }
}

# Собирает элементы окна: сначала дерево, при пустом дереве — сетку точек.
function Get-WindowElements($Win, [int]$MaxNodes, [bool]$InteractiveOnly, [int]$MaxDepth) {
    $hwnd = [IntPtr][int64]$Win.hwnd
    $root = Get-WindowRoot $hwnd
    $script:LabelByParent = @{}

    $tree = Get-TreeElements $root $MaxNodes $InteractiveOnly $MaxDepth
    $actionable = 0
    foreach ($e in $tree.Elements) { if ($e.actions.Count -gt 0) { $actionable++ } }

    $mode = 'tree'
    $elements = $tree.Elements
    $store = $tree.Store
    $lines = $tree.Lines

    if ($tree.Visited -le 3 -or $actionable -eq 0) {
        $points = Get-PointElements $hwnd $MaxNodes
        if ($null -ne $points -and $points.Elements.Count -gt $tree.Elements.Count) {
            $mode = 'points'
            $elements = $points.Elements
            $store = $points.Store
            $lines = $points.Lines
        }
    }

    # Совсем пусто (игра, Citrix, саморисованный интерфейс) — распознаём текст
    # с картинки. Дороже (~100-400 мс), поэтому только как последний шаг.
    # Порог «<= 1»: у окна без содержимого в дереве остаётся только оно само.
    $ocrText = ''
    if ($elements.Count -le 1) {
        $ocr = Get-OcrElements $Win $MaxNodes 1
        if ($null -ne $ocr -and $ocr.Elements.Count -gt 0) {
            $mode = 'ocr'
            foreach ($rec in $ocr.Elements) { [void]$elements.Add($rec) }
            foreach ($k in $ocr.Store.Keys) { $store[$k] = $ocr.Store[$k] }
            foreach ($ln in $ocr.Lines) { [void]$lines.Add($ln) }
            $ocrText = $ocr.Text
        }
    }

    $script:WinElements[[string]$Win.hwnd] = $store

    return [ordered]@{
        mode      = $mode
        elements  = $elements
        lines     = $lines
        ocrText   = $ocrText
        visited   = $tree.Visited
        truncated = $tree.Truncated
    }
}

# --- распознавание текста на картинке ---------------------------------------
#
# Последний резерв: когда дерево доступности пустое и точки ничего не дают
# (игры, Citrix/RDP, саморисованные интерфейсы), текст окна можно распознать
# и получить координаты слов — чтобы нажимать по смыслу, а не наугад.
# Используется встроенный движок Windows (Windows.Media.Ocr), ничего ставить не надо.

function Initialize-Ocr {
    if (-not $script:OcrTried) {
        $script:OcrTried = $true
        try {
            Add-Type -AssemblyName System.Runtime.WindowsRuntime
            $script:OcrAsTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
                $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
            })[0]

            [void][Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
            [void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
            [void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
            [void][Windows.Globalization.Language, Windows.Foundation, ContentType = WindowsRuntime]

            $engine = $null
            try { $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() } catch { }
            if ($null -eq $engine) {
                foreach ($tag in @('ru', 'en-US')) {
                    try {
                        $lang = New-Object Windows.Globalization.Language $tag
                        $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
                        if ($null -ne $engine) { break }
                    } catch { }
                }
            }
            $script:OcrEngine = $engine
        } catch {
            $script:OcrEngine = $null
        }
    }
    return $script:OcrEngine
}

function Await-WinRt($op, $type) {
    $task = $script:OcrAsTask.MakeGenericMethod($type).Invoke($null, @($op))
    $task.Wait(-1) | Out-Null
    return $task.Result
}

# Снимок окна для распознавания. Когда окно на переднем плане, берём реальные
# пиксели с экрана: PrintWindow у UWP/WinUI3 иногда отдаёт недорисованное окно,
# и OCR видит только верхнюю часть.
function New-OcrBitmap([IntPtr]$Hwnd, [int]$Width, [int]$Height, [bool]$FromScreen) {
    $r = New-Object W32+RECT
    [void][W32]::GetWindowRect($Hwnd, [ref]$r)

    if ($FromScreen) {
        $bmp = New-Object System.Drawing.Bitmap($Width, $Height)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try { $g.CopyFromScreen($r.Left, $r.Top, 0, 0, (New-Object System.Drawing.Size($Width, $Height))) } catch { }
        $g.Dispose()
        return $bmp
    }

    $bmp = New-Object System.Drawing.Bitmap($Width, $Height)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    $ok = $false
    try { $ok = [W32]::PrintWindow($Hwnd, $hdc, 2) } catch { $ok = $false }
    $g.ReleaseHdc($hdc)
    $g.Dispose()
    if ($ok) { return $bmp }
    $bmp.Dispose()
    return $null
}

function Invoke-OcrOnBitmap($Engine, $Bitmap) {
    $tmp = Join-Path $env:TEMP ('pi-ocr-' + [guid]::NewGuid().ToString('N') + '.png')
    $Bitmap.Save($tmp, [System.Drawing.Imaging.ImageFormat]::Png)
    try {
        $file = Await-WinRt ([Windows.Storage.StorageFile]::GetFileFromPathAsync($tmp)) ([Windows.Storage.StorageFile])
        $stream = Await-WinRt ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        $decoder = Await-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $bitmap = Await-WinRt ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        return Await-WinRt ($Engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
    } catch {
        return $null
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

# Снимает окно целиком (не ужимая — координаты слов должны совпадать с экраном)
# и возвращает распознанные слова с прямоугольниками в координатах экрана.
function Get-OcrElements($Win, [int]$MaxWords, [double]$Scale) {
    $engine = Initialize-Ocr
    if ($null -eq $engine) { return $null }
    if ($null -eq $Scale -or $Scale -lt 1) { $Scale = 1 }

    $hwnd = [IntPtr][int64]$Win.hwnd
    $r = New-Object W32+RECT
    [void][W32]::GetWindowRect($hwnd, [ref]$r)
    $w = $r.Right - $r.Left
    $h = $r.Bottom - $r.Top
    if ($w -le 0 -or $h -le 0) { return $null }

    # Мелкий текст движок Windows читает плохо — увеличение помогает.
    # Координаты после увеличения делим обратно, чтобы они остались экранными.
    $coordDiv = 1.0
    if ($Scale -gt 1) {
        $w = [int]($w * $Scale)
        $h = [int]($h * $Scale)
        $coordDiv = $Scale
    }

    $isForeground = ([W32]::GetForegroundWindow() -eq $hwnd)
    $ocrResult = $null

    $bmp = New-OcrBitmap $hwnd ([int]($w / $coordDiv)) ([int]($h / $coordDiv)) $isForeground
    if ($null -ne $bmp) {
        if ($coordDiv -gt 1) {
            $big = New-Object System.Drawing.Bitmap($w, $h, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $g = [System.Drawing.Graphics]::FromImage($big)
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.Clear([System.Drawing.Color]::White)
            $g.DrawImage($bmp, 0, 0, $w, $h)
            $g.Dispose()
            $bmp.Dispose()
            $bmp = $big
        }
        $ocrResult = Invoke-OcrOnBitmap $engine $bmp
        $bmp.Dispose()
    }

    # Пустой результат — пробуем другим способом захвата: у одних приложений
    # недорисовывается PrintWindow, у других окно перекрыто.
    $wordCount = 0
    if ($null -ne $ocrResult) { foreach ($ln in $ocrResult.Lines) { $wordCount++ } }
    if ($wordCount -eq 0 -or $null -eq $ocrResult) {
        $bmp2 = New-OcrBitmap $hwnd ([int]($w / $coordDiv)) ([int]($h / $coordDiv)) (-not $isForeground)
        if ($null -ne $bmp2) {
            $second = Invoke-OcrOnBitmap $engine $bmp2
            $bmp2.Dispose()
            if ($null -ne $second) { $ocrResult = $second }
        }
    }

    if ($null -eq $ocrResult) { return $null }

    $elements = New-Object System.Collections.ArrayList
    $store = @{}
    $lines = New-Object System.Collections.ArrayList
    $fullText = New-Object System.Collections.ArrayList
    $idx = 0

    foreach ($line in $ocrResult.Lines) {
        [void]$fullText.Add("$($line.Text)")

        $words = @()
        foreach ($word in $line.Words) { $words += $word }

        foreach ($word in $words) {
            if ($idx -ge $MaxWords) { break }
            $br = $word.BoundingRect
            $idx++
            $eid = 't' + $idx
            $rect = @(
                [int]($r.Left + ($br.X / $coordDiv)),
                [int]($r.Top + ($br.Y / $coordDiv)),
                [int]($br.Width / $coordDiv),
                [int]($br.Height / $coordDiv)
            )
            if ($rect[2] -lt 2 -or $rect[3] -lt 2) { $idx--; continue }

            $rec = [pscustomobject]@{
                eid       = $eid
                type      = 'Text'
                name      = "$($word.Text)"
                aid       = ''
                cls       = ''
                level     = 0
                rect      = $rect
                enabled   = $true
                offscreen = $false
                password  = $false
                value     = $null
                checked   = $false
                expanded  = $false
                actions   = @('click')
            }
            [void]$elements.Add($rec)
            [void]$lines.Add(('  ' + $eid + ' "' + $word.Text + '"'))
            $store[$eid] = [pscustomobject]@{
                path = ''
                rid  = ''
                aid  = ''
                name = "$($word.Text)"
                type = 'Text'
                cls  = ''
                rect = $rect
                from = 'ocr'
            }
        }
        if ($idx -ge $MaxWords) { break }
    }

    return @{
        Elements = $elements
        Store    = $store
        Lines    = $lines
        Text     = ($fullText -join "`n")
        Engine   = $engine.RecognizerLanguage.LanguageTag
        Words    = $elements.Count
        Scale    = $coordDiv
        Capture  = $(if ($isForeground) { 'экран' } else { 'PrintWindow' })
    }
}


function Find-ElementInWindow([IntPtr]$Hwnd, [string]$Aid, [string]$Name, [string]$Type) {
    try { $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd) } catch { return $null }
    if ($null -eq $root) { return $null }
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($root)
    $visited = 0
    $fallback = $null
    while ($queue.Count -gt 0 -and $visited -lt 4000) {
        $visited++
        $el = $queue.Dequeue()
        try {
            $c = $el.Current
            $matchAid = ($Aid -ne '' -and "$($c.AutomationId)" -eq $Aid)
            $matchName = ($Name -ne '' -and "$($c.Name)" -eq $Name)
            $matchType = ($Type -eq '' -or (Get-ShortType $c.ControlType) -eq $Type)
            if ($matchType -and ($matchAid -or $matchName)) {
                if ($matchAid) { return $el }
                if ($null -eq $fallback) { $fallback = $el }
            }
            $child = $walker.GetFirstChild($el)
            while ($null -ne $child) { $queue.Enqueue($child); $child = $walker.GetNextSibling($child) }
        } catch { }
    }
    return $fallback
}

function Resolve-ElementByPath([IntPtr]$Hwnd, [string]$Path, $Store) {
    $root = Get-WindowRoot $Hwnd
    $cur = $root
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    foreach ($part in $Path.Split('.')) {
        $idx = [int]$part
        $child = $walker.GetFirstChild($cur)
        $i = 0
        while ($null -ne $child -and $i -lt $idx) { $child = $walker.GetNextSibling($child); $i++ }
        if ($null -eq $child) { Fail 'ELEMENT_GONE' 'элемент исчез из дерева — сделайте снимок заново' }
        $cur = $child
    }
    return $cur
}

function Resolve-ElementAtPoint($Store) {
    $rect = $Store.rect
    if ($rect[2] -le 0 -or $rect[3] -le 0) { Fail 'ELEMENT_GONE' 'у элемента нет координат — сделайте снимок заново' }
    $x = [int]($rect[0] + $rect[2] / 2)
    $y = [int]($rect[1] + $rect[3] / 2)
    $el = $null
    try { $el = [System.Windows.Automation.AutomationElement]::FromPoint((New-Object System.Windows.Point($x, $y))) } catch { }
    if ($null -eq $el) { Fail 'ELEMENT_GONE' 'в этой точке больше нет элемента — сделайте снимок заново' }
    $rid = ''
    try { $rid = ($el.GetRuntimeId() -join '.') } catch { }
    if ($Store.rid -ne '' -and $rid -ne '' -and $rid -ne $Store.rid) {
        Fail 'ELEMENT_GONE' 'интерфейс изменился — сделайте снимок заново'
    }
    return $el
}

function Resolve-Target($Req) {
    $eid = "$($Req.element_id)"
    $aid = "$($Req.automation_id)"
    $name = "$($Req.name)"

    if ($eid -ne '') {
        $store = $null
        $hwnd = [IntPtr]::Zero
        foreach ($key in $script:WinElements.Keys) {
            $bag = $script:WinElements[$key]
            if ($bag.ContainsKey($eid)) {
                if ($null -ne $store) { Fail 'AMBIGUOUS' ("идентификатор " + $eid + " есть в нескольких окнах — укажите window") }
                $store = $bag[$eid]
                $hwnd = [IntPtr][int64]$key
            }
        }
        if ($null -eq $store) { Fail 'ELEMENT_GONE' ("элемент " + $eid + " неизвестен — сделайте снимок окна") }

        # Распознанное слово не имеет элемента доступности — это просто прямоугольник
        # на экране, поэтому нажимаем по координатам.
        if ($store.from -eq 'ocr') {
            return @{ Element = $null; Store = $store; Hwnd = $hwnd }
        }

        if ($store.from -eq 'point' -or $store.path -eq '') {
            $el = Resolve-ElementAtPoint $store
        } else {
            $el = Resolve-ElementByPath $hwnd $store.path $store
        }
        return @{ Element = $el; Store = $store; Hwnd = $hwnd }
    }

    $win = Resolve-Window $Req.window
    $hwnd = [IntPtr][int64]$win.hwnd
    if ($aid -eq '' -and $name -eq '') {
        Fail 'NO_TARGET' 'укажите element_id, name, automation_id или x/y'
    }
    $el = Find-ElementInWindow $hwnd $aid $name "$($Req.control_type)"
    if ($null -eq $el) {
        Fail 'ELEMENT_NOT_FOUND' ("элемент не найден по name='" + $name + "' aid='" + $aid + "'. Сделайте снимок — возможно, у этого окна другой способ обхода.")
    }

    $r = $el.Current.BoundingRectangle
    $rect = @(0, 0, 0, 0)
    if (-not [double]::IsInfinity($r.Width)) { $rect = @([int]$r.Left, [int]$r.Top, [int]$r.Width, [int]$r.Height) }
    $store = [pscustomobject]@{ path = ''; rid = ''; aid = $aid; name = $name; type = ''; cls = ''; rect = $rect; from = 'point' }
    return @{ Element = $el; Store = $store; Hwnd = $hwnd }
}

# --- операции ---------------------------------------------------------------

function Op-Ping($Req) {
    return [ordered]@{
        ok         = $true
        pid        = $PID
        powershell = $PSVersionTable.PSVersion.ToString()
        started    = $script:StartTime.ToString('o')
    }
}

function Op-State($Req) {
    $all = Update-WindowList
    $ocrReady = ($null -ne (Initialize-Ocr))
    return [ordered]@{
        engine     = 'win-uia'
        version    = 3
        powershell = $PSVersionTable.PSVersion.ToString()
        windows    = $all.Count
        uptime_s   = [int]((Get-Date) - $script:StartTime).TotalSeconds
        capability = [ordered]@{
            uia         = $true
            patterns    = $true
            pointGrid   = $true
            printwindow = $true
            keyboard    = $true
            ocr         = $ocrReady
            ocrLanguage = $(if ($ocrReady) { $script:OcrEngine.RecognizerLanguage.LanguageTag } else { '' })
        }
    }
}

function Op-Windows($Req) {
    $list = Update-WindowList
    $rows = New-Object System.Collections.ArrayList
    $lines = New-Object System.Collections.ArrayList
    foreach ($w in $list) {
        $state = @()
        if ($w.minimized) { $state += 'свёрнуто' }
        if ($w.maximized) { $state += 'развёрнуто' }
        if ($w.foreground) { $state += 'активно' }
        $suffix = ''
        if ($state.Count -gt 0) { $suffix = ' [' + ($state -join ', ') + ']' }

        [void]$rows.Add([ordered]@{
            id      = $w.id
            title   = $w.title
            process = $w.process
            class   = $w.cls
            rect    = @($w.left, $w.top, $w.width, $w.height)
            state   = ($state -join ',')
        })
        [void]$lines.Add(($w.id + '  ' + $w.title + '  (' + $w.process + ')' + $suffix))
    }
    return [ordered]@{ count = $rows.Count; windows = $rows; text = ($lines -join "`n") }
}

function Op-Snapshot($Req) {
    $win = Resolve-Window $Req.window
    if ($win.minimized) { Fail 'WINDOW_MINIMIZED' 'окно свёрнуто — сначала вызовите computer_focus' }

    $maxNodes = 150
    if ($null -ne $Req.max_nodes) { $maxNodes = [int]$Req.max_nodes }
    if ($maxNodes -lt 1) { $maxNodes = 1 }
    if ($maxNodes -gt 1200) { $maxNodes = 1200 }

    $maxDepth = 30
    if ($null -ne $Req.depth) { $maxDepth = [int]$Req.depth }

    $interactiveOnly = $true
    if ($null -ne $Req.interactive_only) { $interactiveOnly = [bool]$Req.interactive_only }

    $bag = Get-WindowElements $win $maxNodes $interactiveOnly $maxDepth

    $text = ($bag.lines -join "`n")
    if ($bag.truncated) {
        $text = $text + "`n… дерево обрезано. Увеличьте max_nodes или сузьте область."
    }

    $hollow = ($bag.elements.Count -eq 0)
    $hint = ''
    if ($hollow) {
        $hint = 'Элементы недоступны ни деревом, ни точками, ни распознаванием текста (игра, Citrix, защищённый интерфейс). Используйте computer_screenshot с annotate=true, затем computer_click по координатам и computer_key.'
    } elseif ($bag.mode -eq 'points') {
        $hint = 'Дерево доступности этого окна пустое — элементы найдены опросом точек. Идентификаторы работают, но порядок может меняться после перерисовки.'
    } elseif ($bag.mode -eq 'ocr') {
        $hint = 'Интерфейс не отдаёт элементы — текст распознан с картинки. Идентификаторы t1, t2… это слова: по ним можно нажимать, они кликаются по координатам. Надёжнее всего сочетать с computer_key (Tab, Alt-меню).'
    }

    return [ordered]@{
        window    = [ordered]@{ id = $win.id; title = $win.title; process = $win.process; handle = $win.hwnd }
        mode      = $bag.mode
        nodes     = $bag.visited
        shown     = $bag.elements.Count
        truncated = $bag.truncated
        hollow    = $hollow
        hint      = $hint
        ocr_text  = $bag.ocrText
        elements  = $bag.elements
        text      = $text
    }
}

function Op-Ocr($Req) {
    $win = Resolve-Window $Req.window
    if ($win.minimized) { Fail 'WINDOW_MINIMIZED' 'окно свёрнуто — сначала вызовите computer_focus' }

    $maxWords = 300
    if ($null -ne $Req.max_words) { $maxWords = [int]$Req.max_words }
    if ($maxWords -lt 10) { $maxWords = 10 }
    if ($maxWords -gt 1200) { $maxWords = 1200 }

    $scale = 1.0
    if ($null -ne $Req.scale) { $scale = [double]$Req.scale }
    if ($scale -lt 1) { $scale = 1 }
    if ($scale -gt 4) { $scale = 4 }

    $ocr = Get-OcrElements $win $maxWords $scale
    if ($null -eq $ocr) {
        Fail 'OCR_UNAVAILABLE' 'распознавание текста недоступно: в Windows не установлен языковой пакет OCR (Параметры → Время и язык → Язык → Дополнительно)'
    }

    # Сливаем с уже известными элементами окна: e-идентификаторы остаются рабочими,
    # к ним добавляются t-идентификаторы слов.
    $bag = @{}
    if ($script:WinElements.ContainsKey([string]$win.hwnd)) { $bag = $script:WinElements[[string]$win.hwnd] }
    foreach ($k in $ocr.Store.Keys) { $bag[$k] = $ocr.Store[$k] }
    $script:WinElements[[string]$win.hwnd] = $bag

    return [ordered]@{
        window   = [ordered]@{ id = $win.id; title = $win.title }
        engine   = $ocr.Engine
        words    = $ocr.Words
        scale    = $ocr.Scale
        capture  = $ocr.Capture
        elements = $ocr.Elements
        text     = "Распознанный текст:`n`n" + $ocr.Text + "`n`nСлова (можно нажимать по идентификатору):`n" + ($ocr.Lines -join "`n")
    }
}

function Op-Read($Req) {
    $win = Resolve-Window $Req.window
    $maxLines = 200
    if ($null -ne $Req.max_nodes) { $maxLines = [int]$Req.max_nodes }
    if ($maxLines -lt 1) { $maxLines = 1 }

    # Собираем широко (400 элементов), а ограничиваем только вывод строк:
    # иначе max_nodes отрезал бы половину окна ещё до фильтрации по типу.
    $bag = Get-WindowElements $win 400 $false 30
    $out = New-Object System.Collections.ArrayList
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'

    foreach ($rec in $bag.elements) {
        # Текст берём не по типу контрола, а по возможности: у WinUI3 поле ввода
        # приходит как Pane, у которого нет ни TextPattern, ни ValuePattern —
        # содержимое лежит в Name.
        $acts = @($rec.actions)
        $editable = ($acts -contains 'value') -or ($acts -contains 'text')
        $named = ($rec.type -eq 'Text' -or $rec.type -eq 'ListItem' -or $rec.type -eq 'DataItem' -or
                  $rec.type -eq 'TreeItem' -or $rec.type -eq 'MenuItem' -or $rec.type -eq 'HeaderItem')
        if (-not ($editable -or $named)) { continue }

        $line = "$($rec.value)"
        if ($line -eq '') { $line = "$($rec.name)" }
        $line = $line.Trim()
        if ($line -eq '') { continue }
        if ($line.Length -gt 200) { $line = $line.Substring(0, 200) + '…' }
        if ($seen.Add($line)) { [void]$out.Add($line) }
        if ($out.Count -ge $maxLines) { break }
    }

    return [ordered]@{
        window = [ordered]@{ id = $win.id; title = $win.title }
        mode   = $bag.mode
        lines  = $out
        text   = ($out -join "`n")
        count  = $out.Count
    }
}

function Op-Find($Req) {
    $win = Resolve-Window $Req.window
    $needle = "$($Req.text)"
    if ($needle -eq '') { Fail 'BAD_REQUEST' 'укажите text для поиска' }
    $needleLower = $needle.ToLower()

    $bag = Get-WindowElements $win 400 $false 30
    $hits = New-Object System.Collections.ArrayList
    $lines = New-Object System.Collections.ArrayList

    foreach ($rec in $bag.elements) {
        if ($rec.name.ToLower().Contains($needleLower) -or $rec.aid.ToLower().Contains($needleLower)) {
            [void]$hits.Add([ordered]@{
                eid     = $rec.eid
                type    = $rec.type
                name    = $rec.name
                aid     = $rec.aid
                rect    = $rec.rect
                enabled = $rec.enabled
            })
            [void]$lines.Add(($rec.eid + ' ' + $rec.type + ' "' + $rec.name + '"'))
            if ($hits.Count -ge 40) { break }
        }
    }

    return [ordered]@{
        window = [ordered]@{ id = $win.id; title = $win.title }
        mode   = $bag.mode
        count  = $hits.Count
        hits   = $hits
        text   = ($lines -join "`n")
    }
}

function Do-MouseClick([int]$X, [int]$Y, [string]$Button, [bool]$Double) {
    [void][W32]::SetCursorPos($X, $Y)
    Start-Sleep -Milliseconds 40
    $down = 0x0002; $up = 0x0004
    if ($Button -eq 'right') { $down = 0x0008; $up = 0x0010 }
    if ($Button -eq 'middle') { $down = 0x0020; $up = 0x0040 }
    $times = 1
    if ($Double) { $times = 2 }
    for ($i = 0; $i -lt $times; $i++) {
        [W32]::mouse_event($down, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 25
        [W32]::mouse_event($up, 0, 0, 0, [UIntPtr]::Zero)
        if ($Double) { Start-Sleep -Milliseconds 60 }
    }
}

function Op-Click($Req) {
    $button = 'left'
    if ($Req.button) { $button = "$($Req.button)" }
    $double = $false
    if ($null -ne $Req.double) { $double = [bool]$Req.double }
    $forceMouse = $false
    if ($null -ne $Req.force_mouse) { $forceMouse = [bool]$Req.force_mouse }

    if ($null -ne $Req.x -and $null -ne $Req.y) {
        Do-MouseClick ([int]$Req.x) ([int]$Req.y) $button $double
        return [ordered]@{ acted = 'mouse'; at = @([int]$Req.x, [int]$Req.y); how = 'координаты' }
    }

    $t = Resolve-Target $Req
    $el = $t.Element
    $store = $t.Store
    $label = ''
    if ($store) { $label = $store.name }

    # Распознанное слово: элемента доступности нет, есть только прямоугольник.
    if ($null -eq $el) {
        $rr = $store.rect
        if ($rr[2] -le 0 -or $rr[3] -le 0) { Fail 'NO_RECT' 'у распознанного слова нет координат' }
        $px = [int]($rr[0] + $rr[2] / 2)
        $py = [int]($rr[1] + $rr[3] / 2)
        Do-MouseClick $px $py $button $double
        return [ordered]@{ acted = 'mouse'; element = $store.eid; name = $label; at = @($px, $py); how = 'клик по распознанному слову' }
    }

    # Паттерн UIA: не двигает мышь, не крадёт фокус, работает поверх всплывших окон.
    if (-not $forceMouse) {
        try {
            $obj = $null
            if ($el.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$obj)) {
                $obj.Invoke()
                return [ordered]@{ acted = 'invoke'; element = $store.eid; name = $label; how = 'паттерн Invoke' }
            }
        } catch { }
        try {
            $obj = $null
            if ($el.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$obj)) {
                $obj.Toggle()
                return [ordered]@{ acted = 'toggle'; element = $store.eid; name = $label; how = 'паттерн Toggle' }
            }
        } catch { }
        try {
            $obj = $null
            if ($el.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$obj)) {
                $obj.Select()
                return [ordered]@{ acted = 'select'; element = $store.eid; name = $label; how = 'паттерн SelectionItem' }
            }
        } catch { }
    }

    $r = $store.rect
    if ($r[2] -le 0 -or $r[3] -le 0) { Fail 'NO_RECT' 'у элемента нет координат — сделайте снимок экрана' }
    $cx = [int]($r[0] + $r[2] / 2)
    $cy = [int]($r[1] + $r[3] / 2)
    $off = "$($Req.offset)"
    if ($off -eq 'left') { $cx = [int]($r[0] + $r[2] * 0.15) }
    if ($off -eq 'right') { $cx = [int]($r[0] + $r[2] * 0.85) }
    if ($off -eq 'top') { $cy = [int]($r[1] + $r[3] * 0.15) }
    if ($off -eq 'bottom') { $cy = [int]($r[1] + $r[3] * 0.85) }

    Do-MouseClick $cx $cy $button $double
    return [ordered]@{ acted = 'mouse'; element = $store.eid; name = $label; at = @($cx, $cy); how = 'клик по координатам' }
}

function Get-VirtualKey([string]$Name) {
    $n = $Name.ToLower()
    if ($n.Length -eq 1) {
        $ch = $n.ToUpper()[0]
        if ($ch -ge 'A' -and $ch -le 'Z') { return [int][char]$ch }
        if ($ch -ge '0' -and $ch -le '9') { return [int]([char]$ch) }
        switch ($ch) {
            '+' { return 0xBB }
            '=' { return 0xBB }
            '-' { return 0xBD }
            ',' { return 0xBC }
            '.' { return 0xBE }
            '/' { return 0xBF }
            ';' { return 0xBA }
            '[' { return 0xDB }
            ']' { return 0xDD }
            '\' { return 0xDC }
            '`' { return 0xC0 }
        }
    }
    if ($n -match '^f(\d{1,2})$') { return (0x70 + [int]$Matches[1] - 1) }
    switch ($n) {
        'enter' { return 0x0D }
        'return' { return 0x0D }
        'tab' { return 0x09 }
        'esc' { return 0x1B }
        'escape' { return 0x1B }
        'space' { return 0x20 }
        'backspace' { return 0x08 }
        'delete' { return 0x2E }
        'del' { return 0x2E }
        'insert' { return 0x2D }
        'home' { return 0x24 }
        'end' { return 0x23 }
        'pageup' { return 0x21 }
        'pagedown' { return 0x22 }
        'up' { return 0x26 }
        'down' { return 0x28 }
        'left' { return 0x25 }
        'right' { return 0x27 }
        'printscreen' { return 0x2C }
        'capslock' { return 0x14 }
        'apps' { return 0x5D }
        'menu' { return 0x5D }
    }
    Fail 'BAD_KEY' ("неизвестная клавиша: " + $Name)
}

function Send-Chord([string]$Chord) {
    $parts = $Chord.ToLower().Replace(' ', '').Split('+')
    $mods = @()
    $key = ''
    foreach ($p in $parts) {
        switch ($p) {
            'ctrl' { $mods += 0x11 }
            'control' { $mods += 0x11 }
            'shift' { $mods += 0x10 }
            'alt' { $mods += 0x12 }
            'win' { $mods += 0x5B }
            'meta' { $mods += 0x5B }
            default { $key = $p }
        }
    }
    if ($key -eq '') { Fail 'BAD_KEY' ("не разобрано сочетание: " + $Chord) }

    $vk = Get-VirtualKey $key
    foreach ($m in $mods) { [W32]::keybd_event([byte]$m, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 15 }
    [W32]::keybd_event([byte]$vk, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 20
    [W32]::keybd_event([byte]$vk, 0, 2, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 15
    for ($i = $mods.Count - 1; $i -ge 0; $i--) {
        [W32]::keybd_event([byte]$mods[$i], 0, 2, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 10
    }
}

function Op-Key($Req) {
    $keys = "$($Req.keys)"
    if (-not $keys -or $keys -eq '') { Fail 'BAD_REQUEST' 'укажите keys, например "ctrl+s"' }
    $seq = $keys.Split(',')
    foreach ($chord in $seq) {
        Send-Chord $chord.Trim()
        Start-Sleep -Milliseconds 60
    }
    return [ordered]@{ acted = 'keys'; keys = $keys }
}

function Set-ClipboardText([string]$Text) {
    try { Set-Clipboard -Value $Text -ErrorAction Stop } catch {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.Clipboard]::SetText($Text)
    }
}

function Op-Type($Req) {
    $text = "$($Req.text)"
    $submit = $false
    if ($null -ne $Req.submit) { $submit = [bool]$Req.submit }
    $clearFirst = $false
    if ($null -ne $Req.clear_first) { $clearFirst = [bool]$Req.clear_first }
    $replace = $false
    if ($null -ne $Req.replace) { $replace = [bool]$Req.replace }

    $target = $null
    if ("$($Req.element_id)" -ne '' -or "$($Req.name)" -ne '' -or "$($Req.automation_id)" -ne '') {
        $target = Resolve-Target $Req
    } elseif ("$($Req.window)" -ne '') {
        try { [void](Op-Focus ([pscustomobject]@{ window = $Req.window })) } catch { }
    }

    if ($null -ne $target) {
        $el = $target.Element
        try { $el.SetFocus() } catch { }
        Start-Sleep -Milliseconds 70

        # replace=true — единственный случай, когда ValuePattern уместен:
        # он пишет значение целиком и не зависит от раскладки клавиатуры.
        if ($replace) {
            try {
                $obj = $null
                if ($el.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$obj)) {
                    if (-not $obj.Current.IsReadOnly) {
                        $obj.SetValue($text)
                        Start-Sleep -Milliseconds 60
                        if ($submit) { Send-Chord 'enter' }
                        return [ordered]@{ acted = 'value'; element = $target.Store.eid; name = $target.Store.name; chars = $text.Length; how = 'паттерн ValuePattern (замена)' }
                    }
                }
            } catch { }
        }
    }

    if ($clearFirst) {
        Send-Chord 'ctrl+a'
        Start-Sleep -Milliseconds 50
        Send-Chord 'delete'
        Start-Sleep -Milliseconds 50
    }

    # Текст любой длины и любые юникод-символы — через буфер обмена:
    # keybd_event не умеет кириллицу, а SetValue заменяет всё поле целиком.
    $old = $null
    try { $old = Get-Clipboard -Raw -ErrorAction Stop } catch { $old = $null }
    Set-ClipboardText $text
    Start-Sleep -Milliseconds 80
    Send-Chord 'ctrl+v'
    Start-Sleep -Milliseconds 140
    if ($null -ne $old) {
        try { Set-Clipboard -Value $old -ErrorAction Stop } catch { }
    }
    if ($submit) {
        Send-Chord 'enter'
        Start-Sleep -Milliseconds 60
    }

    return [ordered]@{ acted = 'paste'; chars = $text.Length; how = 'буфер обмена + Ctrl+V' }
}

function Op-Scroll($Req) {
    $amount = 3
    if ($null -ne $Req.amount) { $amount = [int]$Req.amount }
    if ($amount -eq 0) { $amount = 3 }
    $dir = 'down'
    if ($Req.direction) { $dir = "$($Req.direction)" }

    if ($null -ne $Req.x -and $null -ne $Req.y) {
        $x = [int]$Req.x; $y = [int]$Req.y
    } else {
        $t = Resolve-Target $Req
        $r = $t.Store.rect
        if ($r[2] -le 0) { Fail 'NO_RECT' 'у элемента нет координат' }
        $x = [int]($r[0] + $r[2] / 2)
        $y = [int]($r[1] + $r[3] / 2)
    }

    [void][W32]::SetCursorPos($x, $y)
    Start-Sleep -Milliseconds 40

    $horizontal = ($dir -eq 'left' -or $dir -eq 'right')
    $negative = ($dir -eq 'up' -or $dir -eq 'left')
    $flag = 0x0800
    if ($horizontal) { $flag = 0x01000 }

    for ($i = 0; $i -lt [Math]::Abs($amount); $i++) {
        $step = 120
        if ($negative) { $step = -120 }
        [W32]::mouse_event($flag, 0, 0, [uint32]([int]$step -band 0xFFFFFFFF), [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 45
    }
    return [ordered]@{ acted = 'scroll'; direction = $dir; amount = $amount; at = @($x, $y) }
}

function Op-Focus($Req) {
    $win = Resolve-Window $Req.window
    $hwnd = [IntPtr][int64]$win.hwnd
    if ($win.minimized) { [void][W32]::ShowWindow($hwnd, 9) }
    [void][W32]::SetForegroundWindow($hwnd)
    Start-Sleep -Milliseconds 180
    return [ordered]@{ window = [ordered]@{ id = $win.id; title = $win.title }; focused = $true }
}

function Op-Screenshot($Req) {
    $win = Resolve-Window $Req.window
    $hwnd = [IntPtr][int64]$win.hwnd
    $r = New-Object W32+RECT
    [void][W32]::GetWindowRect($hwnd, [ref]$r)
    $w = $r.Right - $r.Left
    $h = $r.Bottom - $r.Top
    if ($w -le 0 -or $h -le 0) { Fail 'NO_RECT' 'окно нулевого размера' }

    $annotate = $false
    if ($null -ne $Req.annotate) { $annotate = [bool]$Req.annotate }
    $maxWidth = 1600
    if ($null -ne $Req.max_width) { $maxWidth = [int]$Req.max_width }

    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    $ok = $false
    try { $ok = [W32]::PrintWindow($hwnd, $hdc, 2) } catch { $ok = $false }
    $g.ReleaseHdc($hdc)
    $g.Dispose()
    $source = 'PrintWindow'

    if (-not $ok) {
        $bmp.Dispose()
        $bmp = New-Object System.Drawing.Bitmap($w, $h)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try { $g.CopyFromScreen($r.Left, $r.Top, 0, 0, (New-Object System.Drawing.Size($w, $h))) } catch { }
        $g.Dispose()
        $source = 'экран'
    }

    if ($annotate) {
        $bag = $script:WinElements[[string]$win.hwnd]
        if ($null -eq $bag) {
            [void](Op-Snapshot ([pscustomobject]@{ window = $win.id; max_nodes = 200 }))
            $bag = $script:WinElements[[string]$win.hwnd]
        }
        if ($null -ne $bag) {
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $font = New-Object System.Drawing.Font('Segoe UI', 9)
            $brush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(220, 0, 120, 255))
            $textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
            foreach ($eid in $bag.Keys) {
                $rec = $bag[$eid]
                if ($rec.rect[2] -le 0) { continue }
                $lx = $rec.rect[0] - $r.Left
                $ly = $rec.rect[1] - $r.Top
                if ($lx -lt 0 -or $ly -lt 0 -or $lx -gt $w -or $ly -gt $h) { continue }
                $bw = [Math]::Min(40, $eid.Length * 7 + 6)
                $g.FillRectangle($brush, $lx, $ly, $bw, 14)
                $g.DrawString($eid, $font, $textBrush, $lx + 2, $ly + 1)
            }
            $g.Dispose()
            $font.Dispose(); $brush.Dispose(); $textBrush.Dispose()
        }
    }

    $scale = 1.0
    if ($bmp.Width -gt $maxWidth) { $scale = $maxWidth / $bmp.Width }
    if ($scale -lt 1.0) {
        $nw = [int]($bmp.Width * $scale)
        $nh = [int]($bmp.Height * $scale)
        $resized = New-Object System.Drawing.Bitmap($nw, $nh)
        $g = [System.Drawing.Graphics]::FromImage($resized)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.DrawImage($bmp, 0, 0, $nw, $nh)
        $g.Dispose()
        $bmp.Dispose()
        $bmp = $resized
    }

    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bytes = $ms.ToArray()
    $ms.Dispose()
    $finalW = $bmp.Width
    $finalH = $bmp.Height
    $bmp.Dispose()

    return [ordered]@{
        window    = [ordered]@{ id = $win.id; title = $win.title }
        width     = $finalW
        height    = $finalH
        bytes     = $bytes.Length
        source    = $source
        annotated = $annotate
        image     = [Convert]::ToBase64String($bytes)
    }
}

function Op-Wait($Req) {
    $timeout = 8000
    if ($null -ne $Req.timeout_ms) { $timeout = [int]$Req.timeout_ms }
    $until = 'idle'
    if ($Req.until) { $until = "$($Req.until)" }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    if ($until -eq 'idle') {
        $win = Resolve-Window $Req.window
        $prev = ''
        $stableSince = $null
        while ($sw.ElapsedMilliseconds -lt $timeout) {
            $bag = Get-WindowElements $win 400 $true 30
            $src = ($bag.lines -join "`n") -replace 'e\d+', ''
            $sha = [System.Security.Cryptography.SHA1]::Create()
            $hash = [BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($src)))
            $sha.Dispose()
            if ($hash -eq $prev) {
                if ($null -eq $stableSince) { $stableSince = $sw.ElapsedMilliseconds }
                if (($sw.ElapsedMilliseconds - $stableSince) -ge 450) {
                    return [ordered]@{ waited = 'idle'; ms = [int]$sw.ElapsedMilliseconds; mode = $bag.mode }
                }
            } else {
                $stableSince = $null
                $prev = $hash
            }
            Start-Sleep -Milliseconds 150
        }
        return [ordered]@{ waited = 'idle'; ms = [int]$sw.ElapsedMilliseconds; timeout = $true }
    }

    if ($until -eq 'element') {
        $needle = "$($Req.text)"
        if ($needle -eq '') { Fail 'BAD_REQUEST' 'для until=element нужен text' }
        while ($sw.ElapsedMilliseconds -lt $timeout) {
            $found = $null
            try { $found = Op-Find ([pscustomobject]@{ window = $Req.window; text = $needle }) } catch { }
            if ($null -ne $found -and $found.count -gt 0) {
                return [ordered]@{ waited = 'element'; ms = [int]$sw.ElapsedMilliseconds; hits = $found.hits }
            }
            Start-Sleep -Milliseconds 220
        }
        Fail 'TIMEOUT' ("элемент '" + $needle + "' не появился за " + $timeout + " мс")
    }

    if ($until -eq 'window') {
        $needle = "$($Req.text)"
        if ($needle -eq '') { Fail 'BAD_REQUEST' 'для until=window нужен text (часть заголовка)' }
        while ($sw.ElapsedMilliseconds -lt $timeout) {
            $all = Update-WindowList
            foreach ($w in $all) {
                if ($w.title.ToLower().Contains($needle.ToLower())) {
                    return [ordered]@{ waited = 'window'; ms = [int]$sw.ElapsedMilliseconds; window = [ordered]@{ id = $w.id; title = $w.title } }
                }
            }
            Start-Sleep -Milliseconds 220
        }
        Fail 'TIMEOUT' ("окно '" + $needle + "' не появилось за " + $timeout + " мс")
    }

    Fail 'BAD_REQUEST' ("неизвестное условие ожидания: " + $until)
}

function Op-App($Req) {
    $action = 'launch'
    if ($Req.action) { $action = "$($Req.action)" }

    if ($action -eq 'launch') {
        $target = "$($Req.target)"
        if ($target -eq '') { Fail 'BAD_REQUEST' 'укажите target (имя программы, путь или URI)' }
        try {
            if ("$($Req.args)" -ne '') {
                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = $target
                $psi.Arguments = "$($Req.args)"
                $psi.UseShellExecute = $true
                [void][System.Diagnostics.Process]::Start($psi)
            } else {
                Start-Process -FilePath $target | Out-Null
            }
        } catch {
            try {
                Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', 'start', '', $target -WindowStyle Hidden | Out-Null
            } catch {
                Fail 'APP_LAUNCH_FAILED' ("не удалось запустить: " + $target)
            }
        }
        Start-Sleep -Milliseconds 1000
        $all = Update-WindowList
        $match = $null
        foreach ($w in $all) {
            if ($w.foreground) { $match = $w; break }
        }
        $win = $null
        if ($null -ne $match) { $win = [ordered]@{ id = $match.id; title = $match.title } }
        return [ordered]@{ action = 'launch'; target = $target; launched = $true; window = $win }
    }

    if ($action -eq 'close') {
        $win = Resolve-Window $Req.window
        [uint32]$procId = 0
        [void][W32]::GetWindowThreadProcessId([IntPtr][int64]$win.hwnd, [ref]$procId)
        try { (Get-Process -Id $procId).CloseMainWindow() | Out-Null } catch { }
        Start-Sleep -Milliseconds 400
        return [ordered]@{ action = 'close'; process = $win.process; closed = $true }
    }

    if ($action -eq 'list') {
        $procs = Get-Process | Where-Object { $_.MainWindowHandle -ne 0 } | Sort-Object ProcessName
        $rows = New-Object System.Collections.ArrayList
        foreach ($p in $procs) {
            [void]$rows.Add([ordered]@{ process = $p.ProcessName; pid = $p.Id; title = $p.MainWindowTitle })
        }
        return [ordered]@{ action = 'list'; processes = $rows; count = $rows.Count }
    }

    Fail 'BAD_REQUEST' ("неизвестное действие: " + $action)
}

# --- маршрутизация ----------------------------------------------------------

function Invoke-Op($Req) {
    $op = "$($Req.op)"
    switch ($op) {
        'ping' { return Op-Ping $Req }
        'state' { return Op-State $Req }
        'windows' { return Op-Windows $Req }
        'snapshot' { return Op-Snapshot $Req }
        'click' { return Op-Click $Req }
        'type' { return Op-Type $Req }
        'key' { return Op-Key $Req }
        'scroll' { return Op-Scroll $Req }
        'read' { return Op-Read $Req }
        'find' { return Op-Find $Req }
        'ocr' { return Op-Ocr $Req }
        'screenshot' { return Op-Screenshot $Req }
        'focus' { return Op-Focus $Req }
        'wait' { return Op-Wait $Req }
        'app' { return Op-App $Req }
        default { Fail 'BAD_OP' ("неизвестная операция: " + $op) }
    }
}

# --- главный цикл -----------------------------------------------------------

while ($true) {
    $line = $script:In.ReadLine()
    if ($null -eq $line) { break }
    if ($line.Trim() -eq '') { continue }

    $req = $null
    try { $req = $line | ConvertFrom-Json } catch {
        Write-Resp -1 @{ ok = $false; error = @{ code = 'BAD_JSON'; message = 'запрос не разобран как JSON' } }
        continue
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $result = Invoke-Op $req
        $sw.Stop()
        Write-Log "$($req.op)" $true $sw.ElapsedMilliseconds ''
        Write-Resp $req.id @{ ok = $true; result = $result }
    } catch {
        $sw.Stop()
        $msg = $_.Exception.Message
        $code = Get-ErrCode $msg
        $clean = $msg -replace '^\[[A-Z_]+\]\s*', ''
        Write-Log "$($req.op)" $false $sw.ElapsedMilliseconds $clean
        Write-Resp $req.id @{ ok = $false; error = @{ code = $code; message = $clean } }
    }
}
