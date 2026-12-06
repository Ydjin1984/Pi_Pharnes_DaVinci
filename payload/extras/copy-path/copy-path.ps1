#Requires -Version 5.1
<#
    Копирует в буфер обмена полный или относительный путь к файлу.
    Вызывается из контекстного меню Проводника через launch.vbs.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Path,

    [Parameter(Mandatory = $true, Position = 1)]
    [ValidateSet('Full', 'Relative')]
    [string]$Mode
)

$ErrorActionPreference = 'Stop'
$script:LogFile = Join-Path $env:LOCALAPPDATA 'CopyPath\copy-path.log'

function Write-Log {
    param([string]$Message)
    try {
        $dir = Split-Path -Parent $script:LogFile
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
        Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8
    } catch { }
}

# Ищем корень git-репозитория вверх по дереву каталогов.
function Get-RepositoryRoot {
    param([string]$Directory)
    $current = [System.IO.Path]::GetFullPath($Directory)
    while ($current) {
        $candidate = Join-Path $current '.git'
        if (Test-Path -LiteralPath $candidate) { return $current }
        $parent = [System.IO.Path]::GetDirectoryName($current)
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $current) { return $null }
        $current = $parent
    }
    return $null
}

# Относительный путь от $Base к $Target; $null, если Target вне Base.
function Get-RelativeTo {
    param([string]$Base, [string]$Target)
    $b = [System.IO.Path]::GetFullPath($Base).TrimEnd([char]'\')
    $t = [System.IO.Path]::GetFullPath($Target)
    if ($t.Equals($b, [System.StringComparison]::OrdinalIgnoreCase)) { return '.' }
    $prefix = $b + '\'
    if ($t.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $t.Substring($prefix.Length)
    }
    return $null
}

function Set-ClipboardText {
    param([string]$Text)
    try {
        Set-Clipboard -Value $Text -ErrorAction Stop
        return
    } catch { }
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    [System.Windows.Forms.Clipboard]::SetText($Text)
}

try {
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $fullPath)) {
        throw "Путь не существует: $fullPath"
    }

    if ($Mode -eq 'Full') {
        $text = $fullPath
    }
    else {
        $parent = Split-Path -Parent $fullPath
        $repoRoot = Get-RepositoryRoot -Directory $parent
        $baseDir = if ($repoRoot) { $repoRoot } else { $env:USERPROFILE }
        $text = Get-RelativeTo -Base $baseDir -Target $fullPath
        if ([string]::IsNullOrEmpty($text)) { $text = $fullPath }
    }

    Set-ClipboardText -Text $text
    Write-Log ("OK mode={0} copied={1}" -f $Mode, $text)
}
catch {
    Write-Log ("FAIL mode={0} path={1} error={2}" -f $Mode, $Path, $_.Exception.Message)
    exit 1
}
