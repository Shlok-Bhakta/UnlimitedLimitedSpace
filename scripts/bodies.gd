extends Node2D

@export var Mass: float = 1
@export var Velocity: Vector2 = Vector2.ZERO
@export var Radius: float = 20
@export var Type: String = ""

	#var scale_factor = log(M + 1.0) / log(max_mass + 1.0) * max_scale
	
	#sprite_2d.scale *= scale_factor

#func _physics_process(delta: float) -> void:
	#pass
	
func _process(_delta: float) -> void:
	# Orient the sprite only if velocity is non-zero
	if Velocity.length() > 1e-6:
		look_at(global_position + Velocity)

func set_velocity(v: Vector2) -> void:
	# Ensure it's a Vector2 and applied immediately
	Velocity = v
	
func set_type(type: String) -> void:
	Type = type
	if Type == 'Satellite':
		Mass = 0.1
	elif Type == 'Planet':
		Mass = 500.0
	elif Type == 'Star':
		Mass = 10000.0
