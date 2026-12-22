extends Node3D
## 网球：玩家按 H 放在面前，宠物用鼻子顶它、它滚，宠物再追。
## 只做贴地滚动 + 边界反弹，不做精确刚体——够看点，也不跟地形打架。

var vel := Vector3.ZERO
var radius := 0.055
var player: Node3D = null
var _t := 0.0

func _ready() -> void:
	name = "PetToy"
	add_to_group("pet_toy")
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = radius
	sm.height = radius * 2.0
	sm.radial_segments = 20
	sm.rings = 12
	mi.mesh = sm
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.92, 0.87, 0.35)
	m.roughness = 0.55
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(mi)

func kick(v: Vector3) -> void:
	vel += Vector3(v.x, 0.0, v.z)

func _process(dt: float) -> void:
	dt = minf(dt, 0.05)
	_t += dt
	var speed := vel.length()
	if speed > 0.001:
		var p := Vector2(global_position.x + vel.x * dt, global_position.z + vel.z * dt)
		if player != null:
			p = player.resolve(p, radius, global_position.y, radius * 2.0)
		global_position.x = p.x
		global_position.z = p.y
		vel *= maxf(0.0, 1.0 - 2.6 * dt)
		if vel.length() < 0.02:
			vel = Vector3.ZERO
	else:
		vel = Vector3.ZERO
	# 慢慢滚停之后加一点点"停不稳"的微摆，看着不像死掉的贴图
	if player != null:
		var g: float = player.ground_height(global_position.x, global_position.z, global_position.y + 0.3)
		global_position.y = lerpf(global_position.y, g + radius * 0.92, minf(1.0, dt * 12.0))
	rotation.x += speed * dt / maxf(radius, 0.01) * 0.5
	rotation.z += speed * dt / maxf(radius, 0.01) * 0.25
