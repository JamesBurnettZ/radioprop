class_name FirstPersonController
extends Node3D
## Looks through a person's eyes (or from just behind them) and walks them.
##   WASD walk, Space jump, mouse look, Tab frees the mouse. Shift takes off: see
##   flyer.gd.
## A repeater can be looked out from in the same way, but it cannot move.

signal view_changed

enum View { OFF, FIRST, THIRD }

const LOOK_SPEED := 0.0025  ## Radians per pixel.

var view := View.OFF
var person: Person
var camera := Camera3D.new()
var _pitch := 0.0


func _ready() -> void:
	camera.near = 0.05
	camera.far = 200000.0
	camera.fov = 75.0
	add_child(camera)


func enter(who: Person, third_person: bool) -> void:
	if view != View.OFF and person != who:
		_release()
	person = who
	view = View.THIRD if third_person else View.FIRST
	if not person.config.is_repeater():
		person.controlled = true
		person.settled = false
	person.model.visible = view == View.THIRD
	_pitch = 0.0
	camera.make_current()
	capture_mouse(true)
	view_changed.emit()


func leave() -> void:
	if view == View.OFF:
		return
	_release()
	view = View.OFF
	person = null
	capture_mouse(false)
	view_changed.emit()


func capture_mouse(on: bool) -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if on else Input.MOUSE_MODE_VISIBLE


func _release() -> void:
	person.model.visible = true
	if person.config.is_repeater():
		return
	person.controlled = false
	person.walk_input = Vector2.ZERO
	person.settled = false  # let gravity finish any jump
	person.model.animate(0.0, 0.0)


func _unhandled_input(event: InputEvent) -> void:
	if view == View.OFF:
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		person.turn_view(rad_to_deg(event.relative.x * LOOK_SPEED))
		_pitch = clampf(_pitch - event.relative.y * LOOK_SPEED, -1.5, 1.5)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_TAB:
			capture_mouse(Input.mouse_mode != Input.MOUSE_MODE_CAPTURED)
			get_viewport().set_input_as_handled()
		elif event.keycode == KEY_SPACE:
			person.jump = person.controlled
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		capture_mouse(true)


func _process(_delta: float) -> void:
	if view == View.OFF:
		return
	var move := Vector2.ZERO
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		move.x = float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A))
		move.y = float(Input.is_physical_key_pressed(KEY_W)) - float(Input.is_physical_key_pressed(KEY_S))
	person.walk_input = move.limit_length()

	camera.rotation = Vector3(_pitch, -deg_to_rad(person.view_heading()), 0)
	camera.position = person.eye_position()
	if view == View.THIRD:
		camera.position += Vector3.UP * 0.8 + camera.basis.z * 5.0
		var ground := person.terrain.data.get_height(camera.position.x, camera.position.z)
		camera.position.y = maxf(camera.position.y, ground + 0.4)
