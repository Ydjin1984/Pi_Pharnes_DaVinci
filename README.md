# Pi Pharnes DaVinci

Русская сборка [pi](https://github.com/earendil-works/pi) — минималистичного AI-агента для терминала.
Ставится одной командой: **pi + веб-поиск + Context7 + русское меню слэш-команд + `pi update`**.

> pi — это harness: маленькое ядро (read / bash / edit / write) и всё остальное расширениями.
> Эта сборка добавляет то, чего в нём нет «из коробки»: доступ в интернет, актуальную документацию
> библиотек, русский интерфейс меню и обновление, которое не сбрасывает перевод.

---

## Что внутри

| Компонент | Что даёт |
|---|---|
| `payload/extensions/websearch.ts` | Инструменты `web_search` и `web_fetch` без API-ключей: DuckDuckGo → Bing, при блокировке — через ридер `r.jina.ai` |
| `payload/scripts/pi-ru-commands.mjs` | Перевод меню по `/` на русский: 24 встроенные команды + `mcp` и `llama` |
| `payload/scripts/pi-configure.mjs` | Идемпотентная настройка: `selfUpdateCommand`, MCP `context7`, `system-prompt.md`, `AGENTS.md` |
| `payload/scripts/pi-self-update.ps1` / `.sh` | То, что запускает `pi update`: ставит новую версию, заново переводит меню, обновляет веб-поиск |
| `payload/scripts/check-integrity.mjs` | Проверка целостности пакета pi: все относительные импорты бандла разрешаются |
| `payload/config/` | Шаблоны: `mcp.json` (Context7), `system-prompt.md`, `AGENTS.md` (язык + правила поиска) |
| `install.ps1` | Установщик для Windows |
| `install.sh` | Установщик для Linux / macOS |
| `config/` | Примеры: локальная модель, настройки, короткий AGENTS |

---

## Установка одной командой

### Windows (PowerShell)

```powershell
powershell -ExecutionPolicy Bypass -c "iwr -useb https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.ps1 -OutFile $env:TEMP\pi-setup.ps1; & $env:TEMP\pi-setup.ps1"
```

### Linux / macOS

```bash
curl -fsSL https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.sh | bash
```

### Или через git

```bash
git clone https://github.com/Ydjin1984/Pi_Pharnes_DaVinci.git
cd Pi_Pharnes_DaVinci
powershell -ExecutionPolicy Bypass -File install.ps1   # Windows
bash install.sh                                        # Linux / macOS
```

После установки запустите:

```
pi
```

и нажмите `/` — меню будет на русском.

---

## Что делает установщик

1. **Проверяет Node.js** (нужен 22.19 или новее).
2. **Ставит pi** глобально: `npm install -g @earendil-works/pi-coding-agent`. Если pi уже стоит — пропускает шаг (переустановка: `-Force` / `--force`).
3. **Копирует `websearch.ts`** в `~/.pi/agent/extensions/`. Старый файл, если отличался, сохраняется рядом с суффиксом `.bak-<дата>`.
4. **Копирует скрипты** в `~/.pi/agent/scripts/`: русификацию и скрипт самообновления (`tools/` больше не используется — см. ниже).
5. **Настраивает конфиги** через `pi-configure.mjs`:
   - добавляет MCP-сервер `context7` в `mcp.json` (если его там ещё нет);
   - создаёт `system-prompt.md` и `AGENTS.md`, если их нет — существующие **не трогает**;
   - прописывает `selfUpdateCommand` в `settings.json`, чтобы `pi update` возвращал перевод.
6. **Применяет русификацию меню** — запускает `pi-ru-commands.mjs`, который правит описания команд в бандле pi.
7. **Ничего не перезаписывает без нужды**: ваши `settings.json`, `models.json`, `auth.json`, `AGENTS.md` и сессии не трогаются.

Проверить без изменений:

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 -DryRun
```

```bash
bash install.sh --dry-run
```

Полезные флаги:

| Флаг (Windows / Unix) | Что делает |
|---|---|
| `-SkipPi` / `--skip-pi` | не ставить pi, только расширения и конфиги |
| `-NoConfig` / `--no-config` | не трогать `mcp.json`, `system-prompt.md`, `AGENTS.md` |
| `-NoHook` / `--no-hook` | не прописывать `selfUpdateCommand` |
| `-Force` / `--force` | переустановить pi и перезаписать расширение |

---

## Если при старте: `Error: MCP failed to load: Cannot find module .../runtime-XXXX.js`

Это не сбой pi и не сбой сборки — это след обновления: `npm install -g` пишет пакет **пофайлово** (около 120 пакетов, несколько минут),
и если в этот момент запустить pi, он подхватывает бандл, который ссылается на ещё не записанный чанк.

Лечение: дождаться окончания `pi update` и **перезапустить pi**. Если ошибка осталась — пакет действительно неполный:

```powershell
node "$env:USERPROFILE\.pi\agent\scripts\check-integrity.mjs"      # покажет, каких файлов нет
npm install -g @earendil-works/pi-coding-agent@latest --force       # переустановить
node "$env:USERPROFILE\.pi\agent\scripts\pi-ru-commands.mjs"      # вернуть русское меню
```

```bash
node ~/.pi/agent/scripts/check-integrity.mjs
npm install -g @earendil-works/pi-coding-agent@latest --force && node ~/.pi/agent/scripts/pi-ru-commands.mjs
```

Начиная с этой версии `pi update` сам вызывает `check-integrity.mjs` после установки и при необходимости переустанавливает пакет.

---

## Совместимость с pi 1.8+ (почему `scripts/`, а не `tools/`)

В pi 0.35 каталоги `hooks/` и `tools/` объединили в `extensions/`, и начиная с 1.8 старые каталоги считаются устаревшими:

```
Warning: Global tools/ directory contains custom tools. Custom tools have been merged into extensions.
Warning: Project tools/ directory contains custom tools. Custom tools have been merged into extensions.
Move your extensions to the extensions/ directory.
Press any key to continue...
```

Это не ошибка запуска, но и не норма: pi больше не загружает ничего из `tools/`, а сам каталог теперь служебный —
в нём ожидаются только бинарники `fd` / `rg` (pi переносит их в `bin/`). Наши скрипты — не расширения pi,
поэтому они переехали в нейтральный каталог `~/.pi/agent/scripts/`:

| Файл | Зачем |
|---|---|
| `scripts/pi-ru-commands.mjs` | русское меню по `/` |
| `scripts/pi-self-update.ps1` / `.sh` | то, что вызывает `pi update` |

Установщик сам переносит `pi-*` из старого `~/.pi/agent/tools/` в `scripts/` и убирает пустой каталог.
Если правите вручную (PowerShell):

```powershell
$a = "$env:USERPROFILE\.pi\agent"
New-Item -ItemType Directory "$a\scripts" -Force | Out-Null
Get-ChildItem "$a\tools\pi-*" | ForEach-Object { Move-Item $_.FullName "$a\scripts\" -Force }
Remove-Item "$a\tools" -Recurse -Force -ErrorAction SilentlyContinue
```

Свои тулы и хуки кладите в `extensions/` (`*.ts` / `*.js`, один уровень вложенности) — `tools/` больше не поддерживается.

---

## Обновление: `pi update`

В pi уже есть встроенная команда обновления. В этой сборке она настроена так, что **не сбрасывает перевод меню**:

```bash
pi update            # обновить pi, если вышла новая версия
pi update --force    # переустановить текущую версию (подтянуть свежую русификацию и websearch)
pi update --all      # pi + все установленные пакеты расширений
pi update --models   # обновить каталоги моделей
```

Как это работает: в `~/.pi/agent/settings.json` лежит

```json
"selfUpdateCommand": ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
  "C:\\Users\\<вы>\\.pi\\agent\\scripts\\pi-self-update.ps1", "{installSpec}", "{version}"]
```

Когда pi видит новую версию, он вызывает этот скрипт вместо обычного `npm install`. Скрипт:

1. ставит новую версию (`npm install -g {installSpec}`);
2. заново применяет русское меню (`pi-ru-commands.mjs`);
3. обновляет `websearch.ts` из этого репозитория (если файл изменился).
4. проверяет целостность пакета (`check-integrity.mjs`): npm пишет файлы пофайлово, и оборванная установка оставляет бандл со ссылкой на недописанный чанк; если так — установка повторяется.

На Linux/macOS в `selfUpdateCommand` прописывается `bash` и `pi-self-update.sh`.

Обновить **только перевод и расширение**, без переустановки pi (быстро, без npm):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.pi\agent\scripts\pi-self-update.ps1" -SkipNpm
```

```bash
bash ~/.pi/agent/scripts/pi-self-update.sh --skip-npm
```

Перезапустите pi после обновления. Если перевод всё же слетел (например, pi обновили вручную через `npm`):

```powershell
node "$env:USERPROFILE\.pi\agent\scripts\pi-ru-commands.mjs"
```

---

## Русское меню

Меню по `/` берёт описания из массива `BUILTIN_SLASH_COMMANDS` внутри бандла pi.
Скрипт `pi-ru-commands.mjs` находит этот массив по маркеру и заменяет только строки описаний — код, флаги и подсказки аргументов остаются как есть.

```
→ settings        Открыть меню настроек
  model           Выбрать модель (откроется окно выбора)
  tree            Дерево сессии (переключение веток)
  thinking        Задать уровень размышлений
  scoped-models   Модели для перебора по Ctrl+P: включить/отключить
```

Скрипт идемпотентный: повторный запуск ничего не портит.

```powershell
node "$env:USERPROFILE\.pi\agent\scripts\pi-ru-commands.mjs"           # применить
node "$env:USERPROFILE\.pi\agent\scripts\pi-ru-commands.mjs" --check   # только показать
node "$env:USERPROFILE\.pi\agent\scripts\pi-ru-commands.mjs" --restore # вернуть английский
```

Если в новой версии pi появятся новые команды, скрипт покажет их строкой `БЕЗ ПЕРЕВОДА`.

---

## Веб-поиск

В pi нет встроенного доступа в интернет — агент отвечает по памяти и выдумывает факты.
Расширение `websearch.ts` добавляет два инструмента:

| Инструмент | Что делает |
|---|---|
| `web_search` | Поиск: DuckDuckGo (html → lite) → Bing |
| `web_fetch` | Загружает страницу, вырезает скрипты и стили, отдаёт читаемый текст |

Фишка: если провайдер режет прямой запрос (403 / пустая страница / обрыв), тот же запрос идёт через серверный ридер `r.jina.ai` — он скачивает страницу со своего IP и возвращает готовый текст. Поэтому поиск работает и в сетях с блокировками.

Агент вызывает инструменты сам, когда нужны свежие данные. Чтобы он делал это чаще, установщик кладёт `AGENTS.md` с правилом:

> Для актуальных фактов (версии, цены, новости, документация) используй `web_search` и `web_fetch`, не отвечай по памяти.

---

## Context7 — актуальная документация библиотек

Установщик добавляет MCP-сервер `context7` (`https://mcp.context7.com/mcp`) в `mcp.json`.
Ключ не нужен — сервер публичный, с лимитами.

Агент использует его, когда вы говорите «проверь через контекст 7», «посмотри в контекст 7», «через context7»,
или когда нужен актуальный синтаксис библиотеки.

```
mcp__context7__resolve-library-id({ "query": "react hooks" })
mcp__context7__query-docs({ "libraryId": "/facebook/react", "question": "useState" })
```

Проверить, что сервер виден pi:

```bash
pi mcp list
```

---

## Язык и правила агента

`AGENTS.md` в `~/.pi/agent/` задаёт русский язык ответов и порядок работы с поиском.
Установщик создаёт его **только если файла нет** — ваш собственный `AGENTS.md` не перезаписывается.

Шаблон лежит в `payload/config/AGENTS.md`; `system-prompt.md` — короткая инструкция про Context7.

---

## Настройка модели

pi работает с любым OpenAI-совместимым API. Пример локального провайдера — `config/models.example.json`
(в нём `http://127.0.0.1:8091/v1` и модель `Kibborg_Flash_v5.7` — замените на свои).

Скопируйте в `~/.pi/agent/models.json` и поправьте `baseUrl` / `id`:

```json
{
  "providers": {
    "local": {
      "baseUrl": "http://127.0.0.1:8091/v1",
      "api": "openai-completions",
      "apiKey": "local",
      "models": [{ "id": "Kibborg_Flash_v5.7", "name": "Kibborg Flash v5.7 (local)" }]
    }
  }
}
```

Затем в pi: `/model` → выбрать провайдера и модель.

---

## Что не входит

- `cbmem.ts` (граф кода codebase-memory-mcp) — генерируется сторонним инструментом и содержит абсолютный путь к его exe.
- Скиллы — ставятся отдельно (`pi install`, `~/.pi/agent/skills`).
- История сессий и `auth.json` — личные данные, в репозиторий не попадают.

---

## Требования

- Node.js **22.19+**
- Windows 10/11, Linux или macOS
- Интернет для установки (npm), работы веб-поиска и Context7

---

## English

Russian build of [pi](https://github.com/earendil-works/pi): adds keyless `web_search` / `web_fetch`
(DuckDuckGo/Bing with `r.jina.ai` fallback), Context7 MCP, Russian slash-command menu, and a
`pi update` hook that re-applies the translation after every upgrade.

```bash
# Windows
powershell -ExecutionPolicy Bypass -c "iwr -useb https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.ps1 -OutFile $env:TEMP\pi-setup.ps1; & $env:TEMP\pi-setup.ps1"
# Linux / macOS
curl -fsSL https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.sh | bash
```

Then run `pi` and press `/`. To update: `pi update`.

---

## Лицензия

MIT — см. [LICENSE](LICENSE).
