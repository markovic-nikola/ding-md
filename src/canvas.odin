package ding

// Each frame is drawn on a canvas of its own and then copied to the window, so the last frame is
// still there when something goes away: a picture of it, a ghost, stays behind and fades.

import rl "vendor:raylib"
import gl "vendor:OpenGL"
import "vendor:raylib/rlgl"

@(private = "file")
SAMPLES :: 4 // smooth edges for shapes

@(private = "file")
canvas: struct {
	w, h:            i32,
	drawing, colour: u32, // drawn on, with several samples for each pixel
	finished, image: u32, // the frame with its samples joined
}

// Which part of the window a ghost belongs to, as they are drawn at different depths.
Layer :: enum {
	Body,
	Bars,
	Menu,
}

@(private = "file")
Ghost :: struct {
	texture:   rl.Texture2D,
	place:     Rect,
	at, speed: f32, // how much still shows
	duration:  f32,
	layer:     Layer,
}

@(private = "file")
ghosts: [dynamic]Ghost

canvas_begin :: proc() {
	c := &canvas
	if gl.loaded_up_to == {} {
		gl.load_up_to(3, 3, proc(p: rawptr, name: cstring) {(^rawptr)(p)^ = rlgl.GetProcAddress(name)})
	}
	if w, h := rl.GetScreenWidth(), rl.GetScreenHeight(); w != c.w || h != c.h {
		if c.drawing != 0 {
			gl.DeleteFramebuffers(1, &c.drawing)
			gl.DeleteFramebuffers(1, &c.finished)
			gl.DeleteRenderbuffers(1, &c.colour)
			gl.DeleteTextures(1, &c.image)
		}
		c.w, c.h = w, h
		gl.GenRenderbuffers(1, &c.colour)
		gl.BindRenderbuffer(gl.RENDERBUFFER, c.colour)
		gl.RenderbufferStorageMultisample(gl.RENDERBUFFER, SAMPLES, gl.RGB8, w, h)
		gl.GenFramebuffers(1, &c.drawing)
		gl.BindFramebuffer(gl.FRAMEBUFFER, c.drawing)
		gl.FramebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, c.colour)
		gl.GenTextures(1, &c.image)
		gl.BindTexture(gl.TEXTURE_2D, c.image)
		gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGB8, w, h, 0, gl.RGB, gl.UNSIGNED_BYTE, nil)
		gl.BindTexture(gl.TEXTURE_2D, 0)
		gl.GenFramebuffers(1, &c.finished)
		gl.BindFramebuffer(gl.FRAMEBUFFER, c.finished)
		gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, c.image, 0)
	}
	gl.BindFramebuffer(gl.FRAMEBUFFER, c.drawing)
}

canvas_end :: proc() {
	c := &canvas
	rlgl.DrawRenderBatchActive()
	copy_frame :: proc(from, to: u32, w, h: i32) {
		gl.BindFramebuffer(gl.READ_FRAMEBUFFER, from)
		gl.BindFramebuffer(gl.DRAW_FRAMEBUFFER, to)
		gl.BlitFramebuffer(0, 0, w, h, 0, 0, w, h, gl.COLOR_BUFFER_BIT, gl.NEAREST)
	}
	copy_frame(c.drawing, c.finished, c.w, c.h)
	copy_frame(c.finished, 0, c.w, c.h)
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
}

// Keeps what the last frame showed at `place`, to fade over whatever is there now.
ghost_leave :: proc(place: Rect, layer: Layer, duration := SETTLE_OUT) {
	if ui.still || place.width < 1 || place.height < 1 || canvas.finished == 0 do return
	q := px(place)
	w, h := i32(q.width), i32(q.height)
	texture: u32
	gl.GenTextures(1, &texture)
	gl.BindTexture(gl.TEXTURE_2D, texture)
	gl.BindFramebuffer(gl.READ_FRAMEBUFFER, canvas.finished)
	gl.CopyTexImage2D(gl.TEXTURE_2D, 0, gl.RGB8, i32(q.x), canvas.h - i32(q.y) - h, w, h, 0)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
	gl.BindTexture(gl.TEXTURE_2D, 0)
	gl.BindFramebuffer(gl.READ_FRAMEBUFFER, canvas.drawing)
	append(&ghosts, Ghost{{texture, w, h, 1, .UNCOMPRESSED_R8G8B8}, place, 1, 0, duration, layer})
}

ghosts_draw :: proc(layer: Layer) {
	#reverse for &g, i in ghosts {
		if g.layer != layer do continue
		spring(&g.at, &g.speed, 0, g.duration)
		if g.at <= 0 {
			// Drawing with it may still be waiting.
			rlgl.DrawRenderBatchActive()
			rl.UnloadTexture(g.texture)
			ordered_remove(&ghosts, i)
			continue
		}
		size := [2]f32{f32(g.texture.width), f32(g.texture.height)}
		at := px(g.place)
		rl.DrawTextureRec(g.texture, {0, 0, size.x, -size.y}, {at.x, at.y}, faded(rl.WHITE, g.at))
	}
}
