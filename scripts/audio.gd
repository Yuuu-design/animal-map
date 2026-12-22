extends Node

# Soundscape, ported from src/core/audio.js (a 1050-line WebAudio synth engine).
#
# The WebAudio engine is a live graph: shared looping noise beds, per-voice panners, an HRTF bus and a
# small look-ahead scheduler. Godot cannot run that graph, so the same synth *recipes* were rendered
# offline to WAV with tools/export_audio.mjs (they are pure JS functions: sample rate in, Float32Array
# out) and are replayed here as AudioStreamPlayer / AudioStreamPlayer3D with a small scheduler that
# reproduces the original trigger logic:
#   * ambient beds    wind + town (non-positional, looping) + random bird / cat calls around the player
#   * crossingBell     bell0/bell1 alternate every ~0.5 s while the crossing is active, positional
#   * trainRun         looping rolling bed per train, pitch/volume follow speed and distance,
#                      rail-joint clicks every JOINT metres (trains.js AXLES pattern)
#   * one-shots        the exact event table from trains.js (announce chime, door open/close, door chime,
#                      departure melody, brake) and konbini.js' door chime
# Speech synthesis for the Japanese platform announcements has no Godot equivalent, so 'announce'
# plays its ピンポンパンポーン chime only (see docs/迁移对照表.md).

const PERIOD := 120.0
const JOINT := 25.0
const WHEEL_R := 0.43
# Source: shopsA/konbini.js `S.world(1.0, FY, ZF)` and shopsA/cafe.js `S.world(1.5, 1.6, -7.5)`
const KONBINI_DOOR := Vector3(-7.4, 0.39, 8.0)
const CAFE_WINDOW := Vector3(12.3, 1.74, 10.0)
# Source: audio.js AXLES [[offset along train (m), buffer, amplitude, rate], ...]
const AXLES := [[0.0, "clkHi", 0.8, 1.0], [2.1, "clkHi", 1.0, 0.97], [5.6, "clkLo", 0.78, 1.02], [7.7, "clkLo", 0.95, 0.98]]

var rail: Node = null
var cam: Node3D = null

var _snd := {}
var _amb := {}
var _trains := {}
var _bell_player: AudioStreamPlayer3D
var _bell_next := 0.0
var _bell_idx := 0
var _bell_vol := 0.0
var _bird_next := 3.0
var _ugu_next := 7.0
var _ugu_has_pos := false
var _ugu_pos := Vector3.ZERO
var _town_next := 6.0
var _cafe_player: AudioStreamPlayer3D
var _gameplay: Node = null
var _pending_clicks: Array = []
var _passers: Array = []
var _spawned := {}                # regression/debug counters: stream name -> one-shot count
var _rng := RandomNumberGenerator.new()
var _muted := false
var _started := false
var _last_t := -1.0
var _prev_mod := -1.0
var _ev_fired := {}
var _konbini_prev := false
var _enabled := true

# trains.js event table (seconds inside the 120 s timetable cycle)
const EVENTS := [
	{"id": "A", "at": 0.8, "snd": "announceChime", "pos": "platA"},
	{"id": "A", "at": 2.0, "snd": "doorOpen", "pos": "doorA"},
	{"id": "A", "at": 36.0, "snd": "departMelody", "pos": "platA"},
	{"id": "A", "at": 40.2, "snd": "announceChime", "pos": "platA"},
	{"id": "A", "at": 42.0, "snd": "doorChime", "pos": "doorA"},
	{"id": "A", "at": 44.0, "snd": "doorClose", "pos": "doorA"},
	{"id": "A", "at": 108.0, "snd": "announceChime", "pos": "platA"},
	{"id": "A", "at": -10.6667, "snd": "trainBrakeA", "pos": "trainA"},
	{"id": "B", "at": 12.0, "snd": "announceChime", "pos": "platB"},
	{"id": "B", "at": 18.9091, "snd": "trainBrakeB", "pos": "trainB"},
	{"id": "B", "at": 32.8, "snd": "announceChime", "pos": "platB"},
	{"id": "B", "at": 34.0, "snd": "doorOpen", "pos": "doorB"},
	{"id": "B", "at": 64.0, "snd": "departMelody", "pos": "platB"},
	{"id": "B", "at": 66.2, "snd": "announceChime", "pos": "platB"},
	{"id": "B", "at": 68.0, "snd": "doorChime", "pos": "doorB"},
	{"id": "B", "at": 70.0, "snd": "doorClose", "pos": "doorB"},
]

func setup(rail_ref: Node, camera: Node3D) -> void:
	rail = rail_ref
	cam = camera
	_rng.seed = 0x5a4b17
	_ugu_next = _rng.randf_range(5.0, 9.0)
	_town_next = _rng.randf_range(4.0, 9.0)
	_enabled = not OS.has_environment("SAKURA_NOSOUND")
	_load_streams()
	_apply_master()
	if not _enabled:
		print("[audio] disabled (SAKURA_NOSOUND)")
		return
	_build_ambience()
	_build_trains()
	_build_bell()
	_build_cafe()
	_build_gameplay_audio()
	_started = true
	print("[audio] ready: %d streams, ambience on" % _snd.size())

func _load_streams() -> void:
	var names := ["doorOpen", "doorClose", "airRel", "bike", "vending", "clkHi", "clkLo", "bell0", "bell1",
		"meow0", "meow1", "meow2", "sp0", "sp1", "sp2", "sp3", "sp4", "sp5",
		"ugu0", "ugu1", "crow0", "crow1", "carPass", "mopedPass",
		"doorChime", "announceChime", "departMelody", "cafeMusic", "wind", "town", "trainRoll",
		"trainBrakeA", "trainBrakeB",
		# new gameplay content (not in the Three.js source): pets + walkable house
		"dogBark0", "dogBark1", "dogWhine", "dogSnore", "eatCrunch", "ballBounce", "pawStep", "pat",
		"shojiOpen", "shojiClose", "roomTone"]
	for n in names:
		var p := "res://audio/%s.wav" % n
		var s: AudioStream = null
		if ResourceLoader.exists(p):
			s = load(p) as AudioStream
		# A freshly added WAV has no .import yet when running from the project (for example while
		# another tool is editing the project). Parse the PCM WAV directly so gameplay never goes
		# silent just because the editor has not reimported it.
		if s == null and FileAccess.file_exists(p):
			s = AudioStreamWAV.load_from_file(p)
		if s != null:
			_snd[n] = s
		else:
			print("[audio] missing ", p)

func _apply_master() -> void:
	if AudioServer.get_bus_effect_count(0) == 0:
		var lim := AudioEffectLimiter.new()
		lim.ceiling_db = -0.6
		lim.threshold_db = -3.0
		AudioServer.add_bus_effect(0, lim)

func set_muted(on: bool) -> void:
	_muted = on
	AudioServer.set_bus_mute(0, on)

func is_muted() -> bool:
	return _muted

# ---------------------------------------------------------------- ambience
func _loop_stream(n: String) -> AudioStream:
	var s = _snd.get(n)
	if s is AudioStreamWAV:
		var w := s as AudioStreamWAV
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_begin = 0
		w.loop_end = int(round(w.get_length() * w.mix_rate))
		return w
	return s

func _build_ambience() -> void:
	for spec in [["wind", -16.0], ["town", -22.0]]:
		if not _snd.has(spec[0]):
			continue
		var p := AudioStreamPlayer.new()
		p.name = "amb-" + String(spec[0])
		p.stream = _loop_stream(String(spec[0]))
		p.volume_db = float(spec[1])
		p.bus = "Master"
		add_child(p)
		p.play()
		_amb[spec[0]] = p

func _spawn_3d(n: String, pos: Vector3, unit: float, db: float, pitch: float = 1.0) -> AudioStreamPlayer3D:
	if not _snd.has(n):
		return null
	var p := AudioStreamPlayer3D.new()
	p.stream = _snd[n]
	p.unit_size = unit
	p.max_db = 3.0
	p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	p.panning_strength = 1.0
	p.volume_db = db
	p.pitch_scale = pitch
	add_child(p)
	p.global_position = pos
	p.play()
	p.finished.connect(func(): p.queue_free())
	_spawned[n] = int(_spawned.get(n, 0)) + 1
	return p

func _build_trains() -> void:
	for id in ["A", "B"]:
		if not _snd.has("trainRoll"):
			continue
		var p := AudioStreamPlayer3D.new()
		p.name = "trainRun-" + String(id)
		p.stream = _loop_stream("trainRoll")
		p.unit_size = 10.0
		p.max_db = 0.0
		p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
		p.panning_strength = 1.0
		p.volume_db = -60.0
		add_child(p)
		p.play()
		_trains[id] = {"p": p, "s": 0.0, "joint": 0.0, "prev_x": 0.0, "has_prev": false}

func _build_bell() -> void:
	if not _snd.has("bell0"):
		return
	_bell_player = AudioStreamPlayer3D.new()
	_bell_player.name = "crossingBell"
	_bell_player.stream = _snd["bell0"]
	_bell_player.unit_size = 6.0
	_bell_player.max_db = 3.0
	_bell_player.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	_bell_player.panning_strength = 1.0
	_bell_player.volume_db = -60.0
	add_child(_bell_player)
	_bell_player.global_position = Vector3(-12.0, 3.4, -43.0)
	_bell_player.play()

# cafe.js: a music-box waltz loop at the café window, positional with a 3 m reference distance
# and a 45 m range (volume 0.35).
func _build_cafe() -> void:
	if not _snd.has("cafeMusic"):
		return
	_cafe_player = AudioStreamPlayer3D.new()
	_cafe_player.name = "cafeMusic"
	_cafe_player.stream = _loop_stream("cafeMusic")
	_cafe_player.unit_size = 3.0
	_cafe_player.max_db = 0.0
	_cafe_player.max_distance = 45.0
	_cafe_player.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	_cafe_player.panning_strength = 1.1
	_cafe_player.volume_db = linear_to_db(0.35)
	add_child(_cafe_player)
	_cafe_player.global_position = CAFE_WINDOW
	_cafe_player.play()

# Gameplay audio director: watches the pet group and the house (both are optional / duck-typed),
# so pet.gd, pets.gd and home_w3.gd do not need to know anything about audio.
func _build_gameplay_audio() -> void:
	_gameplay = Node.new()
	_gameplay.name = "GameplayAudio"
	_gameplay.set_script(load("res://scripts/gameplay_audio.gd"))
	add_child(_gameplay)
	_gameplay.call("setup", self, cam)

# ---------------------------------------------------------------- public audio API for other systems
## One-shot positional sound. `id` is a key from _snd (e.g. "dogBark0", "shojiOpen").
func play_at(id: String, pos: Vector3, unit: float = 3.0, db: float = -6.0, pitch: float = 1.0) -> AudioStreamPlayer3D:
	return _spawn_3d(id, pos, unit, db, pitch)

## One-shot non-positional sound (UI / feedback).
func play_ui(id: String, db: float = -6.0, pitch: float = 1.0) -> AudioStreamPlayer:
	if not _snd.has(id):
		return null
	var p := AudioStreamPlayer.new()
	p.stream = _snd[id]
	p.volume_db = db
	p.pitch_scale = pitch
	add_child(p)
	p.play()
	p.finished.connect(func(): p.queue_free())
	_spawned[id] = int(_spawned.get(id, 0)) + 1
	return p

func has_sound(id: String) -> bool:
	return _snd.has(id)

## A loop-configured copy of the stream (used by gameplay_audio for room tone / snoring).
func get_loop_stream(id: String) -> AudioStream:
	if not _snd.has(id):
		return null
	return _loop_stream(id)

func usage() -> Dictionary:
	return _spawned.duplicate()

func _exit_tree() -> void:
	if OS.has_environment("SAKURA_AUDIOSTATS"):
		print("[audio] usage ", JSON.stringify(_spawned, "", true))

# ---------------------------------------------------------------- per frame
func update(t: float, dt: float) -> void:
	if not _started:
		return
	if _last_t < 0.0 or t < _last_t - 0.5:
		_prev_mod = -1.0
		_ev_fired.clear()
		_pending_clicks.clear()
		_clear_passers()
		for id in _trains:
			(_trains[id] as Dictionary).has_prev = false
	_last_t = t
	_update_trains(t, dt)
	_update_bell(t)
	_update_events(t)
	_update_birds(t, dt)
	_update_town(t, dt)
	_update_konbini()
	_update_pending_clicks(t)
	_update_passers(t)
	if _gameplay != null:
		_gameplay.call("tick", t, dt)

func _update_trains(t: float, dt: float) -> void:
	for id in _trains:
		var rec: Dictionary = _trains[id]
		var cfg: Dictionary = rail.CFG[id]
		var st: Dictionary = rail.call("state_at", cfg, t)
		var p: AudioStreamPlayer3D = rec.p
		if not bool(st.visible):
			p.volume_db = -60.0
			rec.has_prev = false
			continue
		# sound source: nearest point of the train to the listener (trains.js)
		var cx: float = cam.global_position.x
		var x: float = float(st.x)
		var x0 := minf(x - 18.0, x + 18.0)
		var x1 := maxf(x - 18.0, x + 18.0)
		p.global_position = Vector3(clampf(cx, x0, x1), 1.4, float(cfg.z))
		var v: float = float(st.v)
		# rolling bed: louder and brighter with speed (three: gain ~ (v/20)^1.1, filter tracks v)
		var vn: float = clampf(v / 20.0, 0.0, 1.3)
		p.volume_db = linear_to_db(maxf(0.0025, pow(vn, 1.1)) * 2.2) - 6.0
		p.pitch_scale = clampf(0.82 + 0.5 * vn, 0.6, 1.7)
		# rail joints: every JOINT metres the four axle groups (two bogies x two cars) pass the
		# joint in sequence, giving the ガタン・ゴトン cadence (source: AXLES in audio.js).
		if rec.has_prev and dt > 0.0 and v > 0.3:
			rec.joint += absf(x - float(rec.prev_x))
			if rec.joint >= JOINT:
				rec.joint = fmod(rec.joint, JOINT)
				var amp: float = 0.36 * clampf(v / 9.0, 0.25, 1.2) * (1.0 + 0.5 * clampf((v - 10.0) / 10.0, 0.0, 1.0))
				for a in AXLES:
					var g: float = maxf(0.0005, amp * float(a[2]) * _rng.randf_range(0.88, 1.12))
					_pending_clicks.append({
						"at": t + float(a[0]) / v,
						"key": a[1],
						"pos": Vector3(p.global_position.x, 0.6, float(cfg.z)),
						"db": linear_to_db(g),
						"pitch": float(a[3]) * _rng.randf_range(0.97, 1.03),
					})
		rec.prev_x = x
		rec.has_prev = true

func _update_pending_clicks(t: float) -> void:
	for i in range(_pending_clicks.size() - 1, -1, -1):
		var c: Dictionary = _pending_clicks[i]
		if float(c.at) <= t:
			_spawn_3d(String(c.key), c.pos, 6.0, float(c.db), float(c.pitch))
			_pending_clicks.remove_at(i)

func _update_bell(t: float) -> void:
	if _bell_player == null or rail == null:
		return
	var active: bool = bool(rail.info.get("active", false))
	var target := 1.0 if active else 0.0
	_bell_vol += (target - _bell_vol) * minf(1.0, 0.08 * 12.0)
	_bell_player.volume_db = linear_to_db(maxf(0.001, _bell_vol * 0.62))
	if not active or _bell_vol < 0.01:
		_bell_next = t + 0.015
		return
	if t >= _bell_next:
		_bell_player.stream = _snd["bell0"] if (_bell_idx & 1) == 0 else _snd["bell1"]
		_bell_player.pitch_scale = 1.0 + (_rng.randf() - 0.5) * 0.008
		_bell_player.play()
		_bell_idx += 1
		_bell_next = t + 0.5 * (1.0 + (_rng.randf() - 0.5) * 0.008)

func _event_pos(kind: String, id: String) -> Vector3:
	match kind:
		"platA":
			return Vector3(17.0, 2.2 + 1.2, -38.0)
		"platB":
			return Vector3(17.0, 2.2 + 1.2, -48.0)
		"doorA":
			return Vector3(17.0, 2.2, float(rail.CFG["A"].z) + 1.4)
		"doorB":
			return Vector3(17.0, 2.2, float(rail.CFG["B"].z) - 1.4)
		"trainA":
			return _trains["A"].p.global_position
		"trainB":
			return _trains["B"].p.global_position
	return Vector3.ZERO

func _update_events(t: float) -> void:
	var m := fmod(t, PERIOD)
	if m < 0.0:
		m += PERIOD
	var cycle := int(floor(t / PERIOD))
	for e in EVENTS:
		var at: float = e.at
		if at < 0.0:
			at += PERIOD
		var key := "%s:%s:%d" % [e.id, e.snd, int(at * 10.0)]
		var last: int = int(_ev_fired.get(key, -999999))
		var crossed := false
		if _prev_mod < 0.0:
			crossed = false
		elif m >= _prev_mod:
			crossed = at > _prev_mod and at <= m
		else:
			crossed = at > _prev_mod or at <= m
		if crossed and last != cycle:
			_ev_fired[key] = cycle
			var n: String = e.snd
			var unit := 4.0
			var db := 0.0
			match n:
				"announceChime":
					db = -6.0
					unit = 8.0
				"departMelody":
					db = -9.0
					unit = 8.0
				"doorChime":
					db = -7.0
					unit = 4.0
				"doorOpen", "doorClose":
					db = -2.0
					unit = 4.0
				"trainBrakeA", "trainBrakeB":
					db = -4.0
					unit = 12.0
			_spawn_3d(n, _event_pos(String(e.pos), String(e.id)), unit, db)
	_prev_mod = m

func _update_birds(t: float, dt: float) -> void:
	if cam == null:
		return
	_bird_next -= dt
	if _bird_next <= 0.0:
		_bird_next = _rng.randf_range(4.0, 14.0)
		var pool := ["sp0", "sp1", "sp2", "sp3", "sp4", "sp5", "meow0", "meow1", "meow2"]
		var n: String = pool[_rng.randi() % pool.size()]
		var ang := _rng.randf() * TAU
		var r := _rng.randf_range(8.0, 34.0)
		var pos := cam.global_position + Vector3(cos(ang) * r, _rng.randf_range(1.5, 6.0), sin(ang) * r)
		_spawn_3d(n, pos, 3.0, -6.0, _rng.randf_range(0.93, 1.08))
	# audio.js buildBirds: occasional ホーホケキョ from 26-58 m away, sometimes repeated
	_ugu_next -= dt
	if _ugu_next <= 0.0:
		var again: bool = _ugu_has_pos and _rng.randf() < 0.4
		var upos := _ugu_pos
		if not again:
			var uang := _rng.randf() * TAU
			var ur := _rng.randf_range(26.0, 58.0)
			upos = cam.global_position + Vector3(cos(uang) * ur, _rng.randf_range(4.0, 11.0), sin(uang) * ur)
		_ugu_pos = upos
		_ugu_has_pos = true
		var ukey := "ugu0" if _rng.randf() < 0.65 else "ugu1"
		_spawn_3d(ukey, upos, 7.0, linear_to_db(_rng.randf_range(0.32, 0.42)), _rng.randf_range(0.97, 1.03))
		if again:
			_ugu_next = _rng.randf_range(24.0, 50.0)
		elif _rng.randf() < 0.45:
			_ugu_next = _rng.randf_range(6.0, 9.0)
		else:
			_ugu_next = _rng.randf_range(24.0, 50.0)

# audio.js buildTown/townEvent: background low hum is in town.wav; these are the sparse far events.
func _update_town(t: float, dt: float) -> void:
	_town_next -= dt
	if _town_next > 0.0 or cam == null:
		return
	_town_next = _rng.randf_range(9.0, 24.0)
	var r := _rng.randf()
	if r < 0.42:
		_spawn_pass(false)
	elif r < 0.56:
		_spawn_pass(true)
	elif r < 0.86:
		var az := _rng.randf() * TAU
		var dist := _rng.randf_range(60.0, 120.0)
		var pos := cam.global_position + Vector3(cos(az) * dist, _rng.randf_range(10.0, 25.0), sin(az) * dist)
		_spawn_3d("crow0" if _rng.randf() < 0.6 else "crow1", pos, 12.0, linear_to_db(0.45), _rng.randf_range(0.95, 1.05))
	else:
		var az2 := _rng.randf() * TAU
		var dist2 := _rng.randf_range(25.0, 45.0)
		var pos2 := cam.global_position + Vector3(cos(az2) * dist2, 1.1, sin(az2) * dist2)
		_spawn_3d("bike", pos2, 3.0, linear_to_db(0.22), _rng.randf_range(0.96, 1.04))

# A far vehicle passing the listener on a straight line (audio.js passBy).
func _spawn_pass(moped: bool) -> void:
	var key: String = "mopedPass" if moped else "carPass"
	if cam == null or not _snd.has(key):
		return
	var az := _rng.randf() * TAU
	var dx := cos(az)
	var dz := sin(az)
	var off := _rng.randf_range(40.0, 75.0)
	var half := _rng.randf_range(45.0, 70.0)
	var c := cam.global_position
	var center := Vector3(c.x - dz * off, 1.0, c.z + dx * off)
	var a := center - Vector3(dx * half, 0.0, dz * half)
	var b := center + Vector3(dx * half, 0.0, dz * half)
	var p := AudioStreamPlayer3D.new()
	p.stream = _snd[key]
	p.unit_size = 10.0
	p.max_db = 3.0
	p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	p.panning_strength = 1.0
	p.volume_db = linear_to_db(0.22 if moped else 0.4)
	add_child(p)
	p.global_position = a
	p.play()
	# The pass-by buffer is 7 s long and already carries the 1.2 s fade in/out envelope.
	_passers.append({"p": p, "a": a, "b": b, "t0": _last_t, "dur": 7.0})

func _update_passers(t: float) -> void:
	for i in range(_passers.size() - 1, -1, -1):
		var rec: Dictionary = _passers[i]
		var p: AudioStreamPlayer3D = rec.p
		if not is_instance_valid(p):
			_passers.remove_at(i)
			continue
		var u := clampf((t - float(rec.t0)) / float(rec.dur), 0.0, 1.0)
		p.global_position = (rec.a as Vector3).lerp(rec.b, u)
		if u >= 1.0:
			p.stop()
			p.queue_free()
			_passers.remove_at(i)

func _clear_passers() -> void:
	for rec in _passers:
		var p: AudioStreamPlayer3D = rec.p
		if is_instance_valid(p):
			p.stop()
			p.queue_free()
	_passers.clear()

# konbini.js: the automatic door chirps when the player enters its 2.7 m trigger radius.
func _update_konbini() -> void:
	if cam == null:
		return
	var p := cam.global_position
	var target: bool = p.distance_to(KONBINI_DOOR) < 2.7 and absf(p.y - KONBINI_DOOR.y) < 2.5
	if target and not _konbini_prev:
		door_chime_at(KONBINI_DOOR)
	_konbini_prev = target

func door_chime_at(pos: Vector3, db: float = -13.9) -> void:
	_spawn_3d("doorChime", pos, 4.0, db)

func stats() -> Dictionary:
	return {"streams": _snd.size(), "trains": _trains.size(), "bell": _bell_player != null,
		"muted": _muted, "enabled": _enabled}
