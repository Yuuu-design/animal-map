extends SceneTree

# Headless unit test for the non-invasive gameplay audio director.
# Run: godot --headless --path . --script res://tools/tests/test_gameplay_audio.gd
# Verifies: audio streams load, a home door edge triggers shojiOpen/shojiClose exactly once,
# and the indoor room-tone loop fades in and out with is_inside().

class FakeHome extends Node3D:
	var open := false
	var inside := true
	var anchors := {"door_out": Vector3(0.0, 0.0, 0.0)}

	func _ready() -> void:
		name = "HomeW3"

	func is_inside(_p: Vector3) -> bool:
		return inside

	func is_door_open() -> bool:
		return open

var _failures := 0

func _check(cond: bool, label: String) -> void:
	if cond:
		print("[test:gameplay_audio] PASS ", label)
	else:
		_failures += 1
		print("[test:gameplay_audio] FAIL ", label)

func _initialize() -> void:
	_run()

func _run() -> void:
	await process_frame
	var scene := Node3D.new()
	scene.name = "Main"
	get_root().add_child(scene)
	current_scene = scene
	var home := FakeHome.new()
	scene.add_child(home)
	var cam := Camera3D.new()
	cam.position = Vector3(1.0, 1.5, 1.0)
	scene.add_child(cam)
	cam.global_position = Vector3(1.0, 1.5, 1.0)
	var audio := Node.new()
	audio.set_script(load("res://scripts/audio.gd"))
	scene.add_child(audio)
	await process_frame
	audio.call("setup", null, cam)
	var g: Variant = audio.get("_gameplay")
	_check(g != null, "gameplay audio director exists")
	if g == null:
		quit(1)
		return
	var room: Variant = g.get("_room")
	# First tick primes the door without firing; it also creates the room-tone player.
	(g as Node).call("tick", 0.0, 0.016)
	_check(int(audio.call("usage").get("shojiOpen", 0)) == 0, "door primed without firing")
	(g as Node).call("tick", 0.016, 0.016)
	_check(int(audio.call("usage").get("shojiOpen", 0)) == 0, "closed door stays silent")
	home.open = true
	(g as Node).call("tick", 0.032, 0.016)
	_check(int(audio.call("usage").get("shojiOpen", 0)) == 1, "opening door fires shojiOpen once")
	home.open = false
	(g as Node).call("tick", 0.048, 0.016)
	_check(int(audio.call("usage").get("shojiClose", 0)) == 1, "closing door fires shojiClose once")
	room = g.get("_room")
	_check(room != null, "room tone loop was created")
	if room != null:
		for i in 120:
			(g as Node).call("tick", 0.05 + i * 0.016, 0.016)
		var playing: float = (room as AudioStreamPlayer).volume_db
		_check(playing > -25.0, "room tone audible while inside (%.1f dB)" % playing)
		home.inside = false
		for i in 120:
			(g as Node).call("tick", 1.0 + i * 0.016, 0.016)
		var silent: float = (room as AudioStreamPlayer).volume_db
		_check(silent <= -59.0, "room tone fades out after leaving (%.1f dB)" % silent)
	_check(int(audio.call("usage").get("shojiOpen", 0)) == 1, "no duplicate door-open sound")
	print("[test:gameplay_audio] ", "PASS" if _failures == 0 else "FAIL", " failures=", _failures)
	quit(0 if _failures == 0 else 1)
