class_name CardDraft
extends CanvasLayer

## Экран выбора способностей (Card Draft) в стиле ROUNDS.
## Поддерживает:
## 1) Одиночный режим песочницы (open_draft) — локальный выбор без очереди.
## 2) Матчевый поочерёдный драфт (open_turn_draft) — все игроки видят карты,
##    наведение курсора и выбор активного игрока, очередь и ленту пиков.

signal card_selected(card_def: CardDefinition)
signal turn_card_picked(card_index: int, card_def: CardDefinition)
signal card_hovered(card_index: int)

@onready var background: ColorRect = $Background
@onready var main_vbox: VBoxContainer = $VBox
@onready var header_box: VBoxContainer = $VBox/Header
@onready var title_label: Label = $VBox/Header/Title
@onready var cards_container: HBoxContainer = $VBox/CardsContainer

var _current_offer: Array[CardDefinition] = []
var _target_tank: Tank = null
var _is_draft_active: bool = false
var _is_match_draft: bool = false
var _is_local_turn: bool = true
var _is_input_locked: bool = false

var _active_peer_id: int = -1
var _active_player_name: String = ""
var _active_player_color: Color = Color(0.95, 0.8, 0.25)
var _local_peer_id: int = 1
var _is_round_winner: bool = false
var _hovered_index: int = -1
var _picked_index: int = -1

var _card_panels: Array[Button] = []
var _card_status_labels: Array[Label] = []
var _card_tweens: Array[Tween] = []

# Динамические элементы интерфейса поочерёдного драфта
var _subtitle_label: Label = null
var _queue_panel: PanelContainer = null
var _queue_flow: HFlowContainer = null
var _history_panel: PanelContainer = null
var _history_flow: HFlowContainer = null

func _ready() -> void:
	visible = false
	process_mode = Node.PROCESS_MODE_ALWAYS
	_ensure_dynamic_ui()

func is_match_draft() -> bool:
	return _is_match_draft

func is_local_turn() -> bool:
	return _is_local_turn

func _can_local_pick() -> bool:
	return _is_draft_active and _is_local_turn and not _is_input_locked

func _unhandled_input(event: InputEvent) -> void:
	if not _can_local_pick():
		return

	if event is InputEventKey and event.pressed and not event.echo:
		var picked_idx := -1
		match event.keycode:
			KEY_1:
				picked_idx = 0
			KEY_2:
				picked_idx = 1
			KEY_3:
				picked_idx = 2
			KEY_4:
				picked_idx = 3
			KEY_5:
				picked_idx = 4
		if picked_idx != -1:
			_select_by_index(picked_idx)
			get_viewport().set_input_as_handled()

func open_draft(tank: Tank, custom_offer: Array[CardDefinition] = []) -> void:
	_ensure_dynamic_ui()
	_target_tank = tank
	_is_draft_active = true
	_is_match_draft = false
	_is_local_turn = true
	_is_input_locked = false
	_active_peer_id = -1
	_active_player_name = ""
	_active_player_color = Color(0.95, 0.8, 0.25)
	_hovered_index = -1
	_picked_index = -1
	visible = true

	if custom_offer.is_empty():
		var build: TankBuild = tank.build if tank else null
		_current_offer = CardDatabase.generate_draft_offer(build, 5)
	else:
		_current_offer = custom_offer

	title_label.text = "ВЫБЕРИТЕ УЛУЧШЕНИЕ"
	title_label.modulate = Color.WHITE
	if _subtitle_label:
		_subtitle_label.text = "Клик по карте или клавиши [1-5] • [ESC] Закрыть"
		_subtitle_label.modulate = Color(0.75, 0.8, 0.88)
		_subtitle_label.visible = true
	if _queue_panel:
		_queue_panel.visible = false
	if _history_panel:
		_history_panel.visible = false

	_render_cards()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func open_turn_draft(params: Dictionary) -> void:
	_ensure_dynamic_ui()
	_is_draft_active = true
	_is_match_draft = true
	_is_input_locked = false
	_hovered_index = -1
	_picked_index = -1

	_active_peer_id = int(params.get("active_peer_id", -1))
	_active_player_name = String(params.get("active_player_name", "Игрок"))
	_active_player_color = params.get("active_player_color", Color(0.95, 0.8, 0.25))
	_local_peer_id = int(params.get("local_peer_id", 1))
	_is_local_turn = bool(params.get("is_local_turn", false))
	_is_round_winner = bool(params.get("is_round_winner", false))
	_target_tank = params.get("target_tank", null) as Tank

	_current_offer.clear()
	var raw_offer: Array = params.get("offer", [])
	for item in raw_offer:
		if item is CardDefinition:
			_current_offer.append(item)

	var queue_entries: Array = params.get("queue_entries", [])
	var pick_history: Array = params.get("pick_history", [])

	_update_turn_header(queue_entries)
	_render_queue_bar(queue_entries)
	_render_cards()
	_render_picks_history(pick_history)

	visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func set_remote_hover(card_index: int) -> void:
	if not _is_draft_active or not _is_match_draft or _picked_index != -1:
		return
	var clamped := card_index if (card_index >= 0 and card_index < _card_panels.size()) else -1
	if clamped == _hovered_index:
		return

	var prev := _hovered_index
	_hovered_index = clamped
	if prev >= 0 and prev < _card_panels.size():
		_apply_card_visual_state(prev, "normal")
	if _hovered_index >= 0 and _hovered_index < _card_panels.size():
		_apply_card_visual_state(_hovered_index, "hovered")
		if SoundManager:
			SoundManager.play_sfx("card_hover", -9.0)

func show_picked_card(
	card_index: int,
	picker_name: String,
	picker_color: Color,
	card_def: CardDefinition,
	queue_entries: Array,
	pick_history: Array,
	has_more_turns: bool
) -> void:
	if not _is_draft_active:
		return

	_is_input_locked = true
	_hovered_index = -1
	_picked_index = card_index

	if SoundManager:
		SoundManager.play_sfx("card_select", 1.0 if _is_local_turn else -2.0)

	var card_title := card_def.display_name if card_def else "Карта"
	title_label.text = "%s ВЫБРАЛ: %s" % [picker_name.to_upper(), card_title]
	title_label.modulate = card_def.get_category_color().lightened(0.2) if card_def else picker_color

	if _subtitle_label:
		_subtitle_label.text = "Переход к следующему игроку..." if has_more_turns else "Все выбрали! Подготовка к бою..."
		_subtitle_label.modulate = Color(0.85, 0.9, 0.96)
		_subtitle_label.visible = true

	for i in range(_card_panels.size()):
		if i == card_index:
			_apply_card_visual_state(i, "picked")
		else:
			_apply_card_visual_state(i, "dimmed")

	_render_queue_bar(queue_entries)
	_render_picks_history(pick_history)

func update_queue_and_history(queue_entries: Array, pick_history: Array) -> void:
	if not _is_draft_active or not _is_match_draft:
		return
	if _picked_index == -1:
		_update_turn_header(queue_entries)
	_render_queue_bar(queue_entries)
	_render_picks_history(pick_history)

func close_draft() -> void:
	_kill_card_tweens()
	_is_draft_active = false
	_is_match_draft = false
	_is_local_turn = true
	_is_input_locked = false
	_hovered_index = -1
	_picked_index = -1
	visible = false
	_current_offer.clear()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

func _ensure_dynamic_ui() -> void:
	if not main_vbox or not header_box:
		return

	if _subtitle_label == null:
		_subtitle_label = Label.new()
		_subtitle_label.name = "Subtitle"
		_subtitle_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_subtitle_label.add_theme_font_size_override("font_size", 15)
		_subtitle_label.modulate = Color(0.76, 0.82, 0.9)
		header_box.add_child(_subtitle_label)

	if _queue_panel == null:
		_queue_panel = PanelContainer.new()
		_queue_panel.name = "QueueBarPanel"
		var q_style := StyleBoxFlat.new()
		q_style.bg_color = Color(0.07, 0.09, 0.13, 0.85)
		q_style.border_width_left = 1
		q_style.border_width_top = 1
		q_style.border_width_right = 1
		q_style.border_width_bottom = 1
		q_style.border_color = Color(0.22, 0.27, 0.36, 0.7)
		q_style.corner_radius_top_left = 10
		q_style.corner_radius_top_right = 10
		q_style.corner_radius_bottom_right = 10
		q_style.corner_radius_bottom_left = 10
		q_style.content_margin_left = 14
		q_style.content_margin_right = 14
		q_style.content_margin_top = 8
		q_style.content_margin_bottom = 8
		_queue_panel.add_theme_stylebox_override("panel", q_style)
		_queue_panel.visible = false

		_queue_flow = HFlowContainer.new()
		_queue_flow.name = "QueueFlow"
		_queue_flow.alignment = FlowContainer.ALIGNMENT_CENTER
		_queue_flow.add_theme_constant_override("h_separation", 10)
		_queue_flow.add_theme_constant_override("v_separation", 6)
		_queue_panel.add_child(_queue_flow)

		main_vbox.add_child(_queue_panel)
		main_vbox.move_child(_queue_panel, 0)

	if _history_panel == null:
		_history_panel = PanelContainer.new()
		_history_panel.name = "PicksHistoryPanel"
		var h_style := StyleBoxFlat.new()
		h_style.bg_color = Color(0.06, 0.08, 0.12, 0.88)
		h_style.border_width_left = 1
		h_style.border_width_top = 1
		h_style.border_width_right = 1
		h_style.border_width_bottom = 1
		h_style.border_color = Color(0.2, 0.25, 0.34, 0.7)
		h_style.corner_radius_top_left = 10
		h_style.corner_radius_top_right = 10
		h_style.corner_radius_bottom_right = 10
		h_style.corner_radius_bottom_left = 10
		h_style.content_margin_left = 14
		h_style.content_margin_right = 14
		h_style.content_margin_top = 8
		h_style.content_margin_bottom = 10
		_history_panel.add_theme_stylebox_override("panel", h_style)
		_history_panel.visible = false

		var h_vbox := VBoxContainer.new()
		h_vbox.add_theme_constant_override("separation", 6)
		_history_panel.add_child(h_vbox)

		var h_title := Label.new()
		h_title.text = "ВЫБРАННЫЕ КАРТЫ В ЭТОМ ДРАФТЕ"
		h_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		h_title.add_theme_font_size_override("font_size", 11)
		h_title.modulate = Color(0.62, 0.68, 0.78)
		h_vbox.add_child(h_title)

		_history_flow = HFlowContainer.new()
		_history_flow.name = "HistoryFlow"
		_history_flow.alignment = FlowContainer.ALIGNMENT_CENTER
		_history_flow.add_theme_constant_override("h_separation", 8)
		_history_flow.add_theme_constant_override("v_separation", 6)
		h_vbox.add_child(_history_flow)

		main_vbox.add_child(_history_panel)

func _update_turn_header(queue_entries: Array) -> void:
	if _is_local_turn:
		title_label.text = "ТВОЙ ХОД — ВЫБЕРИ КАРТУ"
		title_label.modulate = Color(1.0, 0.88, 0.3)
		if _subtitle_label:
			_subtitle_label.text = "Клик по карте или клавиши [1-5] • Все игроки видят твой выбор"
			_subtitle_label.modulate = Color(0.85, 0.9, 0.96)
			_subtitle_label.visible = true
	else:
		title_label.text = "ВЫБИРАЕТ: %s" % _active_player_name.to_upper()
		title_label.modulate = _active_player_color.lightened(0.25)
		if _subtitle_label:
			var turns_left := _count_turns_until_local(queue_entries)
			if turns_left == 1:
				_subtitle_label.text = "Ты следующий в очереди! Наблюдение за выбором..."
			elif turns_left > 1:
				_subtitle_label.text = "Твоя очередь через %d ход(а) • Наблюдение за выбором..." % turns_left
			elif _is_round_winner:
				_subtitle_label.text = "Вы победили в раунде! Наблюдение за выбором соперников"
			else:
				_subtitle_label.text = "Твой выбор сделан • Наблюдение за остальными игроками"
			_subtitle_label.modulate = Color(0.76, 0.82, 0.9)
			_subtitle_label.visible = true

func _count_turns_until_local(queue_entries: Array) -> int:
	var count := 0
	var seen_active := false
	for entry in queue_entries:
		if not (entry is Dictionary):
			continue
		var pid := int(entry.get("peer_id", -1))
		var status := String(entry.get("status", ""))
		if status == "active":
			seen_active = true
			count = 1
			continue
		if seen_active and status == "waiting":
			if pid == _local_peer_id:
				return count
			count += 1
	return -1

func _render_queue_bar(queue_entries: Array) -> void:
	if not _queue_panel or not _queue_flow:
		return

	for child in _queue_flow.get_children():
		_queue_flow.remove_child(child)
		child.queue_free()

	if not _is_match_draft or queue_entries.is_empty():
		_queue_panel.visible = false
		return

	_queue_panel.visible = true
	for i in range(queue_entries.size()):
		var entry = queue_entries[i]
		if not (entry is Dictionary):
			continue
		var p_name := String(entry.get("player_name", "Player"))
		var p_color: Color = entry.get("color", Color.WHITE)
		var status := String(entry.get("status", "waiting"))
		var p_id := int(entry.get("peer_id", -1))

		var chip := PanelContainer.new()
		var st := StyleBoxFlat.new()
		st.corner_radius_top_left = 6
		st.corner_radius_top_right = 6
		st.corner_radius_bottom_right = 6
		st.corner_radius_bottom_left = 6
		st.content_margin_left = 10
		st.content_margin_right = 10
		st.content_margin_top = 4
		st.content_margin_bottom = 4

		var lbl := Label.new()
		lbl.add_theme_font_size_override("font_size", 13)
		var you_tag := " (вы)" if p_id == _local_peer_id else ""

		if status == "active":
			st.bg_color = Color(p_color.r * 0.25, p_color.g * 0.25, p_color.b * 0.25, 0.95)
			st.border_width_left = 2
			st.border_width_top = 2
			st.border_width_right = 2
			st.border_width_bottom = 2
			st.border_color = p_color.lightened(0.25)
			lbl.text = "▶ %s%s" % [p_name, you_tag]
			lbl.modulate = Color.WHITE
		elif status == "done":
			st.bg_color = Color(0.1, 0.16, 0.13, 0.75)
			st.border_width_left = 1
			st.border_width_top = 1
			st.border_width_right = 1
			st.border_width_bottom = 1
			st.border_color = Color(0.28, 0.65, 0.4, 0.65)
			lbl.text = "✓ %s%s" % [p_name, you_tag]
			lbl.modulate = Color(0.62, 0.85, 0.68)
		else:
			st.bg_color = Color(0.1, 0.12, 0.16, 0.75)
			st.border_width_left = 1
			st.border_width_top = 1
			st.border_width_right = 1
			st.border_width_bottom = 1
			st.border_color = Color(0.28, 0.32, 0.4, 0.6)
			lbl.text = "%s%s" % [p_name, you_tag]
			lbl.modulate = Color(0.68, 0.72, 0.8)

		chip.add_theme_stylebox_override("panel", st)
		chip.add_child(lbl)
		_queue_flow.add_child(chip)

func _render_picks_history(pick_history: Array) -> void:
	if not _history_panel or not _history_flow:
		return

	for child in _history_flow.get_children():
		_history_flow.remove_child(child)
		child.queue_free()

	if not _is_match_draft or pick_history.is_empty():
		_history_panel.visible = false
		return

	_history_panel.visible = true
	for item in pick_history:
		if not (item is Dictionary):
			continue
		var p_name := String(item.get("player_name", "Player"))
		var p_color: Color = item.get("color", Color.WHITE)
		var card_id := String(item.get("card_id", ""))
		var is_bot := bool(item.get("is_bot", false))
		var card_def := CardDatabase.get_card(card_id)
		var card_name := card_def.display_name if card_def else card_id
		var cat_color := card_def.get_category_color() if card_def else Color(0.7, 0.75, 0.85)

		var chip := PanelContainer.new()
		var st := StyleBoxFlat.new()
		st.bg_color = Color(0.09, 0.11, 0.16, 0.92)
		st.border_width_left = 4
		st.border_width_top = 1
		st.border_width_right = 1
		st.border_width_bottom = 1
		st.border_color = cat_color
		st.corner_radius_top_left = 5
		st.corner_radius_top_right = 5
		st.corner_radius_bottom_right = 5
		st.corner_radius_bottom_left = 5
		st.content_margin_left = 8
		st.content_margin_right = 10
		st.content_margin_top = 4
		st.content_margin_bottom = 4
		chip.add_theme_stylebox_override("panel", st)

		var hbox := HBoxContainer.new()
		hbox.add_theme_constant_override("separation", 6)
		chip.add_child(hbox)

		var player_lbl := Label.new()
		player_lbl.text = ("%s:" % p_name) if not is_bot else ("[БОТ] %s:" % p_name)
		player_lbl.add_theme_font_size_override("font_size", 12)
		player_lbl.modulate = p_color.lightened(0.25)
		hbox.add_child(player_lbl)

		var card_lbl := Label.new()
		card_lbl.text = card_name
		card_lbl.add_theme_font_size_override("font_size", 12)
		card_lbl.modulate = cat_color.lightened(0.2)
		hbox.add_child(card_lbl)

		_history_flow.add_child(chip)

func _render_cards() -> void:
	_kill_card_tweens()
	for child in cards_container.get_children():
		cards_container.remove_child(child)
		child.queue_free()
	_card_panels.clear()
	_card_status_labels.clear()
	_card_tweens.clear()

	for i in range(_current_offer.size()):
		var card_def := _current_offer[i]
		var card_btn := _create_card_widget(card_def, i)
		cards_container.add_child(card_btn)
		_card_panels.append(card_btn)
		_card_tweens.append(null)
		_apply_card_visual_state(i, "normal", true)

func _make_card_style(card: CardDefinition, bg: Color, border_color: Color, border_width: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = bg
	style.border_width_left = border_width
	style.border_width_top = border_width
	style.border_width_right = border_width
	style.border_width_bottom = border_width
	style.border_color = border_color if border_color != Color.TRANSPARENT else card.get_category_color()
	style.corner_radius_top_left = 10
	style.corner_radius_top_right = 10
	style.corner_radius_bottom_right = 10
	style.corner_radius_bottom_left = 10
	style.content_margin_left = 12
	style.content_margin_top = 14
	style.content_margin_right = 12
	style.content_margin_bottom = 14
	return style

func _create_card_widget(card: CardDefinition, index: int) -> Button:
	var root_btn := Button.new()
	root_btn.custom_minimum_size = Vector2(204, 310)
	root_btn.mouse_filter = Control.MOUSE_FILTER_STOP
	root_btn.focus_mode = Control.FOCUS_NONE
	root_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if _is_local_turn else Control.CURSOR_ARROW

	var vbox := VBoxContainer.new()
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vbox.add_theme_constant_override("separation", 8)
	root_btn.add_child(vbox)

	# Заголовок с номером и категорией
	var header := HBoxContainer.new()
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var num_label := Label.new()
	num_label.text = "[%d]" % (index + 1)
	num_label.modulate = Color(0.72, 0.78, 0.85)
	num_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(num_label)

	var badge := Label.new()
	badge.text = " %s " % card.get_category_name()
	badge.modulate = card.get_category_color()
	badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	badge.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(badge)
	vbox.add_child(header)

	# Название
	var name_label := Label.new()
	name_label.text = card.display_name
	name_label.add_theme_font_size_override("font_size", 18)
	name_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(name_label)

	# Разделитель
	var sep := HSeparator.new()
	sep.modulate = card.get_category_color() * 0.7
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(sep)

	# Описание
	var desc_label := Label.new()
	desc_label.text = card.description
	desc_label.add_theme_font_size_override("font_size", 13)
	desc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc_label.size_flags_vertical = Control.SIZE_EXPAND_FILL
	desc_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(desc_label)

	# Текущие стаки у активного танка (если уже есть)
	if _target_tank and _target_tank.build and _target_tank.build.has_card(card.id):
		var stacks_label := Label.new()
		stacks_label.text = "В билде: x%d" % _target_tank.build.get_stacks(card.id)
		stacks_label.modulate = Color(0.32, 0.92, 0.52)
		stacks_label.add_theme_font_size_override("font_size", 12)
		stacks_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		stacks_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		vbox.add_child(stacks_label)

	# Статус-бейдж (наведение / выбор)
	var status_label := Label.new()
	status_label.text = ""
	status_label.add_theme_font_size_override("font_size", 12)
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	status_label.visible = false
	status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(status_label)
	_card_status_labels.append(status_label)

	root_btn.pressed.connect(func():
		_select_by_index(index)
	)
	root_btn.mouse_entered.connect(func():
		_on_card_mouse_entered(index)
	)
	root_btn.mouse_exited.connect(func():
		_on_card_mouse_exited(index)
	)

	return root_btn

func _apply_card_visual_state(idx: int, state: String, instant: bool = false) -> void:
	if idx < 0 or idx >= _card_panels.size() or idx >= _current_offer.size():
		return

	var btn := _card_panels[idx]
	var card := _current_offer[idx]
	var status_lbl: Label = _card_status_labels[idx] if idx < _card_status_labels.size() else null

	var bg := Color(0.09, 0.11, 0.15, 0.95)
	var border_col := card.get_category_color()
	var border_w := 2
	var target_scale := Vector2.ONE
	var target_alpha := 1.0

	match state:
		"hovered":
			bg = Color(0.14, 0.17, 0.24, 0.98)
			border_col = _active_player_color.lightened(0.2) if _is_match_draft else card.get_category_color().lightened(0.25)
			border_w = 4
			target_scale = Vector2(1.04, 1.04)
			if status_lbl:
				if _is_match_draft and not _is_local_turn:
					status_lbl.text = "● Смотрит: %s" % _active_player_name
					status_lbl.modulate = _active_player_color.lightened(0.3)
					status_lbl.visible = true
				else:
					status_lbl.visible = false
		"picked":
			bg = Color(0.15, 0.19, 0.26, 1.0)
			border_col = Color(1.0, 0.88, 0.28)
			border_w = 4
			target_scale = Vector2(1.07, 1.07)
			if status_lbl:
				status_lbl.text = "✓ ВЫБРАНО"
				status_lbl.modulate = Color(1.0, 0.9, 0.3)
				status_lbl.visible = true
		"dimmed":
			bg = Color(0.07, 0.08, 0.11, 0.85)
			border_col = card.get_category_color() * 0.5
			border_w = 1
			target_scale = Vector2(0.95, 0.95)
			target_alpha = 0.35
			if status_lbl:
				status_lbl.visible = false
		_:
			if status_lbl:
				status_lbl.visible = false

	var style := _make_card_style(card, bg, border_col, border_w)
	btn.add_theme_stylebox_override("normal", style)
	btn.add_theme_stylebox_override("hover", style)
	btn.add_theme_stylebox_override("pressed", style)
	btn.add_theme_stylebox_override("focus", style)

	btn.pivot_offset = btn.custom_minimum_size * 0.5

	if idx < _card_tweens.size() and _card_tweens[idx] and _card_tweens[idx].is_valid():
		_card_tweens[idx].kill()
		_card_tweens[idx] = null

	if instant or not is_inside_tree():
		btn.scale = target_scale
		btn.modulate.a = target_alpha
	else:
		var tw := create_tween()
		tw.set_parallel(true)
		tw.tween_property(btn, "scale", target_scale, 0.12).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		tw.tween_property(btn, "modulate:a", target_alpha, 0.14)
		_card_tweens[idx] = tw

func _kill_card_tweens() -> void:
	for tw in _card_tweens:
		if tw and tw.is_valid():
			tw.kill()
	_card_tweens.clear()

func _on_card_mouse_entered(index: int) -> void:
	if not _can_local_pick():
		return
	var prev := _hovered_index
	_hovered_index = index
	if prev >= 0 and prev != index:
		_apply_card_visual_state(prev, "normal")
	_apply_card_visual_state(index, "hovered")
	if SoundManager:
		SoundManager.play_sfx("card_hover", -4.0)
	if _is_match_draft:
		card_hovered.emit(index)

func _on_card_mouse_exited(index: int) -> void:
	if not _can_local_pick():
		return
	if _hovered_index == index:
		_hovered_index = -1
		_apply_card_visual_state(index, "normal")
		if _is_match_draft:
			card_hovered.emit(-1)

func _select_by_index(idx: int) -> void:
	if not _can_local_pick() or idx < 0 or idx >= _current_offer.size():
		return

	var chosen_card := _current_offer[idx]

	if _is_match_draft:
		# В матчевом драфте сервер авторитетно применяет карту и рассылает всем показ выбора
		_is_input_locked = true
		turn_card_picked.emit(idx, chosen_card)
		return

	if SoundManager:
		SoundManager.play_sfx("card_select", 2.0)

	if _target_tank and _target_tank.build:
		_target_tank.build.add_card(chosen_card)

		# Синхронизация билда карт при игре по сети (standalone режим)
		if multiplayer.has_multiplayer_peer() and _target_tank.net_sync:
			if not multiplayer.is_server():
				_target_tank.net_sync.c2s_choose_card.rpc_id(1, chosen_card.id)
			else:
				if _target_tank.stats:
					_target_tank.net_sync.synced_tank_scale = _target_tank.stats.tank_scale
				_target_tank.net_sync.s2c_card_added.rpc(chosen_card.id)

	card_selected.emit(chosen_card)
	close_draft()
