extends SceneTree
# 一次性自检：打印拉布拉多 GLB 里的动画清单、骨架与骨骼名（用于给宠物行为加耳部/头部微动）

func _init() -> void:
	var ps: PackedScene = load("res://assets/models/labrador/Labrador_Toon_flat.glb")
	if ps == null:
		print("[dump] load failed")
		quit(1)
		return
	var scene: Node = ps.instantiate()
	root.add_child(scene)
	var ap := scene.find_child("AnimationPlayer", true, false)
	if ap == null:
		print("[dump] no AnimationPlayer")
	else:
		print("[dump] animations (", ap.get_animation_list().size(), "):")
		for n in ap.get_animation_list():
			var a: Animation = ap.get_animation(n)
			var loop := "once" if a.loop_mode == Animation.LOOP_NONE else "loop"
			print("  %s len=%.2f %s" % [n, a.length, loop])
	var sk := scene.find_child("Skeleton3D", true, false)
	if sk == null:
		print("[dump] no Skeleton3D")
	else:
		print("[dump] bones=", sk.get_bone_count())
		var names := []
		for i in sk.get_bone_count():
			names.append(String(sk.get_bone_name(i)))
		print("  ", " ".join(names))
	quit(0)
