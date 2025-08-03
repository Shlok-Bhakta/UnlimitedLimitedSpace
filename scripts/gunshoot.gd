extends Node2D
const objects: Dictionary[String, PackedScene] = {
	"Star": preload("res://scenes/Yeetables/stars.tscn"),
	"Planet": preload("res://scenes/Yeetables/planet.tscn"),
	"Satellite": preload("res://scenes/Yeetables/satelite.tscn")
}

@export var muzzle_speed_star: float = 0.0
@export var muzzle_speed_planet: float = 200.0
@export var muzzle_speed_satellite: float = 260.0

@onready var universe_node: Node = %universe
@onready var planet_button: Button = %ShootSelector/PlanetButton
@onready var group: ButtonGroup = planet_button.button_group

signal spawn_object(obj: Node2D)


func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		if get_viewport().gui_get_hovered_control() != null:
			return
		_shoot_selected()

func _shoot_selected() -> void:
	var pressed: BaseButton = group.get_pressed_button()
	if pressed == null:
		pressed = %ShootSelector/PlanetButton
	var name_to_key: Dictionary = {
		"StarButton": "Star",
		"PlanetButton": "Planet",
		"SateliteButton": "Satellite",
		"Star": "Star",
		"Planet": "Planet",
		"Satellite": "Satellite",
	}
	var key: String = name_to_key.get(pressed.name, "Planet")
	if not objects.has(key):
		return
	var scene: PackedScene = objects[key]
	var node = scene.instantiate()
	if node.has_method("set_type"):
		node.call("set_type", key)
	universe_node.add_child(node)
	var spawn_offset := Vector2.ZERO
	if node.has_node("AnimatedSprite2D"):
		var sprite: AnimatedSprite2D = node.get_node("AnimatedSprite2D")
		var tex_size := Vector2.ZERO
		var frame_tex := sprite.sprite_frames.get_frame_texture(sprite.animation, sprite.frame)
		if frame_tex:
			tex_size = frame_tex.get_size() * sprite.scale
		var forward := Vector2.UP.rotated(self.global_rotation)
		var half_len = max(tex_size.x, tex_size.y) * 0.5
		spawn_offset = forward * half_len

	# Compute initial velocity based on aim distance for noticeable power
	# Direction from gun to mouse controls both direction and power (no orbit help)
	var aim_dir: Vector2 = (get_global_mouse_position() - self.global_position)
	var dist: float = aim_dir.length()
	var dir: Vector2 = aim_dir.normalized()

	# Base per-type multipliers (exports) combined with distance-based scaling
	var base_speed: float = muzzle_speed_planet
	if key == "Star":
		base_speed = muzzle_speed_star
	elif key == "Satellite":
		base_speed = muzzle_speed_satellite

	# Gentle distance scaling so it's a small push, not a yeet
	# effective_speed = base * clamp(dist / 200.0, 0..2)
	var scale: float = clamp(dist / 200.0, 0.0, 2.0)
	var effective_speed: float = base_speed * scale
	node.Velocity = dir * effective_speed

	node.global_position = self.global_position + spawn_offset
	node.global_rotation = self.global_rotation
	spawn_object.emit(node)
