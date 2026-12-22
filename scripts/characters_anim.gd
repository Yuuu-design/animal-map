extends Node

# Characters: the bundle carries the rig (rest transforms + inverse binds) but no animation tracks,
# so the figures would stay frozen in bind pose. The idle layer ports `breathe()` from
# src/world/characters/anim.js: chest tilt, clavicle lift, weight shift and head drift.
#
# The elderly lady (chr_elder) additionally follows her source sidewalk route (cast.js §7): walk
# 16→27, rest, turn, walk back, rest, turn, with the utility-pole detour. Her gait is an additive
# approximation (thigh/knee swing + bob + arm swing), not the source's planted-feet IK; the other
# actors keep their exported pose plus idle. Full per-frame IK still needs exporter-baked tracks.

const TAU_BREATH := TAU / 4.3

# cast.js §7 / layout.js SPOTS.elderly: A=(3.9,16), B=(3.9,27), v=0.38, stride=0.5
const ELDER_X := 3.9
const ELDER_Z0 := 16.0
const ELDER_LEN := 11.0
const ELDER_V := 0.38
const ELDER_TURN := 2.6
const ELDER_REST := 1.2
const ELDER_STRIDE := 0.5
const ELDER_PERIOD := 2.0 * (ELDER_LEN / ELDER_V + ELDER_TURN + ELDER_REST)
const ELDER_POLE_X := 3.45
const ELDER_POLE_Z := 23.0

var _rigs: Array = []   # [{skel, chest, clavL, clavR, head, spine, hips, phase}]
var _amp := 1.0
var _elder := {}
var _char_dbg := false
var _elder_dbg_next := 0.0

func build(world: Node3D) -> void:
	if OS.has_environment("SAKURA_AMP"):
		_amp = float(OS.get_environment("SAKURA_AMP"))
	_char_dbg = OS.has_environment("SAKURA_CHARDBG")
	for n in world.find_children("*", "Skeleton3D", true, false):
		var skel := n as Skeleton3D
		if skel.get_bone_count() == 0:
			continue
		var rig := {
			"skel": skel,
			"chest": skel.find_bone("chest"),
			"clavL": skel.find_bone("clavL"),
			"clavR": skel.find_bone("clavR"),
			"head": skel.find_bone("head"),
			"spine": skel.find_bone("spine"),
			"hips": skel.find_bone("hips"),
			"rest": {},
			"phase": fmod(float(abs(hash(String(skel.get_parent().name))) % 100000) * 0.0000628, TAU),
		}
		for k in ["chest", "clavL", "clavR", "head", "spine", "hips"]:
			var bi: int = rig[k]
			if bi >= 0:
				rig.rest[k] = skel.get_bone_pose_rotation(bi)
		_rigs.append(rig)
	_build_elder(world)
	if OS.has_environment("SAKURA_DBG"):
		print("[characters] rigs=", _rigs.size(), " elder=", not _elder.is_empty())

func update(t: float) -> void:
	for rig in _rigs:
		var skel: Skeleton3D = rig.skel
		if not skel.is_inside_tree():
			continue
		var ph: float = rig.phase
		var s := sin(t * TAU_BREATH + ph) * _amp
		_tilt(rig, "chest", Vector3(1, 0, 0), -0.012 * s)
		_tilt(rig, "clavL", Vector3(0, 0, 1), 0.012 * s)
		_tilt(rig, "clavR", Vector3(0, 0, 1), -0.012 * s)
		# slow weight shift + head drift, a different period per character
		_tilt(rig, "hips", Vector3(0, 0, 1), 0.008 * sin(t * 0.31 + ph * 1.7))
		_tilt(rig, "spine", Vector3(1, 0, 0), 0.006 * sin(t * 0.27 + ph * 2.3))
		_tilt(rig, "head", Vector3(0, 1, 0), 0.05 * sin(t * 0.19 + ph * 3.1))
	_update_elder(t)

func _tilt(rig: Dictionary, key: String, axis: Vector3, ang: float) -> void:
	var bi: int = rig[key]
	if bi < 0:
		return
	var rest: Quaternion = rig.rest[key]
	var skel: Skeleton3D = rig.skel
	skel.set_bone_pose_rotation(bi, rest * Quaternion(axis, ang))

# ---------------------------------------------------------------- elder walker (cast.js §7)
func _build_elder(world: Node3D) -> void:
	var grp := world.find_child("chr_elder", true, false) as Node3D
	if grp == null:
		return
	var skel := grp.find_child("Skeleton", true, false) as Skeleton3D
	if skel == null:
		return
	var rec := {
		"grp": grp, "skel": skel, "bones": {}, "rest_q": {}, "rest_p": {},
		"y_off": grp.position.y - _street_y(grp.position.z),
	}
	for nm in ["hips", "chest", "spine", "thighL", "thighR", "shinL", "shinR",
			"footL", "footR", "uarmL", "uarmR"]:
		var bi := skel.find_bone(nm)
		rec.bones[nm] = bi
		if bi >= 0:
			rec.rest_q[nm] = skel.get_bone_pose_rotation(bi)
			rec.rest_p[nm] = skel.get_bone_pose_position(bi)
	_elder = rec

func _street_y(z: float) -> float:
	# layout.js heightAt() for the main street (the elder's route is z=16..27, x≈3.9)
	if z <= 0.0:
		return 0.0
	if z < 10.0:
		return 0.028 * z * z / 20.0
	return 0.028 * (z - 5.0)

func _smooth01(u: float) -> float:
	u = clampf(u, 0.0, 1.0)
	return u * u * (3.0 - 2.0 * u)

func _set_limb(skel: Skeleton3D, bones: Dictionary, rest_q: Dictionary, key: String, angle: float) -> void:
	var bi := int(bones.get(key, -1))
	if bi < 0:
		return
	skel.set_bone_pose_rotation(bi, (rest_q[key] as Quaternion) * Quaternion(Vector3.RIGHT, angle))

func _update_elder(t: float) -> void:
	if _elder.is_empty():
		return
	var grp: Node3D = _elder["grp"]
	var skel: Skeleton3D = _elder["skel"]
	if not is_instance_valid(grp) or not is_instance_valid(skel):
		return
	var leg_t: float = ELDER_LEN / ELDER_V
	var c := fposmod(t, ELDER_PERIOD)
	var s := 0.0
	var walking := 0.0
	var turning := 0.0
	var yaw := 0.0
	if c < leg_t:
		s = c * ELDER_V
		walking = 1.0
	elif c < leg_t + ELDER_REST:
		s = ELDER_LEN
	elif c < leg_t + ELDER_REST + ELDER_TURN:
		s = ELDER_LEN
		turning = (c - leg_t - ELDER_REST) / ELDER_TURN
		yaw = PI * _smooth01(turning)
	elif c < 2.0 * leg_t + ELDER_REST + ELDER_TURN:
		s = ELDER_LEN - (c - leg_t - ELDER_REST - ELDER_TURN) * ELDER_V
		walking = 1.0
		yaw = PI
	elif c < 2.0 * leg_t + 2.0 * ELDER_REST + ELDER_TURN:
		s = 0.0
		yaw = PI
	else:
		s = 0.0
		turning = (c - 2.0 * leg_t - 2.0 * ELDER_REST - ELDER_TURN) / ELDER_TURN
		yaw = PI + PI * _smooth01(turning)

	# path A->B plus the source's utility-pole detour around (3.45, 23)
	var z := ELDER_Z0 + s
	var x := ELDER_X
	var dz := z - ELDER_POLE_Z
	x += exp(-(dz * dz) / 1.4) * maxf(0.0, 0.55 - absf(ELDER_X - ELDER_POLE_X))
	var y := _street_y(z) + float(_elder["y_off"])
	grp.position = Vector3(x, y, z)
	grp.rotation.y = yaw

	var dist := 0.0
	if walking > 0.5:
		if c > leg_t + ELDER_REST + ELDER_TURN:
			dist = 2.0 * ELDER_LEN - s
		else:
			dist = s
	var ph := (dist / ELDER_STRIDE) if walking > 0.5 else turning * 2.0
	var amp := 1.0 if walking > 0.5 else (0.3 if turning > 0.0 else 0.0)
	var sw := sin(ph * PI)
	var bob := absf(sw) if walking > 0.5 else 0.0

	var bones: Dictionary = _elder["bones"]
	var rest_q: Dictionary = _elder["rest_q"]
	var rest_p: Dictionary = _elder["rest_p"]
	var hips_i := int(bones.get("hips", -1))
	if hips_i >= 0:
		var bp: Vector3 = rest_p["hips"]
		var xf := 0.018 * sw * (1.0 if walking > 0.5 else (0.3 if turning > 0.0 else 0.0))
		skel.set_bone_pose_position(hips_i, bp + Vector3(xf, 0.012 * bob, 0.0))
		var hy := 0.05 * sw * walking
		var hz := 0.03 * sw * walking
		skel.set_bone_pose_rotation(hips_i,
			skel.get_bone_pose_rotation(hips_i) * Quaternion(Vector3.UP, hy) * Quaternion(Vector3(0, 0, 1), hz))
	var chest_i := int(bones.get("chest", -1))
	if chest_i >= 0:
		skel.set_bone_pose_rotation(chest_i,
			skel.get_bone_pose_rotation(chest_i) * Quaternion(Vector3.UP, -0.05 * sw * walking))

	# Additive gait. The export pose is the source's t=0 stride, so subtract the t=0 target.
	var tL := -0.35 * cos(ph * PI) * amp + 0.35
	var tR := 0.35 * cos(ph * PI) * amp - 0.35
	var kL := 0.55 * maxf(0.0, -sw) * amp
	var kR := 0.55 * maxf(0.0, sw) * amp
	_set_limb(skel, bones, rest_q, "thighL", tL)
	_set_limb(skel, bones, rest_q, "thighR", tR)
	_set_limb(skel, bones, rest_q, "shinL", kL)
	_set_limb(skel, bones, rest_q, "shinR", kR)
	var arm_sw := 0.10 * sw * walking
	_set_limb(skel, bones, rest_q, "uarmL", -arm_sw)
	_set_limb(skel, bones, rest_q, "uarmR", arm_sw)
	if _char_dbg and t >= _elder_dbg_next:
		_elder_dbg_next = t + 1.0
		print("[elder] t=%.1f x=%.2f z=%.2f yaw=%.2f walking=%.0f turning=%.2f ph=%.2f amp=%.2f" % [
			t, x, z, yaw, walking, turning, ph, amp])
