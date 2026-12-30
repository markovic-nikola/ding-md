package ding

// Motion, with the timings of the Rust version's toolkit: critically damped springs that keep their
// speed when their target moves, and short fades. Each is kept by the id of what it moves, so the
// drawing code only says where things belong. While anything moves, `ui.moving` keeps frames coming;
// at rest nothing is drawn.

import "base:runtime"
import "core:math"
import rl "vendor:raylib"

// How long each spring takes, in seconds.
SETTLE :: f32(0.3) // things coming in or changing place
SETTLE_OUT :: f32(0.24) // and going
SNAP :: f32(0.25) // small controls: the mark under the current mode
SNAP_OUT :: f32(0.2) // menus closing
HOVER_OUT :: f32(0.1) // the wash under the mouse, which comes in at once
SCROLL :: f32(0.2) // a notch of the wheel

@(private = "file")
Use :: enum {
	Glide,
	Presence,
	Tint,
	Wash,
}

@(private = "file")
Motion :: struct {
	at, speed: f32,
	from, to:  rl.Color, // for a tint, `at` runs from 0 to 1 between these
}

@(private = "file")
Motion_Key :: struct {
	id:  Id,
	use: Use,
}

@(private = "file")
motions: map[Motion_Key]Motion

@(private = "file")
motion :: proc(id: Id, use: Use, start: Motion) -> ^Motion {
	key := Motion_Key{id, use}
	if key not_in motions {
		context.allocator = runtime.heap_allocator() // kept for the whole run
		motions[key] = start
	}
	return &motions[key]
}

// Moves `at` towards `to`, as far as it gets in this frame. `close` is near enough to stop.
spring :: proc(at, speed: ^f32, to, duration: f32, close := f32(0.002)) {
	away := at^ - to
	if ui.still || (abs(away) < close && abs(speed^) < close * 20) {
		at^, speed^ = to, 0
		return
	}
	w := math.TAU / duration
	fade := math.exp(-w * ui.dt)
	push := speed^ + w * away
	at^ = to + (away + push * ui.dt) * fade
	speed^ = (speed^ - w * push * ui.dt) * fade
	ui.moving = true
}

// Where the thing called `id` is on its way to `to`. The first time, it is there already.
glide :: proc(id: Id, to: f32, duration := SETTLE) -> f32 {
	m := motion(id, .Glide, {at = to})
	spring(&m.at, &m.speed, to, duration, 0.1)
	return m.at
}

// Puts it there at once.
glide_reset :: proc(id: Id, at: f32) {
	m := motion(id, .Glide, {})
	m.at, m.speed = at, 0
}

// How much of something shows, from 0 to 1, as it comes and goes.
presence :: proc(id: Id, shown: bool, enter := SETTLE, leave := SETTLE_OUT) -> f32 {
	m := motion(id, .Presence, {at = 1 if shown else 0})
	spring(&m.at, &m.speed, 1 if shown else 0, enter if shown else leave)
	return clamp(m.at, 0, 1)
}

// Makes it come in from nothing.
presence_reset :: proc(id: Id) {
	m := motion(id, .Presence, {})
	m.at, m.speed = 0, 0
}

// A colour that changes smoothly.
tint :: proc(id: Id, to: rl.Color) -> rl.Color {
	m := motion(id, .Tint, {at = 1, from = to, to = to})
	if to != m.to {
		m.from, m.to = mix(m.from, m.to, clamp(m.at, 0, 1)), to
		m.at, m.speed = 0, 0
	}
	spring(&m.at, &m.speed, 1, SETTLE)
	return mix(m.from, m.to, clamp(m.at, 0, 1))
}

// The wash under the mouse: there at once, and fading when the mouse leaves.
wash :: proc(id: Id, over: bool) -> f32 {
	m := motion(id, .Wash, {})
	if over || ui.still {
		m.at = 1 if over else 0
	} else if m.at > 0 {
		m.at = max(m.at - ui.dt / HOVER_OUT, 0)
		ui.moving = true
	}
	return m.at * m.at // easing out
}

mix :: proc(a, b: rl.Color, t: f32) -> (c: rl.Color) {
	for i in 0 ..< 4 do c[i] = u8(math.round(f32(a[i]) + (f32(b[i]) - f32(a[i])) * t))
	return
}

faded :: proc(c: rl.Color, by: f32) -> rl.Color {
	return {c.r, c.g, c.b, u8(math.round(f32(c.a) * clamp(by, 0, 1)))}
}
