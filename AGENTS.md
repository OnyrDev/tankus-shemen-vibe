# TANKUS — правила проекта

Перед любой работой с проектом (сцены, GDScript, карты, способности, сеть, боты, UI, VFX, тесты) **активируй и следуй скиллу** `.agents/skills/tankus-project/SKILL.md`.

## Обязательные правила

- **Используй Godot MCP** (`godot`) для проверки движка и проекта, работы с UID, создания/правки сцен (`create_scene`, `add_node`, `load_sprite`, `save_scene`, `export_mesh_library`), запуска редактора и игры (`launch_editor`, `run_project`, `get_debug_output`, `stop_project`). Перед вызовом lazy-инструмента читай его JSON-схему из `~/.gemini/antigravity/mcp/godot/<tool>.json`.
- **Не редактируй `.tscn` вслепую**, если задачу можно безопасно сделать через MCP. Если MCP недоступен или вернул ошибку — сообщи об этом явно.
- **CLI headless Godot** (`godot --headless --path . ...`) используй для прогона автотестов в `tests/` и скриптов в `tools/` (учитывай, что оболочка — Windows PowerShell 5.1: без `&&` и `??`).
- **Источник истины** — код, а не устаревшие доки: версия движка в `project.godot` (`4.8`, Forward Plus), список карт в `core/match_rules.gd` (`MatchRules.MAP_SCENES`), каталог карт в `abilities/card_database.gd` (`CardDatabase._init_cards()`).
- **Сеть** — только LAN через ENet; не добавляй Steam/бэкенд/интернет-матчмейкинг. Транспорт изолирован в `autoload/network.gd`.
- **Не перезапускай `tools/build_*.gd` вслепую** — они перезаписывают ручные правки в `maps/*.tscn`.
- **Типизация и пересчёт статов** — пиши typed GDScript; модификаторы способностей применяй через `TankStats.recalculate()`.
