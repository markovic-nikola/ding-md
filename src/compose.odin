package ding

// Keys and typed text in the order they came, and what an input method composes: Chinese, Japanese,
// Korean and others are written by typing something else, which shows where it will stand until
// it's settled. This talks to ibus, or to fcitx, which answers in the same way. Without either, the
// window system's own handling of dead keys and the like remains.

import "base:runtime"
import "core:c"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import rl "vendor:raylib"
import "vendor:x11/xlib"

Compose_Event :: union {
	Key_Press,
	Typed,
	Composed,
	Taken_Back,
}
Typed :: struct {
	text: string,
}
Composed :: struct {
	text:   string, // "" when nothing is being composed any more
	caret:  int, // in bytes
	target: Range, // the part being converted
}
// Text around the caret the input method wants back: from so many characters after it, how many.
Taken_Back :: struct {
	from, count: int,
}

@(private = "file")
compose: struct {
	bus:          Bus,
	modifiers:    string, // the environment's, as it was
	had_modifiers: bool,
	path:         cstring, // of our input context; nil without an input method
	events:       [dynamic]Compose_Event, // since the last frame
	held:         Composed, // what the input method last said, shown or not
	hidden:       bool,
	pass_key:     Key_Callback, // raylib's
	keys:         [256]c.int, // GLFW's names of the keys, by scancode
	swallowed:    bool, // the last key went to the input method, so what it types doesn't count
	// The text being composed stands in the document itself, outside of what undo knows.
	doc:          ^Document,
	range:        Range,
	target:       Range,
	kept:         string, // what was settled by us, should the input method settle it as well
	box:          Id, // the text box the input method writes to; 0 for none
	told_place:   [4]int,
	place:        [4]int, // the caret on the screen
	told_context: [3]int,
}

@(private = "file")
MODIFIERS :: "XMODIFIERS"
@(private = "file")
PORTAL :: "org.freedesktop.portal.IBus"
@(private = "file")
CONTEXT :: "org.freedesktop.IBus.InputContext"

// ---- Starting ------------------------------------------------------------------------------

// Finds the input method. Comes before the window opens, and `compose_attach` after: in between X is
// told to leave the input method to us, or it would pass it the keys as well.
compose_start :: proc() {
	chosen := false
	for name in ([]string{"XMODIFIERS", "GTK_IM_MODULE", "QT_IM_MODULE"}) {
		value := os.get_env(name, context.temp_allocator)
		chosen ||= strings.contains(value, "ibus") || strings.contains(value, "fcitx")
	}
	if !chosen || !dbus_ready() do return
	compose.bus = dbus.bus_get_private(SESSION_BUS, nil)
	if compose.bus == nil do return
	dbus.connection_set_exit_on_disconnect(compose.bus, false)
	if !context_make() do return
	compose.modifiers, compose.had_modifiers = os.lookup_env(MODIFIERS, context.allocator)
	os.set_env(MODIFIERS, "@im=none")
}

compose_attach :: proc() {
	if compose.path != nil {
		// The programs we start should find it as it was.
		if compose.had_modifiers do os.set_env(MODIFIERS, compose.modifiers)
		else do os.unset_env(MODIFIERS)
	}
	LOCK_KEY_MODS :: 0x33004
	window := glfwGetCurrentContext()
	glfwSetInputMode(window, LOCK_KEY_MODS, 1)
	compose.pass_key = glfwSetKeyCallback(window, on_key)
	glfwSetCharCallback(window, on_char)
}

@(private = "file")
context_make :: proc() -> bool {
	delete(compose.path)
	compose.path = nil
	if !dbus.connection_get_is_connected(compose.bus) do return false
	m, args := call_make({PORTAL, "/org/freedesktop/IBus", "org.freedesktop.IBus.Portal"}, "CreateInputContext")
	put_string(&args, APP_NAME)
	answer, it := call_wait(compose.bus, m, 1000)
	if answer == nil do return false
	defer dbus.message_unref(answer)
	path := take_path(&it)
	if path == "" do return false
	compose.path = strings.clone_to_cstring(path)
	compose.box, compose.told_place, compose.told_context = 0, {}, {}

	SHOWS_PREEDIT, HAS_FOCUS, GIVES_CONTEXT :: 1, 8, 32
	m, args = context_call("SetCapabilities")
	put_uint(&args, SHOWS_PREEDIT | HAS_FOCUS | GIVES_CONTEXT)
	bus_send(compose.bus, m)
	// What is being composed when the caret leaves is kept here, not by the input method.
	m, args = call_make({PORTAL, compose.path, "org.freedesktop.DBus.Properties"}, "Set")
	put_string(&args, CONTEXT)
	put_string(&args, "ClientCommitPreedit")
	value := put_open(&args, 'v', "(b)")
	keeps := put_open(&value, 'r')
	put_bool(&keeps, true)
	put_close(&value, &keeps)
	put_close(&args, &value)
	bus_send(compose.bus, m)
	return true
}

@(private = "file")
context_call :: proc(member: cstring) -> (m: Message, args: Message_Iter) {
	return call_make({PORTAL, compose.path, CONTEXT}, member)
}

// ---- Keys ----------------------------------------------------------------------------------

@(private = "file")
RELEASED :: 1 << 30

@(private = "file")
on_key :: proc "c" (window: rawptr, key, scancode, action, mods: c.int) {
	context = runtime.default_context()
	pressed := action != 0
	if pressed do compose.swallowed = false
	if compose.box != 0 && scancode >= 0 && scancode < 256 {
		compose.keys[scancode] = key
		taken := offer(scancode, action, mods)
		if pressed do compose.swallowed = taken
		if taken && pressed && !is_modifier(rl.KeyboardKey(key)) do return
	}
	press(key, scancode, action, mods)

	offer :: proc(scancode, action, mods: c.int) -> bool {
		// GLFW's modifiers in X's order: Shift, Lock, Control, Alt, Num Lock, Super. What else the
		// keyboard has, such as AltGr and the layout in use, is asked for.
		ORDER := [6]u32{1, 4, 8, 64, 2, 16}
		state: u32
		for bit, i in ORDER do if mods & (1 << u32(i)) != 0 do state |= bit
		LEVEL_3 :: 128
		symbol: xlib.KeySym
		if on_wayland() {
			level_3: b32
			symbol = xlib.KeySym(dingKeySymbol(scancode, &level_3))
			if level_3 do state |= LEVEL_3
		} else {
			display := glfwGetX11Display()
			now: xlib.XkbStateRec
			xlib.XkbGetState(display, xlib.XkbUseCoreKbd, &now)
			state |= u32(now.mods) & LEVEL_3 | u32(now.group) << 13
			event := xlib.XKeyEvent {
				type    = .KeyPress,
				display = display,
				keycode = u32(scancode),
				state   = transmute(xlib.InputMask)state,
			}
			typed: [32]u8
			xlib.LookupString(&event, raw_data(typed[:]), len(typed), &symbol, nil)
		}
		if u32(symbol) == 0 do return false
		for attempt in 0 ..< 2 {
			m, args := context_call("ProcessKeyEvent")
			put_uint(&args, u32(symbol))
			put_uint(&args, u32(scancode) - scancode_base())
			put_uint(&args, state | (0 if action != 0 else RELEASED))
			answer, it := call_wait(compose.bus, m, 1000)
			if answer != nil {
				defer dbus.message_unref(answer)
				if action != 0 do keep_nothing()
				taken := take_bool(&it)
				listen() // what the key wrote comes before what's typed next
				return taken
			}
			// It may have been restarted.
			box := compose.box
			if attempt > 0 || !context_make() do break
			enter(box)
		}
		compose.path, compose.box = nil, 0
		return false
	}
}

// Passes on a key that isn't the input method's.
@(private = "file")
press :: proc(key, scancode, action, mods: c.int) {
	REPEATS :: 2
	REPEATING := [?]rl.KeyboardKey{.LEFT, .RIGHT, .UP, .DOWN, .BACKSPACE, .DELETE, .ENTER, .KP_ENTER, .TAB, .PAGE_UP, .PAGE_DOWN, .Z, .Y, .G, .V, .EQUAL, .MINUS}
	compose.pass_key(glfwGetCurrentContext(), key, scancode, action, mods)
	name := rl.KeyboardKey(key)
	if action == 0 || is_modifier(name) || action == REPEATS && !slice.contains(REPEATING[:], name) do return
	append(&compose.events, Key_Press{key = name, letter = key_letter(name), shift = mods & 1 != 0, ctrl = mods & 2 != 0, alt = mods & 4 != 0})
}

@(private = "file")
is_modifier :: proc(key: rl.KeyboardKey) -> bool {
	return key >= .LEFT_SHIFT && key <= .RIGHT_SUPER
}

// X counts keys from 8 more than the kernel does, which Wayland and input methods don't.
@(private = "file")
scancode_base :: proc() -> u32 {
	return 0 if on_wayland() else 8
}

@(private = "file")
on_char :: proc "c" (window: rawptr, letter: rune) {
	context = runtime.default_context()
	if compose.swallowed do return
	compose_type_rune(letter)
}

@(private = "file")
compose_type_rune :: proc(letter: rune) {
	bytes, n := utf8.encode_rune(letter)
	append(&compose.events, Typed{strings.clone(string(bytes[:n]))})
}

@(private = "file")
keep_nothing :: proc() {
	delete(compose.kept)
	compose.kept = ""
}

// ---- Listening -----------------------------------------------------------------------------

// What came since the last frame, for the next one to apply.
compose_poll :: proc() -> []Compose_Event {
	if compose.path != nil {
		dbus.connection_read_write(compose.bus, 0)
		listen()
	}
	return compose.events[:]
}

@(private = "file")
listen :: proc() {
	for {
		m := dbus.connection_pop_message(compose.bus)
		if m == nil do return
		defer dbus.message_unref(m)
		if dbus.message_get_type(m) != SIGNAL || dbus.message_get_path(m) != compose.path do continue
		args: Message_Iter
		dbus.message_iter_init(m, &args)
		switch string(dbus.message_get_member(m)) {
		case "CommitText":
			text, _ := take_text(&args)
			if text != "" && text == compose.kept do keep_nothing()
			else if text != "" do append(&compose.events, Typed{strings.clone(text)})
		case "UpdatePreeditText", "UpdatePreeditTextWithMode":
			text, target := take_text(&args)
			caret, before := 0, take_uint(&args)
			for _ in 0 ..< before do caret = next_rune(text, caret)
			delete(compose.held.text)
			compose.held = {strings.clone(text), caret, target}
			compose.hidden = !take_bool(&args)
			show()
		case "ShowPreeditText":
			compose.hidden = false
			show()
		case "HidePreeditText":
			compose.hidden = true
			show()
		case "DeleteSurroundingText":
			from := take_int(&args)
			append(&compose.events, Taken_Back{from, int(take_uint(&args))})
		case "ForwardKeyEvent":
			symbol, scancode, state := take_uint(&args), take_uint(&args) + scancode_base(), take_uint(&args)
			if scancode >= 256 || state & RELEASED != 0 do continue
			mods := c.int(state & 1) | c.int(state >> 2 & 1) << 1 | c.int(state >> 3 & 1) << 2
			press(compose.keys[scancode], c.int(scancode), 1, mods)
			press(compose.keys[scancode], c.int(scancode), 0, mods)
			LATIN_1, UNICODE :: 0x100, 0x1000000
			letter := rune(symbol if symbol < LATIN_1 else symbol - UNICODE if symbol > UNICODE else 0)
			if letter >= ' ' && letter != 0x7f && mods & 6 == 0 do compose_type_rune(letter)
		}
	}

	show :: proc() {
		shown := compose.held if !compose.hidden else {}
		shown.text = strings.clone(shown.text)
		append(&compose.events, shown)
	}
}

// Reads an IBusText, in a variant: its name, attachments, the text, and a list of its attributes.
@(private = "file")
take_text :: proc(args: ^Message_Iter) -> (text: string, target: Range) {
	take_object :: proc(it: ^Message_Iter) -> (inside: Message_Iter, ok: bool) {
		variant := take_inside(it) or_return
		inside = take_inside(&variant) or_return
		take_string(&inside)
		take_inside(&inside)
		return inside, true
	}
	object, ok := take_object(args)
	if !ok do return
	text = take_string(&object)
	list, _ := take_object(&object)
	attributes, _ := take_inside(&list)
	for {
		a := take_object(&attributes) or_break
		type, value := take_uint(&a), take_uint(&a)
		from, to := take_uint(&a), take_uint(&a)
		// What's being converted has a background, or a double line under it.
		UNDERLINE, BACKGROUND, DOUBLE :: 1, 3, 2
		if type != BACKGROUND && (type != UNDERLINE || value != DOUBLE) do continue
		at := 0
		for i in 0 ..< to {
			if i == from do target.lo = at
			at = next_rune(text, at)
		}
		target.hi = at
	}
	return
}

// ---- The document --------------------------------------------------------------------------

composing :: proc() -> bool {
	return compose.doc != nil
}

// The text being composed in `d`, and the part of it being converted.
composed_in :: proc(d: ^Document) -> (range, target: Range) {
	if compose.doc != d do return
	return compose.range, compose.target
}

// Answers the keys pressed since the last frame, and puts what was typed and composed into the text.
compose_apply :: proc(app: ^App) {
	for event in compose.events {
		compose_event(app, event)
		switch e in event {
		case Key_Press:
		case Typed:
			delete(e.text)
		case Composed:
			delete(e.text)
		case Taken_Back:
		}
	}
	clear(&compose.events)
}

compose_event :: proc(app: ^App, event: Compose_Event) {
	if _, is_key := event.(Key_Press); is_key do compose_end(app)
	take_out()
	switch e in event {
	case Key_Press:
		app_key(app, e)
	case Typed:
		app_type(app, e.text)
	case Taken_Back:
		d := box_focused(app)
		if d == nil do return
		text := doc_text(d)
		lo := d.focus
		for _ in 0 ..< abs(e.from) do lo = prev_rune(text, lo) if e.from < 0 else next_rune(text, lo)
		hi := lo
		for _ in 0 ..< e.count do hi = next_rune(text, hi)
		doc_delete(d, lo, hi)
	case Composed:
		d := box_focused(app)
		if e.text == "" || d == nil do return
		lo, hi := doc_sel(d)
		doc_delete(d, lo, hi)
		compose.doc = d
		compose.range = {lo, lo + len(e.text)}
		compose.target = {lo + e.target.lo, lo + e.target.hi}
		doc_overlay(d, lo, lo, e.text)
		doc_select(d, lo + e.caret, lo + e.caret)
		if d == &app.doc {
			app.resting = nil
			app.reveal = .Caret
		}
	}
}

@(private = "file")
take_out :: proc() {
	d := compose.doc
	if d == nil do return
	compose.doc = nil
	doc_overlay(d, compose.range.lo, compose.range.hi, "")
	doc_select(d, compose.range.lo, compose.range.lo)
}

// Settles what is being composed as it stands. Comes before anything else is done with the text.
compose_end :: proc(app: ^App) {
	d := compose.doc
	if d == nil do return
	text := strings.clone(doc_text(d)[compose.range.lo:compose.range.hi])
	take_out()
	doc_insert(d, text)
	if d == &app.find.query do find_changed(app)
	delete(compose.kept)
	compose.kept = text
	if compose.path != nil {
		m, _ := context_call("Reset")
		bus_send(compose.bus, m)
	}
}

// The text box the keyboard writes in, if any.
@(private = "file")
box_focused :: proc(app: ^App) -> ^Document {
	if app.popup != .None do return nil
	switch app.focus {
	case .Editor:
		return &app.doc if app.settings.mode != .Read else nil
	case .Find, .Replace:
		return focused_text(app) if app.find.open else nil
	case .Control, .Preview:
	}
	return nil
}

// ---- Telling -------------------------------------------------------------------------------

// Where the caret is, for the list of candidates to open under.
compose_place :: proc(r: Rect) {
	q, window := px(r), rl.GetWindowPosition()
	if on_wayland() do q = r // counted from the window, in points
	compose.place = {int(q.x + window.x), int(q.y + window.y), max(int(q.width), 1), int(q.height)}
}

// Tells the input method, after each frame, where it is writing.
compose_follow :: proc(app: ^App, box: Id) {
	if compose.path == nil do return
	d := box_focused(app) if rl.IsWindowFocused() else nil
	enter(box if d != nil else 0)
	if d == nil do return
	if compose.place != compose.told_place {
		compose.told_place = compose.place
		m, args := context_call("SetCursorLocationRelative" if on_wayland() else "SetCursorLocation")
		for n in compose.place do put_int(&args, n)
		bus_send(compose.bus, m)
	}
	now := [3]int{d.version, d.anchor, d.focus}
	if !composing() && now != compose.told_context {
		compose.told_context = now
		// The paragraph around the caret is enough.
		text := doc_text(d)
		lo, hi := line_start(text, min(d.anchor, d.focus)), line_end(text, max(d.anchor, d.focus))
		if hi - lo > 4000 do lo, hi = d.focus, d.focus
		m, args := context_call("SetSurroundingText")
		put_text(&args, text[lo:hi])
		put_uint(&args, u32(utf8.rune_count(text[lo:clamp(d.focus, lo, hi)])))
		put_uint(&args, u32(utf8.rune_count(text[lo:clamp(d.anchor, lo, hi)])))
		bus_send(compose.bus, m)
	}

	put_text :: proc(args: ^Message_Iter, text: string) {
		object := put_open(args, 'v', "(sa{sv}sv)")
		body := put_open(&object, 'r')
		put_string(&body, "IBusText")
		put_nothing(&body)
		put_string(&body, text)
		list := put_open(&body, 'v', "(sa{sv}av)")
		inside := put_open(&list, 'r')
		put_string(&inside, "IBusAttrList")
		put_nothing(&inside)
		none := put_open(&inside, 'a', "v")
		put_close(&inside, &none)
		put_close(&list, &inside)
		put_close(&body, &list)
		put_close(&object, &body)
		put_close(args, &object)
	}
	put_nothing :: proc(it: ^Message_Iter) {
		none := put_open(it, 'a', "{sv}")
		put_close(it, &none)
	}
}

@(private = "file")
enter :: proc(box: Id) {
	if box == compose.box do return
	was := compose.box
	compose.box = box
	if (was == 0) != (box == 0) {
		m, _ := context_call("FocusIn" if box != 0 else "FocusOut")
		bus_send(compose.bus, m)
	} else {
		m, _ := context_call("Reset")
		bus_send(compose.bus, m)
	}
	compose.told_context = {}
}
