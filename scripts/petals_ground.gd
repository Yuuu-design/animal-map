extends Node3D

# Fallen petals ("carpet"). The Three.js build bakes these into a handful of large ground quads that
# sample a pre-rendered petal field texture; a single quad of that atlas is 2-3 m wide and reads as a
# flat pink plate once the per-instance UV offsets are gone. So the quads are used only as a
# placement guide: the centre of every baked quad becomes a small cluster of real single-petal quads.

const PER_CENTER := 2
const RADIUS := 0.55

var _mm: MultiMesh
var _rng := RandomNumberGenerator.new()

func build(world: Node3D, _bundle: SakuraBundle) -> void:
	_rng.seed = 7104
	var centers: Array = _quad_centers(world)
	if centers.is_empty():
		push_warning("[petals-ground] no carpet geometry found")
		return
	var quad := QuadMesh.new()
	quad.size = Vector2(1.0, 1.0)
	quad.orientation = PlaneMesh.FACE_Y
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/petals_ground.gdshader")
	quad.material = mat
	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_custom_data = true
	_mm.mesh = quad
	_mm.instance_count = centers.size() * PER_CENTER
	var i := 0
	for c in centers:
		var base: Vector3 = c
		for _k in PER_CENTER:
			var p := base + Vector3(_rng.randf_range(-RADIUS, RADIUS), 0.0, _rng.randf_range(-RADIUS, RADIUS))
			p.y = base.y + 0.025 + _rng.randf_range(0.0, 0.012)
			var s := _rng.randf_range(0.09, 0.21)
			var b := Basis(Vector3.UP, _rng.randf() * TAU).scaled(Vector3(s, s * 1.3, s))
			_mm.set_instance_transform(i, Transform3D(b, p))
			_mm.set_instance_custom_data(i, Color(_rng.randf(), 0.0, 0.0, 0.0))
			i += 1
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "petals-ground-scatter"
	mmi.multimesh = _mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.extra_cull_margin = 6.0
	add_child(mmi)
	# The baked atlas quads stay visible: shrunk to 0.32 they are the soft pink drifts that the
	# reference frame shows under the trees, and the scatter adds the crisp single petals on top.
	if OS.has_environment("SAKURA_NOCARPET"):
		for nm in ["petals-carpet"]:
			var n := world.find_child(nm, true, false)
			if n is GeometryInstance3D:
				(n as GeometryInstance3D).visible = false
	if OS.has_environment("SAKURA_DBG"):
		print("[petals-ground] centers=", centers.size(), " instances=", centers.size() * PER_CENTER)

func _quad_centers(world: Node3D) -> Array:
	var out: Array = []
	var node := world.find_child("petals-carpet", true, false) as MeshInstance3D
	if node == null or node.mesh == null or node.mesh.get_surface_count() == 0:
		return out
	var arr := node.mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var xf := node.global_transform
	var idx := 0
	var n := verts.size()
	while idx + 3 < n:
		var c := (verts[idx] + verts[idx + 1] + verts[idx + 2] + verts[idx + 3]) * 0.25
		out.append(xf * c)
		idx += 4
	return out
