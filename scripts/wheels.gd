extends Node

# Wheel spin, ported from src/world/trains.js.
#
# The export ships one flat MultiMesh ("train-wheelsets", 16 instances) parented to the world root,
# so the wheels neither travel with their car nor turn. The source rebuilds every instance each
# frame as `trainXform * translate(w) * rotZ(-odometer / WHEEL_R)`, where w is the wheelset offset
# inside the train. We recover w from the exported instance transforms (same snapshot as the train
# node transforms), re-parent one MultiMesh per train, and only re-apply the spin every frame.
#
# A wheelset is wheel+axle only (trains.js::wheelsetGeometry), so spinning the whole instance about
# its local Z is exactly what the original does.

const WHEEL_R := 0.43

var _trains := {}          # id -> {"mm": MultiMesh, "offsets": Array[Vector3], "bases": Array[Basis], "node": Node3D}
var _rail = null
var _ready := false
var _dbg_last := -1e9

func build(world: Node3D, rail_ref) -> void:
	_rail = rail_ref
	var src := world.find_child("train-wheelsets", true, false)
	if src == null or not (src is MultiMeshInstance3D):
		return
	var mmi := src as MultiMeshInstance3D
	var mm := mmi.multimesh
	if mm == null or mm.instance_count <= 0:
		return
	var n := mm.instance_count
	for id in ["A", "B"]:
		var node := world.find_child("train-" + id, true, false) as Node3D
		if node == null:
			continue
		var cfg_z: float = rail_ref.CFG[id].z
		var keep: Array = []
		for i in n:
			var wp: Vector3 = mm.get_instance_transform(i).origin
			if absf(wp.z - cfg_z) < 2.0:
				keep.append(i)
		if keep.is_empty():
			continue
		var sub := MultiMesh.new()
		sub.transform_format = MultiMesh.TRANSFORM_3D
		sub.mesh = mm.mesh
		sub.instance_count = keep.size()
		var local: Array = []
		var bases: Array = []
		for k in keep.size():
			var world_t := mm.get_instance_transform(keep[k])
			var baked := node.global_transform.affine_inverse() * world_t
			local.append(baked.origin)
			bases.append(baked.basis.orthonormalized())
			sub.set_instance_transform(k, Transform3D(baked.basis.orthonormalized(), baked.origin))
		var sub_mi := MultiMeshInstance3D.new()
		sub_mi.name = "train%s-wheels" % id
		sub_mi.multimesh = sub
		sub_mi.material_override = mmi.material_override
		sub_mi.cast_shadow = mmi.cast_shadow
		sub_mi.layers = mmi.layers
		node.add_child(sub_mi)
		_trains[id] = {"mm": sub, "offsets": local, "bases": bases, "node": node}
	# the baked, static copy would double-draw
	mmi.visible = false
	_ready = true
	if OS.has_environment("SAKURA_DBG"):
		for id in _trains:
			print("[wheels] ", id, " inst=", (_trains[id].mm as MultiMesh).instance_count)

func update(t: float) -> void:
	if not _ready or _rail == null:
		return
	for id in _trains:
		var rec: Dictionary = _trains[id]
		var st: Dictionary = _rail.call("state_at", _rail.CFG[id], t)
		var mm: MultiMesh = rec.mm
		var offs: Array = rec.offsets
		var bases: Array = rec.bases
		if not bool(st.visible):
			for k in offs.size():
				mm.set_instance_transform(k, Transform3D(Basis().scaled(Vector3.ZERO), Vector3.ZERO))
			continue
		# three: ang = -s / WHEEL_R, applied as rotation about the wheelset's local Z
		var ang := -float(st.s) / WHEEL_R
		var spin := Basis(Vector3(0.0, 0.0, 1.0), ang)
		for k in offs.size():
			var w: Vector3 = offs[k]
			mm.set_instance_transform(k, Transform3D(bases[k] * spin, w))
		if OS.has_environment("SAKURA_WHEEL_DBG") and t - _dbg_last > 2.0:
			_dbg_last = t
			print("[wheels] t=", "%.1f" % t, " ang=", "%.2f" % ang, " s=", "%.2f" % float(st.s), " x=", "%.2f" % float(st.x))
