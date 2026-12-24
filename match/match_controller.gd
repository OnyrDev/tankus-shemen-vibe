class_name MatchController
extends Node

## Контроллер матча и раундов TANKUS (Server-Authoritative).
## Управляет полным жизненным циклом матча по правилам ROUNDS:
## PREPARE -> DRAFT (все в раунде 1 / проигравшие в раундах 2+) ->
## COUNTDOWN (3..2..1) -> PLAYING (1 жизнь) -> ROUND_END -> MATCH_END.

signal map_change_requested(map_name: String)
signal match_started()
signal round_started(round_number: int)
signal round_ended(winner_peer_or_team: int, is_team: bool)
signal match_ended(winner_peer_or_team: int, is_team: bool)
signal rematch_started()
signal returned_to_lobby()

enum State {
	IDLE,
	PREPARE,
	DRAFT,
	COUNTDOWN,
	PLAYING,
	ROUND_END,
	MATCH_END
}

var current_state: State = State.IDLE
var current_round: int = 0
var _has_selected_match_map: bool = false
var last_round_winner_id: int = -1 # peer_id (FFA) или team_id (Teams), -1 = Draw

@export var spawned_tanks_container: Node3D = null
@export var spawn_points_container: Node3D = null
@export var camera: TPSCamera = null
@export var hud: HUD = null
@export var card_draft: CardDraft = null
@export var lobby: Lobby = null


# UI ноды оверлеев
var _ui_layer: CanvasLayer = null
var _lbl_countdown: Label = null
var _pnl_round_end: PanelContainer = null
var _lbl_round_end_title: Label = null
var _lbl_round_end_sub: Label = null
var _pnl_waiting_draft: PanelContainer = null
var _pnl_spectator: PanelContainer = null
var _lbl_spectator_name: Label = null
var _pnl_match_end: PanelContainer = null
var _lbl_match_end_winner: Label = null
var _lbl_match_end_scores: Label = null
var _btn_rematch: Button = null
var _btn_lobby: Button = null

# Серверное отслеживание поочерёдного драфта
@export var draft_reveal_delay_sec: float = 1.4

var _pending_draft_peers: Array[int] = []
var _draft_order: Array[int] = []
var _draft_active_peer: int = -1
var _draft_current_offer_ids: Array[String] = []
var _draft_pick_history: Array[Dictionary] = []
var _draft_turn_locked: bool = false
var _draft_turn_token: int = 0
var _draft_was_all_draft: bool = true
var _last_sent_hover_index: int = -2

var _countdown_timer: float = 0.0
var _countdown_value: int = 3
var _round_check_timer: float = 0.0

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_create_ui_overlays()
	if not Game.match_state_changed.is_connected(_on_game_state_changed):
		Game.match_state_changed.connect(_on_game_state_changed)
	if not Network.peer_disconnected.is_connected(_on_peer_disconnected):
		Network.peer_disconnected.connect(_on_peer_disconnected)

func _exit_tree() -> void:
	if Game and Game.match_state_changed.is_connected(_on_game_state_changed):
		Game.match_state_changed.disconnect(_on_game_state_changed)
	if Network and Network.peer_disconnected.is_connected(_on_peer_disconnected):
		Network.peer_disconnected.disconnect(_on_peer_disconnected)

func _is_server() -> bool:
	return Network.is_server()

func _get_unique_id() -> int:
	return Network.get_unique_id()

# --- Создание процедурного интерфейса оверлеев матча ---

func _create_ui_overlays() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.name = "MatchUILayer"
	_ui_layer.layer = 15
	add_child(_ui_layer)

	# 1. Оверлей обратного отсчета (COUNTDOWN)
	_lbl_countdown = Label.new()
	_lbl_countdown.name = "CountdownLabel"
	_lbl_countdown.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_lbl_countdown.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_lbl_countdown.grow_vertical = Control.GROW_DIRECTION_BOTH
	_lbl_countdown.add_theme_font_size_override("font_size", 96)
	_lbl_countdown.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lbl_countdown.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_lbl_countdown.visible = false
	_ui_layer.add_child(_lbl_countdown)

	# 2. Оверлей конца раунда (ROUND_END)
	_pnl_round_end = PanelContainer.new()
	_pnl_round_end.name = "RoundEndPanel"
	_pnl_round_end.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_pnl_round_end.offset_left = -300
	_pnl_round_end.offset_right = 300
	_pnl_round_end.offset_top = -100
	_pnl_round_end.offset_bottom = 100
	_pnl_round_end.visible = false
	var re_style := StyleBoxFlat.new()
	re_style.bg_color = Color(0.08, 0.1, 0.14, 0.92)
	re_style.corner_radius_top_left = 12
	re_style.corner_radius_top_right = 12
	re_style.corner_radius_bottom_right = 12
	re_style.corner_radius_bottom_left = 12
	re_style.border_width_left = 3
	re_style.border_width_top = 3
	re_style.border_width_right = 3
	re_style.border_width_bottom = 3
	re_style.border_color = Color(0.95, 0.75, 0.2)
	_pnl_round_end.add_theme_stylebox_override("panel", re_style)

	var re_vbox := VBoxContainer.new()
	re_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	_pnl_round_end.add_child(re_vbox)

	_lbl_round_end_title = Label.new()
	_lbl_round_end_title.add_theme_font_size_override("font_size", 28)
	_lbl_round_end_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	re_vbox.add_child(_lbl_round_end_title)

	_lbl_round_end_sub = Label.new()
	_lbl_round_end_sub.add_theme_font_size_override("font_size", 16)
	_lbl_round_end_sub.modulate = Color(0.75, 0.8, 0.85)
	_lbl_round_end_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	re_vbox.add_child(_lbl_round_end_sub)
	_ui_layer.add_child(_pnl_round_end)

	# 3. Ожидание драфта проигравшими (для победителей)
	_pnl_waiting_draft = PanelContainer.new()
	_pnl_waiting_draft.name = "WaitingDraftPanel"
	_pnl_waiting_draft.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	_pnl_waiting_draft.offset_left = 300
	_pnl_waiting_draft.offset_right = -300
	_pnl_waiting_draft.offset_top = 30
	_pnl_waiting_draft.offset_bottom = 90
	_pnl_waiting_draft.visible = false
	var wd_style := StyleBoxFlat.new()
	wd_style.bg_color = Color(0.1, 0.12, 0.16, 0.9)
	wd_style.corner_radius_top_left = 8
	wd_style.corner_radius_top_right = 8
	wd_style.corner_radius_bottom_right = 8
	wd_style.corner_radius_bottom_left = 8
	_pnl_waiting_draft.add_theme_stylebox_override("panel", wd_style)

	var wd_lbl := Label.new()
	wd_lbl.text = "Вы победили в раунде!\nОжидание выбора способностей проигравшими соперниками..."
	wd_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	wd_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	wd_lbl.add_theme_font_size_override("font_size", 15)
	_pnl_waiting_draft.add_child(wd_lbl)
	_ui_layer.add_child(_pnl_waiting_draft)

	# 4. Панель спектатора (SPECTATOR)
	_pnl_spectator = PanelContainer.new()
	_pnl_spectator.name = "SpectatorPanel"
	_pnl_spectator.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	_pnl_spectator.offset_left = 320
	_pnl_spectator.offset_right = -320
	_pnl_spectator.offset_bottom = -20
	_pnl_spectator.offset_top = -80
	_pnl_spectator.visible = false
	var spec_style := StyleBoxFlat.new()
	spec_style.bg_color = Color(0.08, 0.09, 0.12, 0.85)
	spec_style.corner_radius_top_left = 8
	spec_style.corner_radius_top_right = 8
	spec_style.corner_radius_bottom_right = 8
	spec_style.corner_radius_bottom_left = 8
	_pnl_spectator.add_theme_stylebox_override("panel", spec_style)

	var spec_vbox := VBoxContainer.new()
	spec_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	_pnl_spectator.add_child(spec_vbox)

	_lbl_spectator_name = Label.new()
	_lbl_spectator_name.text = "ВЫ ПОГИБЛИ. НАБЛЮДЕНИЕ ЗА: ..."
	_lbl_spectator_name.modulate = Color(0.95, 0.35, 0.35)
	_lbl_spectator_name.add_theme_font_size_override("font_size", 16)
	_lbl_spectator_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	spec_vbox.add_child(_lbl_spectator_name)

	var spec_hint := Label.new()
	spec_hint.text = "[ЛКМ / ПКМ] Следующий / Предыдущий игрок"
	spec_hint.modulate = Color(0.7, 0.75, 0.8)
	spec_hint.add_theme_font_size_override("font_size", 12)
	spec_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	spec_vbox.add_child(spec_hint)
	_ui_layer.add_child(_pnl_spectator)

	# 5. Оверлей победы в матче (MATCH_END)
	_pnl_match_end = PanelContainer.new()
	_pnl_match_end.name = "MatchEndPanel"
	_pnl_match_end.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_pnl_match_end.offset_left = -340
	_pnl_match_end.offset_right = 340
	_pnl_match_end.offset_top = -200
	_pnl_match_end.offset_bottom = 200
	_pnl_match_end.visible = false
	var me_style := StyleBoxFlat.new()
	me_style.bg_color = Color(0.06, 0.08, 0.12, 0.96)
	me_style.border_width_left = 3
	me_style.border_width_top = 3
	me_style.border_width_right = 3
	me_style.border_width_bottom = 3
	me_style.border_color = Color(1.0, 0.85, 0.2)
	me_style.corner_radius_top_left = 16
	me_style.corner_radius_top_right = 16
	me_style.corner_radius_bottom_right = 16
	me_style.corner_radius_bottom_left = 16
	me_style.content_margin_left = 24
	me_style.content_margin_right = 24
	me_style.content_margin_top = 20
	me_style.content_margin_bottom = 20
	_pnl_match_end.add_theme_stylebox_override("panel", me_style)

	var me_vbox := VBoxContainer.new()
	me_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	me_vbox.add_theme_constant_override("separation", 14)
	_pnl_match_end.add_child(me_vbox)

	var me_cup := Label.new()
	me_cup.text = "🏆 МАТЧ ЗАВЕРШЁН 🏆"
	me_cup.add_theme_font_size_override("font_size", 24)
	me_cup.modulate = Color(1.0, 0.85, 0.2)
	me_cup.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	me_vbox.add_child(me_cup)

	_lbl_match_end_winner = Label.new()
	_lbl_match_end_winner.add_theme_font_size_override("font_size", 22)
	_lbl_match_end_winner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	me_vbox.add_child(_lbl_match_end_winner)

	_lbl_match_end_scores = Label.new()
	_lbl_match_end_scores.add_theme_font_size_override("font_size", 14)
	_lbl_match_end_scores.modulate = Color(0.8, 0.85, 0.9)
	_lbl_match_end_scores.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	me_vbox.add_child(_lbl_match_end_scores)

	var me_btn_hbox := HBoxContainer.new()
	me_btn_hbox.alignment = BoxContainer.ALIGNMENT_CENTER
	me_btn_hbox.add_theme_constant_override("separation", 16)
	me_vbox.add_child(me_btn_hbox)

	_btn_rematch = Button.new()
	_btn_rematch.text = "РЕВАНШ"
	_btn_rematch.custom_minimum_size = Vector2(140, 42)
	_btn_rematch.pressed.connect(_on_btn_rematch_pressed)
	me_btn_hbox.add_child(_btn_rematch)

	_btn_lobby = Button.new()
	_btn_lobby.text = "В ЛОББИ"
	_btn_lobby.custom_minimum_size = Vector2(140, 42)
	_btn_lobby.pressed.connect(_on_btn_lobby_pressed)
	me_btn_hbox.add_child(_btn_lobby)

	_ui_layer.add_child(_pnl_match_end)

# --- Управление матчем (Хост/Сервер) ---

func start_new_match() -> void:
	if not _is_server():
		return

	Game.is_in_match = true
	Game.is_solo_practice = false
	current_round = 0
	last_round_winner_id = -1
	_reset_draft_state()

	# Сбрасываем очки побед у всех игроков
	for p in Network.get_all_players():
		if p is PlayerInfo:
			p.round_wins = 0
			p.is_alive = true
	Network._sync_all_players.rpc(Network._get_players_data_array())

	s2c_match_started.rpc(Game.rules.to_dict())

	# Переход к подготовке первого раунда
	_server_prepare_round()

func _server_prepare_round() -> void:
	if not _is_server():
		return

	current_round += 1
	current_state = State.PREPARE
	Game.set_match_state("PREPARE")

	# Меняем арену до назначения спавнов. Ничья переигрывается на той же карте.
	if current_round == 1 or last_round_winner_id != -1:
		var previous_map := Game.rules.selected_map if _has_selected_match_map else ""
		map_change_requested.emit(Game.rules.pick_random_map(previous_map))
		_has_selected_match_map = true

	# Помечаем всех игроков живыми
	for p in Network.get_all_players():
		if p is PlayerInfo:
			p.is_alive = true
	Network._sync_all_players.rpc(Network._get_players_data_array())

	# Возвращаем ВСЕ танки на спавн-позиции до начала драфта
	_server_reset_and_place_tanks()

	# В 1-м раунде ВСЕ игроки драфтят первую карту
	if current_round == 1:
		_server_start_draft_phase(true)
	else:
		# Во 2+ раундах драфтят только проигравшие
		_server_start_draft_phase(false)

func _reset_draft_state() -> void:
	_draft_turn_token += 1
	_pending_draft_peers.clear()
	_draft_order.clear()
	_draft_active_peer = -1
	_draft_current_offer_ids.clear()
	_draft_pick_history.clear()
	_draft_turn_locked = false
	_last_sent_hover_index = -2

func _server_start_draft_phase(all_draft: bool) -> void:
	current_state = State.DRAFT
	Game.set_match_state("DRAFT")

	_reset_draft_state()
	_draft_was_all_draft = all_draft
	var all_players := Network.get_all_players()
	var human_drafters: Array[PlayerInfo] = []

	for p in all_players:
		if not (p is PlayerInfo):
			continue

		var should_draft := false
		if all_draft:
			should_draft = true
		else:
			# Проигравшие драфтят
			if Game.rules.is_team_mode:
				should_draft = (p.team_id != last_round_winner_id)
			else:
				should_draft = (p.peer_id != last_round_winner_id)

		if should_draft:
			if p.is_bot:
				var bot_card := _server_draft_bot(p)
				if bot_card:
					_draft_pick_history.append(_make_pick_history_entry(p.peer_id, bot_card.id))
			else:
				human_drafters.append(p)

	# Отстающие по победам выбирают первыми; при равном счёте порядок случайный.
	human_drafters.shuffle()
	human_drafters.sort_custom(func(a: PlayerInfo, b: PlayerInfo) -> bool:
		return a.round_wins < b.round_wins
	)

	for p in human_drafters:
		_draft_order.append(p.peer_id)
		_pending_draft_peers.append(p.peer_id)

	# Если драфтовать некому (например, 0 людей), сразу переходим к отсчёту
	if _pending_draft_peers.is_empty():
		_server_start_countdown()
		return

	_server_begin_next_draft_turn()

func _server_begin_next_draft_turn() -> void:
	if not _is_server() or current_state != State.DRAFT:
		return

	_draft_turn_locked = false
	_draft_current_offer_ids.clear()
	_draft_active_peer = -1
	_last_sent_hover_index = -2

	# Пропускаем игроков, которые отключились или не имеют доступных карт
	while not _pending_draft_peers.is_empty():
		var candidate_peer := _pending_draft_peers[0]
		if Network.get_player_info(candidate_peer) == null:
			_pending_draft_peers.remove_at(0)
			_draft_order.erase(candidate_peer)
			continue

		var tank := _get_tank_by_peer_id(candidate_peer)
		var offer_count := maxi(1, Game.rules.initial_draft_count)
		var offer := CardDatabase.generate_draft_offer(tank.build if tank else null, offer_count)
		if offer.is_empty():
			_pending_draft_peers.remove_at(0)
			continue

		_draft_active_peer = candidate_peer
		for card in offer:
			_draft_current_offer_ids.append(card.id)
		break

	if _draft_active_peer == -1:
		s2c_close_all_drafts.rpc()
		_server_start_countdown()
		return

	_draft_turn_token += 1
	var queue_entries := _build_draft_queue_entries()
	s2c_draft_turn_started.rpc(
		_draft_active_peer,
		_draft_current_offer_ids.duplicate(),
		queue_entries,
		_draft_pick_history.duplicate(true),
		_draft_was_all_draft,
		last_round_winner_id
	)

func _server_draft_bot(player: PlayerInfo) -> CardDefinition:
	if not spawned_tanks_container:
		return null
	var tank := spawned_tanks_container.get_node_or_null("Tank_%d" % player.peer_id) as Tank
	if tank == null or tank.net_sync == null:
		return null
	if tank.net_sync.bot_brain == null:
		tank.net_sync.bot_brain = TankBotController.new(tank, player.bot_difficulty)
	var card := tank.net_sync.bot_brain.choose_card()
	if card:
		tank.build.add_card(card)
		if tank.stats:
			tank.net_sync.synced_tank_scale = tank.stats.tank_scale
		if Network.is_multiplayer_active():
			tank.net_sync.s2c_card_added.rpc(card.id)
	return card

func _server_apply_draft_pick(peer_id: int, card_id: String) -> bool:
	if not _is_server() or current_state != State.DRAFT:
		return false
	if _draft_turn_locked or peer_id != _draft_active_peer:
		return false

	var card_index := _draft_current_offer_ids.find(card_id)
	if card_index == -1:
		return false

	var card_def := CardDatabase.get_card(card_id)
	if card_def == null:
		return false

	var tank := _get_tank_by_peer_id(peer_id)
	if tank and tank.build:
		tank.build.add_card(card_def)
		if tank.net_sync:
			if tank.stats:
				tank.net_sync.synced_tank_scale = tank.stats.tank_scale
			if Network.is_multiplayer_active():
				tank.net_sync.s2c_card_added.rpc(card_id, true)

	_draft_turn_locked = true
	_pending_draft_peers.erase(peer_id)
	_draft_pick_history.append(_make_pick_history_entry(peer_id, card_id))

	var has_more_turns := not _pending_draft_peers.is_empty()
	var queue_entries := _build_draft_queue_entries()
	s2c_draft_card_picked.rpc(
		peer_id,
		card_id,
		card_index,
		_draft_pick_history.duplicate(true),
		queue_entries,
		has_more_turns
	)

	var expected_token := _draft_turn_token
	if draft_reveal_delay_sec <= 0.0:
		_server_advance_after_pick(expected_token)
	else:
		get_tree().create_timer(draft_reveal_delay_sec).timeout.connect(func():
			_server_advance_after_pick(expected_token)
		)
	return true

func _server_advance_after_pick(expected_token: int) -> void:
	if not _is_server() or current_state != State.DRAFT:
		return
	if expected_token != _draft_turn_token:
		return
	_server_begin_next_draft_turn()

func _server_force_finish_draft() -> void:
	if current_state != State.DRAFT:
		return
	_reset_draft_state()
	s2c_close_all_drafts.rpc()
	_server_start_countdown()

func _on_peer_disconnected(peer_id: int) -> void:
	if not _is_server() or current_state != State.DRAFT:
		return
	if not _pending_draft_peers.has(peer_id) and peer_id != _draft_active_peer:
		return

	var was_active := (peer_id == _draft_active_peer)
	_pending_draft_peers.erase(peer_id)
	_draft_order.erase(peer_id)

	if was_active:
		_draft_turn_token += 1
		_draft_turn_locked = false
		_server_begin_next_draft_turn()
	else:
		s2c_draft_queue_updated.rpc(_build_draft_queue_entries(), _draft_pick_history.duplicate(true))

func _build_draft_queue_entries() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	for peer_id in _draft_order:
		var status := "done"
		if peer_id == _draft_active_peer and _pending_draft_peers.has(peer_id):
			status = "active"
		elif _pending_draft_peers.has(peer_id):
			status = "waiting"
		entries.append({
			"peer_id": peer_id,
			"player_name": _get_player_display_name(peer_id),
			"color": _get_player_color(peer_id),
			"status": status,
			"is_bot": false
		})
	return entries

func _make_pick_history_entry(peer_id: int, card_id: String) -> Dictionary:
	var info := Network.get_player_info(peer_id)
	return {
		"peer_id": peer_id,
		"player_name": _get_player_display_name(peer_id),
		"color": _get_player_color(peer_id),
		"card_id": card_id,
		"is_bot": info.is_bot if info else false
	}

func _get_player_display_name(peer_id: int) -> String:
	var info := Network.get_player_info(peer_id)
	if info and not info.player_name.is_empty():
		return info.player_name
	return "Player %d" % peer_id

func _get_player_color(peer_id: int) -> Color:
	var tank := _get_tank_by_peer_id(peer_id)
	if tank:
		return tank.team_color
	var info := Network.get_player_info(peer_id)
	var idx: int = (info.team_id - 1) if (info and info.team_id > 0) else absi(peer_id)
	return TestSandbox.TEAM_COLORS[idx % TestSandbox.TEAM_COLORS.size()]

func _get_tank_by_peer_id(peer_id: int) -> Tank:
	if spawned_tanks_container:
		return spawned_tanks_container.get_node_or_null("Tank_%d" % peer_id) as Tank
	return null

@rpc("any_peer", "reliable")
func c2s_choose_draft_card(card_id: String) -> void:
	if not _is_server():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = _get_unique_id()
	_server_apply_draft_pick(sender_id, card_id)

@rpc("any_peer", "reliable")
func c2s_draft_hover(card_index: int) -> void:
	if not _is_server() or current_state != State.DRAFT or _draft_turn_locked:
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = _get_unique_id()
	if sender_id != _draft_active_peer:
		return
	if card_index < -1 or card_index >= _draft_current_offer_ids.size():
		return
	s2c_draft_hover_changed.rpc(sender_id, card_index)

func _server_start_countdown() -> void:
	current_state = State.COUNTDOWN
	Game.set_match_state("COUNTDOWN")

	# Спавним/расставляем и сбрасываем танки перед раундом
	_server_reset_and_place_tanks()

	_countdown_value = 3
	_countdown_timer = 0.0
	s2c_countdown_tick.rpc(_countdown_value)

func _server_reset_and_place_tanks() -> void:
	if not spawned_tanks_container:
		return

	# Очищаем снаряды, оставшиеся с предыдущего раунда
	var scn := get_tree().current_scene
	if scn and scn.has_node("Projectiles"):
		var p_node := scn.get_node("Projectiles")
		for p in p_node.get_children():
			p.queue_free()

	var markers: Array[Marker3D] = []
	if spawn_points_container:
		for child in spawn_points_container.get_children():
			if child is Marker3D:
				markers.append(child)

	var spawns: Dictionary = {}
	if not markers.is_empty():
		spawns = SpawnManager.assign_spawns(Network.get_all_players(), markers, Game.rules.is_team_mode)

	if multiplayer.has_multiplayer_peer():
		s2c_reset_and_place_tanks.rpc(spawns)
	else:
		s2c_reset_and_place_tanks(spawns)

func _server_start_combat() -> void:
	_reset_draft_state()
	current_state = State.PLAYING
	Game.set_match_state("PLAYING")

	var tanks := _get_all_tanks()
	for t in tanks:
		t.is_active = true
		t.is_frozen = false

	s2c_combat_started.rpc(current_round)

func _set_all_tanks_frozen(frozen: bool) -> void:
	for t in _get_all_tanks():
		t.is_frozen = frozen

func _process(delta: float) -> void:
	if not _is_server():
		return

	if current_state == State.COUNTDOWN:
		_countdown_timer += delta
		if _countdown_timer >= 1.0:
			_countdown_timer = 0.0
			_countdown_value -= 1
			s2c_countdown_tick.rpc(_countdown_value)
			if _countdown_value <= 0:
				_server_start_combat()

	elif current_state == State.PLAYING:
		_round_check_timer += delta
		if _round_check_timer >= 0.25:
			_round_check_timer = 0.0
			_server_check_round_end_condition()

func _server_check_round_end_condition() -> void:
	if current_state != State.PLAYING:
		return

	var alive_tanks := _get_alive_tanks()
	var total_tanks := _get_all_tanks()

	if total_tanks.is_empty():
		return

	# Для теста в одиночку: если игрок погиб, раунд завершен
	if total_tanks.size() == 1:
		if alive_tanks.is_empty():
			_server_end_round(-1)
		return

	if Game.rules.is_team_mode:
		var alive_teams: Dictionary = {}
		for t in alive_tanks:
			alive_teams[t.team_id] = true

		if alive_teams.size() <= 1:
			var winning_team := -1
			if alive_teams.size() == 1:
				winning_team = alive_teams.keys()[0]
			_server_end_round(winning_team)
	else:
		# FFA: ждем пока останется 1 или 0
		if alive_tanks.size() <= 1:
			var winner_peer := -1
			if alive_tanks.size() == 1:
				winner_peer = alive_tanks[0].peer_id
			_server_end_round(winner_peer)

func _server_end_round(winner_id: int) -> void:
	current_state = State.ROUND_END
	Game.set_match_state("ROUND_END")
	last_round_winner_id = winner_id

	# Начисляем очко победителю
	if winner_id != -1:
		if Game.rules.is_team_mode:
			for p in Network.get_all_players():
				if p is PlayerInfo and p.team_id == winner_id:
					p.round_wins += 1
		else:
			var winner_info := Network.get_player_info(winner_id)
			if winner_info:
				winner_info.round_wins += 1

	Network._sync_all_players.rpc(Network._get_players_data_array())

	# Проверяем победу в матче
	var match_winner_id := _server_check_match_winner()
	if match_winner_id != -1:
		_server_end_match(match_winner_id)
	else:
		s2c_round_ended.rpc(winner_id, Game.rules.is_team_mode, current_round)
		# Через 3.5 секунды переходим к драфту/следующему раунду
		get_tree().create_timer(3.5).timeout.connect(func():
			if current_state == State.ROUND_END:
				_server_prepare_round()
		)

func _server_check_match_winner() -> int:
	var target := Game.rules.target_round_wins
	if Game.rules.is_team_mode:
		var team_wins: Dictionary = {}
		for p in Network.get_all_players():
			if p is PlayerInfo:
				team_wins[p.team_id] = max(team_wins.get(p.team_id, 0), p.round_wins)
		for t_id in team_wins.keys():
			if team_wins[t_id] >= target:
				return t_id
	else:
		for p in Network.get_all_players():
			if p is PlayerInfo and p.round_wins >= target:
				return p.peer_id
	return -1

func _server_end_match(winner_id: int) -> void:
	current_state = State.MATCH_END
	Game.set_match_state("MATCH_END")
	s2c_match_ended.rpc(winner_id, Game.rules.is_team_mode)

# --- Вспомогательные функции получения танков и спавнов ---

func _get_all_tanks() -> Array[Tank]:
	var list: Array[Tank] = []
	if spawned_tanks_container:
		for child in spawned_tanks_container.get_children():
			if child is Tank:
				list.append(child)
	return list

func _get_alive_tanks() -> Array[Tank]:
	var list: Array[Tank] = []
	for t in _get_all_tanks():
		if t.is_active and t.health and t.health.current_health > 0:
			list.append(t)
	return list

func _get_spawn_transform_for_slot(slot: int) -> Transform3D:
	if spawn_points_container and spawn_points_container.get_child_count() > 0:
		var cnt := spawn_points_container.get_child_count()
		var marker := spawn_points_container.get_child(slot % cnt) as Marker3D
		if marker:
			return marker.global_transform
	return Transform3D.IDENTITY

func _get_spawn_transform_for_tank(tank: Tank, index: int) -> Transform3D:
	if tank.spawn_point != Transform3D.IDENTITY:
		return tank.spawn_point
	return _get_spawn_transform_for_slot(index)

# --- Клиентские RPC обработчики событий ---

@rpc("authority", "reliable", "call_local")
func s2c_reset_and_place_tanks(assigned_spawns: Dictionary = {}) -> void:
	_stop_spectating()
	if _pnl_round_end:
		_pnl_round_end.visible = false

	var tanks := _get_all_tanks()
	for i in range(tanks.size()):
		var t := tanks[i]
		var spawn_tf: Transform3D = Transform3D.IDENTITY
		if assigned_spawns.has(t.peer_id):
			spawn_tf = assigned_spawns[t.peer_id]
		else:
			spawn_tf = _get_spawn_transform_for_tank(t, i)

		t.respawn(spawn_tf)
		t.is_frozen = true

	# Сброс интерактивных ящиков, маятников и мин на арене при старте раунда
	var tree := get_tree()
	if tree:
		CardDatabase.JumpMineEffect.clear_all_mines(tree)
		CardDatabase.FireflyEffect.clear_all_trails(tree)
		CardDatabase.WallhackEffect.clear_all_reveals(tree)
		CardDatabase.BurgerTerminalEffect.clear_all(tree)
		CardDatabase.AirVortexEffect.clear_all(tree)
		GroundTelegraph3D.clear_all(tree)
		for crate in tree.get_nodes_in_group("physics_crates"):
			if crate.has_method("reset_to_start"):
				crate.reset_to_start()
		for pendulum in tree.get_nodes_in_group("pendulums"):
			if pendulum.has_method("reset_to_start"):
				pendulum.reset_to_start()

@rpc("authority", "reliable", "call_local")
func s2c_match_started(rules_dict: Dictionary) -> void:
	Game.is_in_match = true
	Game.rules.load_dict(rules_dict)
	if lobby:
		lobby.close_lobby()
	match_started.emit()
	_hide_all_overlays()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

@rpc("authority", "reliable", "call_local")
func s2c_draft_turn_started(
	active_peer_id: int,
	offer_card_ids: Array,
	queue_entries: Array,
	pick_history: Array,
	all_draft: bool,
	round_winner_id: int
) -> void:
	current_state = State.DRAFT
	Game.set_match_state("DRAFT")
	_set_all_tanks_frozen(true)
	if lobby:
		lobby.close_lobby()
	_hide_all_overlays()

	_last_sent_hover_index = -2
	var my_id := _get_unique_id()
	var is_local_turn := (active_peer_id == my_id)
	var is_round_winner := false
	if not all_draft and round_winner_id != -1:
		var my_info := Network.get_player_info(my_id)
		if Game.rules.is_team_mode:
			is_round_winner = (my_info != null and my_info.team_id == round_winner_id)
		else:
			is_round_winner = (my_id == round_winner_id)

	var offer: Array[CardDefinition] = []
	for cid in offer_card_ids:
		var card := CardDatabase.get_card(String(cid))
		if card:
			offer.append(card)

	var active_name := _get_player_display_name(active_peer_id)
	var active_color := _get_player_color(active_peer_id)
	for entry in queue_entries:
		if entry is Dictionary and int(entry.get("peer_id", -1)) == active_peer_id:
			active_name = String(entry.get("player_name", active_name))
			active_color = entry.get("color", active_color)
			break

	var active_tank := _get_tank_by_peer_id(active_peer_id)
	if card_draft:
		if not card_draft.turn_card_picked.is_connected(_on_card_draft_turn_picked):
			card_draft.turn_card_picked.connect(_on_card_draft_turn_picked)
		if not card_draft.card_hovered.is_connected(_on_card_draft_hovered):
			card_draft.card_hovered.connect(_on_card_draft_hovered)

		card_draft.open_turn_draft({
			"active_peer_id": active_peer_id,
			"active_player_name": active_name,
			"active_player_color": active_color,
			"local_peer_id": my_id,
			"is_local_turn": is_local_turn,
			"is_round_winner": is_round_winner,
			"target_tank": active_tank,
			"offer": offer,
			"queue_entries": queue_entries,
			"pick_history": pick_history,
		})

@rpc("authority", "reliable", "call_local")
func s2c_draft_hover_changed(active_peer_id: int, card_index: int) -> void:
	if current_state != State.DRAFT or not card_draft or not card_draft.visible:
		return
	# Локальный активный игрок и так видит своё наведение напрямую
	if active_peer_id == _get_unique_id():
		return
	card_draft.set_remote_hover(card_index)

@rpc("authority", "reliable", "call_local")
func s2c_draft_card_picked(
	picker_peer_id: int,
	card_id: String,
	card_index: int,
	pick_history: Array,
	queue_entries: Array,
	has_more_turns: bool
) -> void:
	if current_state != State.DRAFT or not card_draft:
		return
	var card_def := CardDatabase.get_card(card_id)
	var picker_name := _get_player_display_name(picker_peer_id)
	var picker_color := _get_player_color(picker_peer_id)
	for entry in pick_history:
		if entry is Dictionary and int(entry.get("peer_id", -1)) == picker_peer_id:
			picker_name = String(entry.get("player_name", picker_name))
			picker_color = entry.get("color", picker_color)
	card_draft.show_picked_card(card_index, picker_name, picker_color, card_def, queue_entries, pick_history, has_more_turns)

@rpc("authority", "reliable", "call_local")
func s2c_draft_queue_updated(queue_entries: Array, pick_history: Array) -> void:
	if current_state != State.DRAFT or not card_draft or not card_draft.visible:
		return
	card_draft.update_queue_and_history(queue_entries, pick_history)

func _close_local_draft() -> void:
	if card_draft:
		if card_draft.turn_card_picked.is_connected(_on_card_draft_turn_picked):
			card_draft.turn_card_picked.disconnect(_on_card_draft_turn_picked)
		if card_draft.card_hovered.is_connected(_on_card_draft_hovered):
			card_draft.card_hovered.disconnect(_on_card_draft_hovered)
		if card_draft.visible:
			card_draft.close_draft()
	if _pnl_waiting_draft:
		_pnl_waiting_draft.visible = false

@rpc("authority", "reliable", "call_local")
func s2c_close_all_drafts() -> void:
	_close_local_draft()

func _on_card_draft_turn_picked(_card_index: int, card_def: CardDefinition) -> void:
	if current_state != State.DRAFT or card_def == null:
		return
	if _is_server():
		_server_apply_draft_pick(_get_unique_id(), card_def.id)
	else:
		c2s_choose_draft_card.rpc_id(1, card_def.id)

func _on_card_draft_hovered(card_index: int) -> void:
	if current_state != State.DRAFT:
		return
	if card_index == _last_sent_hover_index:
		return
	_last_sent_hover_index = card_index
	if _is_server():
		if not _draft_turn_locked and _draft_active_peer == _get_unique_id():
			s2c_draft_hover_changed.rpc(_draft_active_peer, card_index)
	else:
		c2s_draft_hover.rpc_id(1, card_index)

@rpc("authority", "unreliable", "call_local")
func s2c_countdown_tick(value: int) -> void:
	current_state = State.COUNTDOWN
	Game.set_match_state("COUNTDOWN")
	_set_all_tanks_frozen(true)
	_close_local_draft()
	if _pnl_round_end:
		_pnl_round_end.visible = false

	_stop_spectating()

	if _lbl_countdown:
		_lbl_countdown.visible = true
		if value > 0:
			_lbl_countdown.text = str(value)
			_lbl_countdown.modulate = Color(1.0, 0.9, 0.2)
		else:
			_lbl_countdown.text = "БОЙ!"
			_lbl_countdown.modulate = Color(0.3, 0.95, 0.35)

@rpc("authority", "reliable", "call_local")
func s2c_combat_started(round_num: int) -> void:
	current_state = State.PLAYING
	Game.set_match_state("PLAYING")
	_set_all_tanks_frozen(false)
	current_round = round_num
	round_started.emit(round_num)

	if _lbl_countdown:
		var tw := create_tween()
		tw.tween_property(_lbl_countdown, "modulate:a", 0.0, 0.6)
		tw.tween_callback(func(): _lbl_countdown.visible = false)

	_stop_spectating()

@rpc("authority", "reliable", "call_local")
func s2c_round_ended(winner_id: int, is_team: bool, round_num: int) -> void:
	current_state = State.ROUND_END
	Game.set_match_state("ROUND_END")
	_set_all_tanks_frozen(true)
	round_ended.emit(winner_id, is_team)

	_stop_spectating()

	if _pnl_round_end and _lbl_round_end_title and _lbl_round_end_sub:
		_pnl_round_end.visible = true
		if winner_id == -1:
			_lbl_round_end_title.text = "РАУНД %d: НИЧЬЯ!" % round_num
			_lbl_round_end_title.modulate = Color(0.8, 0.8, 0.8)
			_lbl_round_end_sub.text = "Все танки были уничтожены"
		else:
			if is_team:
				_lbl_round_end_title.text = "ПОБЕДА КОМАНДЫ %d!" % winner_id
				_lbl_round_end_title.modulate = Color(0.3, 0.8, 1.0)
			else:
				var winner_name := "Player %d" % winner_id
				var info := Network.get_player_info(winner_id)
				if info:
					winner_name = info.player_name
				_lbl_round_end_title.text = "РАУНД %d ВЗЯЛ: %s" % [round_num, winner_name]
				_lbl_round_end_title.modulate = Color(1.0, 0.85, 0.2)

			_lbl_round_end_sub.text = "Проигравшие готовятся к драфту карт..."

@rpc("authority", "reliable", "call_local")
func s2c_match_ended(winner_id: int, is_team: bool) -> void:
	current_state = State.MATCH_END
	Game.set_match_state("MATCH_END")
	_set_all_tanks_frozen(true)
	match_ended.emit(winner_id, is_team)

	_stop_spectating()
	_close_local_draft()
	if _pnl_round_end:
		_pnl_round_end.visible = false

	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

	if _pnl_match_end and _lbl_match_end_winner and _lbl_match_end_scores:
		_pnl_match_end.visible = true

		if is_team:
			_lbl_match_end_winner.text = "ПОБЕДИТЕЛЬ МАТЧА: КОМАНДА %d!" % winner_id
			_lbl_match_end_winner.modulate = Color(0.3, 0.8, 1.0)
		else:
			var w_name := "Player %d" % winner_id
			var info := Network.get_player_info(winner_id)
			if info:
				w_name = info.player_name
			_lbl_match_end_winner.text = "ЧЕМПИОН АРЕНЫ: %s!" % w_name
			_lbl_match_end_winner.modulate = Color(1.0, 0.85, 0.2)

		# Список очков всех участников
		var score_text := "ИТОГОВЫЙ СЧЁТ ПОБЕД:\n"
		for p in Network.get_all_players():
			if p is PlayerInfo:
				score_text += "• %s: %d побед\n" % [p.player_name, p.round_wins]
		_lbl_match_end_scores.text = score_text

		if _btn_rematch:
			_btn_rematch.visible = Network.is_host or not Network.is_multiplayer_active()

# --- Режим наблюдателя (Spectator) ---

func on_local_tank_died() -> void:
	if current_state != State.PLAYING:
		return

	var alive := _get_alive_tanks()
	var my_tank := _get_local_tank()
	alive.erase(my_tank)

	if alive.is_empty():
		return

	if camera:
		var targets: Array[Node3D] = []
		for t in alive:
			targets.append(t)
		camera.start_spectating(targets)
		if not camera.spectate_target_changed.is_connected(_on_spectate_target_changed):
			camera.spectate_target_changed.connect(_on_spectate_target_changed)
		_on_spectate_target_changed(camera.target_node)


	if _pnl_spectator:
		_pnl_spectator.visible = true

func _on_spectate_target_changed(target: Node3D) -> void:
	if not _lbl_spectator_name or not target:
		return
	var t_name := target.name
	if target is Tank:
		var p_info := Network.get_player_info(target.peer_id)
		if p_info:
			t_name = p_info.player_name
	_lbl_spectator_name.text = "ВЫ ПОГИБЛИ. НАБЛЮДЕНИЕ ЗА: %s" % t_name

func _stop_spectating() -> void:
	if camera and camera.is_spectating:
		var my_tank := _get_local_tank()
		camera.stop_spectating(my_tank)
	if _pnl_spectator:
		_pnl_spectator.visible = false

func _get_local_tank() -> Tank:
	var my_id := _get_unique_id()
	if spawned_tanks_container:
		var t_name := "Tank_%d" % my_id
		var t := spawned_tanks_container.get_node_or_null(t_name) as Tank
		if t:
			return t
	return null

func _hide_all_overlays() -> void:
	if _lbl_countdown:
		_lbl_countdown.visible = false
	if _pnl_round_end:
		_pnl_round_end.visible = false
	if _pnl_waiting_draft:
		_pnl_waiting_draft.visible = false
	if _pnl_spectator:
		_pnl_spectator.visible = false
	if _pnl_match_end:
		_pnl_match_end.visible = false

func _on_game_state_changed(new_state: String) -> void:
	pass

# --- Обработчики кнопок реванша и лобби ---

func _on_btn_rematch_pressed() -> void:
	if _is_server():
		_pnl_match_end.visible = false
		start_new_match()
		rematch_started.emit()

func _on_btn_lobby_pressed() -> void:
	_reset_draft_state()
	_close_local_draft()
	_pnl_match_end.visible = false
	current_state = State.IDLE
	Game.reset_match()
	returned_to_lobby.emit()
