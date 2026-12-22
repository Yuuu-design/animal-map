extends Node3D
## 可交互宠物（拉布拉多）：跟随 / 邀玩 / 亲昵 + 抚摸 / 吃饭 / 追玩具 / 和同伴打招呼 + 四项状态数值。
## 地面与碰撞复用 scripts/player.gd（height_at + colliders 网格），所以地形怎么改它都跟得上。
##
## 行为约束（按真实犬类物理）：
## 1) 不撞墙：移动前用三条"触须"探针预判，近障硬绕行、远障提前变向；被卡住 0.9 s 触发绕行/等待。
## 2) 不穿模：碰撞半径略大于视觉体宽，宠物之间/与主人之间都有分离力；社交时允许贴得更近。
## 3) 走过不去的地方（主人隔着一栋楼）不会拿头一直顶墙，而是坐下等，路一通就跟上。
## 4) 趴下前会先坐一下、绕个小圈再侧躺（转圈卧下），起卧都有交叉淡化。
## 5) 耳朵有愉悦/警觉/放松三种状态 + 随机抖动 + 睡梦抽动；头部会自然地看向主人在看的地方。

enum St { ROAM, FOLLOW, GREET, AFFECTION, STROKE, EAT, PLAY, SOCIAL, SLEEP, HOME }

const LOOPED := ["Idle", "Walk", "Trot", "Gallop", "Sit_Idle", "Lie_Idle", "Sniff"]
const AFFECTION_CLIPS := ["Sit_Idle", "Sit_Idle", "Sniff", "Sniff", "Idle", "Lie_Idle", "Look"]
# 玩耍分段：追到球以后不再一直摆拜年姿，而是 扑→邀玩→闻→甩毛→再邀玩→叼 依次演一遍
const PLAY_CYCLE := ["Jump", "Play_Bow", "Sniff", "Shake", "Play_Bow", "Bite"]
# 转圈卧下：坐一会儿 → 边转边走绕个小圈 → 侧躺 → 进入 Lie_Idle
const SETTLE_SIT := 0.85
const SETTLE_CIRCLE := 1.2
const SETTLE_LIE := 2.4

@export var display_name := "豆豆"
@export var body_scale := 1.0
@export var fur_tint := Color(1, 1, 1)      # 毛色乘法，小只的这只调浅一点
@export var speed_walk := 1.0
@export var speed_trot := 2.6
@export var radius := 0.35                  # 视觉体宽半径（碰撞用 collide_radius）
@export var collide_radius := 0.42          # 碰撞半径：略大于视觉体宽，留出防穿模余量
@export var body_height := 0.9
@export var follow_gap := 1.6
@export var leave_gap := 4.0
@export var chase_max := 30.0
@export var turn_speed := 5.0
@export var wag_amp := 0.055
@export var wag_speed := 9.0
# ---- 避障/行为调参
@export var whisker_len := 1.15             # 远触须长度（米）：提前变向
@export var whisker_angle := 0.62           # 触须相对正前的张角（弧度，约 ±35°）
@export var sep_radius := 1.05              # 宠物之间的常规间距
@export var sep_social_radius := 0.68       # 社交（互相闻）时允许贴更近
@export var player_sep := 0.72              # 与主人的最小圆心距，避免扎进人腿里

var player: Node3D
var ap: AnimationPlayer
var sk: Skeleton3D
var wag: TailWag
var ears: EarFlick
var look: HeadLook
var st: int = St.ROAM
var target := Vector3.ZERO
var timer := 0.0
var check_t := 0.0
var last_pos := Vector3.ZERO

# ---- 状态数值 0..100
var food := 70.0
var energy := 85.0
var affection := 35.0
var social := 30.0
var mood := 60.0

# ---- 交互运行态
var toy = null
var _stroke_on := false
var _stroke_gain := 0.0
var _eat_t := 0.0
var _eat_phase := 0
var _social_partner = null
var _social_t := 0.0
var _social_turn := 0
var _treat: Node3D = null
var _hearts: Node3D = null

# ---- 爪骨贴地：模型原点不在脚底（各 clip 起伏也不同），只靠根节点单点贴地会让爪子扎进地面。
# 每帧取四只爪骨的世界高度，把 Labrador 节点整体抬到"最低的那只爪子刚好落在它脚下的地面"。
var _lab: Node3D = null
var _lab_base_y := 0.0
var _paw_idx: Array = []
var _lift := 0.0

# ---- 玩耍分段：追到球以后不再一直摆拜年姿，而是 扑→邀玩→闻→甩毛→再邀玩→叼 依次演一遍
var _play_phase := 0        # 0=追球，1=在球边上按 PLAY_CYCLE 演
var _play_i := 0
var _play_t := 0.0

# ---- 回家/出门的路点（世界坐标，按顺序走）
var _path: Array = []
var _rest_clip := ""           # 走完路点后播的循环 clip；空 = 回到自由漫步
var _home_rest := 0.0
var _home_stuck := 0
var _settled_rest := false

# ---- 触须避障运行态
var _avoid_side := 0           # -1=向左绕 / +1=向右绕 / 0=未决定
var _avoid_t := 0.0            # 绕行方向记忆剩余时间（避免左右抖动）
var _steer := 0.0              # 连续侧偏角
var _detour_t := 0.0           # 绕行（侧向绕开）剩余时间
var _detour_dir := Vector3.ZERO
var _block_t := 0.0            # 想动却动不了的时间
var _roam_stuck := 0

# ---- 等待覆盖层：路被挡住（主人隔了栋楼）时原地坐着等，路一通就继续
var _waiting := false
var _wait_state := 0
var _wait_t := 0.0
var _wait_clear := 0.0
var _wait_act := 0.0
var _wait_bark_cd := 0.0

# ---- 转圈卧下覆盖层：sit → 绕圈 → lie_down → 目标 clip
var _settling := false
var _settle_phase := 0         # 0=坐 1=绕圈 2=侧躺 3=完成
var _settle_t := 0.0
var _settle_dir := 1.0
var _settle_next := 0
var _settle_clip := ""

# 摇尾巴：动画求值之后再给每节尾骨绕世界竖直轴叠一点旋转。
class TailWag extends SkeletonModifier3D:
	var bones: Array = []
	var amp := 0.0
	var speed := 9.0

	func setup(s: Skeleton3D) -> void:
		for n in range(1, 9):
			var i := s.find_bone("tail%02d" % n)
			if i < 0:
				continue
			var axis := (s.get_bone_global_rest(i).basis.inverse() * Vector3.UP).normalized()
			bones.append([i, axis, float(n) * 0.45])

	func _process_modification() -> void:
		if amp <= 0.002:
			return
		var s := get_skeleton()
		if s == null:
			return
		var t := Time.get_ticks_msec() * 0.001
		for b in bones:
			var ang: float = sin(t * speed - float(b[2])) * amp
			var q := Quaternion(b[1], ang)
			s.set_bone_pose_rotation(int(b[0]), s.get_bone_pose_rotation(int(b[0])) * q)

# 耳部微动：每侧耳朵绕"世界竖直轴"轻微摆动（警觉时整体立起一档），叠加随机抖动；
# 睡眠时偶尔来一次很快的"梦境抽动"。幅度都在 0.02~0.4 rad，不会破皮。
class EarFlick extends SkeletonModifier3D:
	var ears: Array = []
	var alert := 0.0
	var want_alert := 0.0
	var flick := 0.0
	var _wall := 0.0
	var _cd := 1.0

	func setup(s: Skeleton3D) -> void:
		for pair in [["ear.L", "ear_tip.L"], ["ear.R", "ear_tip.R"]]:
			var i0: int = s.find_bone(pair[0])
			if i0 < 0:
				continue
			var i1: int = s.find_bone(pair[1])
			var up: Vector3 = (s.get_bone_global_rest(i0).basis.inverse() * Vector3.UP).normalized()
			var side: Vector3 = (s.get_bone_global_rest(i0).basis.inverse() * Vector3.RIGHT).normalized()
			ears.append([i0, i1, up, side, randf() * TAU])

	func _process_modification() -> void:
		if ears.is_empty():
			return
		var s := get_skeleton()
		if s == null:
			return
		var t := Time.get_ticks_msec() * 0.001
		var dt := clampf(t - _wall, 0.0, 0.1)
		_wall = t
		alert = lerpf(alert, want_alert, minf(1.0, dt * 2.4))
		_cd -= dt
		if _cd <= 0.0:
			_cd = randf_range(0.3, 1.1)
			flick = randf_range(0.25, 0.75)
		if want_alert < 0.1 and randf() < 0.006:   # 睡着时的梦境抽动
			flick = randf_range(0.8, 1.2)
		flick = maxf(0.0, flick - dt * 2.0)
		for e in ears:
			var i0: int = e[0]
			var i1: int = e[1]
			var up: Vector3 = e[2]
			var side: Vector3 = e[3]
			var ph: float = e[4]
			var sway := sin(t * 1.6 + ph) * 0.02
			var sw := sway + flick * 0.24
			var lift := alert * (-0.14)
			var q := Quaternion(up, sw) * Quaternion(side, lift)
			s.set_bone_pose_rotation(i0, s.get_bone_pose_rotation(i0) * q)
			if i1 >= 0:
				var q2 := Quaternion(up, sw * 1.8) * Quaternion(side, lift * 1.9)
				s.set_bone_pose_rotation(i1, s.get_bone_pose_rotation(i1) * q2)

# 头部注视：用 set_bone_global_pose_override 把头骨姿态朝目标方向旋转（全局空间，
# 子骨骼耳朵会自然跟随）。前向取自头骨局部 +Y 轴（实测即吻部朝向），带最大转角限制。
class HeadLook:
	var sk: Skeleton3D = null
	var head := -1
	var weight := 0.0
	var yaw_max := 0.8                # 最大转角（弧度，约 46°）
	var on := false

	func setup(s: Skeleton3D) -> void:
		sk = s
		head = s.find_bone("head")

	func update(dt: float, target_world: Vector3, want: float) -> void:
		if sk == null or head < 0:
			return
		weight = lerpf(weight, want, minf(1.0, dt * 3.5))
		if weight < 0.015:
			if on:
				sk.set_bone_global_pose_override(head, Transform3D(), 0.0, false)
				on = false
			return
		var sgt := sk.global_transform
		var cur := sk.get_bone_global_pose(head)
		var head_w: Vector3 = sgt * cur.origin
		var dir_w := target_world - head_w
		if dir_w.length() < 0.05:
			return
		dir_w = dir_w.normalized()
		var dir_s := (sgt.basis.inverse() * dir_w).normalized()
		var rest := sk.get_bone_global_rest(head)
		var fwd := (rest.basis * Vector3.UP).normalized()
		var ang := fwd.angle_to(dir_s)
		if ang > yaw_max:
			dir_s = fwd.slerp(dir_s, yaw_max / ang).normalized()
		var b := Basis(Quaternion(fwd, dir_s)) * rest.basis
		sk.set_bone_global_pose_override(head, Transform3D(b, cur.origin), weight, false)
		on = true

func _ready() -> void:
	add_to_group("pet")
	ap = find_child("AnimationPlayer", true, false)
	if ap != null:
		for c in LOOPED:
			_force_loop(c)
		ap.play("Idle")
	sk = find_child("Skeleton3D", true, false)
	if sk != null:
		var tw := TailWag.new()
		tw.setup(sk)
		sk.add_child(tw)
		wag = tw
		var ef := EarFlick.new()
		ef.setup(sk)
		sk.add_child(ef)
		ears = ef
		look = HeadLook.new()
		look.setup(sk)
	if not is_equal_approx(body_scale, 1.0):
		var lab := find_child("Labrador", true, false) as Node3D
		if lab != null:
			lab.scale = lab.scale * body_scale
	_lab = find_child("Labrador", true, false) as Node3D
	if _lab != null:
		_lab_base_y = _lab.position.y
	if sk != null:
		for i in sk.get_bone_count():
			var nm := sk.get_bone_name(i).to_lower()
			if nm.contains("paw"):
				_paw_idx.append(i)
	if fur_tint != Color(1, 1, 1):
		_apply_tint(self, fur_tint)
	_hearts = Node3D.new()
	_hearts.name = "Hearts"
	add_child(_hearts)
	# SAKURA_TREATDBG=1：把一份零食与爱心直接摆出来，方便近距离核对造型（不做状态机）
	if OS.get_environment("SAKURA_TREATDBG") != "":
		_spawn_treat()
		_spawn_hearts(3)
	while player == null:
		await get_tree().process_frame
		player = get_tree().current_scene.get_node_or_null("Player")
	if player == null:
		return
	global_position.y = player.ground_height(global_position.x, global_position.z, 1e9)
	last_pos = global_position
	_pick_roam_target()
	print("[pet:%s] ready at %s clips=%d tail_bones=%d ears=%d" % [
		display_name, str(global_position), ap.get_animation_list().size() if ap != null else 0,
		(wag.bones.size() if wag != null else 0), (ears.ears.size() if ears != null else 0)])

func _force_loop(clip: String) -> void:
	var a := ap.get_animation(clip)
	if a != null and a.loop_mode == Animation.LOOP_NONE:
		a.loop_mode = Animation.LOOP_LINEAR

func _apply_tint(root: Node, col: Color) -> void:
	for c in root.get_children():
		if c is MeshInstance3D:
			var mi := c as MeshInstance3D
			if mi.mesh == null:
				continue
			for i in mi.mesh.get_surface_count():
				var m := mi.get_active_material(i)
				if m is StandardMaterial3D:
					var d := (m as StandardMaterial3D).duplicate() as StandardMaterial3D
					d.albedo_color = Color(col.r, col.g, col.b, d.albedo_color.a)
					mi.set_surface_override_material(i, d)
		_apply_tint(c, col)

# ------------------------------------------------------------------ 对外接口
func action_label() -> String:
	if _settling:
		return "趴下休息中"
	if _waiting:
		return "过不去 · 在原地等"
	match st:
		St.STROKE: return "被抚摸中 · 眯眼摇尾"
		St.EAT: return "在吃东西"
		St.PLAY: return "追球玩"
		St.SOCIAL: return "和同伴打招呼"
		St.SLEEP: return "睡着了"
		St.GREET: return "邀你玩"
		St.AFFECTION: return "陪着你"
		St.HOME: return "在家里窝着"
		St.FOLLOW: return "跟着你"
		_: return "自己逛"

func stat_rows() -> Array:
	return [
		["饱食", food, Color(0.98, 0.72, 0.35)],
		["体力", energy, Color(0.45, 0.78, 0.95)],
		["好感", affection, Color(0.98, 0.52, 0.72)],
		["心情", mood, Color(0.66, 0.86, 0.52)],
	]

func mood_face() -> String:
	if mood > 78.0:
		return "♥"
	if mood > 55.0:
		return "◡"
	if mood > 32.0:
		return "·"
	return "﹏"

func can_be_petted() -> bool:
	return st != St.EAT and st != St.SOCIAL and st != St.SLEEP and not _settling and not _waiting

func begin_stroke() -> bool:
	if not can_be_petted():
		return false
	if st != St.STROKE:
		_enter(St.STROKE, "Sit_Idle")
	_stroke_on = true
	return true

func end_stroke(success: bool) -> void:
	_stroke_on = false
	if st != St.STROKE:
		return
	if success:
		affection = minf(100.0, affection + 7.0)
		energy = maxf(0.0, energy - 1.0)
		_spawn_hearts(3)
		_enter(St.AFFECTION, "Sit_Idle")
		timer = 5.0
	else:
		_enter(St.AFFECTION, _random_affection())

func feed() -> bool:
	if st == St.EAT or st == St.SOCIAL or st == St.SLEEP or _settling:
		return false
	_waiting = false
	food = minf(100.0, food + 26.0)
	energy = minf(100.0, energy + 6.0)
	affection = minf(100.0, affection + 2.0)
	_spawn_treat()
	_enter(St.EAT, "Sniff")
	_eat_t = 0.9
	_eat_phase = 0
	return true

func set_toy(t) -> void:
	toy = t
	if toy != null and not _settling and st != St.EAT and st != St.SOCIAL and st != St.SLEEP:
		_waiting = false
		_enter(St.PLAY, "Gallop")

func begin_social(other) -> bool:
	if other == null or other == self:
		return false
	if st == St.EAT or st == St.SOCIAL or st == St.SLEEP or st == St.STROKE or _settling or _waiting:
		return false
	_social_partner = other
	_social_t = 2.8
	_social_turn = 0
	_enter(St.SOCIAL, "Sniff")
	return true

func is_free() -> bool:
	return st == St.ROAM or st == St.FOLLOW or st == St.AFFECTION or st == St.GREET

# ---- 回家 / 出门：给一串路点，依次走过去；走完停在 rest_clip（空则回到自由漫步）
func go_route(points: Array, rest_clip := "") -> void:
	if st == St.EAT or st == St.SOCIAL or st == St.STROKE:
		return
	_settling = false
	_waiting = false
	_settled_rest = false
	_home_stuck = 0
	_path = points.duplicate()
	_rest_clip = rest_clip
	if _path.is_empty():
		return
	_enter(St.HOME, "Trot")
	target = _path[0]
	_home_rest = 0.0

# 瞬间挪到某点（跨门/跨楼层时用：不要在合并网格上贴着墙滑过去）
func warp_to(p: Vector3) -> void:
	global_position = Vector3(p.x, global_position.y, p.z)
	target = Vector3(p.x, global_position.y, p.z)
	_path.clear()
	_clear_overlays()

# 清掉"等待/转圈卧下"覆盖层（换路线、被主人抱走时用）
func _clear_overlays() -> void:
	_settling = false
	_waiting = false
	_settled_rest = false
	_block_t = 0.0
	_steer = 0.0
	_avoid_side = 0
	_detour_t = 0.0

func _tick_home(dt: float) -> void:
	if _path.is_empty():
		_home_rest += dt
		if _rest_clip == "":
			# 路点走完且没有指定收尾动作：回到自由漫步（别停在原地做步态循环）
			if _home_rest > 0.6:
				_enter(St.ROAM, "Idle")
				_pick_roam_target()
			return
		else:
			timer = 0.0
			if _rest_clip == "Lie_Idle":
				# 到家了：转圈卧下，之后保持趴窝（不重复触发）
				if not (_settling or _waiting) and not _settled_rest:
					_enter(St.HOME, "Lie_Idle")
				return
			if ap != null and ap.current_animation != _rest_clip:
				_play(_rest_clip)
			energy = minf(100.0, energy + dt * 0.55)   # 在家休息回体力
			if _rest_clip == "Lie_Idle":
				food = maxf(0.0, food - dt * 0.05)
		return
	var to := Vector3(float(_path[0].x) - global_position.x, 0.0, float(_path[0].z) - global_position.z)
	if to.length() < 0.5:
		_path.remove_at(0)
		_home_stuck = 0
		_block_t = 0.0
		if not _path.is_empty():
			target = _path[0]
		return
	_move(to.normalized(), speed_walk * 1.15, dt)
	_loco("Walk", speed_walk, 1.0)

func _face_point(p: Vector3, dt: float) -> void:
	var dir := Vector3(p.x - global_position.x, 0.0, p.z - global_position.z)
	if dir.length() > 0.05:
		_turn_to(dir.normalized(), dt)

# ------------------------------------------------------------------ 每帧
func _process(dt: float) -> void:
	if player == null:
		return
	dt = minf(dt, 0.05)
	_stats(dt)
	_follow_ground(dt)
	_plant_paws(dt)
	_update_rig(dt)
	if _settling:
		_tick_settle(dt)
		_wag_towards(_wag_target())
		return
	if _waiting:
		_tick_wait(dt)
		_wag_towards(wag_amp * 0.8)
		return
	var pc := _cam_pos()
	var d := Vector2(pc.x - global_position.x, pc.z - global_position.z).length()

	match st:
		St.HOME:
			_tick_home(dt)
		St.SLEEP:
			if energy > 55.0:
				_enter(St.AFFECTION, "Sit_Idle")
				timer = 2.0
		St.STROKE:
			_face_point(pc, dt)
			# 松开 E 由 pets.gd 调 end_stroke()，这里只管盯着主人摇尾巴
			timer = 0.5
		St.EAT:
			_eat_t -= dt
			if _eat_t <= 0.0:
				if _eat_phase == 0:
					_eat_phase = 1
					_eat_treat()
					_play("Bite_Up")
					_eat_t = 1.6
				else:
					_clear_treat()
					_enter(St.AFFECTION, "Sit_Idle")
					timer = 3.0
		St.PLAY:
			_tick_play(dt)
		St.SOCIAL:
			_tick_social(dt)
		St.ROAM:
			if d < chase_max:
				_enter(St.FOLLOW, "Trot")
			else:
				_roam(dt)
		St.FOLLOW:
			if d > chase_max:
				_enter(St.ROAM, "Idle")
				_pick_roam_target()
			elif d < follow_gap + 0.5:
				_enter(St.AFFECTION, _random_affection())
			else:
				_approach(pc, dt)
		St.GREET:
			_face_point(pc, dt)
			timer -= dt
			if d > leave_gap + 1.5:
				_enter(St.FOLLOW, "Trot")
			elif timer <= 0.0:
				_enter(St.AFFECTION, _random_affection())
		St.AFFECTION:
			if d > leave_gap:
				_enter(St.FOLLOW, "Trot")
			else:
				_face_point(pc, dt)
				timer -= dt
				if timer <= 0.0:
					_enter(St.AFFECTION, _random_affection())

	_wag_towards(_wag_target())

func _stats(dt: float) -> void:
	food = maxf(0.0, food - 0.12 * dt)
	social = maxf(0.0, social - 0.03 * dt)
	if _settling:
		# 趴下休息（转圈期间也算）回体力；睡觉和在家窝里消耗都很慢
		if _settle_next == St.SLEEP:
			energy = minf(100.0, energy + 6.0 * dt)
			food = maxf(0.0, food - 0.05 * dt)
		elif _settle_next == St.HOME:
			energy = minf(100.0, energy + 0.55 * dt)
			food = maxf(0.0, food - 0.05 * dt)
	elif st == St.SLEEP:
		energy = minf(100.0, energy + 6.0 * dt)
	elif st == St.PLAY:
		energy = maxf(0.0, energy - 0.9 * dt)
	elif st == St.FOLLOW or st == St.ROAM:
		energy = maxf(0.0, energy - 0.10 * dt)
	else:
		energy = maxf(0.0, energy - 0.03 * dt)
	if food < 18.0:
		affection = maxf(0.0, affection - 0.05 * dt)
	mood = clampf(food * 0.30 + energy * 0.20 + affection * 0.38 + social * 0.12, 0.0, 100.0)
	if energy < 10.0 and st != St.SLEEP and st != St.EAT and st != St.SOCIAL and st != St.STROKE and not _settling and not _waiting:
		_enter(St.SLEEP, "Lie_Idle")

func _cam_pos() -> Vector3:
	var cam: Node3D = player.get("cam")
	return cam.global_position if cam != null else player.global_position

func _wag_target() -> float:
	match st:
		St.STROKE: return wag_amp * 1.8
		St.GREET: return wag_amp * 1.4
		St.AFFECTION: return wag_amp * 1.0
		St.PLAY: return wag_amp * 1.3
		St.SOCIAL: return wag_amp * 1.1
		St.SLEEP: return 0.0
		St.FOLLOW: return wag_amp * 0.5
		_: return wag_amp * 0.2

func _wag_towards(v: float) -> void:
	if wag == null:
		return
	wag.amp = lerpf(wag.amp, v, 0.08)
	wag.speed = wag_speed * (1.3 if st == St.STROKE or st == St.GREET else 0.85)

# ------------------------------------------------------------------ 状态切换
func _enter(s: int, clip: String) -> void:
	if _settling or _waiting:
		return          # 覆盖层期间（转圈卧下 / 原地等待）不被打断
	_do_enter(s, clip)

func _do_enter(s: int, clip: String) -> void:
	_play_phase = 0
	if clip == "Lie_Idle":
		# 卧下走"转圈"覆盖层，不直接播 Lie_Idle
		_settle_begin(s, clip)
		return
	_apply_state(s, clip)

func _apply_state(s: int, clip: String) -> void:
	st = s
	_settling = false
	_waiting = false
	_play(clip)
	if s != St.PLAY:
		_play_phase = 0
	match s:
		St.GREET: timer = maxf(0.8, _anim_len("Play_Bow"))
		St.AFFECTION: timer = _clip_time(clip)
		St.STROKE: timer = 0.5
		_: timer = 0.0

func _play(clip: String) -> void:
	if ap == null:
		return
	if ap.current_animation != clip:
		ap.play(clip, 0.3)
	ap.speed_scale = 1.0

func _anim_len(clip: String) -> float:
	var a := ap.get_animation(clip) if ap != null else null
	return a.length if a != null else 0.0

func _clip_time(clip: String) -> float:
	if clip == "Sit_Idle":
		return randf_range(4.0, 8.0)
	if clip == "Lie_Idle":
		return randf_range(6.0, 12.0)   # 趴下就多趴一会儿
	if LOOPED.has(clip):
		return randf_range(2.5, 5.0)
	return _anim_len(clip) + 0.15

func _random_affection() -> String:
	var pool: Array = AFFECTION_CLIPS.filter(func(c): return c != ap.current_animation)
	if pool.is_empty():
		pool = AFFECTION_CLIPS
	return pool[randi() % pool.size()]

# ------------------------------------------------------------------ 触须避障
# 沿方向 d 走 dist 米后的点会不会被墙/家具顶出去，返回被推出的距离（0 = 畅通）
func _probe(d: Vector3, dist: float) -> float:
	var px := global_position.x + d.x * dist
	var pz := global_position.z + d.z * dist
	var q: Vector2 = player.resolve(Vector2(px, pz), collide_radius, global_position.y, body_height)
	return Vector2(q.x - px, q.y - pz).length()

# 近障硬绕行：比较左右两条触须（一条近的、一条远的），选更空的一边；
# 用 _avoid_side 记忆 + 连续侧偏 _steer，避免在墙根左右抽搐。
func _steer_wall(d: Vector3, dt: float) -> Vector3:
	var l := d.rotated(Vector3.UP, whisker_angle)
	var r := d.rotated(Vector3.UP, -whisker_angle)
	var lp := _probe(l, whisker_len) + _probe(l, whisker_len * 1.9) * 0.55
	var rp := _probe(r, whisker_len) + _probe(r, whisker_len * 1.9) * 0.55
	if _avoid_side < 0:
		lp -= 0.30
	elif _avoid_side > 0:
		rp -= 0.30
	var side := -1 if lp < rp else 1
	_avoid_side = side
	_avoid_t = avoid_persist()
	_steer = lerpf(_steer, float(side) * 0.62, minf(1.0, dt * 7.0))
	return d.rotated(Vector3.UP, _steer)

func avoid_persist() -> float:
	return 0.5

# 被卡住时的侧向绕行点：往左/右大角度探一条路，选更空的走 0.7~1.2 s
func _pick_detour() -> void:
	var to := target - global_position
	to.y = 0.0
	var d := -global_transform.basis.z
	if to.length() > 0.05:
		d = to.normalized()
	var l := d.rotated(Vector3.UP, 1.35)
	var r := d.rotated(Vector3.UP, -1.35)
	var lp := _probe(l, whisker_len * 1.7)
	var rp := _probe(r, whisker_len * 1.7)
	var pick := r if rp < lp else l
	_detour_dir = pick.normalized()
	_detour_t = randf_range(0.7, 1.2)

# 想动却动不了累计 0.9 s：按当前状态选择"绕行"或"原地等"
func _escalate_stuck() -> void:
	_block_t = 0.0
	if _settling or _waiting:
		return
	match st:
		St.FOLLOW, St.PLAY, St.SOCIAL:
			_begin_wait()
		St.ROAM, St.HOME:
			_pick_detour()
		_:
			pass

# 连续 1 s 位移不足 0.25 m：撒手重新选目标 / 推进路点 / 等待
func _on_stuck() -> void:
	if _settling or _waiting:
		return
	match st:
		St.ROAM:
			_roam_stuck += 1
			_pick_roam_target()
			timer = randf_range(0.8, 2.0)
			if _roam_stuck >= 3:
				# 连续被卡：这片区域实在走不动，坐下来缓一缓（别拿头顶墙）
				_roam_stuck = 0
				_pick_roam_target()
				_play("Sit")
				timer = randf_range(2.5, 4.0)
				_block_t = 0.0
				_steer = 0.0
				_avoid_side = 0
				_detour_t = 0.0
		St.HOME:
			_home_stuck += 1
			if _home_stuck >= 2 and not _path.is_empty():
				# 同一点卡两次：直接挪过去（路点是手工安全点，顶墙只会越顶越死）。
				# 注意不能走 warp_to（那会清空整条路线），只跳过当前点。
				var p: Vector3 = _path[0]
				global_position = Vector3(p.x, global_position.y, p.z)
				_path.remove_at(0)
				_home_stuck = 0
				_block_t = 0.0
				_steer = 0.0
				_avoid_side = 0
				_detour_t = 0.0
				if not _path.is_empty():
					target = _path[0]
			else:
				_pick_detour()
		St.FOLLOW:
			_begin_wait()
		St.PLAY, St.SOCIAL:
			_begin_wait()
		St.GREET, St.AFFECTION:
			timer = 0.4
		_:
			pass

# 真实任务：朝目标走一步。先转身（大角度先原地转好），再触须预判，再碰撞求解。
func _move(dir: Vector3, spd: float, dt: float) -> void:
	if spd <= 0.02:
		return
	var diff := _turn_to(dir, dt)
	if absf(diff) > 1.15:
		return          # 还要转大弯就先原地转，别侧着滑行顶墙
	var d := Vector3(dir.x, 0.0, dir.z)
	if d.length_squared() < 1e-6:
		d = -global_transform.basis.z
	d = d.normalized()
	if _detour_t > 0.0:
		_detour_t -= dt
		d = _detour_dir.normalized()
	else:
		var near := _probe(d, collide_radius + 0.5)
		if near > 0.05:
			d = _steer_wall(d, dt)
		else:
			_steer = lerpf(_steer, 0.0, minf(1.0, dt * 3.0))
			if _avoid_t > 0.0:
				_avoid_t -= dt
			elif _avoid_side != 0 and _probe(d, whisker_len * 1.5) < 0.05:
				_avoid_side = 0
	var sep := _separation()
	var px := global_position.x + d.x * spd * dt
	var pz := global_position.z + d.z * spd * dt
	if sep != Vector3.ZERO:
		px += sep.x * dt
		pz += sep.z * dt
	var q: Vector2 = player.resolve(Vector2(px, pz), collide_radius, global_position.y, body_height)
	var actual := Vector2(q.x - global_position.x, q.y - global_position.z).length()
	global_position.x = q.x
	global_position.z = q.y
	var want := spd * dt
	if actual < maxf(0.012, want * 0.30):
		_block_t += dt
		if _block_t > 0.9:
			_escalate_stuck()
	else:
		_block_t = maxf(0.0, _block_t - dt * 2.0)
	check_t += dt
	if check_t > 1.0:
		if Vector2(global_position.x - last_pos.x, global_position.z - last_pos.z).length() < 0.25:
			_on_stuck()
		last_pos = global_position
		check_t = 0.0

# ------------------------------------------------------------------ 等待覆盖层
func _begin_wait() -> void:
	if _waiting or _settling:
		return
	_waiting = true
	_wait_state = st
	_wait_t = 0.0
	_wait_clear = 0.0
	_wait_act = randf_range(0.8, 1.6)
	_wait_bark_cd = 2.0
	_block_t = 0.0
	_play("Sit_Idle")

func _wait_goal() -> Variant:
	match _wait_state:
		St.PLAY:
			if toy != null and is_instance_valid(toy):
				return toy.global_position
			return null
		St.SOCIAL:
			var o = _social_partner
			if o != null and is_instance_valid(o):
				return o.global_position
			return null
		St.FOLLOW, St.GREET, St.AFFECTION:
			return _cam_pos()
	return null

func _tick_wait(dt: float) -> void:
	_wait_t += dt
	_wait_bark_cd = maxf(0.0, _wait_bark_cd - dt)
	var goal = _wait_goal()
	if goal == null:
		# 目标没了（球收走 / 伙伴走远）：回到陪主人状态
		if _wait_state == St.PLAY:
			toy = null
			_play_phase = 0
		_social_partner = null
		_enter(St.AFFECTION, "Sit_Idle")
		timer = 2.0
		return
	_face_point(goal, dt)
	var to := Vector3(goal.x - global_position.x, 0.0, goal.z - global_position.z)
	var dist := to.length()
	# 探针：路通了（连续 0.35 s 畅通）就结束等待
	if dist > 0.05:
		if _probe(to.normalized(), whisker_len * 1.9) < 0.04:
			_wait_clear += dt
			if _wait_clear > 0.35:
				_exit_wait()
				return
		else:
			_wait_clear = 0.0
	# 等待时的自选动作：坐着看，偶尔叫一声（叫给主人听）
	_wait_act -= dt
	if _wait_act <= 0.0:
		_wait_act = randf_range(2.0, 3.6)
		if _wait_state == St.FOLLOW and _wait_t > 2.5 and _wait_bark_cd <= 0.0 and randf() < 0.35:
			_play("Bark")
			_wait_bark_cd = 6.0
		elif ap != null and ap.current_animation != "Sit_Idle" and randf() < 0.5:
			_play("Sit_Idle")
	# 球被卡得实在够不着：放弃，回到主人身边
	if _wait_state == St.PLAY and _wait_t > 6.0:
		toy = null
		_play_phase = 0
		_enter(St.AFFECTION, "Sit_Idle")
		timer = 2.0
		return
	if _wait_state == St.SOCIAL and _wait_t > 5.0:
		_social_partner = null
		_enter(St.AFFECTION, "Sit_Idle")
		timer = 1.0

func _exit_wait() -> void:
	var s := _wait_state
	_waiting = false
	_wait_clear = 0.0
	_block_t = 0.0
	match s:
		St.PLAY:
			_enter(St.PLAY, "Gallop")
		St.SOCIAL:
			_enter(St.SOCIAL, "Sniff")
			_social_t = maxf(_social_t, 1.0)
		_:
			_enter(St.FOLLOW, "Trot")

# ------------------------------------------------------------------ 转圈卧下
func _settle_begin(s: int, clip: String) -> void:
	_settling = true
	_waiting = false
	_play_phase = 0
	st = s
	_settle_phase = 0
	_settle_t = 0.0
	_settle_next = s
	_settle_clip = clip
	_settle_dir = -1.0 if randf() < 0.5 else 1.0
	_play("Sit")
	timer = 0.0

func _tick_settle(dt: float) -> void:
	_settle_t += dt
	match _settle_phase:
		0:
			if _settle_t >= SETTLE_SIT:
				_settle_phase = 1
				_settle_t = 0.0
				_play("Walk")
				if ap != null:
					ap.speed_scale = 0.8
		1:
			# 绕小圈：边转边走。ω=1.5 rad/s、v≈0.55 m/s → 半径约 0.37 m（真实犬类的卧前转圈）
			rotation.y += _settle_dir * dt * 1.5
			var f := -global_transform.basis.z
			f.y = 0.0
			f = f.normalized()
			if _probe(f, 0.9) < 0.08:
				var p := Vector2(global_position.x + f.x * 0.55 * dt,
					global_position.z + f.z * 0.55 * dt)
				var q: Vector2 = player.resolve(p, collide_radius, global_position.y, body_height)
				global_position.x = q.x
				global_position.z = q.y
			if _settle_t >= SETTLE_CIRCLE:
				_settle_phase = 2
				_settle_t = 0.0
				_play("Lie_Down")
		2:
			if _settle_t >= SETTLE_LIE:
				_settle_finish()

func _settle_finish() -> void:
	var s := _settle_next
	var c := _settle_clip
	_settling = false
	_settle_phase = 3
	if s == St.HOME:
		_settled_rest = true
	_apply_state(s, c)

# ------------------------------------------------------------------ 行为
func _pick_roam_target() -> void:
	var b: Rect2 = player.get("bounds")
	var base := Vector2(global_position.x, global_position.z)
	var best := base
	var best_pen := 1e9
	for _i in 12:
		var ang := randf() * TAU
		var r := randf_range(3.0, 10.0)
		var t := Vector2(clampf(base.x + cos(ang) * r, b.position.x + 2.0, b.end.x - 2.0),
			clampf(base.y + sin(ang) * r, b.position.y + 2.0, b.end.y - 2.0))
		var to := t - base
		if to.length() < 2.0:
			continue
		# 直线大半程都通的优先；都堵就选"堵得最轻"的
		var pen := _probe(Vector3(to.x, 0.0, to.y).normalized(), minf(to.length() * 0.6, 6.0))
		if pen < 0.08:
			target = Vector3(t.x, 0.0, t.y)
			_roam_stuck = 0
			return
		if pen < best_pen:
			best_pen = pen
			best = t
	target = Vector3(best.x, 0.0, best.y)

func _roam(dt: float) -> void:
	if timer > 0.0:
		timer -= dt
		return
	var to := target - global_position
	to.y = 0.0
	if to.length() < 0.7:
		# 主人就在附近：先过去打个招呼（邀玩），再继续自己的事
		var pc := _cam_pos()
		if Vector2(pc.x - global_position.x, pc.z - global_position.z).length() < 6.5 and randf() < 0.5:
			_enter(St.GREET, "Play_Bow")
			return
		# 到了就歇一下：idle / 嗅探 / 张望 / 坐一会儿
		var pick: String = ["Idle", "Idle", "Sniff", "Look", "Sit"][randi() % 5]
		_play(pick)
		timer = 0.5 if pick == "Look" else randf_range(1.5, 5.0)
		_pick_roam_target()
		return
	_move(to.normalized(), speed_walk, dt)
	if ap != null and ap.current_animation != "Sniff":
		_loco("Walk", speed_walk, 1.0)
	# 散步途中偶尔低头嗅一嗅（配合走到一半停下的动作）
	if ap != null and ap.current_animation == "Walk" and randf() < 0.0008:
		timer = 0.6
		_play("Sniff")

func _approach(pc: Vector3, dt: float) -> void:
	var to := Vector3(pc.x - global_position.x, 0.0, pc.z - global_position.z)
	var dist := to.length()
	if dist < 0.05:
		return
	var trot := dist > 6.0
	if trot:
		_loco("Trot", speed_trot, 2.6)
	else:
		_loco("Walk", speed_walk, 1.0)
	_move(to, speed_trot if trot else speed_walk, dt)

func _tick_play(dt: float) -> void:
	if toy == null or not is_instance_valid(toy):
		toy = null
		_play_phase = 0
		_enter(St.AFFECTION, "Sit_Idle")
		timer = 2.0
		return
	var to: Vector3 = toy.global_position - global_position
	to.y = 0.0
	var dist := to.length()
	if dist > 1.15:
		# 追球：跑起来，靠近后自动收速，不会冲过头
		_play_phase = 0
		var far := dist > 2.5
		var want := speed_trot * (1.55 if far else 0.95) * clampf(dist / 2.5, 0.55, 1.0)
		_loco("Gallop" if far else "Trot", want, 4.0 if far else 2.6)
		_move(to, want, dt)
		return
	# 到球边：扑一下、邀玩、闻一闻、甩毛、再邀玩、最后叼一口，依次演，动作之间有 0.3 s 交叉淡化
	_face_point(toy.global_position, dt)
	if _play_phase == 0:
		_play_phase = 1
		_play_i = 0
		_play_t = 0.0
		_play_cycle_step()
	_play_t += dt
	if _play_t >= maxf(_anim_len(ap.current_animation if ap != null else ""), 0.6):
		_play_t = 0.0
		_play_i += 1
		if _play_i >= PLAY_CYCLE.size():
			_play_i = 0
			# 一轮玩完，把球再顶出去一点，让它自己追起来
			toy.kick(Vector3(to.x, 0.0, to.z).normalized() * randf_range(1.0, 2.2))
		_play_cycle_step()

func _play_cycle_step() -> void:
	var clip: String = PLAY_CYCLE[_play_i]
	_play(clip)
	# 只有"叼一口"那一下才把球顶出去；扑和邀玩时球留在原地，狗围着它演，不会一扑就散
	if clip == "Bite" and toy != null and is_instance_valid(toy):
		var d: Vector3 = toy.global_position - global_position
		d.y = 0.0
		toy.kick(d.normalized() * randf_range(1.2, 2.6))

func _tick_social(dt: float) -> void:
	var other = _social_partner
	if other == null or not is_instance_valid(other):
		_social_partner = null
		_enter(St.AFFECTION, "Sit_Idle")
		timer = 1.0
		return
	_face_point(other.global_position, dt)
	_social_t -= dt
	var gap: float = Vector2(other.global_position.x - global_position.x,
		other.global_position.z - global_position.z).length()
	if _social_t > 0.0:
		# 先凑近互相闻，再一起低头邀玩，最后叫一声收尾 —— 三段各自有动作，不是干站着
		if gap > 0.9:
			_loco("Walk", speed_walk * 0.8, 1.0)
			_move(Vector3(other.global_position.x - global_position.x, 0.0,
				other.global_position.z - global_position.z), speed_walk * 0.8, dt)
		else:
			_play("Sniff")
		if _social_t < 1.5 and _social_turn == 0:
			_social_turn = 1
			timer = 0.0
		if _social_t < 0.9 and _social_turn == 1:
			_social_turn = 2
			_play("Play_Bow")
		if _social_t < 0.35 and _social_turn == 2:
			_social_turn = 3
			_play("Bark")
	elif _social_t > -0.4:
		# 收尾：社交/心情加分，双方都涨
		social = minf(100.0, social + 8.0)
		affection = minf(100.0, affection + 1.5)
		energy = maxf(0.0, energy - 2.0)
		_spawn_hearts(2)
		_social_t = -10.0
		_social_partner = null
		_enter(St.AFFECTION, "Sit_Idle")
		timer = 3.0

# ------------------------------------------------------------------ 防穿模的分离力
func _player_feet() -> Vector3:
	var q = player.get("pos")
	if q is Vector3:
		return q
	return player.global_position

func _separation() -> Vector3:
	var push := Vector3.ZERO
	var social := st == St.SOCIAL and not _waiting and _social_partner != null
	for p in get_tree().get_nodes_in_group("pet"):
		if p == self or not is_instance_valid(p):
			continue
		var d := Vector3(global_position.x - p.global_position.x, 0.0,
			global_position.z - p.global_position.z)
		var l := d.length()
		var rr := sep_social_radius if (social and p == _social_partner) else sep_radius
		if l > 0.01 and l < rr:
			push += d.normalized() * (rr - l) * 1.5
	# 主人也是一根圆柱：别离太近，别把自己塞进人腿里
	var pf := _player_feet()
	var dx := global_position.x - pf.x
	var dz := global_position.z - pf.z
	var dl := sqrt(dx * dx + dz * dz)
	if dl > 0.01 and dl < player_sep:
		push += Vector3(dx / dl, 0.0, dz / dl) * (player_sep - dl) * 1.5
	return push

func _turn_to(dir: Vector3, dt: float) -> float:
	var yaw := atan2(-dir.x, -dir.z)
	var diff := angle_difference(rotation.y, yaw)
	if absf(diff) > 0.03:
		rotation.y += diff * minf(1.0, dt * turn_speed)
	return diff

func _follow_ground(dt: float) -> void:
	var g: float = player.ground_height(global_position.x, global_position.z, global_position.y + 0.5)
	global_position.y = lerpf(global_position.y, g, minf(1.0, dt * 10.0))

# 四只爪子各自查出脚下地面高度，取"需要抬得最多"的那一只，把整只狗抬上去。
# 这样坡道、路缘、台阶边上都不会有一只爪子陷进去；坐下 / 卧下 / 奔跑时也是同一套规则。
func _plant_paws(dt: float) -> void:
	if _lab == null or sk == null or _paw_idx.is_empty() or player == null:
		return
	var xf := sk.global_transform
	var need := -1e9
	for i in _paw_idx:
		var wp: Vector3 = xf * sk.get_bone_global_pose(int(i)).origin
		var g: float = player.ground_height(wp.x, wp.z, wp.y + 1.5)
		need = maxf(need, g - wp.y)
	# 只往上抬、不往下压：跳跃 clip 里四只脚本来就离地，压下去会把跳给抹平
	var target := _lab_base_y + clampf(maxf(need, 0.0), 0.0, 0.65)
	# 向上抬要快（脚正在陷进去），放下来要慢一点，避免一路抖
	var k := 18.0 if target > _lab.position.y else 9.0
	_lab.position.y = lerpf(_lab.position.y, target, minf(1.0, dt * k))
	_lift = _lab.position.y - _lab_base_y

# 让陆行 clip 的步频跟着实际位移速度走，避免"脚在原地滑"。
func _loco(clip: String, spd: float, nominal: float) -> void:
	_play(clip)
	if ap != null:
		ap.speed_scale = clampf(spd / maxf(nominal, 0.01), 0.75, 1.55)

# 耳/头微动：按状态给目标值，具体旋转在两个修改器里逐帧平滑
func _update_rig(dt: float) -> void:
	if ears != null:
		ears.want_alert = _ear_alert()
	if look == null:
		return
	var w := 0.0
	match st:
		St.STROKE: w = 0.55
		St.GREET: w = 0.5
		St.AFFECTION: w = 0.45
		St.FOLLOW: w = 0.3
		St.HOME: w = 0.25
		St.ROAM: w = 0.15
		St.SOCIAL: w = 0.2
	if _settling:
		w = 0.0
	elif _waiting:
		w = 0.6
	var g := _cam_pos()
	if st == St.SOCIAL and _social_partner != null and is_instance_valid(_social_partner):
		g = _social_partner.global_position
	look.update(dt, g, w)

func _ear_alert() -> float:
	if _settling:
		return 0.0
	match st:
		St.GREET: return 1.0
		St.PLAY: return 0.95
		St.SOCIAL: return 0.9
		St.STROKE: return 0.35
		St.AFFECTION: return 0.55
		St.FOLLOW: return 0.5
		St.EAT: return 0.25
		St.HOME: return 0.2
		St.ROAM: return 0.3
		St.SLEEP: return 0.02
	return 0.3

# ------------------------------------------------------------------ 小道具：零食与爱心
# 原来是一颗棕色球，看着像色块。改成骨头形零食：一根横杆 + 两端各两个球，投下去会掉一下、弹一下。
func _spawn_treat() -> void:
	_clear_treat()
	var t := Node3D.new()
	t.name = "Treat"
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.66, 0.44, 0.24)
	mat.roughness = 0.42
	mat.rim_enabled = true
	mat.rim = 0.35
	var shaft := CapsuleMesh.new()
	shaft.radius = 0.0125
	shaft.height = 0.085
	shaft.radial_segments = 12
	shaft.rings = 4
	var sm := MeshInstance3D.new()
	sm.mesh = shaft
	sm.material_override = mat
	sm.rotation_degrees = Vector3(0, 0, 90)
	t.add_child(sm)
	var knuckle := SphereMesh.new()
	knuckle.radius = 0.0175
	knuckle.height = 0.035
	knuckle.radial_segments = 12
	knuckle.rings = 6
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			var kb := MeshInstance3D.new()
			kb.mesh = knuckle
			kb.material_override = mat
			kb.position = Vector3(0.0345 * sx, 0.0125 * sy, 0.0)
			t.add_child(kb)
	# 从嘴前上方掉到地上，落地弹一下再停住
	var fwd := -global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	t.position = Vector3(0.0, 0.42, 0.0) + fwd * 0.44
	add_child(t)
	_treat = t
	var rest := Vector3(0.0, 0.035, 0.0) + fwd * 0.44
	var tw := create_tween()
	tw.tween_property(t, "position", rest, 0.28).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.tween_property(t, "position:y", rest.y + 0.045, 0.11).set_ease(Tween.EASE_OUT)
	tw.tween_property(t, "position:y", rest.y, 0.10).set_ease(Tween.EASE_IN)
	tw.parallel().tween_property(t, "rotation", Vector3(0.0, randf_range(-0.6, 0.6), 0.0), 0.21)

func _clear_treat() -> void:
	if _treat != null and is_instance_valid(_treat):
		_treat.queue_free()
	_treat = null

# 被咬掉：缩一点、晃一下再消失，不是整块凭空不见
func _eat_treat() -> void:
	if _treat == null or not is_instance_valid(_treat):
		_treat = null
		return
	var t := _treat
	_treat = null
	var tw := create_tween()
	tw.tween_property(t, "scale", Vector3(0.55, 0.55, 0.55), 0.12)
	tw.tween_property(t, "scale", Vector3.ZERO, 0.18)
	tw.tween_callback(t.queue_free)

func _spawn_hearts(n: int) -> void:
	if _hearts == null:
		return
	var hm := _make_heart_mesh()
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(1.0, 0.45, 0.62)
	m.emission_enabled = true
	m.emission = Color(1.0, 0.42, 0.6)
	m.emission_energy_multiplier = 0.6
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	for _i in n:
		var mi := MeshInstance3D.new()
		mi.mesh = hm
		mi.material_override = m
		mi.position = Vector3(randf_range(-0.22, 0.22), body_height * 0.9 + randf_range(0.0, 0.2), randf_range(-0.2, 0.2))
		_hearts.add_child(mi)
		var tw := create_tween()
		tw.tween_property(mi, "position:y", mi.position.y + 0.55, 1.1)
		tw.parallel().tween_property(mi, "rotation:y", randf_range(-0.5, 0.5), 1.1)
		tw.parallel().tween_property(mi, "scale", Vector3(0.2, 0.2, 0.2), 1.1)
		tw.tween_callback(mi.queue_free)

# 心形薄片：心形轮廓挤出一点点厚度，正反两面都可见
func _make_heart_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var n := 24
	var pts: Array = []
	for i in n:
		var a := TAU * float(i) / float(n)
		var x := 16.0 * pow(sin(a), 3.0)
		var y := 13.0 * cos(a) - 5.0 * cos(2.0 * a) - 2.0 * cos(3.0 * a) - cos(4.0 * a)
		pts.append(Vector2(x / 17.0, y / 17.0) * 0.034)
	var half := 0.006
	for side in [-1.0, 1.0]:
		var z: float = half * side
		for i in n:
			var a2: Vector2 = pts[i]
			var b2: Vector2 = pts[(i + 1) % n]
			# 扇形三角：中心 -> 当前点 -> 下一点；材质关掉背面剔除，两面都能看见
			st.add_vertex(Vector3(0, 0, z))
			st.add_vertex(Vector3(a2.x, a2.y, z))
			st.add_vertex(Vector3(b2.x, b2.y, z))
	st.generate_normals()
	return st.commit()
