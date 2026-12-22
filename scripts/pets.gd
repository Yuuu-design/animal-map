extends Node
## 宠物交互调度：找最近的宠物、处理按键、驱动状态卡，并安排两只宠物之间的社交。
## 由 world_root.gd 在场景建好后挂到 Main 下面。

const HOLD_TIME := 0.8     # 抚摸长按多久算一次
const REACH := 2.8         # 交互距离（米）
const SOCIAL_GAP := 3.5
const SOCIAL_CD := 22.0

var player: Node3D = null
var ui: CanvasLayer = null
var pets: Array = []
var toy: Node3D = null
var target = null
var stroke_p := 0.0
var forced := false
var _social_cd := 4.0
var _dbg_t := 0.0
var _demo := false       # SAKURA_PETDEMO=1：无人值守跑一遍抚摸/投喂/玩具/社交，供自检
var _demo_t := 0.0
var _demo_step := 0
var home: Node = null          # home.gd：玩家进屋后，两只狗会跟着进家、各回各的窝
var _in_home := false
var _home_wait := 0.0

const PetToy := preload("res://scripts/pet_toy.gd")
const PetUI := preload("res://scripts/pet_ui.gd")

func _ready() -> void:
	name = "Pets"
	ui = PetUI.new()
	get_tree().current_scene.add_child(ui)
	_demo = OS.get_environment("SAKURA_PETDEMO") != ""
	if OS.get_environment("SAKURA_PETDBG") != "":
		print("[pets] manager up demo=%s" % str(_demo))

func _player() -> Node3D:
	if player == null or not is_instance_valid(player):
		player = get_tree().current_scene.get_node_or_null("Player")
	return player

func _collect() -> void:
	var got := get_tree().get_nodes_in_group("pet")
	if got.size() != pets.size():
		pets = got
		if OS.get_environment("SAKURA_PETDBG") != "":
			print("[pets] found %d" % pets.size())

func _process(dt: float) -> void:
	var pl := _player()
	if pl == null or ui == null:
		return
	_collect()
	if pets.is_empty():
		return
	_pick_target(pl)
	_tick_stroke(pl, dt)
	_tick_social(dt)
	_tick_home(pl, dt)
	_tick_demo(dt)
	ui.set_state(target, forced, stroke_p)
	if OS.get_environment("SAKURA_PETDBG") != "":
		_dbg_t += dt
		if _dbg_t > 1.0:
			_dbg_t = 0.0
			var names := []
			for p in pets:
				names.append("%s(%s f=%.0f e=%.0f a=%.0f m=%.0f @%.1f,%.1f,%.1f)" % [
					p.display_name, p.action_label(), p.food, p.energy, p.affection, p.mood,
					p.global_position.x, p.global_position.y, p.global_position.z])
			print("[pets] t=%.1f target=%s | %s" % [
				Time.get_ticks_msec() * 0.001,
				target.display_name if target != null else "-", " ".join(names)])

func _cam_pos(pl) -> Vector3:
	var cam: Node3D = pl.get("cam")
	return cam.global_position if cam != null else pl.global_position

func _pick_target(pl) -> void:
	var cp := _cam_pos(pl)
	var cam: Node3D = pl.get("cam")
	var fwd := -cam.global_transform.basis.z if cam != null else Vector3.FORWARD
	fwd.y = 0.0
	fwd = fwd.normalized()
	var best = null
	var best_d := REACH
	for p in pets:
		if not is_instance_valid(p):
			continue
		var d := Vector2(cp.x - p.global_position.x, cp.z - p.global_position.z).length()
		if d >= best_d:
			continue
		var dir := Vector3(p.global_position.x - cp.x, 0.0, p.global_position.z - cp.z).normalized()
		if dir.dot(fwd) < -0.25:
			continue      # 在身后就不弹面板，避免"看不见的宠物"占着状态卡
		best_d = d
		best = p
	target = best

func _tick_stroke(pl, dt: float) -> void:
	var held := Input.is_key_pressed(KEY_E)
	if held and target != null and is_instance_valid(target) and target.can_be_petted():
		if target.begin_stroke():
			stroke_p = minf(1.0, stroke_p + dt / HOLD_TIME)
			if stroke_p >= 1.0:
				target.end_stroke(true)
				ui.toast("摸了摸「%s」 · 好感 +7" % target.display_name)
				stroke_p = 0.0
			return
	if stroke_p > 0.0:
		if target != null and is_instance_valid(target):
			target.end_stroke(false)
		stroke_p = 0.0

func _tick_social(dt: float) -> void:
	_social_cd = maxf(0.0, _social_cd - dt)
	if _social_cd > 0.0 or pets.size() < 2:
		return
	for i in pets.size():
		for j in range(i + 1, pets.size()):
			var a = pets[i]
			var b = pets[j]
			if not (is_instance_valid(a) and is_instance_valid(b)):
				continue
			if not (a.is_free() and b.is_free()):
				continue
			var d: float = Vector2(a.global_position.x - b.global_position.x,
				a.global_position.z - b.global_position.z).length()
			if d > SOCIAL_GAP:
				continue
			if a.begin_social(b) and b.begin_social(a):
				_social_cd = SOCIAL_CD
				ui.toast("「%s」和「%s」打了个招呼" % [a.display_name, b.display_name])
				return

# ------------------------------------------------------------------ 跟着进屋 / 出门
# 主人走进家门（含玄关），两只狗会在 1.2 s 后跟到门口 → 进屋 → 各回自己的窝卧下；
# 主人走出房子，它们按原路出去，回到自由漫步。路由点由 home.gd 提供，避免穿墙。
func _tick_home(pl: Node3D, dt: float) -> void:
	if home == null or pets.is_empty() or pl == null:
		return
	var inside: bool = home.call("is_inside", _feet(pl))
	if inside == _in_home:
		if not inside:
			_home_wait = 0.0
		return
	# 门是真门：门没开就先开门等着，狗不会穿门板
	if not bool(home.call("door_ready")):
		home.call("open_door")
		return
	if inside:
		_home_wait += dt
		if _home_wait < 1.2:
			return
		_in_home = true
		home.call("open_door")
		var an: Dictionary = home.get("anchors")
		var route: Array = (an["route_inside"] as Array).duplicate()
		var keys := ["bed1", "bed2"]
		var i := 0
		for p in pets:
			if not is_instance_valid(p):
				continue
			var bed: Vector3 = an[keys[i % 2]]
			# W3 那栋是原建筑的合并网格，没法真的留门洞：主人进屋后狗直接挪到门内，
			# 再从门内走进去各回各窝（不贴着墙滑进去，看着才不别扭）
			p.call("warp_to", route[0])
			p.call("go_route", route + [Vector3(bed.x, bed.y, bed.z + 0.18)], "Lie_Idle")
			i += 1
		ui.toast("豆豆和团子跟进屋，各回窝里趴下了")
		if not _fed_dbg and OS.has_environment("SAKURA_FEEDDBG"):
			_fed_dbg = true
			var ok: bool = _feed_bowl(pl)
			print("[pets] feeddbg bowl=%s ok=%s" % ["-", ok])
	else:
		_in_home = false
		_home_wait = 0.0
		var an2: Dictionary = home.get("anchors")
		var dout: Vector3 = an2["door_out"]
		var roam := Vector3(dout.x + 1.7, dout.y, dout.z)
		for p in pets:
			if is_instance_valid(p):
				p.call("warp_to", dout)
				p.call("go_route", [roam], "")
		ui.toast("狗狗们跟着你出门了")

# 玩家真实位置在 player.pos（feet 点），Player 节点自身的 global_position 恒为 0
func _feet(pl: Node3D) -> Vector3:
	var q = pl.get("pos")
	if q is Vector3:
		return q
	return pl.global_position

# SAKURA_FEEDDBG=1：进屋后自动试一次"食盆添饭"，用来在无输入的情况下验证这条链路
var _fed_dbg := false

func _feed_bowl(pl: Node3D) -> bool:
	if home == null:
		return false
	var feet := _feet(pl)
	var an: Dictionary = home.get("anchors")
	var b1: Vector3 = an["bowl1"]
	var b2: Vector3 = an["bowl2"]
	var d1: float = Vector2(feet.x - b1.x, feet.z - b1.z).length()
	var d2: float = Vector2(feet.x - b2.x, feet.z - b2.z).length()
	var bowl: Vector3 = b1 if d1 < d2 else b2
	if minf(d1, d2) > 2.0:
		return false
	if pets.is_empty():
		return false
	var who = null
	var bd := 1e9
	for p in pets:
		if not is_instance_valid(p):
			continue
		var dd: float = Vector2(p.global_position.x - bowl.x, p.global_position.z - bowl.z).length()
		if dd < bd:
			bd = dd
			who = p
	if who == null:
		return false
	var d_in: Vector3 = an["door_in"]
	var target_pos := Vector3(bowl.x, bowl.y, bowl.z + 0.55)
	if who.call("go_route", [d_in, target_pos], "Sniff") == null:
		pass
	who.food = minf(100.0, who.food + 24.0)
	who.energy = minf(100.0, who.energy + 8.0)
	ui.toast("碗里添了饭，「%s」跑过来吃了" % who.display_name)
	return true

# ------------------------------------------------------------------ 按键
func _unhandled_input(e: InputEvent) -> void:
	var k := e as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	match k.keycode:
		KEY_G:
			_feed()
			get_viewport().set_input_as_handled()
		KEY_H:
			_toggle_toy()
			get_viewport().set_input_as_handled()
		KEY_TAB:
			forced = not forced
			get_viewport().set_input_as_handled()

func _feed() -> void:
	var pl := _player()
	if pl != null and _feed_bowl(pl):
		return
	if target == null or not is_instance_valid(target):
		ui.toast("先走近一只宠物再投喂")
		return
	if target.feed():
		ui.toast("喂了「%s」一根零食 · 饱食 +26" % target.display_name)
	else:
		ui.toast("「%s」现在没空吃" % target.display_name)

func _toggle_toy() -> void:
	if toy != null and is_instance_valid(toy):
		var who = []
		for p in pets:
			if is_instance_valid(p) and p.toy == toy:
				p.set_toy(null)
				who.append(p.display_name)
		toy.queue_free()
		toy = null
		ui.toast("把球收回口袋")
		return
	_spawn_toy()

# ------------------------------------------------------------------ 自检脚本
func _tick_demo(dt: float) -> void:
	if not _demo:
		return
	_demo_t += dt
	var a = target if (target != null and is_instance_valid(target)) else (pets[0] if not pets.is_empty() else null)
	if a == null:
		return
	if _demo_step == 0 and _demo_t > 1.0:
		_demo_step = 1
		a.begin_stroke()
		ui.toast("demo 抚摸「%s」" % a.display_name)
	elif _demo_step == 1 and _demo_t > 1.9:
		_demo_step = 2
		a.end_stroke(true)
	elif _demo_step == 2 and _demo_t > 2.6:
		_demo_step = 3
		a.feed()
		ui.toast("demo 投喂「%s」" % a.display_name)
	elif _demo_step == 3 and _demo_t > 4.8:
		_demo_step = 4
		_spawn_toy()
	elif _demo_step == 4 and _demo_t > 8.0:
		_demo_step = 5
		if pets.size() >= 2:
			if pets[0].begin_social(pets[1]) and pets[1].begin_social(pets[0]):
				_social_cd = SOCIAL_CD
				ui.toast("demo 社交「%s」「%s」" % [pets[0].display_name, pets[1].display_name])

func _spawn_toy() -> void:
	var pl := _player()
	var cam: Node3D = pl.get("cam")
	var pos: Vector3 = cam.global_position
	var fwd := -cam.global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	pos += fwd * 1.5
	pos.y = pl.ground_height(pos.x, pos.z, pos.y)
	toy = PetToy.new()
	toy.player = pl
	get_tree().current_scene.add_child(toy)
	toy.global_position = Vector3(pos.x, pos.y + 0.06, pos.z)
	var n := 0
	for p in pets:
		if not is_instance_valid(p):
			continue
		var d: float = Vector2(p.global_position.x - pos.x, p.global_position.z - pos.z).length()
		if d < 12.0:
			p.set_toy(toy)
			n += 1
	ui.toast("丢出网球 · %d 只跑过去了" % n)
