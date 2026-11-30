extends Node

var game
var fails: Array = []


func _check(ok: bool, msg: String) -> void:
	print(("  OK   " if ok else "  FAIL ") + msg)
	if not ok:
		fails.append(msg)


func _ready() -> void:
	game = $Arena
	game.set_physics_process(false)

	var d: ModuleDef = DemoDefs.wheeled()
	var err := d.layout_error()
	_check(err == "", "布局校验：" + ("通过" if err == "" else err))

	print("[任意朝向下 W+D 净推力朝车头]")
	for i in 8:
		var rot := TAU * float(i) / 8.0
		var w = game._make_player_assembly(DemoDefs.wheeled(), Vector2.ZERO, rot)
		w._apply_thrust(Vector2.ZERO, 1.0, 1.0, 0.0)
		var net_world: Vector2 = w.global_transform.basis_xform(w._net_thrust_dir)
		var dot := net_world.normalized().dot(w.get_control_forward()) if net_world.length() > 0.001 else 0.0
		_check(dot > 0.9, "rot %.0f°：前进（dot=%.3f）" % [rad_to_deg(rot), dot])
		w.queue_free()

	print("[任意朝向下 S+D 净推力朝车尾且车头左转]")
	for i in 4:
		var rot := TAU * float(i) / 4.0
		var w = game._make_player_assembly(DemoDefs.wheeled(), Vector2.ZERO, rot)
		w._apply_thrust(Vector2.ZERO, 1.0, -1.0, 0.0)
		var net_world: Vector2 = w.global_transform.basis_xform(w._net_thrust_dir)
		var dot := net_world.normalized().dot(w.get_control_forward()) if net_world.length() > 0.001 else 0.0
		var app: float = w._net_thrust_dir.cross(Vector2(24, 0) ) if false else 0.0
		_check(dot < -0.9, "rot %.0f°：倒车（dot=%.3f）" % [rad_to_deg(rot), dot])
		w.queue_free()

	print("[转向符号：局部坐标下与车身朝向无关]")
	var w0 = game._make_player_assembly(DemoDefs.wheeled(), Vector2.ZERO, 0.0)
	w0._apply_thrust(Vector2.ZERO, 1.0, -1.0, 0.0)
	var rev_torque: float = Vector2(24, 0).cross(w0._net_thrust_dir)
	print("   S+D 局部力矩 = %.0f（应为负）" % rev_torque)
	_check(rev_torque < 0.0, "S+D：车头左转")
	w0._apply_thrust(Vector2.ZERO, -1.0, -1.0, 0.0)
	var rev_torque_a: float = Vector2(24, 0).cross(w0._net_thrust_dir)
	print("   S+A 局部力矩 = %.0f（应为正）" % rev_torque_a)
	_check(rev_torque_a > 0.0, "S+A：车头右转")
	w0.queue_free()

	print("")
	print("MODEL_RESULT=" + ("PASS" if fails.is_empty() else "FAIL"))
	get_tree().quit()
