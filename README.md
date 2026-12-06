# Pi Pharnes DaVinci

Русская сборка [pi](https://github.com/earendil-works/pi) — минималистичного AI-агента для терминала.
Ставится одной командой: **pi + веб-поиск + русское меню слэш-команд**.

> pi — это harness: маленькое ядро (read / bash / edit / write) и всё остальное расширениями.
> Эта сборка добавляет то, чего в нём нет «из коробки»: доступ в интернет и русский интерфейс меню.

---

## Что внутри

| Компонент | Что даёт |
|---|---|
| `payload/extensions/websearch.ts` | Инструменты `web_search` и `web_fetch` без API-ключей: DuckDuckGo → Bing, при блокировке — через ридер `r.jina.ai` |
| `payload/tools/pi-ru-commands.mjs` | Перевод меню по `/` на русский: 24 встроенные команды + `mcp` и `llama` |
| `install.ps1` | Установщик для Windows |
| `install.sh` | Установщик для Linux / macOS |
| `config/` | Примеры конфигов: локальная модель, контекст агента |

---

## Установка одной командой

### Windows (PowerShell)

~~~powershell
powershell -ExecutionPolicy Bypass -c "iwr -useb https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.ps1 -OutFile $env:TEMP\pi-setup.ps1; & $env:TEMP\pi-setup.ps1"
~~~

### Linux / macOS

~~~bash
curl -fsSL https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.sh | bash
~~~

### Или через git

~~~bash
git clone https://github.com/Ydjin1984/Pi_Pharnes_DaVinci.git
cd Pi_Pharnes_DaVinci
powershell -ExecutionPolicy Bypass -File install.ps1   # Windows
bash install.sh                                        # Linux / macOS
~~~

После установки запустите:

~~~
pi
~~~

и нажмите `/` — меню будет на русском.

---

## Что делает установщик

1. **Проверяет Node.js** (нужен 22.19 или новее).
2. **Ставит pi** глобально: `npm install -g @earendil-works/pi-coding-agent`. Если pi уже стоит — пропускает шаг (переустановка: `-Force`).
3. **Копирует `websearch.ts`** в `~/.pi/agent/extensions/`. Старый файл, если отличался, сохраняется рядом с суффиксом `.bak-<дата>`.
4. **Применяет русификацию меню** — запускает `pi-ru-commands.mjs`, который правит описание команд в бандле pi.
5. **Ничего не перезаписывает без нужды**: ваши `settings.json`, `models.json`, `auth.json` и сессии не трогаются.

Проверить без изменений:

~~~powershell
powershell -ExecutionPolicy Bypass -File install.ps1 -DryRun
~~~

---

## Русское меню

Меню по `/` берёт описания из массива `BUILTIN_SLASH_COMMANDS` внутри бандла pi.
Скрипт `pi-ru-commands.mjs` находит этот массив по маркеру и заменяет только строки описаний — код, флаги и подсказки аргументов остаются как есть.

~~~
→ settings        Открыть меню настроек
  model           Выбрать модель (откроется окно выбора)
  tree            Дерево сессии (переключение веток)
  thinking        Задать уровень размышлений
  scoped-models   Модели для перебора по Ctrl+P: включить/отключить
~~~

Скрипт идемпотентный: повторный запуск ничего не портит.

~~~powershell
node "$env:USERPROFILE\.pi\agent\tools\pi-ru-commands.mjs"           # применить
node "$env:USERPROFILE\.pi\agent\tools\pi-ru-commands.mjs" --check   # только показать
node "$env:USERPROFILE\.pi\agent\tools\pi-ru-commands.mjs" --restore # вернуть английский
~~~

### После обновления pi

Обновление перезаписывает бандл, и перевод слетает. Вернуть его:

~~~powershell
node "$env:USERPROFILE\.pi\agent\tools\pi-ru-commands.mjs"
~~~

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

Агент вызывает инструменты сам, когда нужны свежие данные. Чтобы он делал это чаще, добавьте в `AGENTS.md` проекта правило:

~~~markdown
- Для актуальных фактов (версии, цены, новости, документация) используй web_search и web_fetch, не отвечай по памяти.
~~~

Готовый пример — `config/AGENTS.example.md`.

---

## Настройка модели

pi работает с любым OpenAI-совместимым API. Пример локального провайдера — `config/models.example.json`
(в нём `http://127.0.0.1:8091/v1` и модель `Kibborg_Flash_v5.7` — замените на свои).

Скопируйте в `~/.pi/agent/models.json` и поправьте `baseUrl` / `id`:

~~~json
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
~~~

Затем в pi: `/model` → выбрать провайдера и модель.

---

## Что не входит

- `cbmem.ts` (граф кода codebase-memory-mcp) — генерируется сторонним инструментом и содержит абсолютный путь к его exe.
- Скиллы и MCP-серверы — ставятся отдельно.
- История сессий и `auth.json` — личные данные, в репозиторий не попадают.

---

## Требования

- Node.js **22.19+**
- Windows 10/11, Linux или macOS
- Интернет для установки (npm) и работы веб-поиска

---

## English

Russian build of [pi](https://github.com/earendil-works/pi): adds keyless `web_search` / `web_fetch`
(DuckDuckGo/Bing with `r.jina.ai` fallback) and translates the slash-command menu to Russian.

~~~bash
# Windows
powershell -ExecutionPolicy Bypass -c "iwr -useb https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.ps1 -OutFile $env:TEMP\pi-setup.ps1; & $env:TEMP\pi-setup.ps1"
# Linux / macOS
curl -fsSL https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.sh | bash
~~~

Then run `pi` and press `/`.

---

## Лицензия

MIT — см. [LICENSE](LICENSE).
