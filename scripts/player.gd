extends Node3D

# 1:1 port of src/core/player.js + src/core/physics.js (+ layout.heightAt).
# Feet position, circle-in-XZ vs oriented boxes/cylinders/walk boxes/ramps, steps, fly mode.

const DEG := PI / 180.0
const STEP_HEIGHT := 0.45
const EYE := 1.52
const RADIUS := 0.3
const HEIGHT := 1.7
const WALK := 3.1
const RUN := 6.4
const GRAVITY := 12.0
const JUMP_V := 4.2

enum Kind { BOX, CYL, WALK, RAMP }

var cam: Camera3D
var pos := Vector3.ZERO          # feet
var vel := Vector3.ZERO
var vy := 0.0
var yaw := 0.0
var pitch := 0.0
var fly := false
var enabled := true
var on_ground := true
var bob := 0.0
var smooth_y := 0.0
var has_smooth := false
var look := Vector2.ZERO
var bounds := Rect2()

var items: Array = []
var grid: Dictionary = {}
var cell := 8.0
# 运行时追加的碰撞：家(home.gd)的墙/地板/台阶走 add_collider 进格子；
# 门板这种要开关的走 add_extra，不进格子、逐帧线性查（数量个位数，代价可忽略）。
var extra: Array = []

var world: Node3D
var bundle: SakuraBundle
var rail = null              # rail.gd: gives the two moving train boxes every frame
var _dbg_t := 0.0

func setup(w: Node3D, b: SakuraBundle) -> void:
	world = w
	bundle = b
	bounds = Rect2(float(b.json.meta.play.x0), float(b.json.meta.play.z0),
		float(b.json.meta.play.x1) - float(b.json.meta.play.x0),
		float(b.json.meta.play.z1) - float(b.json.meta.play.z0))
	cam = Camera3D.new()
	cam.fov = float(b.json.meta.camera.fov)
	cam.near = float(b.json.meta.camera.near)
	cam.far = float(b.json.meta.camera.far)
	cam.rotation_order = EULER_ORDER_YXZ
	cam.current = true
	cam.cull_mask = 0xFFFFF  # layer 2 holds three's noOutline objects, they must still render
	add_child(cam)
	_load_colliders()

func _load_colliders() -> void:
	var t0 := Time.get_ticks_msec()
	for c in bundle.json.colliders:
		var it: Dictionary = c
		var d := {
			"kind": _kind_of(String(it.type)),
			"cx": float(it.get("cx", 0.0)), "cz": float(it.get("cz", 0.0)),
			"y0": float(it.get("y0", -50.0)), "y1": float(it.get("y1", 200.0)),
			"hw": float(it.get("hw", 0.0)), "hd": float(it.get("hd", 0.0)),
			"c": float(it.get("c", 1.0)), "s": float(it.get("s", 0.0)),
			"r": float(it.get("r", 0.0)), "top": float(it.get("top", 0.0)),
			"ya": float(it.get("yA", 0.0)), "yb": float(it.get("yB", 0.0)),
		}
		items.append(d)
		_grid_insert(d)
	print("[player] %d colliders in %d ms" % [items.size(), Time.get_ticks_msec() - t0])

# 把一个碰撞条目按格子范围塞进 grid（家、运行时新增的墙体都走这里）
func _grid_insert(d: Dictionary) -> void:
	var rad: float = d.r if int(d.kind) == Kind.CYL else sqrt(d.hw * d.hw + d.hd * d.hd)
	var x0 := int(floor((d.cx - rad) / cell))
	var x1 := int(floor((d.cx + rad) / cell))
	var z0 := int(floor((d.cz - rad) / cell))
	var z1 := int(floor((d.cz + rad) / cell))
	for ix in range(x0, x1 + 1):
		for iz in range(z0, z1 + 1):
			var k := "%d,%d" % [ix, iz]
			if not grid.has(k):
				grid[k] = []
			(grid[k] as Array).append(d)

# ---- 对外：把某块矩形里的碰撞条目整体摘掉，再按剩下的重建格子
# 用途：主街西侧 W3 那栋民宅在导出数据里是"整栋一个实体盒"，要进屋就得先把它换掉，
# 换成 home_w3.gd 自己的四面墙 + 家具，否则玩家会被实体盒直接顶出去。
func remove_colliders_in(min_x: float, min_z: float, max_x: float, max_z: float) -> int:
	var keep: Array = []
	var n := 0
	for d in items:
		var cx := float(d["cx"])
		var cz := float(d["cz"])
		if cx > min_x and cx < max_x and cz > min_z and cz < max_z:
			n += 1
		else:
			keep.append(d)
	if n == 0:
		return 0
	items = keep
	grid.clear()
	for d in items:
		_grid_insert(d)
	return n

# ---- 对外：家的墙体 / 楼板 / 台阶
func add_collider(d: Dictionary) -> void:
	items.append(d)
	_grid_insert(d)

func add_box(cx: float, cz: float, hw: float, hd: float, y0: float, y1: float, rot := 0.0) -> void:
	add_collider({"kind": Kind.BOX, "cx": cx, "cz": cz, "hw": hw, "hd": hd,
		"y0": y0, "y1": y1, "c": cos(rot), "s": sin(rot), "r": 0.0, "top": y1, "ya": y0, "yb": y1})

func add_walk(cx: float, cz: float, hw: float, hd: float, top: float, rot := 0.0, y0 := -50.0) -> void:
	add_collider({"kind": Kind.WALK, "cx": cx, "cz": cz, "hw": hw, "hd": hd,
		"y0": y0, "y1": top, "c": cos(rot), "s": sin(rot), "r": 0.0, "top": top, "ya": y0, "yb": top})

func add_ramp(cx: float, cz: float, hw: float, hd: float, ya: float, yb: float, rot := 0.0) -> void:
	add_collider({"kind": Kind.RAMP, "cx": cx, "cz": cz, "hw": hw, "hd": hd,
		"y0": minf(ya, yb), "y1": maxf(ya, yb), "c": cos(rot), "s": sin(rot), "r": 0.0,
		"top": maxf(ya, yb), "ya": ya, "yb": yb})

# ---- 可开关的门板：不进格子，逐帧线性查
func add_extra(d: Dictionary) -> Dictionary:
	extra.append(d)
	return d

func del_extra(d: Dictionary) -> void:
	extra.erase(d)

func _kind_of(t: String) -> int:
	match t:
		"box": return Kind.BOX
		"cyl": return Kind.CYL
		"walk": return Kind.WALK
		"ramp": return Kind.RAMP
	return Kind.BOX

# ---------------------------------------------------------------- terrain
static func sstep(a: float, b: float, x: float) -> float:
	var t: float = clampf((x - a) / (b - a), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)

func height_at(x: float, z: float) -> float:
	var h: float
	if z <= 0.0:
		h = 0.0
	elif z < 10.0:
		h = 0.028 * z * z / 20.0
	else:
		h = 0.028 * (z - 5.0)
	if z < -33.0 and z > -53.0:
		var inner := sstep(-33.0, -34.0, z) * sstep(-53.0, -52.0, z)
		var hc: float = lerpf(0.0, -0.30, inner)
		var dx := absf(x - -12.0)
		if dx < 2.75 + 1.5:
			var wx := 1.0 - sstep(2.75, 4.25, dx)
			var along := sstep(-35.4, -38.4, z) * sstep(-50.6, -47.6, z)
			hc = lerpf(hc, lerpf(0.0, 0.15, along), wx)
		h = hc
	if z < -84.0:
		if z >= -91.5:
			h = 3.2 * sstep(-84.0, -91.5, z)
		elif z >= -94.5:
			h = 3.2
		elif z >= -99.0:
			h = lerpf(3.2, 0.2, sstep(-94.5, -99.0, z))
		elif z >= -101.0:
			h = lerpf(0.2, -1.2, sstep(-99.0, -101.0, z))
		elif z >= -116.0:
			h = -1.2
		elif z >= -119.0:
			h = lerpf(-1.2, 0.6, sstep(-116.0, -119.0, z))
		else:
			h = 0.6 + 0.02 * (-119.0 - z)
	return h

# ---------------------------------------------------------------- queries
func _near(x: float, z: float, r: float) -> Array:
	var out: Array = []
	var x0 := int(floor((x - r) / cell))
	var x1 := int(floor((x + r) / cell))
	var z0 := int(floor((z - r) / cell))
	var z1 := int(floor((z + r) / cell))
	for ix in range(x0, x1 + 1):
		for iz in range(z0, z1 + 1):
			var k := "%d,%d" % [ix, iz]
			if grid.has(k):
				for it in grid[k]:
					if not out.has(it):
						out.append(it)
	for it in extra:
		var dx: float = float(it.cx) - x
		var dz: float = float(it.cz) - z
		if absf(dx) <= r + float(it.hw) and absf(dz) <= r + float(it.hd):
			out.append(it)
	return out

func _local(it: Dictionary, x: float, z: float) -> Vector2:
	var dx: float = x - it.cx
	var dz: float = z - it.cz
	return Vector2(dx * it.c - dz * it.s, dx * it.s + dz * it.c)

# The source gives every visible train one moving box (trains.js: addDynamic — w TRAIN_LEN+0.4,
# d 2.86, y 0.2..4.2). Those are not in the baked static collider list, so they are rebuilt here
# every frame from rail.state_at: the player walks into the car and stops, the doors stay painted on.
func _train_boxes() -> Array:
	var out: Array = []
	if rail == null:
		return out
	for id in ["A", "B"]:
		var cfg: Dictionary = rail.CFG[id]
		var st: Dictionary = rail.state_at(cfg, rail.time)
		if not bool(st.get("visible", false)):
			continue
		out.append({
			"kind": Kind.BOX,
			"cx": float(st.x), "cz": float(cfg.z),
			"y0": 0.2, "y1": 4.2,
			"hw": 18.2, "hd": 1.43, "c": 1.0, "s": 0.0, "r": 0.0, "top": 0.0, "ya": 0.0, "yb": 0.0,
		})
	return out

func ground_height(x: float, z: float, feet_y: float = 1e9) -> float:
	var g := height_at(x, z)
	for it in _near(x, z, 0.01):
		var kind: int = it.kind
		if kind != Kind.WALK and kind != Kind.RAMP:
			continue
		var l := _local(it, x, z)
		if absf(l.x) > it.hw or absf(l.y) > it.hd:
			continue
		var top: float
		if kind == Kind.WALK:
			top = it.top
		else:
			top = it.ya + (it.yb - it.ya) * (l.y / (2.0 * it.hd) + 0.5)
		if top <= feet_y + STEP_HEIGHT and top > g:
			g = top
	return g

func resolve(p: Vector2, r: float, feet_y: float, height: float) -> Vector2:
	for _iter in 3:
		var moved := false
		var near := _near(p.x, p.y, r + 0.5)
		near.append_array(_train_boxes())
		for it in near:
			var kind: int = it.kind
			if kind == Kind.BOX:
				if feet_y + STEP_HEIGHT >= it.y1 or feet_y + height <= it.y0:
					continue
			elif kind == Kind.CYL:
				if feet_y + STEP_HEIGHT >= it.y1 or feet_y + height <= it.y0:
					continue
			elif kind == Kind.WALK:
				if it.top <= feet_y + STEP_HEIGHT or feet_y + height <= it.y0:
					continue
			elif kind == Kind.RAMP:
				var l0 := _local(it, p.x, p.y)
				var lz0: float = clampf(l0.y, -it.hd, it.hd)
				var top0: float = it.ya + (it.yb - it.ya) * (lz0 / (2.0 * it.hd) + 0.5)
				if top0 <= feet_y + STEP_HEIGHT:
					continue
			if kind == Kind.CYL:
				var dx: float = p.x - it.cx
				var dz: float = p.y - it.cz
				var dd := sqrt(dx * dx + dz * dz)
				var m: float = r + it.r
				if dd < m:
					var k: float = (m - dd) / dd if dd > 1e-6 else 0.0
					p.x += dx * k
					p.y += dz * k
					if dd <= 1e-6:
						p.x += m
					moved = true
				continue
			var l := _local(it, p.x, p.y)
			var qx: float = clampf(l.x, -it.hw, it.hw)
			var qz: float = clampf(l.y, -it.hd, it.hd)
			var ddx: float = l.x - qx
			var ddz: float = l.y - qz
			var d := sqrt(ddx * ddx + ddz * ddz)
			var nx: float
			var nz: float
			var pen: float
			if d > 1e-6:
				if d >= r:
					continue
				nx = ddx / d
				nz = ddz / d
				pen = r - d
			else:
				var ex: float = it.hw - absf(l.x)
				var ez: float = it.hd - absf(l.y)
				if ex < ez:
					nx = signf(l.x) if signf(l.x) != 0.0 else 1.0
					nz = 0.0
					pen = ex + r
				else:
					nx = 0.0
					nz = signf(l.y) if signf(l.y) != 0.0 else 1.0
					pen = ez + r
			var wx: float = nx * it.c + nz * it.s
			var wz: float = -nx * it.s + nz * it.c
			p.x += wx * pen
			p.y += wz * pen
			moved = true
		if not moved:
			break
	return p

# ---------------------------------------------------------------- pose / camera
func set_pose(x: float, z: float, yaw_deg: float = 0.0, pitch_deg: float = 0.0, y = null) -> void:
	pos = Vector3(x, 0.0, z)
	if y != null:
		pos.y = float(y) - EYE
		fly = true
	else:
		pos.y = ground_height(x, z, 1e9)
	yaw = yaw_deg * DEG
	pitch = pitch_deg * DEG
	vy = 0.0
	has_smooth = false
	_apply_camera(0.0)

func _apply_camera(dt: float) -> void:
	var sp := Vector2(vel.x, vel.z).length()
	if on_ground and sp > 0.3:
		bob += dt * sp * 2.1
	else:
		bob *= 0.9
	var bob_y := 0.0 if fly else sin(bob * 2.0) * 0.022 * minf(1.0, sp / 3.0)
	var eye_y := pos.y + EYE
	if not has_smooth or fly:
		smooth_y = eye_y
		has_smooth = true
	else:
		smooth_y += (eye_y - smooth_y) * minf(1.0, dt * 14.0)
	if absf(smooth_y - eye_y) > 1.2:
		smooth_y = eye_y
	cam.position = Vector3(pos.x, smooth_y + bob_y, pos.z)
	cam.rotation = Vector3(pitch, yaw, sin(bob) * 0.0025 * minf(1.0, sp / 3.0))

# ---------------------------------------------------------------- input
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		look.x += event.relative.x
		look.y += event.relative.y
	elif event is InputEventMouseButton and event.pressed:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_ESCAPE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			KEY_F:
				fly = not fly
			KEY_R:
				var h: Dictionary = bundle.json.meta.hero
				set_pose(float(h.x), float(h.z), float(h.yaw), float(h.pitch))
			KEY_1: set_pose(1.6, 34.0, 4.0, 2.0)
			KEY_2: set_pose(9.5, -9.0, 12.0, 6.0)
			KEY_3: set_pose(20.0, -37.6, 95.0, 0.0)
			KEY_4: set_pose(-12.8, -31.5, -8.0, 3.0)
			KEY_5: set_pose(-20.0, -92.8, 160.0, -2.0)

func _process(dt: float) -> void:
	dt = minf(dt, 0.05)
	var sens := 0.0022
	yaw -= look.x * sens
	pitch -= look.y * sens
	look = Vector2.ZERO
	pitch = clampf(pitch, -85.0 * DEG, 85.0 * DEG)

	var f := 0.0
	var s := 0.0
	var u := 0.0
	if enabled and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): f += 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): f -= 1.0
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): s -= 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): s += 1.0
		if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_SPACE): u += 1.0
		if Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_CTRL): u -= 1.0
		if fly and Input.is_key_pressed(KEY_SPACE) and on_ground_key():
			pass
	var running := Input.is_key_pressed(KEY_SHIFT)
	var speed := (RUN if running else WALK) * (2.6 if fly else 1.0)
	var fx := -sin(yaw)
	var fz := -cos(yaw)
	var rx := cos(yaw)
	var rz := -sin(yaw)
	var mx := fx * f + rx * s
	var mz := fz * f + rz * s
	var ml := sqrt(mx * mx + mz * mz)
	if ml > 1.0:
		mx /= ml
		mz /= ml
	var tx := mx * speed
	var tz := mz * speed
	var acc := 10.0 if (on_ground or fly) else 2.5
	vel.x += (tx - vel.x) * minf(1.0, acc * dt)
	vel.z += (tz - vel.z) * minf(1.0, acc * dt)

	if fly:
		pos.x += vel.x * dt
		pos.z += vel.z * dt
		pos.y += u * speed * dt
		on_ground = false
	else:
		if Input.is_key_pressed(KEY_SPACE) and on_ground:
			vy = JUMP_V
			on_ground = false
		var dist := sqrt(vel.x * vel.x + vel.z * vel.z) * dt
		var n: int = maxi(1, int(ceil(dist / 0.12)))
		var p := Vector2(pos.x, pos.z)
		for _i in n:
			var ox := p.x
			var oz := p.y
			p.x += vel.x * dt / n
			p.y += vel.z * dt / n
			p = resolve(p, RADIUS, pos.y, HEIGHT)
			var g := ground_height(p.x, p.y, pos.y)
			if g - pos.y > STEP_HEIGHT:
				p.x = ox
				p.y = oz
		p.x = clampf(p.x, bounds.position.x, bounds.position.x + bounds.size.x)
		p.y = clampf(p.y, bounds.position.y, bounds.position.y + bounds.size.y)
		pos.x = p.x
		pos.z = p.y
		var g2 := ground_height(pos.x, pos.z, pos.y)
		vy -= GRAVITY * dt
		pos.y += vy * dt
		if pos.y <= g2:
			pos.y = g2
			vy = 0.0
			on_ground = true
		elif pos.y - g2 < 0.06 and vy <= 0.0:
			pos.y = g2
			vy = 0.0
			on_ground = true
		else:
			on_ground = false
	_apply_camera(dt)
	if OS.has_environment("SAKURA_TRAINDBG"):
		_dbg_t += dt
		if _dbg_t >= 1.0:
			_dbg_t = 0.0
			var boxes := _train_boxes()
			print("[trainbox] boxes=%d pos=(%.2f, %.2f, %.2f)" % [boxes.size(), pos.x, pos.y, pos.z])
			for b in boxes:
				print("   cx=%.2f cz=%.2f hw=%.1f hd=%.2f" % [b.cx, b.cz, b.hw, b.hd])

func on_ground_key() -> bool:
	return on_ground
