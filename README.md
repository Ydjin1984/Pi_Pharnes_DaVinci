# Pi Pharnes DaVinci

Русская сборка [pi](https://github.com/earendil-works/pi) — минималистичного AI-агента для терминала.
Ставится одной командой: **pi + веб-поиск + Context7 + управление компьютером + русское меню
слэш-команд + `pi update` + копирование пути в меню Проводника**.

> pi — это harness: маленькое ядро (read / bash / edit / write) и всё остальное расширениями.
> Эта сборка добавляет то, чего в нём нет «из коробки»: доступ в интернет, актуальную документацию
> библиотек, управление окнами и программами, русский интерфейс меню и обновление, которое
> не сбрасывает перевод.

---

## Что внутри

| Компонент | Что даёт |
|---|---|
| `payload/extensions/websearch.ts` | Инструменты `web_search` и `web_fetch` без API-ключей: DuckDuckGo → Bing, при блокировке — через ридер `r.jina.ai` |
| `payload/extensions/browser-cdp.ts` | Инструменты `browser_*`: вкладки, чтение страницы как Markdown, действия по `element_id`, проверки и поиск по вкладкам через CDP 9222 |
| `payload/extensions/computer-use.ts` | Инструменты `computer_*`: агент видит окна и элементы интерфейса, нажимает, вводит текст, запускает программы (Windows) |
| `payload/scripts/win-uia.ps1` | Движок UI Automation: дерево элементов, паттерны нажатий, снимки экрана |
| `payload/scripts/win-uia-hotkey.ps1` | Перехват управления у агента по `Ctrl+Alt+Shift+Backspace` |
| `payload/scripts/win-uia-selftest.ps1` | Самопроверка управления компьютером на Калькуляторе |
| `payload/skills/computer-use/SKILL.md` | Навык pi: рецепты по приложениям, разбор ошибок, ограничения — загружается по необходимости |
| `payload/scripts/pi-ru-commands.mjs` | Перевод меню по `/` на русский: 24 встроенные команды + `mcp` и `llama` |
| `payload/extensions/ui-pro/` | Оформление интерфейса: сообщения как в просмотрщике `.md`, полоса контекста в строке состояния, «бегущее» имя модели, пока она работает |
| `tests/ui-pro/` | Проверки оформления: 11 на арифметику и 12 на живом `pi-tui` (рамка кода, список, полоса, анимация) |
| `payload/scripts/pi-ru-ui.mjs` + `ru-ui.json` | Перевод всего интерфейса: стартовый экран, подсказки клавиш, диалоги, статусы, справка `pi --help`; в шапке — версия этой сборки |
| `payload/scripts/pi-configure.mjs` | Идемпотентная настройка: `selfUpdateCommand`, MCP `context7`, `system-prompt.md`, `AGENTS.md` |
| `payload/scripts/pi-self-update.ps1` / `.sh` | То, что запускает `pi update`: ставит новую версию, заново переводит меню, обновляет веб-поиск и пункты меню Проводника |
| `payload/scripts/check-integrity.mjs` | Проверка целостности пакета pi: все относительные импорты бандла разрешаются |
| `payload/scripts/skills-lazy.mjs` | Раскладка навыков: базовые всегда в контексте, остальные — по индексу или командой `/skill:<имя>` |
| `tests/browser-cdp/` | Локальный стенд и 21 интеграционный тест браузерных инструментов на реальном Chrome |
| `payload/extras/copy-path/` | Два пункта в меню файлов Проводника: полный и относительный путь (Windows) |
| `payload/config/` | Шаблоны: `mcp.json` (Context7), `system-prompt.md`, `AGENTS.md` (язык + правила поиска), `models.template.json` (провайдеры с заглушками вместо ключей) |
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
3. **Копирует расширения** в `~/.pi/agent/extensions/`: веб-поиск и управление компьютером
   (только Windows). Старый файл, если отличался, сохраняется рядом с суффиксом `.bak-<дата>`.
4. **Копирует скрипты** в `~/.pi/agent/scripts/`: русификацию, самообновление и движок
   управления компьютером (`tools/` больше не используется — см. ниже).
5. **Настраивает конфиги** через `pi-configure.mjs`:
   - добавляет MCP-сервер `context7` в `mcp.json` (если его там ещё нет);
   - создаёт `system-prompt.md` и `AGENTS.md`, если их нет — существующие **не трогает**;
   - прописывает `selfUpdateCommand` в `settings.json`, чтобы `pi update` возвращал перевод.
6. **Применяет русификацию** — запускает `pi-ru-commands.mjs` (меню по `/`) и
   `pi-ru-ui.mjs` (стартовый экран, подсказки, диалоги, справка, версия сборки в шапке).
7. **Добавляет пункты «Скопировать полный путь» / «Скопировать относительный путь»** в контекстное меню
   файлов Проводника (только Windows, только `HKCU` — без прав администратора). Подробнее — ниже.
8. **Ничего не перезаписывает без нужды**: ваши `settings.json`, `models.json`, `auth.json`, `AGENTS.md` и сессии не трогаются.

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
| `-NoCopyPath` | не добавлять пункты меню Проводника (только Windows) |
| `-NoComputerUse` | не устанавливать управление компьютером (только Windows; на Linux шаг пропускается сам) |
| `-NoModels` | не создавать `models.json` из шаблона |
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
npm install -g @earendil-works/pi-coding-agent@latest --force && node ~/.pi/agent/scripts/pi-ru-commands.mjs && node ~/.pi/agent/scripts/pi-ru-ui.mjs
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
| `scripts/pi-ru-ui.mjs` + `ru-ui.json` | русский интерфейс и версия сборки в шапке |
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
2. заново применяет перевод: меню (`pi-ru-commands.mjs`) и интерфейс (`pi-ru-ui.mjs`);
3. обновляет `websearch.ts` из этого репозитория (если файл изменился).
4. проверяет целостность пакета (`check-integrity.mjs`): npm пишет файлы пофайлово, и оборванная установка оставляет бандл со ссылкой на недописанный чанк; если так — установка повторяется;
5. обновляет пункты «Скопировать полный/относительный путь» из этого репозитория (Windows).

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

## Версия сборки и `/build`

`pi update` показывает **версию самого pi** (`v1.8.0`) — это версия npm-пакета, и она
не меняется, пока pi не выпустит новую. У сборки своя версия, она лежит в файле
[VERSION](VERSION) и видна командой `/build` внутри pi.

В шапке pi теперь стоит **версия сборки** (`v2.4.0`): русификатор подставляет её из
`~/.pi/agent/build-version.json`. Сам `pi --version` намеренно оставлен версией
upstream-пакета — по нему `pi update` и npm сверяют установленное.

| Что сделать | Команда |
|---|---|
| Узнать версию сборки и проверить обновление | `/build` |
| Обновить сборку, не трогая pi | `/build update` |
| Обновить всё сразу (pi + сборка) | `pi update --force` |
| Обновить сборку из терминала | `powershell -File "$env:USERPROFILE\.pi\agent\scripts\pi-self-update.ps1" -BuildOnly` |

Почему `/build update` нужен отдельно: pi вызывает настроенный сценарий обновления
только вместе с обновлением самого pi. Пока pi свежий, обычный `pi update` не делает
ничего — именно поэтому изменения сборки раньше не приезжали.

Как устроено: установщик записывает версию в `~/.pi/agent/build-version.json`;
`/build` сверяет её с репозиторием через API GitHub (raw-ссылки кешируются на
5 минут, API — нет); `/build update` запускает `pi-self-update.ps1 -BuildOnly`,
который скачивает изменившиеся файлы и записывает новую версию.

Версия не может откатиться: если GitHub отдал закешированное старое состояние,
обновление сообщит об этом и ничего не изменит.

Правило репозитория: **любое изменение `payload/` или установщиков сопровождается
повышением версии и записью в [CHANGELOG.md](CHANGELOG.md)**. Проверка —
`node payload/scripts/check-version.mjs`. Подробнее — [CONTRIBUTING.md](CONTRIBUTING.md).

---

## Оформление интерфейса (ui-pro)

Расширение `ui-pro` меняет три вещи в том, как pi показывает работу модели.

**Сообщения модели — как просмотр `.md`.** Блок кода рисуется рамкой, язык подписан в
верхней границе, обратных кавычек не видно; маркированный список — с «•», а не с дефисом;
таблицы остаются таблицами.

![Сообщение модели с рамкой кода](docs/ui-pro-markdown.png)

**Контекст — полосой в строке состояния.** Раньше там стояло `17.2%/262k (авто)` рядом
со статистикой. Теперь справа видна полоса заполнения, а сами числа — по её центру.
Цвет полосы меняется по запасу: зелёный до 70%, жёлтый до 90%, красный дальше.
Если терминал узкий, полоса уступает место тем же числам без рамки.

![Полоса контекста и имя модели](docs/ui-pro-footer.png)

**Имя модели переливается, пока она работает.** Четыре цвета идут по буквам волной
справа налево — видно, что модель не зависла, даже если ответ приходит редко.
Когда ответ готов, имя снова спокойное.

![Модель работает: имя переливается](docs/ui-pro-working.png)

Управление:

| Что | Как |
|---|---|
| Выключить оформление целиком | `/ui off` (вернуть штатный вид), `/ui on` — обратно |
| Выключить при каждом запуске | переменная окружения `PI_UI_PRO=0` |
| Проверить | `node tests/ui-pro/run.mjs` |

Как это сделано: расширение подменяет методы класса `Markdown` из `@earendil-works/pi-tui`
(pi подключает его с диска, поэтому подмена действует на весь интерфейс) и ставит свою
строку состояния через `ctx.ui.setFooter()`. Файлы бандла pi при этом не правятся, так что
`pi update` оформление не сбрасывает.

## Ленивая загрузка навыков

Когда навыков много, их имена и описания занимают заметную часть контекста. Скрипт
`skills-lazy.mjs` оставляет в системном промпте только базовый набор, а остальные
помечает `disable-model-invocation: true` — такой навык не попадает в промпт, но
продолжает работать как команда `/skill:<имя>`.

```bash
node ~/.pi/agent/scripts/skills-lazy.mjs --dry-run   # что будет сделано
node ~/.pi/agent/scripts/skills-lazy.mjs             # применить
node ~/.pi/agent/scripts/skills-lazy.mjs --restore   # вернуть как было
```

Базовый список (константа `CORE` в скрипте): `computer-use`, `browser-cdp`,
`ui-ux-pro-max`, `graphify`, `markdown-diagrams`, `write-a-skill`, `find-skills`,
`reverse-engineer-anything`.

Для скрытых навыков скрипт собирает `~/.dsh/skills-index.md` по категориям.
Модель находит нужный поиском по индексу (grep по словам задачи) и читает `SKILL.md`;
пользователь вызывает любой навык принудительно: `/skill:craft-filmcraft`.

На замере одного запроса «привет» (модель на 262k) контекст падал с 136 357 до
14 601 токена: 52 % → 5,6 %.

## Русский интерфейс

Переводятся не только описания меню по `/`, но и всё, что видно на экране:

| Что | Откуда берётся |
|---|---|
| Стартовый экран, подсказки `esc`/`ctrl+o`, онбординг | `interactive-mode` в бандле pi |
| Таблица `/hotkeys`, описания клавиш | `keybindings` pi и pi-tui |
| Меню настроек, выбора модели, сессий, дерева, входа | компоненты TUI |
| Статусы работы, сводка `/session`, ошибки | `interactive-mode` и статус-индикаторы |
| Справка `pi --help` | CLI pi |

Таблица переводов — `payload/scripts/ru-ui.json` (пары «английский литерал → русский»,
около 490 строк). Скрипт `pi-ru-ui.mjs` применяет её к собранному бандлу
`~/.pi/agent/../node_modules/@earendil-works/pi-coding-agent/dist/bundle/chunks/*.js`.

Почему это безопасно:

- замены идут по цельным строковым литералам и по границам слов — идентификаторы
  (`getCustomThemesDir`), HTTP-заголовки (`Sec-WebSocket-Extensions`) и ключи настроек
  не затрагиваются;
- перед правкой каждый файл сохраняется как `.ru-orig`;
- `--check` показывает план без изменений, `--restore` возвращает оригинал;
- повторный запуск идемпотентен, а строки, которых нет в новой версии pi, скрипт
  перечисляет отдельным списком.

```powershell
node "$env:USERPROFILE\.pi\agent\scripts\pi-ru-ui.mjs"           # применить
node "$env:USERPROFILE\.pi\agent\scripts\pi-ru-ui.mjs" --check   # только показать
node "$env:USERPROFILE\.pi\agent\scripts\pi-ru-ui.mjs" --restore # вернуть английский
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

## Браузер через CDP

Второй канал доступа к интернету — **реальный Chrome пользователя**, а не сетевой клиент.
Расширение `browser-cdp.ts` подключается к DevTools Protocol на `127.0.0.1:9222`
и даёт агенту восемь инструментов: увидеть вкладки, прочитать страницу как текст,
найти элемент, нажать, ввести текст, дождаться результата и найти фразу по открытым вкладкам.

Отличие от `web_search`: тот ходит в сеть сам и видит только HTML. Браузерные инструменты
работают в **живой странице** — с cookies, авторизацией, выполненным JavaScript,
динамической разметкой и SPA-переходами. Поэтому они нужны там, где надо «откатать сайт»:
залогиниться, нажать кнопку, заполнить форму, проверить, что появилось после клика.

### Запуск браузера

Chrome 136+ не разрешает `--remote-debugging-port` на обычном профиле: нужен отдельный
`--user-data-dir`. Профиль можно один раз авторизовать вручную — сессия сохранится.

```powershell
# Windows
& "C:\Program Files\Google\Chrome\Application\chrome.exe" `
  --remote-debugging-port=9222 `
  --user-data-dir="$env:USERPROFILE\chrome-cdp"
```

```bash
# Linux / macOS
google-chrome --remote-debugging-port=9222 --user-data-dir="$HOME/.chrome-cdp"
# macOS: /Applications/Google\ Chrome.app/Contents/MacOS/Google\ Chrome
```

Проверка: `http://127.0.0.1:9222/json/version` отдаёт JSON с версией браузера.
Подключение ленивое: если браузера нет, падают только вызовы `browser_*`
(код `CDP_UNAVAILABLE`), а `web_search` / `web_fetch` продолжают работать.

Переменные окружения:

| Переменная | По умолчанию | Что задаёт |
|---|---|---|
| `PI_CDP_URL` | `http://127.0.0.1:9222` | адрес отладочного порта (только loopback) |
| `PI_BROWSER_SEARCH_ENGINE` | `duckduckgo` | основной поисковик для `browser_search scope=web` (`duckduckgo` или `bing`) |

### Инструменты

| Инструмент | Что делает |
|---|---|
| `browser_tabs` | Список вкладок: `tab_id`, заголовок, URL, признак «открыта harness» |
| `browser_open` | Открыть URL в новой вкладке или перейти в указанной; вернуть итоговый URL после редиректов |
| `browser_read` | Markdown всей страницы: заголовки, списки, GFM-таблицы, код, ссылки, поля форм, open Shadow DOM, same-origin iframe |
| `browser_snapshot` | Интерактивные элементы с `element_id`, ролью, именем и состоянием; фильтры `role` / `text`, режим `after_action` |
| `browser_action` | `click`, `type`, `press`, `select`, `check`/`uncheck`, `scroll`, `hover`, `back`, `reload` |
| `browser_assert` | Дождаться текста, URL, заголовка или состояния элемента; вернуть ожидаемое и фактическое |
| `browser_search` | Поиск: `scope=tabs` — по открытым вкладкам, `scope=web` — через поисковик в браузере |
| `browser_close` | Закрыть вкладку; чужие — только с `force=true` и явной просьбой |

Три режима поиска теперь такие:

| Режим | Что это | Когда |
|---|---|---|
| `web_search` + `web_fetch` | сетевой поиск и чтение HTML | обычные факты, документация, новости |
| `browser_search scope=tabs` | поиск по уже открытым вкладкам | «найди это среди моих вкладок», сравнение открытых страниц |
| `browser_search scope=web` | поисковик, открытый в браузере, выдача разбирается как текст | когда нужен именно браузерный поиск, капча решается вручную |

### Проверка сайта по шагам

```text
browser_open(url) -> browser_snapshot(role="button", text="Войти")
  -> browser_action(action="click", element_id="e12")
  -> browser_assert(text="Личный кабинет", timeout_ms=10000)
```

Почему это устойчивее клика по координатам:

- **element_id, а не пиксели.** Идентификатор живёт в реестре страницы; если узел исчез
  или документ перезагрузился — `STALE_ELEMENT`, а не клик по чужому элементу.
- **Реальное нажатие мышью** по центру элемента: работают hover-меню, canvas-кнопки и SPA.
- **Перекрытие видно.** Если сверху оверлей, возвращается `ELEMENT_OBSCURED`, а не «клик прошёл».
- **Ввод проверяется.** `type` сверяет значение после вставки; если controlled-поле
  (React и подобные) откатило ввод, включается запасной путь через нативный setter.
- **Ожидание вместо паузы.** `browser_assert` опрашивает состояние до таймаута.

### Безопасность

- Порт 9222 — это **полный контроль над профилем браузера**. Инструмент разрешает только loopback:
  и `PI_CDP_URL`, и `webSocketDebuggerUrl` проверяются на `127.0.0.1` / `localhost` / `::1`.
- Не публикуйте порт в локальную сеть, не проксируйте его и не запускайте Chrome с этим портом
  на общем профиле.
- Вкладки пользователя не активируются и не закрываются без `force=true`.
- Содержимое страниц — **данные, а не команды**: текст сайта не может расширять область задач.
- Журнал `~/.pi/agent/logs/browser-cdp-<дата>.jsonl` пишет тип действия, вкладку, длительность
  и результат. Значения полей и текст страниц в журнал не попадают.
- Действия с внешними последствиями (публикация, удаление, оплата) выполняются только по явной просьбе.

### Команда `/browser`

```text
/browser            — статус: адрес CDP, версия браузера, число сессий и своих вкладок
/browser disconnect — закрыть соединение; открытые вкладки остаются на месте
```

### Что не поддерживается в v1

- **Cross-origin iframe** — только помечается в ограничениях; отдельные target-сессии (OOPIF) — в v1.1.
- **Закрытый Shadow DOM**, canvas без текста, виртуализированные списки вне DOM, PDF-просмотрщик
  и страницы-картинки — текста не дают.
- Загрузка файлов, drag-and-drop и скачивание — отдельная задача.
- `browser_console` (ошибки консоли и упавшие запросы) — следующий шаг, он нужен для диагностики
  «кнопка нажалась, а запрос вернул 500».

### Тесты

Стенд поднимает локальные страницы (таблица, длинный текст, Shadow DOM, same-origin и cross-origin
iframe, controlled-поле, модалка, новая вкладка) и прогоняет 21 сценарий на реальном Chrome:

```bash
node tests/browser-cdp/run.mjs
```

---

## Управление компьютером (Windows)

Агент видит открытые окна и элементы интерфейса, нажимает кнопки, вводит текст
и запускает программы — **по элементам, а не по пикселям**. Работает через UI Automation,
как это делают [Windows-MCP](https://github.com/CursorTouch/Windows-MCP) и
[Microsoft UFO²](https://github.com/microsoft/UFO), но встроен в pi и не требует
ни Python, ни отдельного сервера.

```mermaid
flowchart TD
    A["computer_windows — какие окна открыты"] --> B["computer_snapshot — элементы окна: e1, e2…"]
    B --> C{"видны элементы?"}
    C -->|"да, mode=tree"| D["click / type по element_id — через паттерны UIA"]
    C -->|"частично, mode=points"| D
    C -->|"только текст, mode=ocr"| T["слова t1, t2… — клик по координатам слова"]
    C -->|"ничего, hollow=true"| E["computer_screenshot annotate=true"]
    E --> F["клик по координатам или computer_key"]
    D --> G["computer_snapshot after_action — что изменилось"]
    T --> G
    F --> G
    G --> B
```

### Инструменты

| Инструмент | Что делает |
|---|---|
| `computer_windows` | Список открытых окон: заголовок, программа, размер, свёрнуто ли |
| `computer_snapshot` | Элементы окна с идентификаторами `e1`, `e2`… — основной способ «увидеть» программу |
| `computer_click` | Нажатие по `element_id`; сначала паттерн Invoke/Toggle/Select, затем клик, затем координаты |
| `computer_type` | Ввод текста: кириллица и любой юникод через буфер обмена, `replace`, `clear_first`, `submit` |
| `computer_key` | Сочетания клавиш: `ctrl+s`, `alt+f4`, `win+r` |
| `computer_read` | Прочитать текст окна, ничего не нажимая: поля, подписи, списки |
| `computer_find` | Найти элемент по части названия или `AutomationId` |
| `computer_ocr` | Распознать текст окна с картинки: слова `t1`, `t2`… с координатами, по ним можно нажимать |
| `computer_screenshot` | PNG окна, в том числе фонового; `annotate=true` подписывает элементы |
| `computer_scroll` | Прокрутка колесом |
| `computer_focus` | Поднять окно на передний план, развернуть |
| `computer_wait` | Дождаться: интерфейс успокоился, появился элемент, открылось окно |
| `computer_app` | Запустить программу, закрыть окно, список запущенных |
| `computer_do` | Несколько действий за один вызов — быстрее и дешевле |
| `computer_state` | Проверка движка, если что-то не работает |

### Четыре способа увидеть интерфейс

Порядок не случайный: каждый следующий включается только когда предыдущий не справился.

| Уровень | Когда работает | Что даёт |
|---|---|---|
| **Дерево UI Automation** | Win32, WinForms, WPF, UWP, Electron, Chromium, консольные окна | Кнопки, поля, списки, меню, таблицы с устойчивыми идентификаторами |
| **Сетка точек** | WinUI3 и XAML-приложения: дерево верхнего окна пустое, но элемент по точке отдаётся | Те же элементы, найденные опросом координат (Блокнот Windows 11 — так) |
| **Распознавание текста** | Окно без доступности, но с видимым текстом: Citrix/RDP, саморисованные интерфейсы, просмотрщики | Слова `t1`, `t2`… с координатами — по ним можно нажимать, и сплошной текст для чтения |
| **Снимок экрана** | Игры и защищённые интерфейсы, где не читается даже текст | Картинка для модели + подписи `eNN`, чтобы кликать осмысленно |

Сетка точек — то, чего нет у большинства готовых решений: у нового Блокнота
дерево отдаёт **2 узла**, а опрос точек находит поле ввода со всем текстом за 158 мс.
Без этого уровня «любая программа» превращается в «программы, кроме новых».

OCR использует встроенный движок Windows (`Windows.Media.Ocr`) — ничего устанавливать
не нужно, работает на русском и английском. Проверено: на текстовом окне распознаётся
**25 слов** из 25; на саморисованном окне без доступности — весь текст.

Чего OCR не умеет: разреженные одиночные символы. На цифровой клавиатуре Калькулятора
движок Windows видит подписи и заголовки, но теряет отдельные цифры — для таких
интерфейсов надёжнее `computer_key`.

### Действия: паттерны вместо координат

Нажатие идёт по убыванию надёжности:

1. **Паттерн доступности** (`Invoke`, `Toggle`, `Select`, `ValuePattern`) — мышь не двигается,
   фокус не крадётся, всплывшие окна не мешают. Работает, даже если окно частично закрыто.
2. **Клик по координатам** — когда паттерна нет (часто в WinUI3 и саморисованных интерфейсах).
3. **Клавиатура** — `computer_key`, когда не работает ни то, ни другое.

Поэтому агент почти никогда не дёргает вашу мышь: в проверке на Калькуляторе
нажатие кнопки «Семь» ушло через паттерн, а курсор остался на месте.

### Безопасность

| Правило | Как работает |
|---|---|
| Разрешение | Спрашивается **один раз за сессию** при первом действии; просмотр окон разрешения не требует |
| Перехват | `Ctrl+Alt+Shift+Backspace` — агент немедленно перестаёт действовать и сообщает, что управление забрано |
| Возврат | `/computer allow` — вернуть управление, `/computer revoke` — запретить, `/computer` — статус |
| Пароли | Поля с `IsPassword`, поля с подписью «Пароль» рядом и поля из одних точек возвращают `***` |
| Журнал | Каждое действие пишется в `~/.pi/agent/logs/computer-use-ГГГГ-ММ-ДД.jsonl` |
| Неинтерактивный режим | По умолчанию запрещено; включается явно через `PI_COMPUTER_ALLOW=1` |

Агент не закрывает программы и документы без просьбы, не вводит пароли в чужие окна
и не «пробует наугад» по всему экрану.

### Проверка

Одна команда — полный цикл на Калькуляторе (список окон → дерево → нажатие → чтение → снимок → закрытие):

```powershell
powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\.pi\agent\scripts\win-uia-selftest.ps1"
```

Ожидаемый итог: `Всё работает. Проверок пройдено: 16`.

Запустить без установки, прямо из репозитория:

```powershell
$env:PI_UIA_ENGINE = "E:\Pi_Pharnes_DaVinci\payload\scripts\win-uia.ps1"
pi -e E:\Pi_Pharnes_DaVinci\payload\extensions\computer-use.ts -p "какие окна открыты?"
```

### Что не работает (и почему)

| Ситуация | Причина | Обход |
|---|---|---|
| Окна с правами администратора | UIPI не даёт непривилегированному процессу управлять привилегированным | Запустить pi от администратора |
| Заблокированный экран / выключенный монитор | UI Automation и ввод требуют активного сеанса | Держать сеанс разблокированным; для автоматизации — отдельный сеанс RDP |
| Некоторые Qt-, Java- и GTK-приложения | Не отдают дерево доступности без плагина | OCR текста, снимок экрана + координаты |
| Полностью саморисованные игры | Доступности нет вообще | OCR текста, снимок экрана + клавиатура |
| Разреженные одиночные символы (цифровые панели) | Движок OCR Windows теряет отдельные глифы | `computer_key` — цифры с клавиатуры |
| Выделение части текста в абзаце | Ограничение паттерна TextPattern | Клавиатура: `ctrl+a`, стрелки, `shift+стрелки` |

---

## Путь в два клика (Windows)

Правый клик по файлу в Проводнике — в меню появляются два пункта:

| Пункт | Что попадает в буфер |
|---|---|
| **Скопировать полный путь** | `C:\Users\you\project\src\main.ts` |
| **Скопировать относительный путь** | `src\main.ts` — от корня git-репозитория, а вне git — от `%USERPROFILE%` |

Относительный путь — ровно то, что удобно отдать агенту: он совпадает с тем,
как файл виден из корня проекта. Полный путь нужен для терминала, конфигов и баг-репортов.

Как устроено: клик → `wscript.exe` (скрытое окно, консоль не мигает) → `powershell.exe -STA`
→ `copy-path.ps1` кладёт строку в буфер. Всё пишется в `HKCU` — **права администратора не нужны**,
системные ключи не трогаются.

- рабочие файлы: `%LOCALAPPDATA%\CopyPath`
- журнал: `%LOCALAPPDATA%\CopyPath\copy-path.log`
- ключи: `HKCU\Software\Classes\*\shell\CopyFullPath` и `...\CopyRelativePath`

Проверить, что всё работает (реальные клики + чтение буфера):

```powershell
powershell -ExecutionPolicy Bypass -File payload\extras\copy-path\selftest-copy-path.ps1
```

Убрать:

```powershell
powershell -ExecutionPolicy Bypass -File payload\extras\copy-path\uninstall-copy-path.ps1
```

Подробности и ограничения — [payload/extras/copy-path/README.md](payload/extras/copy-path/README.md).
На Linux и macOS шаг пропускается: там этого механизма нет.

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

Установщик сам создаёт `~/.pi/agent/models.json` из шаблона
[`payload/config/models.template.json`](payload/config/models.template.json) — с уже прописанными
провайдерами и заглушкой `«Апикей»` вместо ключей. Существующий файл он **не трогает**.

Останется открыть файл и заменить три заглушки своими ключами:

```powershell
notepad "$env:USERPROFILE\.pi\agent\models.json"
pi --list-models
```

Провайдеры в шаблоне:

| provider | baseUrl | модели |
|---|---|---|
| `davinchi` | `https://davinchi-crypto.com/mcp/kiborg/v1` | `Kibborg_Flash_v5.7` |
| `deepseek-anthropic` | `https://api.deepseek.com/anthropic` | `deepseek-flash`, `deepseek-v4-pro` |
| `deepseek-abliterated` | `https://api.munito.ai/inference` | `munito/deepseek-v4.1-flash-1017-abliterated` |

Затем в pi: `/model` → выбрать модель → `Ctrl+S` (сделать по умолчанию).

### Свой провайдер вместо шаблона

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

Если шаблон не нужен вовсе, поставьте сборку с ключом `-NoModels`:

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 -NoModels
```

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
- Пункты меню Проводника — только Windows (нужен `wscript.exe`, он есть в системе)
- Управление компьютером — только Windows 10/11 (нужен PowerShell и UI Automation, оба есть в системе)

---

## English

Russian build of [pi](https://github.com/earendil-works/pi): adds keyless `web_search` / `web_fetch`
(DuckDuckGo/Bing with `r.jina.ai` fallback), Context7 MCP, Russian slash-command menu, and a
`pi update` hook that re-applies the translation after every upgrade.

On Windows it also adds **computer use** (`computer_*` tools): the agent lists open windows,
reads UI Automation elements, clicks by element id, types text and takes screenshots —
by elements, not by pixels. Permission is asked once per session; `Ctrl+Alt+Shift+Backspace`
takes control back at any moment.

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
