extends CanvasLayer

# HUD, ported from index.html + main.js (the DOM overlay): intro board, location toast, corner clock,
# sound chip, crosshair and the key help line.

const AREAS := [
	{"name": "桜ヶ丘駅 1番線ホーム", "x0": -7.0, "x1": 46.0, "z0": -40.0, "z1": -35.5},
	{"name": "桜ヶ丘駅 2番線ホーム", "x0": -7.0, "x1": 46.0, "z0": -51.0, "z1": -46.0},
	{"name": "桜ヶ丘駅", "x0": -4.0, "x1": 12.0, "z0": -35.5, "z1": -25.0},
	{"name": "桜川線 第一踏切", "x0": -17.0, "x1": -7.0, "z0": -52.0, "z1": -34.0},
	{"name": "駅前広場", "x0": -9.25, "x1": 26.0, "z0": -25.0, "z1": -5.0},
	{"name": "駅前通り", "x0": -95.0, "x1": 95.0, "z0": -5.5, "z1": 1.5},
	{"name": "桜ヶ丘駅前商店街", "x0": -12.0, "x1": 14.0, "z0": 1.5, "z1": 60.0},
	{"name": "桜ヶ丘 住宅街", "x0": -95.0, "x1": 95.0, "z0": 60.0, "z1": 130.0},
	{"name": "河川敷 · 桜川堤", "x0": -130.0, "x1": 130.0, "z0": -120.0, "z1": -84.0},
	{"name": "線路北の住宅街", "x0": -95.0, "x1": 95.0, "z0": -84.0, "z1": -52.0},
	{"name": "桜ヶ丘町", "x0": -999.0, "x1": 999.0, "z0": -999.0, "z1": 999.0},
]
const FALLBACK_AREA := "桜ヶ丘駅前商店街"

var player: Node3D = null
var audio: Node = null

var root: Control
var intro: Control
var clock_label: Label
var mute_button: Button
var quality_button: Button
var toast: PanelContainer
var toast_label: Label
var crosshair: Control
var help: Control
var toast_timer := 0.0
var area_name := ""
var started := false
var _shot_mode := false

func setup(player_ref: Node3D, audio_ref: Node) -> void:
	player = player_ref
	audio = audio_ref
	layer = 90
	_shot_mode = _has_arg("--shot") and not _has_arg("--hud")
	_build()

func _has_arg(p: String) -> bool:
	for a in OS.get_cmdline_user_args():
		if a == p or a.begins_with(p + "="):
			return true
	return false

func _font() -> Font:
	var f := SystemFont.new()
	f.font_names = PackedStringArray(["Microsoft YaHei", "Yu Gothic", "Meiryo", "Noto Sans CJK JP", "SimHei", "sans-serif"])
	f.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	return f

func _label(text: String, size: int, col: Color = Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", _font())
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	return l

func _build() -> void:
	root = Control.new()
	root.name = "HUDRoot"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)
	if _shot_mode:
		root.visible = false
		if _has_arg("--intro"):
			root.visible = true
		else:
			return
	_build_crosshair()
	_build_corner()
	_build_toast()
	_build_help()
	_build_intro()
	# screenshot runs skip the overlay; --hudstart renders the in-game HUD right away
	if _has_arg("--hudstart"):
		_start.call_deferred()

func _build_crosshair() -> void:
	crosshair = Control.new()
	crosshair.name = "Crosshair"
	crosshair.set_anchors_preset(Control.PRESET_FULL_RECT)
	crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crosshair.draw.connect(func():
		var c := crosshair.size * 0.5
		crosshair.draw_circle(c, 1.6, Color(1, 1, 1, 0.75))
		crosshair.draw_circle(c, 3.2, Color(0, 0, 0, 0.25)))
	crosshair.visible = false
	root.add_child(crosshair)

func _build_corner() -> void:
	var box := HBoxContainer.new()
	box.name = "Corner"
	box.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	box.position = Vector2(-16, 0)
	box.offset_left = -300
	box.offset_top = 14
	box.offset_right = -16
	box.offset_bottom = 52
	box.alignment = BoxContainer.ALIGNMENT_END
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 10)
	root.add_child(box)
	clock_label = _label("16:02", 18, Color(1, 1, 1, 0.92))
	box.add_child(clock_label)
	# index.html's top-right <select id="quality">: click to cycle high -> mid -> low
	quality_button = Button.new()
	quality_button.text = _quality_text(_current_quality())
	quality_button.focus_mode = Control.FOCUS_NONE
	quality_button.add_theme_font_override("font", _font())
	quality_button.add_theme_font_size_override("font_size", 15)
	quality_button.pressed.connect(_cycle_quality)
	box.add_child(quality_button)
	mute_button = Button.new()
	mute_button.text = "Sound"
	mute_button.focus_mode = Control.FOCUS_NONE
	mute_button.add_theme_font_override("font", _font())
	mute_button.add_theme_font_size_override("font_size", 15)
	mute_button.pressed.connect(_toggle_mute)
	box.add_child(mute_button)

func _current_quality() -> String:
	if player == null:
		return "high"
	var w := player.get_parent()
	if w == null:
		return "high"
	var q: Variant = w.get("_quality")
	return String(q) if q != null else "high"

func _quality_text(q: String) -> String:
	return "Quality: " + q.capitalize()

func _cycle_quality() -> void:
	if player == null:
		return
	var w := player.get_parent()
	if w == null or not w.has_method("_apply_quality"):
		return
	var order := ["high", "mid", "low"]
	var i := order.find(_current_quality())
	var next: String = order[(i + 1) % order.size()] if i >= 0 else "high"
	w.call("_apply_quality", next)
	if quality_button != null:
		quality_button.text = _quality_text(next)

func _toggle_mute() -> void:
	if audio != null:
		audio.call("set_muted", not bool(audio.call("is_muted")))
		mute_button.text = "Muted" if bool(audio.call("is_muted")) else "Sound"

func _build_toast() -> void:
	toast = PanelContainer.new()
	toast.name = "Toast"
	toast.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	toast.offset_left = -220
	toast.offset_right = 220
	toast.offset_top = -150
	toast.offset_bottom = -100
	toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.16, 0.14, 0.17, 0.86)
	sb.set_corner_radius_all(10)
	sb.content_margin_left = 22
	sb.content_margin_right = 22
	sb.content_margin_top = 10
	sb.content_margin_bottom = 10
	toast.add_theme_stylebox_override("panel", sb)
	toast_label = _label("", 20, Color(1, 1, 1, 0.96))
	toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	toast.add_child(toast_label)
	toast.visible = false
	root.add_child(toast)

func _build_help() -> void:
	help = VBoxContainer.new()
	help.name = "Help"
	help.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	help.offset_left = 18
	help.offset_top = -76
	help.offset_right = 900
	help.offset_bottom = -16
	help.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(help)
	var hint := _label("W A S D  Walk     Mouse  Look     Shift  Run     F  Fly     R  Reset     1–5  Places     M  Sound     H  UI     Esc  Release", 14, Color(1, 1, 1, 0.7))
	help.add_child(hint)

func _build_intro() -> void:
	intro = Control.new()
	intro.name = "Intro"
	intro.set_anchors_preset(Control.PRESET_FULL_RECT)
	intro.mouse_filter = Control.MOUSE_FILTER_STOP
	root.add_child(intro)
	var bg := ColorRect.new()
	bg.color = Color(0.05, 0.045, 0.06, 0.93)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	intro.add_child(bg)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	intro.add_child(center)
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.97, 0.96, 0.94, 1.0)
	sb.set_corner_radius_all(14)
	sb.content_margin_left = 46
	sb.content_margin_right = 46
	sb.content_margin_top = 30
	sb.content_margin_bottom = 26
	panel.add_theme_stylebox_override("panel", sb)
	center.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 6)
	panel.add_child(v)
	var kana := _label("さくらがおか", 20, Color(0.42, 0.40, 0.42))
	kana.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(kana)
	var name_row := HBoxContainer.new()
	name_row.alignment = BoxContainer.ALIGNMENT_CENTER
	name_row.add_theme_constant_override("separation", 14)
	v.add_child(name_row)
	var no := _label("SK\n07", 16, Color(0.86, 0.42, 0.53))
	no.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	name_row.add_child(no)
	var nm := _label("桜ヶ丘", 62, Color(0.10, 0.09, 0.10))
	name_row.add_child(nm)
	var stripe := ColorRect.new()
	stripe.color = Color(0.937, 0.624, 0.745)
	stripe.custom_minimum_size = Vector2(0, 6)
	v.add_child(stripe)
	var ends := HBoxContainer.new()
	ends.add_theme_constant_override("separation", 60)
	ends.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_child(ends)
	ends.add_child(_label("← はなみだい  SK06 · Hanamidai", 14, Color(0.35, 0.33, 0.35)))
	ends.add_child(_label("かすがの →  SK08 · Kasugano", 14, Color(0.35, 0.33, 0.35)))
	var roma := _label("SAKURAGAOKA", 15, Color(0.55, 0.53, 0.55))
	roma.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(roma)
	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0, 14)
	v.add_child(gap)
	var keys := _label("W A S D  Walk      Mouse  Look      Shift  Run      1–5  Places", 14, Color(0.42, 0.40, 0.42))
	keys.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(keys)
	var go := Button.new()
	go.text = "散策をはじめる · Start walking"
	go.focus_mode = Control.FOCUS_NONE
	go.add_theme_font_override("font", _font())
	go.add_theme_font_size_override("font_size", 17)
	go.custom_minimum_size = Vector2(0, 44)
	var gsb := StyleBoxFlat.new()
	gsb.bg_color = Color(0.937, 0.624, 0.745)
	gsb.set_corner_radius_all(8)
	go.add_theme_stylebox_override("normal", gsb)
	go.add_theme_color_override("font_color", Color(0.15, 0.10, 0.12))
	go.pressed.connect(_start)
	v.add_child(go)

func _start() -> void:
	started = true
	if intro != null:
		intro.visible = false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if crosshair != null:
		crosshair.visible = true
	toast_timer = 0.0
	area_name = ""
	_show_toast(FALLBACK_AREA)

func say(n: String) -> void:
	_show_toast(n)

func _show_toast(n: String) -> void:
	if toast == null:
		return
	toast_label.text = n
	toast.visible = true
	toast_timer = 3.8

func _process(dt: float) -> void:
	if player == null or _shot_mode:
		return
	var t: float = 0.0
	var w := player.get_parent()
	if w != null and "sim_time" in w:
		t = float(w.get("sim_time"))
	if clock_label != null:
		var mins := 2 + int(floor(t / 60.0))
		clock_label.text = "16:%02d" % mini(59, mins)
	if crosshair != null:
		crosshair.visible = Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	if toast_timer > 0.0:
		toast_timer -= dt
		if toast_timer <= 0.0 and toast != null:
			toast.visible = false
	if not started:
		return
	var p: Vector3 = player.get("pos")
	var n := ""
	for a in AREAS:
		if p.x >= a.x0 and p.x <= a.x1 and p.z >= a.z0 and p.z <= a.z1:
			n = String(a.name)
			break
	if n != area_name:
		area_name = n
		if n != "":
			_show_toast(n)
	elif toast == null and n != "":
		_show_toast(n)

func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo:
		if e.keycode == KEY_M and audio != null:
			_toggle_mute()
		elif e.keycode == KEY_H and started and root != null:
			# source index.html control: H hides/shows the whole HUD
			root.visible = not root.visible
			get_viewport().set_input_as_handled()
