extends SceneTree
# 一次性自检：打印关键骨骼的静止全局变换，用于推导 HeadLook / EarFlick 的旋转轴与正方向。

func _init() -> void:
	var ps: PackedScene = load("res://assets/models/labrador/Labrador_Toon_flat.glb")
	if ps == null:
		print("[dump2] load failed")
		quit(1)
		return
	var wrapper := Node3D.new()
	# 与 scenes/pet.tscn 的 Labrador 节点同款变换（180° Y + 0.6 缩放）
	wrapper.transform = Transform3D(Basis(Vector3(-0.6, 0, 0), Vector3(0, 0.6, 0), Vector3(0, 0, -0.6)), Vector3.ZERO)
	root.add_child(wrapper)
	var scene: Node = ps.instantiate()
	wrapper.add_child(scene)
	var sk := scene.find_child("Skeleton3D", true, false)
	if sk == null:
		print("[dump2] no Skeleton3D")
		quit(1)
		return
	print("[dump2] sk global = ", sk.global_transform)
	for nm in ["root", "pelvis", "spine01", "head", "neck01", "ear.L", "ear.R", "tail01", "jaw"]:
		_dump_bone(sk, nm)
	# 头部相对骨盆的方向（判断模型朝向）
	var hip: int = sk.find_bone("pelvis")
	var hd: int = sk.find_bone("head")
	if hip >= 0 and hd >= 0:
		var d: Vector3 = sk.get_bone_global_rest(hd).origin - sk.get_bone_global_rest(hip).origin
		print("[dump2] head-pelvis dir = ", d.normalized())
	quit(0)

func _dump_bone(sk: Skeleton3D, nm: String) -> void:
	var i := sk.find_bone(nm)
	if i < 0:
		print("[dump2] %s: missing" % nm)
		return
	var rest := sk.get_bone_global_rest(i)
	var par := sk.get_bone_parent(i)
	print("[dump2] %s idx=%d parent=%s origin=%s" % [nm, i, sk.get_bone_name(par), str(rest.origin)])
	print("   rest x=%s y=%s z=%s" % [str(rest.basis.x), str(rest.basis.y), str(rest.basis.z)])
