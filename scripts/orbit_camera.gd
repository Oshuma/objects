class_name OrbitCamera
extends Camera3D

const MIN_DIST := 0.3
const MAX_DIST := 60.0
const HOME_DIST := 7.0

var target := Vector3.ZERO
var yaw := 0.5
var pitch := -0.35
var distance := HOME_DIST
var smooth := true  # false snaps camera moves instead of easing them
var _goal_target := Vector3.ZERO
var _goal_distance := HOME_DIST
var _orbiting := false
var _panning := false


func _ready() -> void:
	fov = 50.0
	near = 0.01
	far = 500.0


## Fed by the 3D view widget so UI clicks never move the camera.
func handle_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_LEFT:
				_orbiting = event.pressed
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				_panning = event.pressed
			MOUSE_BUTTON_WHEEL_UP:
				if event.pressed:
					_goal_distance = maxf(MIN_DIST, _goal_distance * 0.88)
			MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed:
					_goal_distance = minf(MAX_DIST, _goal_distance / 0.88)
	elif event is InputEventMouseMotion:
		if _orbiting:
			yaw -= event.relative.x * 0.008
			pitch = clampf(pitch - event.relative.y * 0.008, -1.5, 1.5)
		elif _panning:
			var b := global_transform.basis
			_goal_target += (-b.x * event.relative.x + b.y * event.relative.y) * distance * 0.0015


func _process(delta: float) -> void:
	var k := 1.0 - exp(-10.0 * delta) if smooth else 1.0
	distance = lerpf(distance, _goal_distance, k)
	target = target.lerp(_goal_target, k)
	var offset := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, pitch) * Vector3(0, 0, distance)
	position = target + offset
	look_at(target)


func home() -> void:
	_goal_target = Vector3.ZERO
	_goal_distance = HOME_DIST


## Fly toward a point; resolves when the move is mostly done.
func zoom_into(point: Vector3, duration := 0.5) -> void:
	_goal_target = point
	_goal_distance = MIN_DIST
	await get_tree().create_timer(duration).timeout


## Jump to a start distance and ease back out to the home view.
func reveal(start_distance: float) -> void:
	target = Vector3.ZERO
	distance = start_distance
	home()
