# CopyPath — путь в два клика

Два пункта в контекстном меню файлов Проводника:

| Пункт | Что попадает в буфер |
|---|---|
| **Скопировать полный путь** | `C:\Users\you\project\src\main.ts` |
| **Скопировать относительный путь** | `src\main.ts` — от корня git-репозитория, а вне git — от `%USERPROFILE%` |

Относительный путь — то, что удобно отдать агенту: он совпадает с тем, как
файл виден из корня проекта.

## Установка

Ставится вместе с Pi Pharnes DaVinci (шаг «Копирование пути»). Отдельно:

```powershell
powershell -ExecutionPolicy Bypass -File payload\extras\copy-path\install-copy-path.ps1
```

Никаких прав администратора: всё пишется в `HKCU`, системные ключи не трогаются.

## Проверка

```powershell
powershell -ExecutionPolicy Bypass -File payload\extras\copy-path\selftest-copy-path.ps1
```

Прогоняет реальные клики через `launch.vbs` и читает буфер: пробелы,
кириллица, git-корень, поведение вне git, наличие пунктов в меню.

## Удаление

```powershell
powershell -ExecutionPolicy Bypass -File payload\extras\copy-path\uninstall-copy-path.ps1
```

`-KeepFiles` оставит файлы, уберёт только пункты меню.

## Как устроено

Клик → `wscript.exe` (скрытое окно, консоль не мигает) →
`powershell.exe -STA` → `copy-path.ps1` кладёт строку в буфер.

- рабочие файлы: `%LOCALAPPDATA%\CopyPath`
- лог операций: `%LOCALAPPDATA%\CopyPath\copy-path.log`
- ключи реестра: `HKCU\Software\Classes\*\shell\CopyFullPath` и `...\CopyRelativePath`

Пункты регистрируются для **файлов**. Для папок добавьте те же два ключа
в `Software\Classes\Directory\shell`.

## Ограничения

- Только Windows (нужен `wscript.exe`).
- Один файл за клик: `MultiSelectModel = Document`.
