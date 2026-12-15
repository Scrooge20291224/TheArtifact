extends SceneTree

## 量机甲转向：不同 steer_gain 下转 90° 要多久。用来定阶段 9 的测试手感。

func _init() -> void:
	await physics_frame
	var scene = load("res://game/scenes/arena.tscn").instantiate()
	root.add_child(scene)
	await physics_frame
	await physics_frame

	var player = scene.player_assembly
	var hull = player.controller_module
	if is_instance_valid(scene._orbit_uav):
		scene._orbit_uav.queue_free()
	await physics_frame

	print("机甲：质量 %.2f  惯量 %.0f  默认 steer_gain %.2f" % [
		player.mass, player.inertia, hull.def.steer_gain
	])
	Input.action_press("strafe_right")
	for gain in [0.18, 0.30, 0.45, 0.60, 1.00]:
		hull.def.steer_gain = gain
		player.angular_velocity = 0.0
		player.rotation = 0.0
		var t90 := -1.0
		var w1 := 0.0
		for i in 240:
			await physics_frame
			if i == 60:
				w1 = player.angular_velocity
			if t90 < 0.0 and absf(player.rotation) >= PI * 0.5:
				t90 = float(i + 1) / 60.0
		print("gain %.2f：0.5s ω=%.2f / 1s ω=%.2f / 末 ω=%.2f (%.0f°/s)   转 90° 用时 %s" % [
			gain, w1, player.angular_velocity, player.angular_velocity,
			rad_to_deg(player.angular_velocity),
			("%.2fs" % t90) if t90 > 0.0 else ">4s 未到",
		])
	Input.action_release("strafe_right")
	print("PROBE_DONE")
	quit()
