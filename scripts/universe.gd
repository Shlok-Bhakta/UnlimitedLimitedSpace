extends Node2D

const G: float = 4.0 * PI * PI

# Accurate gravity settings
@export var dt_sim: float = 6.0e-3  # slow the simulation a bit more
@export var gravity_strength: float = 36.0  # further reduced to slow global dynamics
@export var eps_len: float = 2.0e-3   # slightly larger softening to reduce sharp accelerations

# UI/score fields (reworked anti-cheese model)
@export var score: int = 0
var score_accum: float = 0.0

# Global scoring config
@export var score_tick_rate: float = 0.25          # base drip while clearly looping (pts/sec per body)
@export var density_radius: float = 180.0          # neighborhood radius to measure local crowding
@export var loop_curvature_gate: float = 0.01      # min curvature considered "looping"
@export var loop_sustain_time: float = 0.8         # time of sustained curvature before we consider it a loop
@export var loop_award: float = 1.0                # points per confirmed loop (discrete award)
@export var per_second_score_cap: float = 20.0     # global cap to avoid spikes
@export var per_body_cooldown: float = 0.4         # seconds before the same body can add again (for drip)
@export var min_mass_threshold: float = 0.2        # ignore trivial specks
@export var diminishing_k: float = 0.6             # stronger diminishing returns vs body count

# Internal scoring state
var _last_score_time: float = 0.0
var _body_last_scored: Dictionary = {} # body_id -> time (for drip gating)
var _loop_accum: Dictionary = {}       # body_id -> accumulated loop time while above curvature gate
var _loop_winding: Dictionary = {}     # body_id -> cumulative signed angle change (radians)

# Type score weights (kept)
@export var score_satellite: int = 5
@export var score_planet: int = 3
@export var score_star: int = 0

# Legacy exports kept for scene compatibility (unused)
@export var damping: float = 0.0
@export var max_speed: float = 0.0
@export var snap_orbit: bool = false
@export var snap_lerp: float = 0.0
@export var orbit_radial_tol: float = 0.0
@export var orbit_speed_low: float = 0.0
@export var orbit_speed_high: float = 0.0

var _eps2: float = 0.0
var _accum: float = 0.0  # substep accumulator

@onready var space_ship: AnimatedSprite2D = $SpaceShip
@onready var score_label: Label = %ScoreLabel

# Chain/primary state kept so scoring/UI doesn't break
var _last_primary: Dictionary = {}      # body -> Node
var _chain_timer: float = 0.0
var _last_chain_id: int = -1
var _slingshot_cd: Dictionary = {}      # body -> float (seconds)

# Collision-driven loss state (unchanged)
var _lost_this_frame: bool = false
@onready var panel: Panel = %LosePanel

func _on_area_collision_entered(_body: Node) -> void:
	var score_label_2: Label = panel.get_node("Score")
	score_label_2.text = "Score: " + str(score)
	panel.visible = true
	# Freeze simulation accumulation so restart is clean
	_accum = 0.0

func _on_restart_pressed() -> void:
	# Reset score/labels
	score = 0
	score_accum = 0
	score_label.text = "Score: " + str(score)

	# Clear dynamic bodies and reset state
	var to_free: Array = []
	for child in get_children():
		# Keep UI elements and ship; remove spawned bodies
		if child == panel or child == space_ship:
			continue
		if child.get('Type') in ['Star', 'Planet', 'Satellite']:
			to_free.append(child)
	for n in to_free:
		n.queue_free()

	# Reset ship velocity/position if present
	if is_instance_valid(space_ship):
		if space_ship.has_method('set_velocity'):
			space_ship.call('set_velocity', Vector2.ZERO)
		# Optional: place ship at its initial position if stored
		# space_ship.position = Vector2.ZERO

	# Reset timers/cooldowns/accumulator
	_chain_timer = 0.0
	_last_chain_id = -1
	_slingshot_cd.clear()
	_last_primary.clear()
	_body_last_scored.clear()
	_last_score_time = 0.0
	_accum = 0.0
	_lost_this_frame = false

	# Also zero velocities of any remaining bodies to remove drift on restart
	for n2 in get_children():
		if n2.get('Type') in ['Star', 'Planet', 'Satellite']:
			if n2.has_method('set_velocity'):
				n2.call('set_velocity', Vector2.ZERO)

	panel.visible = false

func _ready() -> void:
	_eps2 = max(1.0e-12, eps_len * eps_len)

func _process(_delta: float) -> void:
	pass

func _physics_process(delta: float) -> void:
	var bodies: Array = _collect_bodies()
	if bodies.is_empty():
		return

	# Fixed-step substepping for stability
	_accum += delta
	var max_steps := 8  # guard to avoid spiral-of-death on frame hitches
	var steps := 0
	while _accum >= dt_sim and steps < max_steps:
		_step_gravity_verlet(bodies, dt_sim)
		_update_score_events(bodies, dt_sim)
		_accum -= dt_sim
		steps += 1
	if steps == max_steps:
		# prevent runaway accumulation; drop leftover to keep game responsive
		_accum = min(_accum, dt_sim)

	# simple cooldown decay (kept for scoring hooks)
	for b in bodies:
		var t: float = _slingshot_cd.get(b, 0.0)
		_slingshot_cd[b] = max(0.0, t - delta)

	if _chain_timer > 0.0:
		_chain_timer = max(0.0, _chain_timer - delta)

func _collect_bodies() -> Array:
	var out: Array = []
	for n in get_children():
		if n.get('Type') in ['Star', 'Planet', 'Satellite']:
			out.append(n)
	return out

# Preferred primary: purely mass/distance based for scoring display, not used for forces
func _preferred_primary(bodies: Array, node: Node) -> Node:
	var best: Node = null
	var best_score: float = -INF
	for other in bodies:
		if other == node:
			continue
		var r2: float = (node.position - other.position).length_squared()
		var score_val: float = other.Mass / max(1e-6, r2)
		if score_val > best_score:
			best_score = score_val
			best = other
	return best

# Plummer-softened gravity acceleration on a due to mass of b
func _pair_accel(a: Node, b: Node) -> Vector2:
	var dr: Vector2 = b.position - a.position
	var r2: float = dr.length_squared() + _eps2
	var inv_r: float = 1.0 / sqrt(r2)
	var inv_r3: float = inv_r * inv_r * inv_r
	# a = G * gravity_strength * M / (r^2 + eps^2)^(3/2) * dr
	return dr * (G * gravity_strength * b.Mass * inv_r3)

# Velocity-Verlet (leapfrog) step: better energy conservation for orbits
func _step_gravity_verlet(bodies: Array, dt: float) -> void:
	var N := bodies.size()

	# compute accelerations at current positions
	var acc: Array = []
	acc.resize(N)
	for i in N:
		acc[i] = Vector2.ZERO
	for i in N:
		var a = bodies[i]
		for j in (i + 1):
			if j >= N: break
			var b = bodies[j]
			var ab: Vector2 = _pair_accel(a, b)
			var ba: Vector2 = -_pair_accel(b, a) # equal and opposite
			acc[i] += ab
			acc[j] += ba

	# half-kick: v(t+dt/2) = v(t) + 0.5*a(t)*dt
	for i in N:
		var n = bodies[i]
		n.Velocity += 0.5 * dt * acc[i]

	# drift: x(t+dt) = x(t) + v(t+dt/2)*dt
	for i in N:
		var n2 = bodies[i]
		n2.position += n2.Velocity * dt

	# recompute accelerations at new positions
	for i in N:
		acc[i] = Vector2.ZERO
	for i in N:
		var a2 = bodies[i]
		for j in (i + 1):
			if j >= N: break
			var b2 = bodies[j]
			var ab2: Vector2 = _pair_accel(a2, b2)
			var ba2: Vector2 = -_pair_accel(b2, a2)
			acc[i] += ab2
			acc[j] += ba2

	# half-kick: v(t+dt) = v(t+dt/2) + 0.5*a(t+dt)*dt
	for i in N:
		var n3 = bodies[i]
		n3.Velocity += 0.5 * dt * acc[i]

# Curvature helper (kept for score flavor)
func _curvature(v: Vector2, a: Vector2) -> float:
	var vlen: float = v.length()
	if vlen <= 1e-5:
		return 0.0
	return clamp(abs(v.cross(a)) / max(1e-6, pow(vlen, 3.0)), 0.0, 0.1)

func _type_score(n: Node) -> int:
	# Legacy weight retained but not directly used in new scoring; keep for compatibility.
	var t: String = n.get('Type')
	if t == 'Satellite':
		return score_satellite
	if t == 'Planet':
		return score_planet
	return score_star

# Proximity scoring: wider radius, more points when closer.
# For each unordered pair within an expanded radius, add weight = max(0, 1 - (d / max_radius)) per frame.
# This preserves "closer -> more points", while being simple and fast.
func _update_score_events(bodies: Array, dt: float) -> void:
	var n: int = bodies.size()
	if n <= 1:
		return

	# Use a wider radius than density_radius. Factor can be tuned in the inspector via density_radius.
	var max_radius: float = density_radius * 2.5
	var max_r2: float = max_radius * max_radius

	var frame_points: float = 0.0

	for i in n:
		var a = bodies[i]
		if a.Mass < min_mass_threshold:
			continue
		for j in range(i + 1, n):
			var b = bodies[j]
			if b.Mass < min_mass_threshold:
				continue
			var d2: float = (a.position - b.position).length_squared()
			if d2 <= max_r2:
				var d: float = sqrt(d2)
				# Linear falloff: 1 at contact, 0 at max_radius
				var w: float = max(0.0, 1.0 - (d / max_radius))
				frame_points += w

	score_accum += frame_points
	score = int(score_accum)
	score_label.text = "Score:" + str(score)

func _on_child_entered_tree(node: Node) -> void:
	if node.get('Type') in ['Star', 'Planet', 'Satellite']:
		# Do not override spawn velocity; leave whatever the spawner set.
		pass

func _on_star_spawn_point_spawn_object(obj: Node2D) -> void:
	var area_node: Node = obj.get_child(1)
	if area_node.get_class() != "Area2D":
		print("Area2D child missing on spawned object")
	area_node.connect("area_entered", Callable(self, "_on_area_collision_entered"))
	# Do not zero velocity here; gunshoot sets initial velocity intentionally.
