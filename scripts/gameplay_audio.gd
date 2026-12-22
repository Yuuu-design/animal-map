extends Node

# Non-invasive audio director for the Godot-added gameplay layers (pets + walkable house).
# It deliberately does not edit pet.gd / pets.gd / home_w3.gd: it only polls their public state
# through the "pet" group, AnimationPlayer.current_animation, the St enum and the home's
# is_door_open()/is_inside() methods, then asks audio.gd to play the matching WAV.
#
# Sounds are one-shots from audio/ (dogBark0/1, dogWhine, eatCrunch, ballBounce, pawStep, pat,
# shojiOpen/shojiClose) plus two loops managed here (dogSnore for sleeping dogs, roomTone indoors).

const PET_BARK_VOL_DB := -6.0
const PET_WHINE_VOL_DB := -12.0
const PET_EAT_VOL_DB := -9.0
const PET_PAT_VOL_DB := -14.0
const PET_STEP_VOL_DB := -16.0
const PET_BALL_VOL_DB := -6.0
const DOOR_VOL_DB := -8.0
const ROOM_TONE_DB := -18.0
const SILENT_DB := -60.0

var _audio: Node = null
var _cam: Node3D = null
var _dbg := false
var _home: Node = null
var _home_primed := false
var _door_open := false
var _room: AudioStreamPlayer = null
var _rng := RandomNumberGenerator.new()

# instance id -> { st, anim, eat_t, pat_t, move_t, last_pos, snore }
var _pet_rec := {}
var _st_cache := {}

func setup(audio_ref: Node, camera: Node3D) -> void:
	_audio = audio_ref
	_cam = camera
	_rng.seed = 0x7a11
	_dbg = OS.has_environment("SAKURA_AUDIODBG")

func tick(t: float, dt: float) -> void:
	_update_home(dt)
	_update_pets(dt)

# ------------------------------------------------------------------ pets
func _state_map(pet: Node) -> Dictionary:
	var sc: Script = pet.get_script()
	if sc == null:
		return {}
	var sid := sc.get_instance_id()
	if _st_cache.has(sid):
		return _st_cache[sid]
	var cm: Dictionary = sc.get_script_constant_map()
	var raw: Variant = cm.get("St", {})
	var out: Dictionary = raw if typeof(raw) == TYPE_DICTIONARY else {}
	_st_cache[sid] = out
	return out

func _update_pets(dt: float) -> void:
	var tree := get_tree()
	if tree == null:
		return
	var seen := {}
	for pet in tree.get_nodes_in_group("pet"):
		if not is_instance_valid(pet):
			continue
		var id: int = pet.get_instance_id()
		seen[id] = true
		_tick_pet(pet, id, dt)
	for id in _pet_rec.keys():
		if not seen.has(id):
			_cleanup_pet(id)

func _tick_pet(pet: Node, id: int, dt: float) -> void:
	var pos: Vector3 = (pet as Node3D).global_position
	var st: int = int(pet.get("st")) if pet.get("st") != null else -1
	var ap: AnimationPlayer = pet.get("ap") as AnimationPlayer
	var anim: String = ap.current_animation if ap != null else ""
	var smap := _state_map(pet)
	var s_stroke: int = int(smap.get("STROKE", 4))
	var s_eat: int = int(smap.get("EAT", 5))
	var s_play: int = int(smap.get("PLAY", 6))
	var s_sleep: int = int(smap.get("SLEEP", 8))

	var rec: Dictionary = _pet_rec.get(id, {})
	var first := rec.is_empty()
	if first:
		rec = {
			"st": st, "anim": anim, "eat_t": 0.0, "pat_t": 0.0, "move_t": 0.0,
			"last_pos": pos, "snore": null,
		}
		_pet_rec[id] = rec
	var prev_st: int = int(rec.st)
	var prev_anim: String = String(rec.anim)

	# Bark clip: played by greeting and by social "say hello" moments.
	if not first and anim == "Bark" and prev_anim != "Bark":
		var key := "dogBark0" if _rng.randf() < 0.5 else "dogBark1"
		_play(key, pos + Vector3(0.0, 0.55, 0.0), 2.5, PET_BARK_VOL_DB, _rng.randf_range(0.94, 1.06))

	# State entry: being petted gets a soft whine + the first pat; eating restarts the chew clock.
	if not first and st != prev_st:
		if st == s_stroke:
			_play("pat", pos + Vector3(0.0, 0.35, 0.0), 2.0, PET_PAT_VOL_DB, 1.0)
			_play("dogWhine", pos + Vector3(0.0, 0.50, 0.0), 2.0, PET_WHINE_VOL_DB, _rng.randf_range(0.98, 1.05))
			rec.pat_t = 0.28
		elif st == s_eat:
			rec.eat_t = 0.12

	# Continuous chewing while in EAT.
	if st == s_eat:
		rec.eat_t = float(rec.eat_t) - dt
		if float(rec.eat_t) <= 0.0:
			rec.eat_t = 0.34
			_play("eatCrunch", pos + Vector3(0.0, 0.28, 0.0), 2.0, PET_EAT_VOL_DB, _rng.randf_range(0.95, 1.05))
	else:
		rec.eat_t = 0.0

	# Pats keep coming while the player holds the stroke; one soft whine only on entering STROKE.
	if st == s_stroke:
		rec.pat_t = float(rec.pat_t) - dt
		if float(rec.pat_t) <= 0.0:
			rec.pat_t = 0.26
			_play("pat", pos + Vector3(0.0, 0.35, 0.0), 2.0, PET_PAT_VOL_DB, 1.0)

	# Ball-kick moment: the play cycle's Bite clip is the only one that kicks the toy.
	if not first and st == s_play and anim == "Bite" and prev_anim != "Bite":
		var toy: Variant = pet.get("toy")
		var bpos: Vector3 = pos + Vector3(0.0, 0.06, 0.0)
		if toy != null and is_instance_valid(toy):
			bpos = (toy as Node3D).global_position + Vector3(0.0, 0.05, 0.0)
		_play("ballBounce", bpos, 2.5, PET_BALL_VOL_DB, _rng.randf_range(0.96, 1.05))

	# Footsteps while a locomotion clip is moving the dog.
	var step_interval := 0.0
	var step_pitch := 1.0
	if anim == "Walk":
		step_interval = 0.42
	elif anim == "Trot":
		step_interval = 0.28
		step_pitch = 1.10
	elif anim == "Gallop":
		step_interval = 0.18
		step_pitch = 1.22
	if step_interval > 0.0 and not first:
		var moved: float = Vector2(pos.x - (rec.last_pos as Vector3).x, pos.z - (rec.last_pos as Vector3).z).length()
		rec.move_t = maxf(0.0, float(rec.move_t) - dt)
		if moved > 0.008:
			if float(rec.move_t) <= 0.0:
				rec.move_t = step_interval
				_play("pawStep", pos + Vector3(0.0, 0.04, 0.0), 1.6, PET_STEP_VOL_DB, step_pitch * _rng.randf_range(0.94, 1.06))
		else:
			rec.move_t = minf(float(rec.move_t), 0.1)

	# Sleeping loop.
	if st == s_sleep:
		_start_snore(rec, pos)
	else:
		_stop_snore(rec)

	rec.st = st
	rec.anim = anim
	rec.last_pos = pos

func _start_snore(rec: Dictionary, pos: Vector3) -> void:
	var p: Variant = rec.get("snore")
	if p != null and is_instance_valid(p):
		return
	if _audio == null or not bool(_audio.call("has_sound", "dogSnore")):
		return
	var stream: AudioStream = _audio.call("get_loop_stream", "dogSnore") as AudioStream
	if stream == null:
		return
	var player := AudioStreamPlayer3D.new()
	player.stream = stream
	player.unit_size = 1.5
	player.max_db = 0.0
	player.max_distance = 14.0
	player.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	player.volume_db = -17.0
	add_child(player)
	player.global_position = pos + Vector3(0.0, 0.25, 0.0)
	player.play()
	rec.snore = player

func _stop_snore(rec: Dictionary) -> void:
	var p: Variant = rec.get("snore")
	if p != null and is_instance_valid(p):
		(p as AudioStreamPlayer3D).stop()
		(p as AudioStreamPlayer3D).queue_free()
	rec.snore = null

func _cleanup_pet(id: int) -> void:
	var rec: Dictionary = _pet_rec.get(id, {})
	if rec.is_empty():
		return
	_stop_snore(rec)
	_pet_rec.erase(id)

# ------------------------------------------------------------------ house
func _find_home() -> void:
	var cs := get_tree().current_scene if get_tree() != null else null
	if cs == null:
		return
	_home = cs.find_child("HomeW3", true, false)
	if _home == null:
		_home = cs.find_child("Home", true, false)
	if _home == null:
		for n in cs.get_children():
			if n.has_method("is_inside") and n.has_method("is_door_open"):
				_home = n
				break
	_home_primed = false
	if _dbg:
		print("[gameplay_audio] home=", _home)

func _door_pos() -> Vector3:
	if _home == null:
		return Vector3.ZERO
	var a: Variant = _home.get("anchors")
	if typeof(a) == TYPE_DICTIONARY:
		var d: Variant = (a as Dictionary).get("door_out", (a as Dictionary).get("door_in", Vector3.ZERO))
		if typeof(d) == TYPE_VECTOR3:
			return (d as Vector3) + Vector3(0.0, 1.0, 0.0)
	return (_home as Node3D).global_position + Vector3(0.0, 1.2, 0.0)

func _update_home(dt: float) -> void:
	if _home == null or not is_instance_valid(_home):
		_find_home()
	if _home == null:
		return
	var inside := false
	if _cam != null and _home.has_method("is_inside"):
		inside = bool(_home.call("is_inside", _cam.global_position))
	var open := false
	if _home.has_method("is_door_open"):
		open = bool(_home.call("is_door_open"))
	if not _home_primed:
		_home_primed = true
		_door_open = open
		if _dbg:
			print("[gameplay_audio] home primed inside=%s open=%s" % [inside, open])
	elif open != _door_open:
		_door_open = open
		if _dbg:
			print("[gameplay_audio] door ", "open" if open else "close", " inside=", inside)
		_play("shojiOpen" if open else "shojiClose", _door_pos(), 2.6, DOOR_VOL_DB, _rng.randf_range(0.97, 1.03))

	# Quiet indoor bed, fading in only while the camera is inside the house.
	if _room == null:
		if _audio == null or not bool(_audio.call("has_sound", "roomTone")):
			return
		var stream: AudioStream = _audio.call("get_loop_stream", "roomTone") as AudioStream
		if stream == null:
			return
		_room = AudioStreamPlayer.new()
		_room.stream = stream
		_room.volume_db = SILENT_DB
		_room.autoplay = false
		add_child(_room)
		_room.play()
		if _dbg:
			print("[gameplay_audio] room tone player ready")
	var target := ROOM_TONE_DB if inside else SILENT_DB
	_room.volume_db = move_toward(_room.volume_db, target, dt * 24.0)

func _play(id: String, pos: Vector3, unit: float, db: float, pitch: float) -> void:
	if _audio != null:
		_audio.call("play_at", id, pos, unit, db, pitch)
