extends Node

var _failures: int = 0
var _sandbox: TestSandbox = null
var _client_ready: bool = false
var _client_ack: bool = false
var _client_done: bool = false

func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error("FAIL: " + message)

func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	if "--draft-server" in args or "--draft-client" in args:
		await _run_network_test("--draft-server" in args)
		return

	await _run_local_tests()
	print("TURN DRAFT LOCAL: %d failures" % _failures)
	get_tree().quit(1 if _failures > 0 else 0)

func _run_local_tests() -> void:
	seed(20261222)
	Game.is_in_match = false
	Game.rules = MatchRules.new()
	Game.rules.bot_count = 1
	Game.rules.bot_difficulty = 1
	Game.rules.is_team_mode = false

	Network.players.clear()
	Network.players[1] = PlayerInfo.new(1, "Host", 1)
	Network.players[2] = PlayerInfo.new(2, "Alice", 2)
	Network.players[3] = PlayerInfo.new(3, "Bob", 3)
	Network._reconcile_bots()

	_sandbox = preload("res://maps/test_sandbox.tscn").instantiate() as TestSandbox
	add_child(_sandbox)
	await get_tree().process_frame
	_sandbox._set_solo_tanks_active(false)
	for p in Network.get_all_players():
		_sandbox._server_spawn_tank_for_peer(p.peer_id)

	var controller := _sandbox.match_controller
	var draft := _sandbox.card_draft
	controller.set_process(false)
	controller.draft_reveal_delay_sec = 0.08

	controller.start_new_match()
	await get_tree().process_frame

	_check(controller.current_state == MatchController.State.DRAFT, "Match enters DRAFT state")
	_check(controller._pending_draft_peers.size() == 3, "Three humans queued in round 1")
	_check(controller._draft_active_peer == controller._pending_draft_peers[0], "First queued human is active")
	_check(controller._draft_current_offer_ids.size() == 5, "Server generated 5 offer cards for active player")
	_check(controller._draft_pick_history.size() == 1 and bool(controller._draft_pick_history[0].get("is_bot", false)), "Bot pick is immediately recorded in draft pick history")
	_check(draft.visible and draft.is_match_draft(), "CardDraft opens in match mode for everyone")
	_check(draft._history_panel.visible and draft._history_flow.get_child_count() == 1, "Bot pick is visible in picks history bar")
	_check(draft._queue_panel.visible and draft._queue_flow.get_child_count() == 3, "Queue bar shows all 3 human drafters")

	# 1. Защита от выбора не в свою очередь и выбора карты не из предложения
	var active_first := controller._draft_active_peer
	var inactive_peer := controller._pending_draft_peers[1]
	var valid_card_id := controller._draft_current_offer_ids[0]
	_check(not controller._server_apply_draft_pick(inactive_peer, valid_card_id), "Inactive player pick is rejected")

	var invalid_card_id := ""
	for c in CardDatabase.get_all_cards():
		if not controller._draft_current_offer_ids.has(c.id):
			invalid_card_id = c.id
			break
	_check(not controller._server_apply_draft_pick(active_first, invalid_card_id), "Card outside current offer is rejected")

	# 2. Защита Esc в матчевом драфте (открывает PauseMenu поверх, не закрывая CardDraft)
	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	_sandbox._unhandled_input(esc)
	_check(draft.visible, "Esc must not close match CardDraft")
	_check(_sandbox.pause_menu.is_open() and _sandbox.pause_menu.layer >= 30, "Esc opens PauseMenu above CardDraft")
	_sandbox.pause_menu.close()
	_check(draft.visible and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "Closing PauseMenu keeps draft visible and cursor unlocked")

	# 3. Валидный выбор 1-го игрока -> блокировка хода, показ выбора, затем переход ко 2-му
	var tank_first := controller._get_tank_by_peer_id(active_first)
	var cards_before := tank_first.build.cards.size()
	_check(controller._server_apply_draft_pick(active_first, valid_card_id), "Active player valid pick succeeds")
	_check(tank_first.build.cards.size() == cards_before + 1, "Picked card applied once to active tank")
	_check(controller._draft_turn_locked, "Turn locks during reveal delay")
	_check(not controller._server_apply_draft_pick(active_first, controller._draft_current_offer_ids[1]), "Duplicate pick during reveal delay rejected")
	_check(draft._picked_index == 0, "UI highlights picked card index")
	_check(draft._history_flow.get_child_count() == 2, "History bar updated with human pick")

	await get_tree().create_timer(0.15).timeout
	var active_second := controller._draft_active_peer
	_check(active_second == inactive_peer, "Turn advanced to second queued player")
	_check(controller._pending_draft_peers.size() == 2, "Two humans remain in queue")
	_check(controller._draft_current_offer_ids.size() == 5, "Second player got fresh 5 cards")

	# 4. Проверка режима наблюдателя и live hover
	if active_second != 1:
		_check(not draft.is_local_turn(), "Host is in spectator mode during another player's turn")
		draft.set_remote_hover(2)
		_check(draft._hovered_index == 2, "Spectator highlights remote hovered card")
		_check(draft._card_status_labels[2].visible, "Spectator shows watching badge on hovered card")
		var before_pick := controller._draft_turn_locked
		draft._select_by_index(0)
		_check(controller._draft_turn_locked == before_pick, "Spectator cannot click cards")

	# 5. Отключение активного игрока двигает очередь без зависания
	Network.players.erase(active_second)
	controller._on_peer_disconnected(active_second)
	var active_third := controller._draft_active_peer
	_check(active_third != active_second and active_third != -1, "Disconnect of active drafter advances turn immediately")
	_check(controller._pending_draft_peers.size() == 1, "One human remains after disconnect")

	# Завершаем последний ход -> драфт закрывается, переход в COUNTDOWN
	var last_card := controller._draft_current_offer_ids[0]
	_check(controller._server_apply_draft_pick(active_third, last_card), "Final drafter pick succeeds")
	await get_tree().create_timer(0.15).timeout
	_check(controller.current_state == MatchController.State.COUNTDOWN, "Draft finishes and enters COUNTDOWN")
	_check(not draft.visible, "CardDraft closes after final turn")

	# 6. Раунд 2: победитель (Host = 1) наблюдает, а проигравшие сортируются по round_wins по возрастанию
	Network.players[2] = PlayerInfo.new(2, "Alice", 2)
	_sandbox._server_spawn_tank_for_peer(2)
	Network.players[1].round_wins = 2
	Network.players[2].round_wins = 1
	Network.players[3].round_wins = 0
	controller.last_round_winner_id = 1
	controller.current_round = 1
	controller._server_prepare_round()
	await get_tree().process_frame

	_check(controller._pending_draft_peers == [3, 2], "Losers ordered by fewest round_wins first")
	_check(controller._draft_active_peer == 3, "Trailing player picks first")
	_check(draft.visible and not draft.is_local_turn(), "Round winner sees CardDraft in spectator mode")
	_check(draft._subtitle_label.text.contains("победили"), "Round winner sees winner spectator subtitle")

	_sandbox.queue_free()
	await get_tree().process_frame
	Network.players.clear()
	Game.rules = MatchRules.new()
	Game.reset_match()

# --- Реальный сетевой ENet тест поочерёдного драфта (Host + Client + 1 Bot) ---

func _run_network_test(is_server: bool) -> void:
	get_tree().create_timer(25.0).timeout.connect(func():
		push_error("TIMEOUT in network turn draft test")
		get_tree().quit(2)
	)
	Game.rules = MatchRules.new()
	Game.is_in_match = false
	if is_server:
		Game.rules.bot_count = 1
		Game.rules.bot_difficulty = 1

	_sandbox = preload("res://maps/test_sandbox.tscn").instantiate() as TestSandbox
	_sandbox.name = "Arena"
	add_child(_sandbox)
	await get_tree().process_frame
	_sandbox.match_controller.set_process(false)
	_sandbox.match_controller.draft_reveal_delay_sec = 0.25

	if not is_server:
		_sandbox._set_solo_tanks_active(false)
		Network.connected_to_server.connect(_on_net_client_connected, CONNECT_DEFERRED)
		_check(Network.join_host("127.0.0.1", 17235) == OK, "Client joins host")
		return

	_check(Network.create_host(17235) == OK, "Host creates server")
	while not _client_ready:
		await get_tree().process_frame
	await get_tree().physics_frame
	await get_tree().physics_frame

	var controller := _sandbox.match_controller
	var draft := _sandbox.card_draft
	controller.start_new_match()
	await _wait_frames(4)

	var first_active := controller._draft_active_peer
	var first_offer := controller._draft_current_offer_ids.duplicate()
	_check(first_offer.size() == 5, "Host generated 5 cards for turn 1")

	# Шаг 1: проверяем, что клиент видит те же 5 карт, ту же очередь и пик бота
	await _ask_client_verify(1, {
		"active_peer": first_active,
		"offer_ids": first_offer,
		"history_count": 1
	})

	# Шаг 2: активный игрок наводит на карту #2 и выбирает её
	var first_card_id: String = first_offer[2]
	if first_active == 1:
		draft._on_card_mouse_entered(2)
		await _wait_frames(4)
		await _ask_client_verify(2, {"hovered_index": 2})
		draft._select_by_index(2)
	else:
		await _ask_client_action("hover_and_pick", {"index": 2})
		await _wait_frames(5)
		_check(draft._picked_index == 2, "Host spectator saw client's picked card highlight")

	# Проверяем что выбранная карта применилась ровно 1 раз к активному танку на сервере
	var first_tank := controller._get_tank_by_peer_id(first_active)
	_check(first_tank.build.cards.size() == 1 and first_tank.build.has_card(first_card_id), "Host applied turn 1 card exactly once")
	await _ask_client_verify(3, {"peer_id": first_active, "card_id": first_card_id, "picked_index": 2})

	# Ждём перехода хода ко 2-му игроку
	await get_tree().create_timer(0.4).timeout
	var second_active := controller._draft_active_peer
	var second_offer := controller._draft_current_offer_ids.duplicate()
	_check(second_active != first_active and second_active != -1, "Turn 2 switched to the other human")
	_check(second_offer.size() == 5, "Turn 2 generated 5 cards")

	await _ask_client_verify(1, {
		"active_peer": second_active,
		"offer_ids": second_offer,
		"history_count": 2
	})

	# Ход 2: второй игрок наводит на карту #1 и выбирает её
	var second_card_id: String = second_offer[1]
	if second_active == 1:
		draft._on_card_mouse_entered(1)
		await _wait_frames(4)
		await _ask_client_verify(2, {"hovered_index": 1})
		draft._select_by_index(1)
	else:
		await _ask_client_action("hover_and_pick", {"index": 1})
		await _wait_frames(5)
		_check(draft._picked_index == 1, "Host spectator saw client's turn 2 pick")

	var second_tank := controller._get_tank_by_peer_id(second_active)
	_check(second_tank.build.cards.size() == 1 and second_tank.build.has_card(second_card_id), "Host applied turn 2 card exactly once")
	await _ask_client_verify(3, {"peer_id": second_active, "card_id": second_card_id, "picked_index": 1})

	# Ждём окончания драфта и перехода в COUNTDOWN
	await get_tree().create_timer(0.4).timeout
	_check(controller.current_state == MatchController.State.COUNTDOWN, "Host entered COUNTDOWN after all turns")
	_check(not draft.visible, "Host closed CardDraft")
	await _ask_client_verify(4, {})

	_finish_client.rpc(_failures)
	while not _client_done:
		await get_tree().process_frame
	print("TURN DRAFT NETWORK HOST: %d failures" % _failures)
	Network.disconnect_session()
	get_tree().quit(1 if _failures > 0 else 0)

func _on_net_client_connected() -> void:
	while Network.players.size() < 3:
		await get_tree().process_frame
	_report_client_ready.rpc_id(1)

@rpc("any_peer", "reliable")
func _report_client_ready() -> void:
	_client_ready = true

func _ask_client_verify(step: int, payload: Dictionary) -> void:
	_client_ack = false
	_c_verify.rpc(step, payload)
	while not _client_ack:
		await get_tree().process_frame

func _ask_client_action(action: String, payload: Dictionary) -> void:
	_client_ack = false
	_c_action.rpc(action, payload)
	while not _client_ack:
		await get_tree().process_frame

@rpc("authority", "reliable")
func _c_action(action: String, payload: Dictionary) -> void:
	var draft := _sandbox.card_draft
	if action == "hover_and_pick":
		var idx := int(payload.get("index", 0))
		_check(draft.is_local_turn(), "Client is active drafter for action")
		draft._on_card_mouse_entered(idx)
		await _wait_frames(3)
		draft._select_by_index(idx)
		await _wait_frames(3)
	_s_ack.rpc_id(1, _failures)

@rpc("authority", "reliable")
func _c_verify(step: int, payload: Dictionary) -> void:
	await _wait_frames(4)
	var draft := _sandbox.card_draft
	var controller := _sandbox.match_controller
	var my_id := Network.get_unique_id()

	if step == 1:
		var expected_active := int(payload.get("active_peer", -1))
		var expected_offer: Array = payload.get("offer_ids", [])
		var expected_hist := int(payload.get("history_count", 0))
		_check(draft.visible and draft.is_match_draft(), "Client sees match CardDraft")
		_check(draft.is_local_turn() == (expected_active == my_id), "Client turn flag matches active peer")
		var actual_ids: Array[String] = []
		for c in draft._current_offer:
			actual_ids.append(c.id)
		_check(actual_ids == expected_offer, "Client sees exact same 5 cards as host")
		_check(draft._history_flow.get_child_count() == expected_hist, "Client sees matching pick history count")
	elif step == 2:
		var expected_hover := int(payload.get("hovered_index", -1))
		_check(draft._hovered_index == expected_hover, "Client spectator received live hover index %d (got %d)" % [expected_hover, draft._hovered_index])
	elif step == 3:
		var target_peer := int(payload.get("peer_id", -1))
		var expected_card := String(payload.get("card_id", ""))
		var expected_idx := int(payload.get("picked_index", -1))
		var tank := controller._get_tank_by_peer_id(target_peer)
		_check(draft._picked_index == expected_idx, "Client sees picked card highlight")
		_check(tank != null and tank.build.cards.size() == 1 and tank.build.has_card(expected_card), "Client replicated picked card exactly once (no duplicate on owner)")
	elif step == 4:
		_check(controller.current_state == MatchController.State.COUNTDOWN, "Client transitioned to COUNTDOWN")
		_check(not draft.visible, "Client closed CardDraft")

	_s_ack.rpc_id(1, _failures)

@rpc("any_peer", "reliable")
func _s_ack(client_failures: int) -> void:
	_failures = maxi(_failures, client_failures)
	_client_ack = true

@rpc("authority", "reliable")
func _finish_client(server_failures: int) -> void:
	print("TURN DRAFT NETWORK CLIENT: %d failures" % _failures)
	_s_client_done.rpc_id(1)
	await get_tree().create_timer(0.1).timeout
	Network.disconnect_session()
	get_tree().quit(1 if (_failures + server_failures) > 0 else 0)

@rpc("any_peer", "reliable")
func _s_client_done() -> void:
	_client_done = true

func _wait_frames(n: int) -> void:
	for _i in range(n):
		await get_tree().process_frame
