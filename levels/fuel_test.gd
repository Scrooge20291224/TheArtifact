extends Node2D

@onready var player: CharacterBody2D = $Player
@onready var throttle_slider: HSlider = $HUD/Panel/VBox/Throttle
@onready var readout: Label = $HUD/Panel/VBox/Readout

func _ready() -> void:
	throttle_slider.value = 0.0
	player.throttle = 0.0
	throttle_slider.value_changed.connect(_on_throttle_changed)

func _on_throttle_changed(value: float) -> void:
	player.throttle = value

func _process(_delta: float) -> void:
	var fuel_text := "∞" if player.fuel < 0.0 else "%.1f / %.0f" % [player.fuel, player.max_fuel]
	readout.text = "油门：%d%%\n燃料：%s\n速度：%.1f" % [roundi(throttle_slider.value * 100.0), fuel_text, player.velocity.length()]
