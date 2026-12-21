class_name HealthComponent
extends Node

## Компонент очков прочности (HP) танка TANKUS.
## Обрабатывает получение урона, проверку активного блока,
## визуальный Hit Flash при попадании и смерть танка.

signal health_changed(current: float, max_health: float)
signal damage_taken(amount: float, attacker: Node)
signal damage_taken_from(amount: float, attacker: Node, has_origin: bool, origin: Vector3)
signal healed(amount: float)
signal died(killer: Node)

@export var max_health: float = 100.0
@export var current_health: float = 100.0

const EXPLOSION_SCENE: PackedScene = preload("res://vfx/explosion_vfx.tscn")

var _tank: Tank = null
var _hit_flash_tween: Tween = null
var _original_materials: Dictionary = {}

func _ready() -> void:
	_tank = get_parent() as Tank
	current_health = max_health

func take_damage(amount: float, attacker: Node = null, source_pos: Variant = null) -> bool:
	if current_health <= 0.0:
		return false

	if _tank and not _tank.is_active:
		return false

	# Проверяем активный блок
	if _tank and _tank.block and _tank.block.is_blocking():
		return false

	var valid_attacker: Node = attacker if is_instance_valid(attacker) else null
	if Game.rules.is_team_mode and not Game.rules.friendly_fire and valid_attacker is Tank:
		if _tank and valid_attacker != _tank and valid_attacker.team_id == _tank.team_id:
			return false

	var has_origin := false
	var resolved_origin := Vector3.ZERO
	if source_pos is Vector3:
		var sp := source_pos as Vector3
		if sp.is_finite():
			has_origin = true
			resolved_origin = sp
	elif valid_attacker is Node3D:
		has_origin = true
		resolved_origin = (valid_attacker as Node3D).global_position

	var actual_damage := minf(current_health, amount)
	current_health = maxf(0.0, current_health - amount)

	damage_taken.emit(actual_damage, valid_attacker)
	damage_taken_from.emit(actual_damage, valid_attacker, has_origin, resolved_origin)
	health_changed.emit(current_health, max_health)

	if _tank and _tank.events:
		_tank.events.emit_damage_taken(actual_damage, valid_attacker)

	_play_hit_flash()

	if current_health <= 0.0:
		# Проверяем карточный спасбросок (Phoenix)
		if _tank and _tank.events and _tank.events.check_prevent_death(valid_attacker):
			return true

		if valid_attacker is Tank and (valid_attacker as Tank).events:
			(valid_attacker as Tank).events.emit_kill(_tank)

		_die(valid_attacker)

	return true

## Мгновенная летальная смерть от окружения (пропасть, яма, кипящая печь).
## Игнорирует активный щит и спасбросок Phoenix, обнуляет HP и синхронизирует смерть в сети.
func kill_environmental() -> void:
	if _tank and not _tank.is_active:
		return
	if current_health <= 0.0 and (_tank == null or not _tank.is_active):
		return

	if _tank and _tank.block:
		_tank.block.set("_is_blocking", false)

	var actual_damage := maxf(current_health, 0.0)
	current_health = 0.0

	if actual_damage > 0.0:
		damage_taken.emit(actual_damage, null)
		damage_taken_from.emit(actual_damage, null, false, Vector3.ZERO)
		if _tank and _tank.events:
			_tank.events.emit_damage_taken(actual_damage, null)
	health_changed.emit(0.0, max_health)

	_die(null)

	if _tank and _tank.net_sync:
		_tank.net_sync.synced_health = 0.0
		_tank.net_sync.synced_is_active = false

func heal(amount: float) -> void:
	if current_health <= 0.0:
		return

	var actual_heal := minf(max_health - current_health, amount)
	current_health = minf(max_health, current_health + amount)

	if actual_heal > 0.0:
		healed.emit(actual_heal)
		health_changed.emit(current_health, max_health)

func is_alive() -> bool:
	return current_health > 0.0

func get_health_ratio() -> float:
	if max_health <= 0.0:
		return 0.0
	return clampf(current_health / max_health, 0.0, 1.0)

func _play_hit_flash() -> void:
	if not _tank or not _tank.visuals:
		return

	if _hit_flash_tween and _hit_flash_tween.is_valid():
		_hit_flash_tween.kill()

	var flash_mat := StandardMaterial3D.new()
	flash_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	flash_mat.albedo_color = Color(1.0, 1.0, 1.0, 1.0)

	for node in _tank.visuals.find_children("*", "MeshInstance3D", true, false):
		var mesh := node as MeshInstance3D
		if mesh != _tank.shield_mesh:
			mesh.material_override = flash_mat

	_hit_flash_tween = create_tween()
	_hit_flash_tween.tween_interval(0.08)
	_hit_flash_tween.tween_callback(func():
		if _tank:
			_tank._apply_team_color()
	)

func _die(killer: Node) -> void:
	if _tank:
		_tank.is_active = false
		_tank.velocity = Vector3.ZERO
		var col := _tank.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if col:
			col.set_deferred("disabled", true)

	_spawn_death_explosion()

	if _tank and _tank.visuals:
		_tank.visuals.visible = false

	died.emit(killer)

func _spawn_death_explosion() -> void:
	if not _tank:
		return

	var explosion_pos := _tank.global_position + Vector3.UP * 0.5

	var spawn_parent: Node = null
	if get_tree() and get_tree().current_scene:
		spawn_parent = get_tree().current_scene
	elif _tank.get_parent():
		spawn_parent = _tank.get_parent()
	elif get_tree() and get_tree().root:
		spawn_parent = get_tree().root

	if spawn_parent and EXPLOSION_SCENE:
		var boom := EXPLOSION_SCENE.instantiate() as ExplosionVFX
		if boom:
			spawn_parent.add_child(boom)
			boom.global_position = explosion_pos
			boom.setup(2.2, Color(1.0, 0.45, 0.1))

	if SoundManager:
		SoundManager.play_sfx_3d("explosion", explosion_pos, 4.0)

	if Game:
		Game.shake_camera(0.65)

func reset() -> void:
	current_health = max_health
	if _tank:
		if _tank.visuals:
			_tank.visuals.visible = true
		var col := _tank.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if col:
			col.set_deferred("disabled", false)
	health_changed.emit(current_health, max_health)
