extends Node

## Автотест смертельности пропастей (KillVolume) и кипящей печи (LavaHazardZone) в матче.

var _failures: int = 0

func _ready() -> void:
	call_deferred("_run")

func _check(ok: bool, label: String) -> void:
	if ok:
		print("[PASS] " + label)
	else:
		_failures += 1
		push_error("[FAIL] " + label)

func _run() -> void:
	print("\n=== [TEST] Environmental Death (Pits & Furnace) ===")

	var sandbox_scene := load("res://maps/test_sandbox.tscn") as PackedScene
	var sandbox := sandbox_scene.instantiate()
	add_child(sandbox)
	await get_tree().process_frame
	await get_tree().physics_frame

	# 1. В матче падение в пропасть (KillVolume) мгновенно убивает танк (даже с щитом и Phoenix)
	Game.is_in_match = true
	var t: Tank = sandbox.tank
	t.respawn(Transform3D(Basis(), Vector3(0.0, 1.0, 0.0)))
	if t.build:
		t.build.add_card(CardDatabase.get_card("phoenix"))
	if t.block:
		t.block.activate_block()

	var died_flag := [false]
	t.died.connect(func(_k: Node): died_flag[0] = true)

	t.global_position = Vector3(0.0, -10.0, 0.0)
	for _i in range(6):
		await get_tree().physics_frame

	_check(
		died_flag[0] and not t.is_active and is_zero_approx(t.health.current_health),
		"Pit (KillVolume) kills tank in match (bypasses block & Phoenix, hp=0, is_active=false)"
	)
	if t.net_sync:
		_check(
			not t.net_sync.synced_is_active and is_zero_approx(t.net_sync.synced_health),
			"TankNetworkSync immediately replicates pit death (synced_is_active=false, synced_health=0)"
		)

	# 2. В матче падение в кипящую печь (LavaHazardZone) на factory_smelter мгновенно убивает танк
	sandbox.load_map("factory_smelter")
	await get_tree().process_frame
	await get_tree().physics_frame

	t.respawn(Transform3D(Basis(), Vector3(0.0, 1.0, 0.0)))
	if t.block:
		t.block.activate_block()
	died_flag[0] = false

	var lava := sandbox.current_arena.get_node_or_null("Architecture/CentralFurnacePit/LavaHazardZone") as Area3D
	var burned_flag := [false]
	if lava:
		lava.connect("tank_incinerated", func(_tank: Tank): burned_flag[0] = true)

	t.global_position = Vector3(4.0, -2.5, 0.0)
	for _i in range(6):
		await get_tree().physics_frame

	_check(
		died_flag[0] and burned_flag[0] and not t.is_active and is_zero_approx(t.health.current_health),
		"Molten furnace (LavaHazardZone) kills tank in match (hp=0, is_active=false, tank_incinerated=true)"
	)

	Game.is_in_match = false
	sandbox.queue_free()
	await get_tree().process_frame

	print("=== [TEST] Environmental Death finished: %d failed ===" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)
