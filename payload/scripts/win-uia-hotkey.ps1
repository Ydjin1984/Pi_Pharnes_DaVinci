#requires -version 5.1
<#
    win-uia-hotkey.ps1 — перехват управления у агента.

    Висит скрытым окном и ждёт Ctrl+Alt+Shift+Backspace. При нажатии создаёт
    файл-флаг: движок перед каждым действием проверяет его и отказывается
    работать, пока пользователь не вернёт управление командой /computer allow.

    Запускается расширением computer-use.ts, только когда разрешение выдано.
    Глобальную горячую клавишу нельзя повесить из Node без нативных модулей,
    поэтому это отдельный маленький процесс на WinForms.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$FlagPath
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class HotkeyForm : Form {
    [DllImport("user32.dll")]
    public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")]
    public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    private const int WM_HOTKEY = 0x0312;
    private const uint MOD_ALT = 0x0001;
    private const uint MOD_CONTROL = 0x0002;
    private const uint MOD_SHIFT = 0x0004;
    private const uint VK_BACK = 0x08;

    public int HotkeyId = 0xB001;
    public string FlagPath = "";
    public bool Registered = false;

    public HotkeyForm() {
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.None;
        Opacity = 0;
        Size = new System.Drawing.Size(1, 1);
        StartPosition = FormStartPosition.Manual;
        Location = new System.Drawing.Point(-3000, -3000);
    }

    protected override void OnHandleCreated(EventArgs e) {
        base.OnHandleCreated(e);
        Registered = RegisterHotKey(Handle, HotkeyId, MOD_ALT | MOD_CONTROL | MOD_SHIFT, VK_BACK);
        Console.Out.WriteLine(Registered ? "REGISTERED" : "FAILED");
        Console.Out.Flush();
    }

    protected override void WndProc(ref Message m) {
        if (m.Msg == WM_HOTKEY && m.WParam.ToInt32() == HotkeyId) {
            try { File.WriteAllText(FlagPath, DateTime.Now.ToString("o")); } catch { }
            Close();
            Application.Exit();
            return;
        }
        base.WndProc(ref m);
    }

    protected override void OnFormClosed(FormClosedEventArgs e) {
        try { UnregisterHotKey(Handle, HotkeyId); } catch { }
        base.OnFormClosed(e);
    }
}
'@

$form = New-Object HotkeyForm
$form.FlagPath = $FlagPath

# Создаём handle заранее, чтобы узнать, удалось ли занять сочетание.
$null = $form.Handle
if (-not $form.Registered) {
    [Console]::Error.WriteLine('Ctrl+Alt+Shift+Backspace уже занят другой программой')
    exit 2
}

[System.Windows.Forms.Application]::Run($form)
exit 0
