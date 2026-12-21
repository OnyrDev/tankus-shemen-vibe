---
name: tankus-project
description: >-
  Use this skill whenever working on the TANKUS Godot 4.8 project — editing
  scenes, GDScript code, tank mechanics, cards/abilities, arenas, LAN
  multiplayer, bots, UI, VFX, or running tests. Covers the game concept,
  actual codebase architecture, and mandatory Godot MCP workflow.
---

# TANKUS — скилл проекта

## 1. Обязательное использование Godot MCP

Для работы с проектом используй MCP-сервер `godot` вместо ручных догадок и слепого редактирования `.tscn`:

1. **Перед вызовом lazy-инструмента** прочитай его JSON-схему из `~/.gemini/antigravity/mcp/godot/<tool>.json`.
2. **Инспекция и проверка окружения:**
   - `get_godot_version` — проверить активную версию движка (проект на `4.8.stable`).
   - `list_projects` / `get_project_info` — убедиться в структуре проекта (`d:\Projects\tankus`).
   - `get_uid` / `update_project_uids` — работать с UID ресурсов при добавлении/переименовании сцен и скриптов.
3. **Работа со сценами:**
   - `create_scene`, `add_node`, `load_sprite`, `save_scene`, `export_mesh_library` — использовать для создания и модификации сцен вместо хрупкой ручной правки `.tscn` вслепую.
4. **Запуск и отладка:**
   - `launch_editor` — открыть проект в редакторе Godot.
   - `run_project` + `get_debug_output` + `stop_project` — запускать игру, читать логи/ошибки и корректно останавливать процесс.
5. **Когда использовать CLI (`run_command`, PowerShell 5.1):**
   - Для прогона автотестов (`godot --headless --path . --fixed-fps 60 res://tests/test_<name>.tscn`).
   - Для служебных скриптов (`tools/build_*.gd`, `tools/prepare_cobalt_scout.gd`, `tools/run_bot_tests.py`, `tools/run_prediction_tests.py`).
   - В PowerShell 5.1 не используй `&&` и `??` — разделяй команды через `;` или проверяй `$?`.

Если MCP недоступен или падает, явно сообщи об ошибке, а не молча обходи её.

## 2. Описание игры

**TANKUS** — яркая 3D party arena game для **2–8 игроков** (плюс боты) на **Godot 4.8 (Forward Plus)** с карточной прогрессией способностей между раундами в духе *ROUNDS*.

- **Жанр и цикл матча:** серия раундов на компактных многоуровневых 3D-аренах. Одна жизнь на раунд (если карта не меняет правило). Внутри раунда нет очков за фраги/урон.
- **Режимы:** FFA (побеждает последний живой) и командный (2–4 команды, побеждает последняя команда с живым танком). Порог побед задаётся через `MatchRules.target_round_wins` (по умолчанию `5`).
- **Драфт карт:** до 1-го боя каждый выбирает 1 из 5 случайных карт. После каждого раунда карты **не получают** победитель FFA или игроки победившей команды — выбирают только проигравшие. Внутри offer все 5 карт различны; `unique`-карты не предлагаются повторно.
- **Боевая база танка** (`tank/tank_stats.gd`):
  - HP `100`, скорость `8.0`, прыжок `8.0`, урон `28.0`, скорость снаряда `24.0`, отскоки **`0` по умолчанию** (рикошет только через карты).
  - Магазин `6`, интервал выстрела `0.55 с`, перезарядка `1.8 с` (авто при 0 или вручную на `R`).
  - Щит (`E`): длительность `0.35 с`, кулдаун `3.0 с`.
- **Управление:** `WASD`/стрелки (движение относительно камеры), `Space` (прыжок), мышь (камера 3-го лица и башня), `LMB` (огонь), `R` (перезарядка), `E` (блок), `Tab` (счёт/билды), `Esc` (пауза), `F3` (Debug Overlay).
- **Визуал танка:** модель Cobalt Scout (`assets/tanks/cobalt_scout/CobaltScout_game.glb`), сцена `tank/tank_visuals.tscn`, процедурная анимация гусениц (`tank/track_animation.gd`, `tank/track_belt.gdshader`).

## 3. Архитектура и ключевые файлы

> Внимание: старые доки и докстринги могут отставать от кода (например, `README.md` местами упоминает Godot `4.7.x` и 7 карт, а шапка `card_database.gd` — 42 карты). Источник истины — всегда `project.godot`, `MatchRules.MAP_SCENES` и `CardDatabase._init_cards()`.

- **Autoload-синглтоны** (`project.godot`): `Game`, `Network`, `MusicManager`, `SoundManager`, `SettingsManager`, `DebugOverlay`.
- **Состояния матча** (`Game.match_state`): `IDLE`, `LOBBY`, `PREPARE`, `COUNTDOWN`, `PLAYING`, `ROUND_END`, `DRAFT`, `MATCH_END`.
- **Слои 3D-физики:** `1=World`, `2=Tanks`, `3=Projectiles`, `4=Props`, `5=ShotSurfaces`, `6=TankHitboxes`.
- **Карты (`MatchRules.MAP_SCENES`, 9 арен):** `sky_courtyard`, `iceworks`, `pendulum_yard`, `shift`, `atrium`, `ceramic_garden`, `radio_station`, `factory_smelter`, `de_dust`. Сервер меняет карту после каждой победы без повторов подряд; при ничьей карта сохраняется.
- **Карты способностей (`abilities/card_database.gd`, 51 карта):** `SHOT` (22), `BLOCK` (10), `JUMP` (6), `GENERAL` (13).
- **Структура папок:**
  - `autoload/` — глобальные менеджеры (`game.gd`, `network.gd`, аудио, настройки).
  - `core/` — `MatchRules`, `PlayerInfo`, `TeamInfo`, камеры (`tps_camera`, `top_down_camera`).
  - `tank/` — сцена танка, `tank_stats.gd`, `tank_controller.gd`, `weapon_component.gd`, `block_component.gd`, `health_component.gd`, `turret.gd`, ИИ ботов (`tank_bot_controller.gd`, `bot_navigation.gd`), `tank_network_sync.gd`.
  - `projectile/` — физические снаряды с поддержкой рикошета и эффектов карт.
  - `abilities/` — `CardDefinition`, `CardEffect`, `CardDatabase`.
  - `maps/` — сцены арен, `*_practice.tscn`, `components/` (конвейеры, маятники, лёд, лава, ящики), `materials/` (шейдеры).
  - `match/`, `lobby/`, `network/` — контроллер матча, спавны, лобби, UDP LAN Discovery.
  - `ui/`, `vfx/`, `assets/`, `tests/`, `tools/`.

## 4. Ограничения и правила разработки

- **Сеть — только LAN через ENet** (порт `7000`, до `8` игроков). Steam/Steamworks, бэкенд и интернет-матчмейкинг не добавлять; транспорт держи изолированным в `autoload/network.gd` (`NetworkManager`).
- **Авторитетный сервер + клиентское предсказание:** логика матча, драфта, урона и ротации карт авторитетна на сервере; локальный танк клиента предсказывает движение и прыжки с серверной коррекцией.
- **Боты:** `BOT_ID_BASE = -1000`, 3 уровня сложности (`0/1/2`), режим `bot_count = 8` означает автозаполнение свободных слотов людьми/ботами.
- **Типизация:** используй typed GDScript везде, где это разумно.
- **Статы танка:** все модификаторы карт считаются чисто через `TankStats.recalculate()` по формуле `(base + flat) * mult` без накопления float-погрешностей.
- **Редактируемые сцены карт:** не перезапускай `tools/build_*.gd` вслепую — они перезаписывают ручные правки в соответствующих `maps/*.tscn`.
- **Локализация проекта:** UI, описания карт и доки — на русском; идентификаторы кода, пути и команды — на английском.

## 5. Проверка и документация

- После правок запускай игру через MCP (`run_project` + `get_debug_output` + `stop_project`) или профильные автотесты из `tests/` (например, `test_bots`, `test_map_rotation`, `test_draft_safety`, `test_network`, `test_prediction`, `test_tank_model`, `test_track_animation`, `test_ceramic_garden`, `test_radio_station`, `test_factory_smelter`, `test_de_dust`).
- Подробности подсистем: `README.md`, `DESIGN_NOTES.md`, `docs/bots.md`, `docs/client_prediction.md`, `docs/debug_mode.md`, `docs/implementation_plan.md`.
