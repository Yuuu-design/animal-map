extends CanvasLayer
## 宠物状态卡：平时不挡画面，靠近宠物或按 Tab 才淡入，几秒没有目标就淡出。
## 同时负责交互提示行（E/G/H/Tab）、抚摸进度条和事件小提示。

var root: Control
var panel: PanelContainer
var name_label: Label
var face_label: Label
var act_label: Label
var rows: Array = []          # [["饱食", Label, ColorRect, ColorRect], ...]
var prompt: Label
var stroke_bg: ColorRect
var stroke_fill: ColorRect
var note: Label
var note_t := 0.0
var target = null
var forced := false
var stroke_p := 0.0
var _alpha := 0.0
var _last_act := ""

const BAR_W := 132.0

func _ready() -> void:
	layer = 92
	root = Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)
	_build_panel()
	_build_prompt()
	_build_note()
	_crosshair()

func _font() -> Font:
	var f := SystemFont.new()
	f.font_names = PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "Yu Gothic UI", "Noto Sans CJK SC", "sans-serif"])
	f.subpixel_positioning = 2
	return f

func _label(text: String, size: int, col: Color = Color(1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", _font())
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_outline_color", Color(0.05, 0.04, 0.06, 0.85))
	l.add_theme_constant_override("outline_size", 4)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l

func _build_panel() -> void:
	panel = PanelContainer.new()
	panel.position = Vector2(28, 28)
	panel.custom_minimum_size = Vector2(262, 0)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.10, 0.09, 0.12, 0.74)
	sb.border_color = Color(1, 1, 1, 0.16)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(10)
	sb.content_margin_left = 13
	sb.content_margin_right = 13
	sb.content_margin_top = 10
	sb.content_margin_bottom = 11
	panel.add_theme_stylebox_override("panel", sb)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.modulate = Color(1, 1, 1, 0)
	root.add_child(panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 5)
	panel.add_child(vb)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 6)
	vb.add_child(head)
	name_label = _label("豆豆", 15)
	head.add_child(name_label)
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head.add_child(sp)
	face_label = _label("◡", 15, Color(1.0, 0.78, 0.86))
	head.add_child(face_label)

	for n in ["饱食", "体力", "好感", "心情"]:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		vb.add_child(row)
		var nl := _label(n, 11, Color(0.85, 0.85, 0.88, 0.9))
		nl.custom_minimum_size = Vector2(30, 0)
		row.add_child(nl)
		var holder := Control.new()
		holder.custom_minimum_size = Vector2(BAR_W, 9)
		holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(holder)
		var bg := ColorRect.new()
		bg.color = Color(1, 1, 1, 0.16)
		bg.size = Vector2(BAR_W, 7)
		bg.position = Vector2(0, 1)
		bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		holder.add_child(bg)
		var fill := ColorRect.new()
		fill.color = Color(0.9, 0.9, 0.9)
		fill.size = Vector2(0, 7)
		fill.position = Vector2(0, 1)
		fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
		holder.add_child(fill)
		rows.append([n, holder, fill])

	act_label = _label("自己逛", 11, Color(0.80, 0.86, 0.95))
	vb.add_child(act_label)

func _build_prompt() -> void:
	prompt = _label("E 抚摸（长按）    G 投喂    H 放玩具    Tab 状态", 13)
	prompt.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	prompt.position = Vector2(-190, -96)
	prompt.custom_minimum_size = Vector2(380, 0)
	prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	prompt.modulate = Color(1, 1, 1, 0)
	root.add_child(prompt)

	stroke_bg = ColorRect.new()
	stroke_bg.color = Color(1, 1, 1, 0.20)
	stroke_bg.position = Vector2(-70, -70)
	stroke_bg.size = Vector2(140, 4)
	stroke_bg.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	stroke_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(stroke_bg)
	stroke_fill = ColorRect.new()
	stroke_fill.color = Color(1.0, 0.62, 0.78)
	stroke_fill.size = Vector2(0, 4)
	stroke_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stroke_bg.add_child(stroke_fill)

func _build_note() -> void:
	note = _label("", 15, Color(1.0, 0.92, 0.72))
	note.set_anchors_preset(Control.PRESET_CENTER_TOP)
	note.position = Vector2(-180, 122)
	note.custom_minimum_size = Vector2(360, 0)
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	note.modulate = Color(1, 1, 1, 0)
	root.add_child(note)

func _crosshair() -> void:
	pass  # 准星由 hud.gd 管，这里不重复画

func toast(text: String) -> void:
	note.text = text
	note_t = 2.4

func set_state(t, is_forced: bool, sp: float) -> void:
	target = t
	forced = is_forced
	stroke_p = sp

func _process(dt: float) -> void:
	var want := 1.0 if (target != null or forced) else 0.0
	_alpha = lerpf(_alpha, want, minf(1.0, dt * 6.0))
	var show := _alpha > 0.02
	panel.visible = show
	if show:
		panel.modulate = Color(1, 1, 1, _alpha)
	var near := target != null
	prompt.modulate = Color(1, 1, 1, _alpha if near else 0.0)
	stroke_bg.visible = near and stroke_p > 0.01
	stroke_fill.size.x = 140.0 * clampf(stroke_p, 0.0, 1.0)

	if target != null and is_instance_valid(target):
		name_label.text = target.display_name
		face_label.text = target.mood_face()
		var act: String = target.action_label()
		if act != _last_act:
			_last_act = act
		act_label.text = act
		var list: Array = target.stat_rows()
		for i in rows.size():
			var r: Array = rows[i]
			var v := float(list[i][1]) / 100.0
			var fill: ColorRect = r[2]
			fill.color = list[i][2]
			fill.size.x = BAR_W * clampf(v, 0.0, 1.0)

	if note_t > 0.0:
		note_t -= dt
		note.modulate = Color(1, 1, 1, clampf(note_t, 0.0, 1.0))
	else:
		note.modulate = Color(1, 1, 1, 0)
