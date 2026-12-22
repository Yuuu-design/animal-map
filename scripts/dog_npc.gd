extends Node3D
# 主人视角的宠物狗 NPC：看见你就小跑过来、到面前邀玩（Play_Bow）、坐/闻/看你，
# 你一走开就继续跟着；只有你跑到很远它才自己逛。不再冲主人吠。
# 地面和碰撞复用 scripts/player.gd（heightAt 公式 + colliders 网格），建模怎么优化它都跟得上。

@export var speed_walk: float = 1.0       # 跟着你时的速度
@export var speed_trot: float = 2.6       # 距离远时小跑追
@export var radius: float = 0.35
@export var body_height: float = 0.9
@export var follow_gap: float = 1.6       # 跟到你身边这个距离就停
@export var leave_gap: float = 4.0        # 你离开这个距离它就开始跟
@export var chase_max: float = 30.0       # 你跑超过这个距离，它先自己逛
@export var turn_speed: float = 5.0
@export var face_offset: float = 0.0
@export var wag_amp: float = 0.055        # 每节尾骨的摆幅（弧度），8 节累积约 25°
@export var wag_speed: float = 9.0

enum St { ROAM, FOLLOW, GREET, AFFECTION }

# 真正的循环片段（首尾姿态一致）；Look / Play_Bow 都是一次性动作，不能循环
const LOOPED := ["Idle", "Walk", "Trot", "Gallop", "Sit_Idle", "Lie_Idle", "Sniff"]
# 亲昵动作池：只放首尾姿态闭合、动作幅度温和的片段。
# - Look 的尾帧头部偏 19.8°、颈部偏 21.3°，播完会停在歪头姿势再被下一个动作拽回来 → 看起来像乱甩头，不用。
# - Play_Bow 只在刚见面（GREET）时来一次，放进循环会变成反复撅屁股，低头抬头也被读成摇头。
# 多写几次 Sit_Idle 就是加权：狗会更多地坐在你旁边。
const AFFECTION_CLIPS := ["Sit_Idle", "Sit_Idle", "Sniff", "Idle"]

var player: Node3D
var ap: AnimationPlayer
var sk: Skeleton3D
var wag: TailWag
var st: int = St.ROAM
var greeted := false
var target := Vector3.ZERO
var timer := 0.0
var check_t := 0.0
var last_pos := Vector3.ZERO

# 摇尾巴：不改动画，直接在动画求值之后把每节尾骨绕世界竖直轴叠一点旋转。
# 轴向是从骨骼静止姿态反推出来的，所以不依赖模型里骨骼的朝向约定。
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

func _ready() -> void:
	# 自动化截图/对比时默认不出现，免得污染建模优化的基线画面。
	# 命令行加 "--nodog" 或 "--shot=..." 时狗直接不生成；想强制保留就加 "--keepdog"。
	var keep := false
	var suppress := false
	for a in OS.get_cmdline_user_args():
		if a == "--keepdog":
			keep = true
		elif a == "--nodog" or a.begins_with("--shot="):
			suppress = true
	if suppress and not keep:
		queue_free()
		return

	ap = find_child("AnimationPlayer", true, false)
	for c in LOOPED:
		_force_loop(c)
	ap.play("Idle")
	sk = find_child("Skeleton3D", true, false)
	if sk != null:
		var tw := TailWag.new()
		tw.setup(sk)
		sk.add_child(tw)
		wag = tw
	# world_root 在父节点 _ready 里才建出 Player，所以这里等它出现
	while player == null:
		await get_tree().process_frame
		player = get_tree().current_scene.get_node_or_null("Player")
	global_position.y = player.ground_height(global_position.x, global_position.z, 1e9)
	last_pos = global_position
	_pick_target()
	print("[dog] ready at %s bounds=%s clip=%s tail_bones=%d" % [
		str(global_position), str(player.get("bounds")), ap.current_animation,
		(wag.bones.size() if wag != null else 0)])

func _force_loop(clip: String) -> void:
	var a := ap.get_animation(clip)
	if a != null and a.loop_mode == Animation.LOOP_NONE:
		a.loop_mode = Animation.LOOP_LINEAR

func _anim_len(clip: String) -> float:
	var a := ap.get_animation(clip)
	return a.length if a != null else 0.0

func _clip_time(clip: String) -> float:
	if clip == "Sit_Idle":
		return randf_range(4.0, 8.0)   # 坐下来就多坐一会儿，别频繁起身
	if LOOPED.has(clip):
		return randf_range(2.5, 5.0)
	return _anim_len(clip) + 0.15

func _random_affection() -> String:
	var pool: Array = AFFECTION_CLIPS.filter(func(c): return c != ap.current_animation)
	if pool.is_empty():
		pool = AFFECTION_CLIPS
	return pool[randi() % pool.size()]

func _process(dt: float) -> void:
	if player == null:
		return
	dt = minf(dt, 0.05)
	_follow_ground(dt)

	var cam: Node3D = player.get("cam")
	var pc: Vector3 = cam.global_position if cam != null else player.global_position
	var d := Vector2(pc.x - global_position.x, pc.z - global_position.z).length()

	match st:
		St.ROAM:
			if d < chase_max:
				_enter(St.FOLLOW, "Trot")
			else:
				_roam(dt)
		St.FOLLOW:
			if d > chase_max:
				_enter(St.ROAM, "Idle")
				_pick_target()
			elif d < follow_gap + 0.5:
				_enter(St.AFFECTION if greeted else St.GREET, "Sit_Idle" if greeted else "Play_Bow")
			else:
				_approach(pc, dt)
		St.GREET:
			_face_player(pc, dt)
			timer -= dt
			if d > leave_gap + 1.5:
				_enter(St.FOLLOW, "Trot")
			elif timer <= 0.0:
				greeted = true
				_enter(St.AFFECTION, _random_affection())
		St.AFFECTION:
			if d > leave_gap:
				greeted = false
				_enter(St.FOLLOW, "Trot")
			else:
				_face_player(pc, dt)
				timer -= dt
				if timer <= 0.0:
					_enter(St.AFFECTION, _random_affection())

	_wag_towards(_wag_target())

func _wag_target() -> float:
	match st:
		St.GREET: return wag_amp * 1.4
		St.AFFECTION: return wag_amp * 1.0
		St.FOLLOW: return wag_amp * 0.5
		_: return wag_amp * 0.2

func _wag_towards(v: float) -> void:
	if wag == null:
		return
	wag.amp = lerpf(wag.amp, v, 0.08)
	wag.speed = wag_speed * (1.25 if st == St.GREET or st == St.AFFECTION else 0.8)

func _enter(s: int, clip: String) -> void:
	st = s
	_play(clip)
	match s:
		St.GREET: timer = maxf(0.8, _anim_len("Play_Bow"))
		St.AFFECTION: timer = _clip_time(clip)
		_: timer = 0.0

func _play(clip: String) -> void:
	if ap.current_animation != clip:
		ap.play(clip, 0.35)
	ap.speed_scale = 1.0

func _pick_target() -> void:
	var b: Rect2 = player.get("bounds")
	var cx := clampf(global_position.x, b.position.x + 2.0, b.end.x - 2.0)
	var cz := clampf(global_position.z, b.position.y + 2.0, b.end.y - 2.0)
	for _i in 8:
		var t := Vector3(randf_range(b.position.x + 2.0, b.end.x - 2.0), 0.0,
			randf_range(b.position.y + 2.0, b.end.y - 2.0))
		if Vector2(t.x - cx, t.z - cz).length() > 4.0:
			target = t
			return
	target = Vector3(cx, 0.0, cz)

func _roam(dt: float) -> void:
	if timer > 0.0:
		timer -= dt
		return
	var to := target - global_position
	to.y = 0.0
	if to.length() < 0.7:
		timer = randf_range(1.5, 5.0)
		_play(["Idle", "Sniff", "Idle"][randi() % 3])
		_pick_target()
		return
	_step_toward(to.normalized(), speed_walk, dt)
	if ap.current_animation == "Idle":
		_play("Walk")

func _approach(pc: Vector3, dt: float) -> void:
	var to := Vector3(pc.x - global_position.x, 0.0, pc.z - global_position.z)
	var dist := to.length()
	if dist < 0.05:
		return
	var trot := dist > 6.0
	_play("Trot" if trot else "Walk")
	_step_toward(to.normalized(), speed_trot if trot else speed_walk, dt)

func _step_toward(dir: Vector3, spd: float, dt: float) -> void:
	var ang := _turn_to(dir, dt)
	if absf(ang) > 0.9:
		return  # 还要转大弯就先原地转，别侧着滑行
	var p := Vector2(global_position.x, global_position.z) + Vector2(dir.x, dir.z) * spd * dt
	p = player.resolve(p, radius, global_position.y, body_height)
	global_position.x = p.x
	global_position.z = p.y
	# 卡住了（撞墙/被地形挡住）就换目标，免得贴着墙抽搐
	check_t += dt
	if check_t > 1.0:
		if global_position.distance_to(last_pos) < 0.25:
			_pick_target()
			timer = randf_range(0.8, 2.0)
		last_pos = global_position
		check_t = 0.0

func _face_player(pc: Vector3, dt: float) -> void:
	var dir := Vector3(pc.x - global_position.x, 0.0, pc.z - global_position.z)
	if dir.length() > 0.05:
		_turn_to(dir.normalized(), dt)

# 返回还需要转多少角度（弧度）
func _turn_to(dir: Vector3, dt: float) -> float:
	var yaw := atan2(-dir.x, -dir.z) + face_offset
	var diff := angle_difference(rotation.y, yaw)
	if absf(diff) > 0.03:
		rotation.y += diff * minf(1.0, dt * turn_speed)
	return diff

func _follow_ground(dt: float) -> void:
	var g: float = player.ground_height(global_position.x, global_position.z, global_position.y + 0.5)
	global_position.y = lerpf(global_position.y, g, minf(1.0, dt * 10.0))
