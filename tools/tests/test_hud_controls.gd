extends SceneTree

# HUD interaction test (source index.html controls):
#   - clicking Quality cycles high -> mid -> low -> high and calls Main._apply_quality
#   - H hides/shows the in-game HUD, but only after the intro has been dismissed
# Run: godot --headless --path . --script res://tools/tests/test_hud_controls.gd

class FakeMain extends Node:
	var _quality := "high"
	var applied: Array = []
	func _apply_quality(lv: String) -> void:
		_quality = lv
		applied.append(lv)

class FakePlayer extends Node3D:
	var pos := Vector3.ZERO

var _fail := 0

func _check(cond: bool, label: String) -> void:
	if cond:
		print("[test:hud] PASS ", label)
	else:
		_fail += 1
		print("[test:hud] FAIL ", label)

func _initialize() -> void:
	_run()

func _run() -> void:
	await process_frame
	var main := FakeMain.new()
	get_root().add_child(main)
	var player := FakePlayer.new()
	main.add_child(player)
	var audio := Node.new()
	main.add_child(audio)
	var hud := CanvasLayer.new()
	hud.set_script(load("res://scripts/hud.gd"))
	main.add_child(hud)
	await process_frame
	hud.call("setup", player, audio)
	var qb: Button = hud.get("quality_button")
	_check(qb != null and qb.text == "Quality: High", "initial quality label")
	if qb == null:
		quit(1)
		return
	hud.call("_cycle_quality")
	_check(main._quality == "mid" and qb.text == "Quality: Mid", "click quality -> mid")
	hud.call("_cycle_quality")
	_check(main._quality == "low" and qb.text == "Quality: Low", "click quality -> low")
	hud.call("_cycle_quality")
	_check(main._quality == "high" and qb.text == "Quality: High", "click quality -> high")
	var root: Control = hud.get("root")
	var ev := InputEventKey.new()
	ev.keycode = KEY_H
	ev.pressed = true
	# Before starting the intro owns the screen: H must not hide it.
	hud.call("_unhandled_input", ev)
	_check(root.visible, "H does not hide the intro")
	hud.set("started", true)
	hud.call("_unhandled_input", ev)
	_check(not root.visible, "H hides the in-game HUD")
	hud.call("_unhandled_input", ev)
	_check(root.visible, "H shows the in-game HUD again")
	print("[test:hud] ", "PASS" if _fail == 0 else "FAIL", " failures=", _fail)
	quit(0 if _fail == 0 else 1)
