extends Node3D

# Ambient petals in the air: the GPU petal field of the Three.js build cannot travel through the
# data bundle (its positions are generated from the instance id inside the shader), so this is a
# native Godot re-implementation with the same look: small pink quads drifting down with a sway,
# emitted from the sakura crown volumes and recycled at the ground.

const COUNT := 3600
const FALL_MIN := 0.55
const FALL_MAX := 1.25

var _mmi: MultiMeshInstance3D
var _mm: MultiMesh
var _pos: PackedVector3Array
var _vel: PackedVector3Array
var _phase := PackedFloat32Array()
var _size := PackedFloat32Array()
var _crowns: Array = []   # [center:Vector3, radius:float, rate:int]
# 室内不该飘花瓣：world_root 会把房子的包围盒塞进来，落在里面的花瓣直接改到地下重生
var blockers: Array = []   # [AABB]
var _rng := RandomNumberGenerator.new()

func build(world: Node3D, bundle: SakuraBundle, ground: Callable) -> void:
	_rng.seed = 20240407
	_crowns = _collect_crowns(world, bundle)
	if _crowns.is_empty():
		push_warning("[petals] no sakura crowns found")
		visible = false
		return
	var quad := QuadMesh.new()
	quad.size = Vector2(1.0, 1.0)
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/petal_air.gdshader")
	quad.material = mat
	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_custom_data = true
	_mm.mesh = quad
	_mm.instance_count = COUNT
	_mmi = MultiMeshInstance3D.new()
	_mmi.name = "petals-air"
	_mmi.multimesh = _mm
	_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mmi)
	_pos.resize(COUNT)
	_vel.resize(COUNT)
	_phase.resize(COUNT)
	_size.resize(COUNT)
	var leaves := []
	for c in _crowns:
		for _i in int(c[2]):
			leaves.append(c)
	for i in COUNT:
		var c: Array = _crowns[_rng.randi() % _crowns.size()]
		_respawn(i, c, true)
	_mmi.extra_cull_margin = 40.0

func _collect_crowns(world: Node3D, bundle: SakuraBundle) -> Array:
	var out: Array = []
	var nodes: Array = bundle.json.nodes
	var mats: Array = bundle.json.materials
	for i in nodes.size():
		var n: Dictionary = nodes[i]
		var mi := int(n.get("mat", -1))
		if mi < 0:
			continue
		var md: Dictionary = mats[mi]
		var nm := String(md.get("name", ""))
		if nm != "sakura:blob" and nm != "sakura:cards":
			continue
		var t: Array = n.t
		var center := Vector3(float(t[0]), float(t[1]) + 3.2, float(t[2]))
		var node := world.get_node_or_null(String(n.name) if String(n.name) != "" else "n%d" % i)
		var rad := 5.0
		if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
			var aabb: AABB = (node as MeshInstance3D).mesh.get_aabb()
			center = node.global_transform * aabb.get_center()
			rad = maxf(2.0, aabb.size.length() * 0.5)
		out.append([center, clampf(rad, 2.0, 9.0), 26])
	return out

func _blocked(p: Vector3) -> bool:
	for b in blockers:
		if (b as AABB).has_point(p):
			return true
	return false

func _respawn(i: int, c: Array, initial: bool) -> void:
	var center: Vector3 = c[0]
	var rad: float = c[1]
	var r := Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(-0.8, 0.8), _rng.randf_range(-1.0, 1.0))
	if r.length() > 1.0:
		r = r.normalized()
	_pos[i] = center + r * rad
	if not blockers.is_empty() and _blocked(_pos[i]):
		# 抽到房子里面就往上挪出屋脊，视觉上等于从屋顶上方飘落
		_pos[i].y = maxf(_pos[i].y, 4.9)
	if initial:
		_pos[i].y -= _rng.randf_range(0.0, 6.0)
	_vel[i] = Vector3(_rng.randf_range(-0.12, 0.16), -_rng.randf_range(FALL_MIN, FALL_MAX), _rng.randf_range(-0.1, 0.1))
	_phase[i] = _rng.randf() * TAU
	_size[i] = _rng.randf_range(0.018, 0.042)

func _process(dt: float) -> void:
	if _mm == null:
		return
	dt = minf(dt, 0.05)
	var t := Time.get_ticks_msec() * 0.001
	for i in COUNT:
		var p := _pos[i]
		var v := _vel[i]
		# drift: fall speed plus a slow sway, matching the source's air motion
		p.y += v.y * dt
		p.x += (v.x + sin(t * 1.3 + _phase[i]) * 0.35) * dt
		p.z += (v.z + cos(t * 0.9 + _phase[i] * 1.7) * 0.3) * dt
		# 飘进屋里的花瓣立刻回收，免得室内下花瓣雨
		if p.y < 0.06 or (not blockers.is_empty() and _blocked(p)):
			_respawn(i, _crowns[_rng.randi() % _crowns.size()], false)
			p = _pos[i]
		else:
			_pos[i] = p
		var m := Basis(Vector3.UP, t * 0.6 + _phase[i]).scaled(Vector3(_size[i], _size[i], _size[i]))
		_mm.set_instance_transform(i, Transform3D(m, p))
		var cy := 0.5 + 0.5 * sin(t * 2.0 + _phase[i] * 3.0)
		_mm.set_instance_custom_data(i, Color(_rng.randf_range(0.0, 1.0), cy, 1.0, 0.0))
