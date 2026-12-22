# 昼夜：把「太阳方向/颜色/强度 + 环境底色 + 后处理里的雾色雾浓曝光 + toon 材质的半球光 + 家里的灯」打成一组，
# 在 正午 / 黄昏 / 夜晚 / 清晨 四个时段之间平滑过渡。N 键切换，--time=noon|dusk|night|dawn 直接定位（截图用）。
#
# 为什么改 toon 材质的 u_hemi_*：这套渲染把 three.js 的半球环境光烘进 EMISSION（见 shaders/toon.gdshader），
# 只调太阳会让夜景整体发亮、对比度不对，所以半球光必须跟着时段走。
extends Node

const ORDER := ["noon", "dusk", "night", "dawn"]
const NAME_CN := {"noon": "正午", "dusk": "黄昏", "night": "夜晚", "dawn": "清晨"}

var root: Node = null
var sun: DirectionalLight3D = null
var quad_mat: ShaderMaterial = null
var env: Environment = null
var home: Node = null

var hemi_mats: Array = []
var cur := 0
var A := {}
var B := {}
var _hemi_t := 0.0

func setup(p_root: Node) -> void:
	root = p_root
	sun = root.get("sun")
	quad_mat = root.get("quad_mat")
	home = root.get("home")
	env = _find_env(root)
	_collect_hemi(root.get("world"))
	var start := "noon"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--time="):
			start = a.substr(7)
	if not ORDER.has(start):
		start = "noon"
	cur = ORDER.find(start)
	A = _preset(ORDER[cur]).duplicate()
	B = _preset(ORDER[cur]).duplicate()
	_apply(A, 0.0)
	print("[daynight] start=%s hemi_mats=%d" % [ORDER[cur], hemi_mats.size()])

func _find_env(n: Node) -> Environment:
	for c in n.get_children():
		if c is WorldEnvironment:
			return (c as WorldEnvironment).environment
		var e := _find_env(c)
		if e != null:
			return e
	return null

func _collect_hemi(n: Node) -> void:
	if n == null:
		return
	var seen := {}
	_gather(n, seen)

func _gather(n: Node, seen: Dictionary) -> void:
	for c in n.get_children():
		if c is GeometryInstance3D:
			var m = (c as GeometryInstance3D).material_override
			if m is ShaderMaterial:
				var sm := m as ShaderMaterial
				if sm.shader != null and sm.shader.code.contains("u_hemi_intensity") and not seen.has(sm):
					seen[sm] = true
					hemi_mats.append(sm)
		_gather(c, seen)

func _base_azim() -> float:
	var d: Vector3 = root.get("bundle").call("sun_dir")
	return atan2(d.x, d.z)

# 每个时段的一组参数
func _preset(id: String) -> Dictionary:
	var fog0: Color = root.get("bundle").call("fog_color")
	var az := _base_azim()
	match id:
		"noon":
			return {"elev": 46.0, "azim": az, "sc": Color(1.0, 0.98, 0.94), "si": 2.35,
				"bg": fog0, "fog": fog0, "fd": 0.0026, "exp": 1.0, "leak": 1.0,
				"sky": Color(0.663, 0.702, 0.933), "gnd": Color(0.851, 0.776, 0.784), "hi": 1.62,
				"night": 0.0}
		"dusk":
			return {"elev": 9.0, "azim": az + 1.30, "sc": Color(1.0, 0.615, 0.345), "si": 1.45,
				"bg": Color(0.560, 0.400, 0.430), "fog": Color(0.640, 0.440, 0.440), "fd": 0.0034, "exp": 1.04, "leak": 0.85,
				"sky": Color(0.700, 0.595, 0.760), "gnd": Color(0.930, 0.660, 0.560), "hi": 1.24,
				"night": 0.35}
		"night":
			return {"elev": 38.0, "azim": az + 2.60, "sc": Color(0.560, 0.680, 1.0), "si": 0.18,
				"bg": Color(0.042, 0.055, 0.120), "fog": Color(0.080, 0.100, 0.185), "fd": 0.0042, "exp": 0.96, "leak": 0.16,
				"sky": Color(0.105, 0.140, 0.290), "gnd": Color(0.085, 0.095, 0.155), "hi": 0.34,
				"night": 1.0}
		"dawn":
			return {"elev": 16.0, "azim": az - 1.20, "sc": Color(1.0, 0.850, 0.760), "si": 1.10,
				"bg": Color(0.560, 0.600, 0.700), "fog": Color(0.640, 0.660, 0.730), "fd": 0.0031, "exp": 1.02, "leak": 0.55,
				"sky": Color(0.700, 0.760, 0.900), "gnd": Color(0.905, 0.835, 0.845), "hi": 1.40,
				"night": 0.18}
	return {}

func next_time() -> void:
	cur = (cur + 1) % ORDER.size()
	B = _preset(ORDER[cur])
	var h = root.get("hud")
	if h != null and h.has_method("toast"):
		h.call("toast", "时段：" + NAME_CN[ORDER[cur]])

func _input(e: InputEvent) -> void:
	if e is InputEventKey and (e as InputEventKey).pressed and not (e as InputEventKey).echo:
		if (e as InputEventKey).keycode == KEY_N:
			next_time()

func _process(delta: float) -> void:
	if sun == null:
		return
	# 收敛到目标：一旦差值小于阈值就整体吸附到 B 并停手。
	# 否则 Color/float 的渐近插值永远差一点点，"moved" 恒为真，每帧刷 401 个材质的 uniform（掉帧元凶）。
	var k := clampf(delta * 1.6, 0.0, 1.0)
	var maxd := 0.0
	for key in B.keys():
		if A[key] is Color:
			var ca: Color = A[key]
			var cb: Color = B[key]
			maxd = maxf(maxd, absf(ca.r - cb.r) + absf(ca.g - cb.g) + absf(ca.b - cb.b))
			A[key] = ca.lerp(cb, k)
		elif A[key] is float:
			maxd = maxf(maxd, absf(float(A[key]) - float(B[key])))
			A[key] = lerpf(float(A[key]), float(B[key]), k)
	if maxd < 1e-4:
		A = B.duplicate()
		return
	_apply(A, delta)

func _apply(v: Dictionary, delta: float) -> void:
	# 太阳
	var el := float(v.elev)
	var az := float(v.azim)
	var dir := Vector3(sin(az) * cos(deg_to_rad(el)), sin(deg_to_rad(el)), cos(az) * cos(deg_to_rad(el))).normalized()
	sun.look_at_from_position(dir * 260.0, Vector3.ZERO, Vector3.UP)
	sun.light_color = v.sc
	sun.light_energy = float(v.si)
	# 环境底 + 后处理里的雾/曝光
	if env != null:
		env.background_color = v.bg
		env.ambient_light_color = v.bg
	if quad_mat != null:
		quad_mat.set_shader_parameter("u_fog_color", Vector3((v.fog as Color).r, (v.fog as Color).g, (v.fog as Color).b))
		quad_mat.set_shader_parameter("u_fog_density", float(v.fd))
		quad_mat.set_shader_parameter("u_exposure", float(v.exp))
	quad_mat.set_shader_parameter("u_leak", float(v.get("leak", 1.0)))
	# 半球光（10 Hz 足够，501 个材质逐个 set 比较贵）
	_hemi_t += delta
	if _hemi_t > 0.1:
		_hemi_t = 0.0
		var sky: Color = v.sky
		var gnd: Color = v.gnd
		var hi := float(v.hi)
		for m in hemi_mats:
			var sm := m as ShaderMaterial
			sm.set_shader_parameter("u_hemi_sky", Vector3(sky.r, sky.g, sky.b))
			sm.set_shader_parameter("u_hemi_ground", Vector3(gnd.r, gnd.g, gnd.b))
			sm.set_shader_parameter("u_hemi_intensity", hi)
	# 家里的灯
	if home != null and home.has_method("set_night"):
		home.call("set_night", float(v.night))

func time_name() -> String:
	return NAME_CN[ORDER[cur]]
