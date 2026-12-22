extends Node

# Timetable + level-crossing state machine, ported from src/world/trains/schedule.js and the
# services part of src/world/crossing.js. Everything here is a function of the simulation time t,
# exactly like the Three.js original: train position/speed, door slide, and the crossing's
# warning/barrier state. Node references are resolved once by name after the bundle is built.

const BasicShader := preload("res://shaders/basic.gdshader")

const PERIOD := 120.0
const HALF := 18.0          # TRAIN_LEN / 2 (2 cars x 18 m)
const LIMIT := 402.0        # RAIL.xMax - HALF: beyond this the train is hidden
const CX := -12.0           # crossing centre x
const ZONE := 4.0           # crossing half-zone
const LEAD_T := 25.0
const LEAD_D := 260.0
const PRE_DEPART := 8.0
const DOOR_SLIDE := 0.66
const UP_ANGLE := 1.53      # raised arm angle (~88 deg)
const LOWER_DELAY := 3.0
const LOWER_T := 5.0
const RAISE_T := 4.0
const LOD_FAR := 95.0

# crossing light colours (three: M.lensOn / M.lensOff / M.arrowOn / M.arrowOff / M.reactOn / M.reactOff)
const LENS_ON := Color(2.4, 0.2233, 0.1193)
const LENS_OFF := Color(0.3278, 0.0578, 0.0648)
const ARROW_ON := Color(2.1, 1.4571, 0.5507)
const ARROW_OFF := Color(0.1046, 0.0976, 0.1274)
const REACT_ON := Color(2.2, 1.9718, 1.5424)
const REACT_OFF := Color(0.1046, 0.0976, 0.1274)

var CFG := {
	"A": {"dir": -1.0, "z": -41.0, "stop_x": 17.0, "arrive_t": 0.0, "depart_t": 48.0,
		"doors": [2.0, 44.0], "acc": 0.8, "vmax": 25.0, "vc": 20.0, "brake": 0.75},
	"B": {"dir": 1.0, "z": -45.0, "stop_x": 17.0, "arrive_t": 32.0, "depart_t": 76.0,
		"doors": [34.0, 70.0], "acc": 0.8, "vmax": 25.0, "vc": 18.0, "brake": 2.0 * 11.0 / 36.0},
}

var root: Node3D                 # the built world (bundle root)
var time := 0.0
var enabled := true

var train := {}                  # id -> {node, doors_neg, doors_pos, lamps, lod[], far_parts[], far}
var barrier := []                # [{rot, halo, lens}]
var cross := {}                  # halos/cones/lens/arrow/react
var _mat_cache := {}             # MeshInstance3D -> ShaderMaterial (duplicated, switchable)
var _state := {"active": false, "t_on": -1e9, "t_off": -1e9, "d_on": 0.0, "d0": 0.0, "last_t": -1.0e9}
var info := {"active": false, "down": 0.0, "from_west": false, "from_east": false}


# ---------------------------------------------------------------- math helpers
static func _mod(a: float, n: float) -> float:
	return fposmod(a, n)

static func _clamp01(v: float) -> float:
	return clampf(v, 0.0, 1.0)

static func _ease(v: float) -> float:
	v = clampf(v, 0.0, 1.0)
	return v * v * (3.0 - 2.0 * v)

static func _brake_dist(sig: float, vc: float, b: float) -> float:
	var tb := vc / b
	return 0.5 * b * sig * sig if sig <= tb else 0.5 * b * tb * tb + vc * (sig - tb)

static func _brake_speed(sig: float, vc: float, b: float) -> float:
	return minf(vc, b * sig)

static func _acc_dist(tau: float, a: float, vmax: float) -> float:
	var ta := vmax / a
	return 0.5 * a * tau * tau if tau <= ta else 0.5 * a * ta * ta + vmax * (tau - ta)

static func _acc_speed(tau: float, a: float, vmax: float) -> float:
	return minf(vmax, a * tau)

static func doors_at(cfg: Dictionary, tm: float) -> float:
	var o: float = cfg.doors[0]
	var c: float = cfg.doors[1]
	if tm < o or tm > c + 2.2:
		return 0.0
	return _ease((tm - o) / 1.8) * (1.0 - _ease((tm - c) / 2.2))


# ---------------------------------------------------------------- train state (schedule.js stateAt)
func state_at(cfg: Dictionary, t: float) -> Dictionary:
	var tm := _mod(t, PERIOD)
	var dwell := _mod(cfg.depart_t - cfg.arrive_t, PERIOD)
	var ta := _mod(tm - cfg.arrive_t, PERIOD)
	var st := {"x": cfg.stop_x, "v": 0.0, "s": 0.0, "braking": false,
		"phase": "stopped", "visible": true, "doors": 0.0, "stopped": true, "tm": tm}
	if ta <= dwell:
		st.doors = doors_at(cfg, tm)
		return st
	st.stopped = false
	var tau := ta - dwell
	var sig := _mod(cfg.arrive_t - tm, PERIOD)
	var s_dep := _acc_dist(tau, cfg.acc, cfg.vmax)
	var x_dep: float = cfg.stop_x + cfg.dir * s_dep
	var d_arr := _brake_dist(sig, cfg.vc, cfg.brake)
	var x_arr: float = cfg.stop_x - cfg.dir * d_arr
	if absf(x_dep) <= LIMIT:
		st.phase = "departing"
		st.x = x_dep
		st.v = _acc_speed(tau, cfg.acc, cfg.vmax)
		st.s = s_dep
	elif absf(x_arr) <= LIMIT:
		st.phase = "arriving"
		st.x = x_arr
		st.v = _brake_speed(sig, cfg.vc, cfg.brake)
		st.braking = sig <= cfg.vc / cfg.brake
		st.s = -d_arr
	else:
		st.phase = "hidden"
		st.visible = false
		st.x = cfg.dir * 1e4
	st.s += floorf((t - cfg.arrive_t) / PERIOD) * 1000.0
	return st


static func front_x(cfg: Dictionary, st: Dictionary) -> float:
	return (st.x as float) + (cfg.dir as float) * HALF


static func tail_x(cfg: Dictionary, st: Dictionary) -> float:
	return (st.x as float) - (cfg.dir as float) * HALF


# ---------------------------------------------------------------- crossing warning (schedule.js crossingFor)
func crossing_for(cfg: Dictionary, x: float, t: float) -> bool:
	var st := state_at(cfg, t)
	if st.visible:
		var f := front_x(cfg, st)
		var tl := tail_x(cfg, st)
		if maxf(f, tl) >= x - ZONE and minf(f, tl) <= x + ZONE:
			return true
	var edge: float = x - cfg.dir * ZONE
	var before: bool = st.visible and (cfg.dir * (front_x(cfg, st) - edge) < 0.0)
	var horizon := LEAD_T
	if st.stopped:
		var to_depart := _mod(cfg.depart_t - st.tm, PERIOD)
		if to_depart > PRE_DEPART:
			return false
		horizon = to_depart + LEAD_T
	var dt := 0.25
	var k := 1
	while k * dt <= horizon:
		var tt := t + k * dt
		var s2 := state_at(cfg, tt)
		if not s2.visible:
			before = false
			k += 1
			continue
		if s2.stopped:
			if not st.stopped:
				return false
			before = cfg.dir * (front_x(cfg, s2) - edge) < 0.0
			k += 1
			continue
		var b2: bool = cfg.dir * (front_x(cfg, s2) - edge) < 0.0
		if before and not b2:
			if st.stopped:
				return true
			var dist: float = cfg.dir * (edge - front_x(cfg, st))
			return st.visible and dist <= LEAD_D
		before = b2
		k += 1
	return false


func crossing_approach(t: float) -> Dictionary:
	var out := {"any": false, "from_west": false, "from_east": false}
	for id in CFG:
		if crossing_for(CFG[id], CX, t):
			out.any = true
			if (CFG[id].dir as float) > 0.0:
				out.from_west = true
			else:
				out.from_east = true
	return out


func _svc_down(t: float) -> float:
	if _state.active:
		return _state.d_on + (1.0 - _state.d_on) * _ease(_clamp01((t - _state.t_on - LOWER_DELAY) / LOWER_T))
	return _state.d0 * (1.0 - _ease(_clamp01((t - _state.t_off) / RAISE_T)))


func _svc_at(t: float) -> Dictionary:
	var ap := crossing_approach(t)
	var act: bool = ap.any
	if t < _state.last_t - 0.5:
		_state.active = false
		_state.t_off = -1.0e9
		_state.d0 = 0.0
	if act and not _state.active:
		_state.d_on = _svc_down(t)
		_state.active = true
		_state.t_on = t
	elif (not act) and _state.active:
		_state.d0 = _svc_down(t)
		_state.active = false
		_state.t_off = t
	_state.last_t = t
	return {"active": act, "from_west": ap.from_west, "from_east": ap.from_east, "down": _svc_down(t)}


# ---------------------------------------------------------------- setup
func build(world_root: Node3D) -> void:
	root = world_root
	_train("A", _find("train-A"))
	_train("B", _find("train-B"))
	for suffix in ["SW", "NE"]:
		var rot := _find("barrierRot" + suffix)
		if rot == null:
			continue
		barrier.append({"rot": rot, "halo": _find_mesh("armHalo" + suffix), "lens": _find_mesh("armLens" + suffix)})
	var names := ["crossLens0", "crossLens1", "crossArrowE", "crossArrowW", "crossReact"]
	cross.chain = []
	for n in names:
		cross.chain.append(_find_mesh(n))
	cross.halos = [_find_mesh("crossHalo0"), _find_mesh("crossHalo1")]
	cross.cones = [_find_mesh("crossCone0"), _find_mesh("crossCone1")]
	cross.react_halo = _find_mesh("crossReactHalo")
	for mi in cross.chain:
		if mi != null:
			_mat_cache[mi] = _lamp_mat(mi)
	for b in barrier:
		if b.lens != null:
			_mat_cache[b.lens] = _lamp_mat(b.lens)
	# halo/cone meshes keep their exported lamp material; every one of them already owns a distinct
	# material instance (uColor/uStreak differ per phase), so u_on can be animated in place.
	var flex := [cross.halos[0], cross.halos[1], cross.cones[0], cross.cones[1], cross.react_halo]
	for b in barrier:
		flex.append(b.halo)
	for mi in flex:
		var mesh_i := mi as MeshInstance3D
		if mesh_i != null and mesh_i.material_override is ShaderMaterial:
			_mat_cache[mesh_i] = mesh_i.material_override
	print("[rail] trains=%d barriers=%d cross_meshes=%d" % [train.size(), barrier.size(), cross.chain.size()])
	if OS.has_environment("SAKURA_DBG"):
		for i in cross.chain.size():
			var m2: MeshInstance3D = cross.chain[i]
			print("[rail] chain[%d]=%s mat=%s" % [i, "null" if m2 == null else m2.name,
				"-" if m2 == null or m2.material_override == null else m2.material_override.resource_path])
		for i in 2:
			var h: MeshInstance3D = cross.halos[i]
			print("[rail] halo[%d]=%s cached=%s" % [i, "null" if h == null else h.name, str(_mat_cache.has(h))])
		for b in barrier:
			var r: Node3D = b.rot
			print("[rail] barrier %s children=%d rot=%s" % [r.name, r.get_child_count(), str(r.rotation)])
			for c in r.get_children():
				var mi := c as MeshInstance3D
				if mi != null:
					print("    %s aabb=%s gpos=%s" % [mi.name, str(mi.get_aabb()), str(mi.global_position)])
				else:
					print("    %s (%s)" % [c.name, c.get_class()])


func _train(id: String, node: Node) -> void:
	if node == null:
		push_warning("[rail] train " + id + " not found")
		return
	var rec := {"node": node as Node3D, "far": false}
	rec.doors_neg = node.get_node_or_null("doorsNeg") as Node3D
	rec.doors_pos = node.get_node_or_null("doorsPos") as Node3D
	rec.lamps = node.get_node_or_null("train%s-lamps" % id) as Node3D
	rec.lod = []
	for k in ["interior", "iLight", "petal"]:
		var m := node.get_node_or_null("train%s-%s" % [id, k]) as Node3D
		if m != null:
			rec.lod.append(m)
	rec.proxy = node.get_node_or_null("train%s-farInterior" % id) as Node3D
	if rec.proxy != null:
		rec.proxy.visible = false
	train[id] = rec


func _find(nm: String) -> Node:
	if root == null:
		return null
	var q: Array = [root]
	while not q.is_empty():
		var n: Node = q.pop_front()
		if n.name == nm:
			return n
		for c in n.get_children():
			q.append(c)
	return null


func _find_mesh(nm: String) -> MeshInstance3D:
	return _find(nm) as MeshInstance3D


func _dup_mat(mi: MeshInstance3D) -> ShaderMaterial:
	var src := mi.material_override
	if src is ShaderMaterial:
		var cp := (src as ShaderMaterial).duplicate() as ShaderMaterial
		mi.material_override = cp
		return cp
	return null


# The crossing lamps (lens glass, direction arrows, 踏切動作反応灯) switch colour every flash phase,
# so each one gets its own unlit material that we can recolour (three swaps between M.lensOn/Off etc).
func _lamp_mat(mi: MeshInstance3D) -> ShaderMaterial:
	var sh := (BasicShader as Shader).duplicate() as Shader
	sh.code = sh.code.replace("//RENDER_MODE", "render_mode unshaded, cull_back;")
	var m := ShaderMaterial.new()
	m.shader = sh
	m.set_shader_parameter("u_color", LENS_OFF)
	m.set_shader_parameter("u_has_map", false)
	m.set_shader_parameter("u_vertex_color", false)
	m.set_shader_parameter("u_opacity", 1.0)
	mi.material_override = m
	return m


func _set_color(mi: MeshInstance3D, c: Color) -> void:
	var m: ShaderMaterial = _mat_cache.get(mi, null)
	if m != null:
		m.set_shader_parameter("u_color", c)


func _set_on(mi: MeshInstance3D, on: bool) -> void:
	if mi == null:
		return
	var m: ShaderMaterial = _mat_cache.get(mi, null)
	if m != null:
		m.set_shader_parameter("u_on", 1.0 if on else 0.0)


# ---------------------------------------------------------------- per frame
var _prerolled := false
var _dbg_f := 0
var _dbg_once := false

func update(t: float, cam_pos: Vector3) -> void:
	if not enabled:
		return
	time = t
	# The crossing state machine integrates over time (warning start -> 3 s delay -> 5 s lowering),
	# so starting mid-warning would leave the barriers up. Replay the last 40 s once to settle it.
	if not _prerolled:
		_prerolled = true
		var pt := maxf(t - 40.0, 0.0)
		while pt < t:
			_svc_at(pt)
			pt += 0.1
	_update_trains(t, cam_pos)
	_update_crossing(t)
	if OS.has_environment("SAKURA_DBG"):
		_dbg_f += 1
		if _dbg_f == 4:
			for b in barrier:
				var rb: Node3D = b.rot
				for c in rb.get_children():
					if c is MeshInstance3D and (c as MeshInstance3D).mesh != null:
						var bb: AABB = ((c as MeshInstance3D).mesh as Mesh).get_aabb()
						print("[arm] ", c.name, " vis=", (c as MeshInstance3D).is_visible_in_tree(),
							" world=", rb.global_transform * bb)
		if _dbg_f % 2 == 0:
			print("[rail-dbg] t=%.2f active=%s down=%.3f ang=%.3f" % [t, str(info.active), info.down,
				(1.0 - info.down) * UP_ANGLE - info.down * 0.012])


func _update_trains(t: float, cam_pos: Vector3) -> void:
	for id in train:
		var rec: Dictionary = train[id]
		var cfg: Dictionary = CFG[id]
		var st := state_at(cfg, t)
		var node: Node3D = rec.node
		node.visible = st.visible
		if st.visible:
			node.position.x = st.x
			node.position.z = cfg.z
		var d: float = st.doors
		if rec.doors_neg != null:
			rec.doors_neg.position.x = -DOOR_SLIDE * d
		if rec.doors_pos != null:
			rec.doors_pos.position.x = DOOR_SLIDE * d
		if rec.lamps != null:
			rec.lamps.visible = d > 0.01
		# distance LOD: the saloon interior is dropped when the train is far from the camera
		if st.visible:
			var lo := minf(front_x(cfg, st), tail_x(cfg, st))
			var hi := maxf(front_x(cfg, st), tail_x(cfg, st))
			var far: bool = Vector2(cam_pos.x - clampf(cam_pos.x, lo, hi), cam_pos.z - (cfg.z as float)).length() > LOD_FAR
			if far != rec.far:
				rec.far = far
				for m in rec.lod:
					(m as Node3D).visible = not far
				if rec.proxy != null:
					rec.proxy.visible = far


func _update_crossing(t: float) -> void:
	var st := _svc_at(t)
	if OS.has_environment("SAKURA_DBG") and not _dbg_once:
		_dbg_once = true
		var a := state_at(CFG["A"], t)
		var b := state_at(CFG["B"], t)
		print("[rail] t=%.2f A(%s x=%.1f front=%.1f vis=%s stop=%s) B(%s x=%.1f front=%.1f vis=%s stop=%s) act=%s" % [
			t, a.phase, a.x, front_x(CFG["A"], a), str(a.visible), str(a.stopped),
			b.phase, b.x, front_x(CFG["B"], b), str(b.visible), str(b.stopped), str(st.active)])
	info.active = st.active
	info.down = clampf(st.down, 0.0, 1.0)
	info.from_west = st.from_west
	info.from_east = st.from_east
	var ph := int(floorf(t / 0.6)) % 2
	for i in 2:
		var on: bool = st.active and ph == i
		_set_on(cross.halos[i], on)
		_set_on(cross.cones[i], on)
		var lens: MeshInstance3D = cross.chain[i]
		if lens != null:
			_set_color(lens, LENS_ON if on else LENS_OFF)
	var arrow_e: MeshInstance3D = cross.chain[2]
	var arrow_w: MeshInstance3D = cross.chain[3]
	_set_color(arrow_e, ARROW_ON if (st.active and st.from_west) else ARROW_OFF)
	_set_color(arrow_w, ARROW_ON if (st.active and st.from_east) else ARROW_OFF)
	_set_color(cross.chain[4], REACT_ON if st.active else REACT_OFF)
	_set_on(cross.react_halo, st.active)
	# barrier arms: raised at UP_ANGLE, lowered to ~0 with a tiny droop
	var ang: float = (1.0 - info.down) * UP_ANGLE - info.down * 0.012
	var arm_on: bool = st.active and info.down > 0.02 and ph == 0
	for b in barrier:
		var rot: Node3D = b.rot
		rot.rotation = Vector3(0.0, 0.0, ang)
		_set_on(b.halo, arm_on)
		if b.lens != null:
			_set_color(b.lens, LENS_ON if arm_on else LENS_OFF)

# Train slots for the petal gust field (src/world/petals/shaders.js trainWake expects
# uTr = (x, z, signed speed, half length) and uTr2 = (doors 0..1, side +-1, active, 0)).
func petal_slots() -> Array:
	var out := []
	for id in ["A", "B"]:
		var cfg: Dictionary = CFG[id]
		var st := state_at(cfg, time)
		if not st.visible:
			continue
		var side := 1.0 if String(id) == "A" else -1.0
		out.append({"x": float(st.x), "z": float(cfg.z), "v": float(cfg.dir) * float(st.v),
			"half": HALF, "doors": float(st.doors), "side": side})
		if out.size() >= 4:
			break
	return out
