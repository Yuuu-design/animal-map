extends Node
# 一次性验证：确认头骨局部 +Y 轴是吻部前向；set_bone_global_pose_override 的
# amount 混合平滑；耳部 SkeletonModifier 与 head 全局覆盖并存时耳朵仍跟随头部。

class EarTestMod extends SkeletonModifier3D:
	func _process_modification() -> void:
		var s := get_skeleton()
		if s == null:
			return
		var i := s.find_bone("ear.L")
		if i >= 0:
			s.set_bone_pose_rotation(i, s.get_bone_pose_rotation(i) * Quaternion(Vector3(0, 1, 0), 0.2))

func _ready() -> void:
	var ps: PackedScene = load("res://assets/models/labrador/Labrador_Toon_flat.glb")
	if ps == null:
		print("[lk] load failed")
		get_tree().quit(1)
		return
	var scene: Node = ps.instantiate()
	add_child(scene)
	var sk := scene.find_child("Skeleton3D", true, false) as Skeleton3D
	if sk == null:
		print("[lk] no skeleton")
		get_tree().quit(1)
		return
	var mod := EarTestMod.new()
	mod.name = "EarTestMod"
	sk.add_child(mod)
	var head: int = sk.find_bone("head")
	var ear: int = sk.find_bone("ear.L")
	var rest := sk.get_bone_global_rest(head)
	var fwd := (rest.basis * Vector3.UP).normalized()
	print("[lk] fwd(local +Y)=", fwd)
	await get_tree().process_frame
	await get_tree().process_frame
	_apply(sk, head, Vector3(0, 0.15, 1.0), 1.0)
	await get_tree().process_frame
	var a := sk.get_bone_global_pose(head)
	print("[lk] A target=+Z fwd_after=", (a.basis * Vector3.UP).normalized(), " want≈(0,0.15,1)")
	_apply(sk, head, Vector3(1, 0.15, 0.2), 0.5)
	await get_tree().process_frame
	var b := sk.get_bone_global_pose(head)
	print("[lk] B target=+X amt=0.5 fwd_after=", (b.basis * Vector3.UP).normalized(), " want≈(0.9,0.14,0.18)")
	print("[lk] ear after=", sk.get_bone_global_pose(ear).origin, " rest=", sk.get_bone_global_rest(ear).origin)
	get_tree().quit()

func _apply(sk: Skeleton3D, head: int, target: Vector3, amount: float) -> void:
	var rest := sk.get_bone_global_rest(head)
	var fwd := (rest.basis * Vector3.UP).normalized()
	var dir := target.normalized()
	var ang := fwd.angle_to(dir)
	if ang > 0.85:
		dir = fwd.slerp(dir, 0.85 / ang).normalized()
	var b := Basis(Quaternion(fwd, dir)) * rest.basis
	sk.set_bone_global_pose_override(head, Transform3D(b, rest.origin), amount, false)
