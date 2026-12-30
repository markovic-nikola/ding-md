package ding

// What screen readers are told. While one is there, each control describes itself as it is drawn;
// the frame's descriptions form a tree that is offered on the accessibility bus (AT-SPI), and what
// has changed since the frame before is announced. The numbers are AT-SPI's own.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"
import rl "vendor:raylib"

Role :: enum u32 {
	Check_Box         = 7,
	Check_Menu_Item   = 8,
	Column_Header     = 10,
	Frame             = 23,
	Image             = 27,
	Label             = 29,
	List              = 31,
	List_Item         = 32,
	Menu              = 33,
	Menu_Item         = 35,
	Page_Tab          = 37,
	Page_Tab_List     = 38,
	Panel             = 39,
	Button            = 43,
	Radio_Menu_Item   = 45,
	Separator         = 50,
	Status_Bar        = 54,
	Table             = 55,
	Table_Cell        = 56,
	Toggle_Button     = 62,
	Tool_Bar          = 63,
	Application       = 75,
	Entry             = 79,
	Heading           = 83,
	Table_Row         = 90,
	Notification      = 101,
	Block_Quote       = 105,
}

State :: enum u64 {
	Active          = 1,
	Checked         = 4,
	Editable        = 7,
	Enabled         = 8,
	Focusable       = 11,
	Focused         = 12,
	Horizontal      = 14,
	Multi_Line      = 17,
	Pressed         = 20,
	Selectable      = 22,
	Selected        = 23,
	Sensitive       = 24,
	Showing         = 25,
	Single_Line     = 26,
	Visible         = 30,
	Selectable_Text = 38,
	Checkable       = 41,
	Read_Only       = 43,
}
States :: bit_set[State;u64]

Text_Box :: enum {
	None,
	Document,
	Find,
	Replace,
}

Access_Node :: struct {
	id:                      Id,
	parent:                  int, // where in the list; -1 for the window
	role:                    Role,
	name, description, keys: string,
	r:                       Rect,
	states:                  States,
	clicks:                  bool, // it does something when pressed
	text:                    Text_Box,
	origin:                  [2]f32, // where the text of a box starts
	level:                   int, // a heading's
	place, count:            int, // which of how many it is, from 1
	cell:                    [2]int, // a table cell's row and column
	size:                    [2]int, // a table's rows and columns
	first_child, children:   int, // in `kids`
}

@(private = "file")
Tree :: struct {
	nodes: [dynamic]Access_Node,
	kids:  []int,
	index: map[Id]int,
	focus: Id,
	arena: virtual.Arena, // everything above, and the names
}

@(private = "file")
access: struct {
	bus:         Bus,
	ready:       bool, // set by the thread that opened the bus, once it's done
	name:        string, // ours on the bus
	desktop:     [2]string, // what the desktop calls the application's parent: a name and a path
	trees:       [2]Tree,
	now:         int, // which of them the last frame made
	making:      bool,
	inside:      [dynamic]int, // the nodes still open
	dummy:       Access_Node, // written to while nobody listens
	pressed:     Id, // what a screen reader pressed, for the next frame
	active:      bool, // whether the window had the keyboard
	said:        string, // the document's text as last told
	caret:       [2]int,
	application: i32,
}

@(private = "file")
PATH :: "/org/a11y/atspi/accessible/"
@(private = "file")
ROOT :: PATH + "root"
@(private = "file")
NOBODY :: "/org/a11y/atspi/null"
WINDOW :: Id(#hash("window", "fnv64a"))

// ---- The bus -------------------------------------------------------------------------------

// Waits in the background for a screen reader, which may be started at any time.
access_start :: proc() {
	thread.create_and_start(proc() {
		context.allocator = runtime.heap_allocator()
		defer free_all(context.temp_allocator)
		if !dbus_ready() do return
		session := dbus.bus_get_private(SESSION_BUS, nil)
		if session == nil do return
		dbus.connection_set_exit_on_disconnect(session, false)
		dbus.bus_add_match(session, "type='signal',path='/org/a11y/bus',member='PropertiesChanged'", nil)
		for !wanted(session) {
			for {
				if !dbus.connection_read_write(session, -1) do return
				m := dbus.connection_pop_message(session)
				if m == nil do continue
				changed := string(dbus.message_get_member(m)) == "PropertiesChanged"
				dbus.message_unref(m)
				if changed do break
			}
		}
		m, _ := call_make({"org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus"}, "GetAddress")
		answer, it := call_wait(session, m)
		if answer == nil do return
		address := strings.clone_to_cstring(take_string(&it), context.temp_allocator)
		dbus.message_unref(answer)
		bus := dbus.connection_open_private(address, nil)
		if bus == nil || !dbus.bus_register(bus, nil) do return
		dbus.connection_set_exit_on_disconnect(bus, false)
		access.name = strings.clone(string(dbus.bus_get_unique_name(bus)))
		access.bus = bus
		sync.atomic_store(&access.ready, true)
	}, self_cleanup = true)

	wanted :: proc(session: Bus) -> bool {
		for property in ([]string{"IsEnabled", "ScreenReaderEnabled"}) {
			m, args := call_make({"org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties"}, "Get")
			put_string(&args, "org.a11y.Status")
			put_string(&args, property)
			answer, it := call_wait(session, m)
			if answer == nil do continue
			defer dbus.message_unref(answer)
			if value, ok := take_inside(&it); ok && take_bool(&value) do return true
		}
		return false
	}
}

@(private = "file")
listening :: proc() -> bool {
	return sync.atomic_load(&access.ready)
}

// Rests for as long as nothing asks for anything.
access_rest :: proc(milliseconds: int) {
	fd: c.int
	if !listening() || !dbus.connection_get_unix_fd(access.bus, &fd) {
		time.sleep(time.Duration(milliseconds) * time.Millisecond)
		return
	}
	polled := posix.pollfd{fd = posix.FD(fd), events = {.IN}}
	posix.poll(&polled, 1, c.int(milliseconds))
}

// Answers what screen readers have asked; true when the window has to be drawn for it.
access_serve :: proc(app: ^App) -> (acted: bool) {
	if !listening() do return
	tree := &access.trees[access.now]
	if len(tree.nodes) == 0 do return true
	if !dbus.connection_get_is_connected(access.bus) {
		sync.atomic_store(&access.ready, false)
		return
	}
	if access.desktop[0] == "" do join()
	dbus.connection_read_write(access.bus, 0)
	for {
		m := dbus.connection_pop_message(access.bus)
		if m == nil do break
		if dbus.message_get_type(m) == METHOD_CALL {
			if string(dbus.message_get_interface(m)) == "org.a11y.atspi.EditableText" do compose_end(app)
			acted |= answer(app, tree, m)
		}
		dbus.message_unref(m)
	}
	return

	// Puts the application among those on the desktop.
	join :: proc() {
		m, args := call_make({"org.a11y.atspi.Registry", ROOT, "org.a11y.atspi.Socket"}, "Embed")
		put_object(&args, access.name, ROOT)
		reply, it := call_wait(access.bus, m, 1000)
		access.desktop = {"org.a11y.atspi.Registry", ROOT}
		if reply == nil do return
		defer dbus.message_unref(reply)
		if parent, ok := take_inside(&it); ok {
			access.desktop = {strings.clone(take_string(&parent), runtime.heap_allocator()), strings.clone(take_path(&parent), runtime.heap_allocator())}
		}
	}
}

// ---- Telling -------------------------------------------------------------------------------

// Starts a frame's descriptions with the window itself.
access_begin :: proc(app: ^App, w, h: f32) {
	access.making = listening()
	if !access.making do return
	access.now = 1 - access.now
	t := &access.trees[access.now]
	virtual.arena_free_all(&t.arena)
	kept := virtual.arena_allocator(&t.arena)
	t.nodes = make([dynamic]Access_Node, 0, 128, kept)
	t.index = make(map[Id]int, kept)
	if access.inside == nil do access.inside = make([dynamic]int, runtime.heap_allocator())
	clear(&access.inside)
	n := access_open(.Frame, WINDOW, app_title(app), {0, 0, w, h})
	if rl.IsWindowFocused() do n.states += {.Active}
}

access_making :: proc() -> bool {return access.making}

// Describes something with nothing inside; returns the description, to add to until the next one.
access_add :: proc(role: Role, id: Id, name: string, r: Rect, clicks := false) -> ^Access_Node {
	if !access.making do return &access.dummy
	t := &access.trees[access.now]
	parent := access.inside[len(access.inside) - 1] if len(access.inside) > 0 else -1
	append(&t.nodes, Access_Node{id = id, parent = parent, role = role, name = name, r = r, clicks = clicks, states = {.Enabled, .Sensitive, .Visible, .Showing}})
	t.index[id] = len(t.nodes) - 1
	return &t.nodes[len(t.nodes) - 1]
}

// Describes something that holds what's described until `access_close`.
access_open :: proc(role: Role, id: Id, name: string, r: Rect) -> ^Access_Node {
	n := access_add(role, id, name, r)
	if access.making do append(&access.inside, len(access.trees[access.now].nodes) - 1)
	return n
}

access_close :: proc() {
	if access.making do pop(&access.inside)
}

// The one described last.
access_last :: proc() -> ^Access_Node {
	if !access.making do return &access.dummy
	nodes := access.trees[access.now].nodes[:]
	return &nodes[len(nodes) - 1]
}

// Names something once its words are known.
access_name :: proc(id: Id, name: string) {
	if !access.making do return
	t := &access.trees[access.now]
	if at, ok := t.index[id]; ok do t.nodes[at].name = name
}

// Whether a screen reader pressed this in the last frame.
access_pressed :: proc(id: Id) -> bool {
	if access.pressed != id || id == 0 do return false
	access.pressed = 0
	return true
}

// Ends a frame's descriptions, and tells what has changed.
access_end :: proc(app: ^App, focus: Id) {
	if !access.making do return
	access.making = false
	access.pressed = 0
	t, was := &access.trees[access.now], &access.trees[1 - access.now]
	kept := virtual.arena_allocator(&t.arena)
	t.focus = focus
	if at, ok := t.index[focus]; ok && rl.IsWindowFocused() do t.nodes[at].states += {.Focused}
	for &n in t.nodes {
		n.name = strings.clone(n.name, kept)
		n.description = strings.clone(n.description, kept)
		n.keys = strings.clone(n.keys, kept)
		if n.parent >= 0 do t.nodes[n.parent].children += 1
	}
	t.kids = make([]int, len(t.nodes), kept)
	at := 0
	for &n in t.nodes {
		n.first_child = at
		at += n.children
		n.children = 0
	}
	for n, i in t.nodes {
		if n.parent < 0 do continue
		parent := &t.nodes[n.parent]
		t.kids[parent.first_child + parent.children] = i
		parent.children += 1
	}
	if access.desktop[0] != "" && len(was.nodes) > 0 do tell_changes(app, t, was)
}

// Has a screen reader say something that isn't the name of anything.
@(private = "file")
access_say :: proc(words: string) {
	if !listening() || words == "" do return
	m, args := event_make(WINDOW, "Object", "Announcement", "", 1, 0)
	value := put_open(&args, 'v', "s")
	put_string(&value, words)
	put_close(&args, &value)
	event_send(m, &args)
}

// ---- Changes -------------------------------------------------------------------------------

@(private = "file")
path_of :: proc(id: Id) -> string {
	return fmt.tprintf("%s%d", PATH, u64(id))
}

@(private = "file")
event_make :: proc(from: Id, class, event: cstring, detail: string, one, two: int) -> (m: Message, args: Message_Iter) {
	m = dbus.message_new_signal(strings.clone_to_cstring(path_of(from), context.temp_allocator), fmt.ctprintf("org.a11y.atspi.Event.%s", class), event)
	dbus.message_iter_init_append(m, &args)
	put_string(&args, detail)
	put_int(&args, one)
	put_int(&args, two)
	return
}

@(private = "file")
event_send :: proc(m: Message, args: ^Message_Iter) {
	more := put_open(args, 'a', "{sv}") // nothing more to say
	put_close(args, &more)
	bus_send(access.bus, m)
}

// An event that carries a piece of text, or nothing.
@(private = "file")
tell :: proc(from: Id, event: cstring, detail: string, one := 0, two := 0, text: Maybe(string) = nil, class: cstring = "Object") {
	m, args := event_make(from, class, event, detail, one, two)
	words, some := text.?
	value := put_open(&args, 'v', "s" if some else "i")
	if some do put_string(&value, words)
	else do put_int(&value, 0)
	put_close(&args, &value)
	event_send(m, &args)
}

@(private = "file")
tell_child :: proc(parent, child: Id, what: string, at: int) {
	m, args := event_make(parent, "Object", "ChildrenChanged", what, at, 0)
	value := put_open(&args, 'v', "(so)")
	put_object(&value, access.name, path_of(child))
	put_close(&args, &value)
	event_send(m, &args)
}

@(private = "file")
place_among :: proc(t: ^Tree, i: int) -> int {
	n := t.nodes[i]
	if n.parent < 0 do return 0
	parent := t.nodes[n.parent]
	for kid, place in t.kids[parent.first_child:][:parent.children] do if kid == i do return place
	return -1
}

@(private = "file")
tell_changes :: proc(app: ^App, t, was: ^Tree) {
	active := .Active in t.nodes[0].states
	if active != access.active {
		access.active = active
		tell(WINDOW, "Activate" if active else "Deactivate", "", text = app_title(app), class = "Window")
		tell(WINDOW, "StateChanged", "active", int(active))
	}
	// Only the top of what came or went is told; the rest is found inside it.
	for n, i in was.nodes {
		if n.id in t.index || n.parent < 0 do continue
		parent := was.nodes[n.parent].id
		if parent in t.index do tell_child(parent, n.id, "remove", place_among(was, i))
	}
	for n, i in t.nodes {
		before, there := was.index[n.id]
		if !there {
			if n.parent < 0 do continue
			parent := t.nodes[n.parent].id
			if parent in was.index do tell_child(parent, n.id, "add", place_among(t, i))
			continue
		}
		old := was.nodes[before]
		if old.name != n.name do tell(n.id, "PropertyChange", "accessible-name", text = n.name)
		NAMES := [?]struct {
			state: State,
			name:  string,
		}{{.Checked, "checked"}, {.Pressed, "pressed"}, {.Selected, "selected"}, {.Sensitive, "sensitive"}, {.Showing, "showing"}}
		for s in NAMES {
			if (s.state in old.states) != (s.state in n.states) do tell(n.id, "StateChanged", s.name, int(s.state in n.states))
		}
	}
	if at, ok := t.index[id("bar")]; ok {
		before, there := was.index[id("bar")]
		if !there || was.nodes[before].name != t.nodes[at].name do access_say(t.nodes[at].name)
	}
	focused :: proc(t: ^Tree) -> Id {
		at, ok := t.index[t.focus]
		return t.focus if ok && .Focused in t.nodes[at].states else 0
	}
	if from, to := focused(was), focused(t); from != to {
		if from != 0 && from in t.index do tell(from, "StateChanged", "focused", 0)
		if to != 0 do tell(to, "StateChanged", "focused", 1)
	}
	if EDITOR in t.index do tell_text(app)

	tell_text :: proc(app: ^App) {
		d := &app.doc
		text := doc_text(d)
		if access.said != text {
			// One stretch was replaced: what stands before and after it is the same.
			said := access.said
			lo := 0
			for lo < len(said) && lo < len(text) && said[lo] == text[lo] do lo += 1
			for lo > 0 && (lo < len(said) && !utf8.rune_start(said[lo]) || lo < len(text) && !utf8.rune_start(text[lo])) do lo -= 1
			tail := 0
			for tail < min(len(said), len(text)) - lo && said[len(said) - 1 - tail] == text[len(text) - 1 - tail] do tail += 1
			for tail > 0 && !utf8.rune_start(text[len(text) - tail]) do tail -= 1
			gone, new := said[lo:len(said) - tail], text[lo:len(text) - tail]
			start := characters(text[:lo])
			if gone != "" do tell(EDITOR, "TextChanged", "delete", start, characters(gone), gone)
			if new != "" do tell(EDITOR, "TextChanged", "insert", start, characters(new), new)
			delete(access.said, runtime.heap_allocator())
			access.said = strings.clone(text, runtime.heap_allocator())
		}
		caret := [2]int{d.anchor, d.focus}
		if caret == access.caret do return
		if caret[1] != access.caret[1] do tell(EDITOR, "TextCaretMoved", "", characters(text[:d.focus]))
		if caret[0] != caret[1] || access.caret[0] != access.caret[1] do tell(EDITOR, "TextSelectionChanged", "")
		access.caret = caret
	}
}

// ---- Answers -------------------------------------------------------------------------------

@(private = "file")
put_object :: proc(it: ^Message_Iter, name, path: string) {
	object := put_open(it, 'r')
	put_string(&object, name)
	put_path(&object, path)
	put_close(it, &object)
}

// Refers to a node by its place in the list: -1 for the application, less for none.
@(private = "file")
put_node :: proc(it: ^Message_Iter, t: ^Tree, i: int) {
	if i < -1 do put_object(it, "", NOBODY)
	else do put_object(it, access.name, ROOT if i == -1 else path_of(t.nodes[i].id))
}

@(private = "file")
NONE :: -2

// The interfaces a node has; -1 is the application.
@(private = "file")
interfaces :: proc(t: ^Tree, i: int) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	append(&out, "org.a11y.atspi.Accessible")
	if i < 0 {
		append(&out, "org.a11y.atspi.Application")
		return out[:]
	}
	n := t.nodes[i]
	append(&out, "org.a11y.atspi.Component")
	if n.clicks do append(&out, "org.a11y.atspi.Action")
	if n.text != .None do append(&out, "org.a11y.atspi.Text", "org.a11y.atspi.EditableText")
	#partial switch n.role {
	case .Page_Tab_List:
		append(&out, "org.a11y.atspi.Selection")
	case .Table:
		append(&out, "org.a11y.atspi.Table")
	case .Table_Cell, .Column_Header:
		append(&out, "org.a11y.atspi.TableCell")
	}
	return out[:]
}

@(private = "file")
answer :: proc(app: ^App, t: ^Tree, call: Message) -> (acted: bool) {
	path, interface, member := string(dbus.message_get_path(call)), string(dbus.message_get_interface(call)), string(dbus.message_get_member(call))
	fail :: proc(call: Message, name, words: cstring) {
		bus_send(access.bus, dbus.message_new_error(call, name, words))
	}
	at := NONE
	if path == ROOT {
		at = -1
	} else if strings.has_prefix(path, PATH) {
		if number, ok := strconv.parse_u64(path[len(PATH):], 10); ok do at = t.index[Id(number)] or_else NONE
	}
	if path == "/org/a11y/atspi/cache" {
		// Nothing to hand over in one go: each is asked about when it's needed.
		reply := dbus.message_new_method_return(call)
		out: Message_Iter
		dbus.message_iter_init_append(reply, &out)
		list := put_open(&out, 'a', "((so)(so)(so)iiassusau)")
		put_close(&out, &list)
		bus_send(access.bus, reply)
		return
	}
	if at == NONE {
		fail(call, "org.freedesktop.DBus.Error.UnknownObject", "It is no longer there")
		return
	}
	args, out: Message_Iter
	dbus.message_iter_init(call, &args)
	reply := dbus.message_new_method_return(call)
	dbus.message_iter_init_append(reply, &out)
	known := true
	n: ^Access_Node = &t.nodes[at] if at >= 0 else nil
	switch interface {
	case "org.freedesktop.DBus.Properties":
		known = answer_property(app, t, at, member, &args, &out)
	case "org.freedesktop.DBus.Introspectable":
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "<node>")
		for name in interfaces(t, at) do fmt.sbprintf(&b, "<interface name=\"%s\"/>", name)
		strings.write_string(&b, "</node>")
		put_string(&out, strings.to_string(b))
	case "org.freedesktop.DBus.Peer":
	case "org.a11y.atspi.Accessible":
		known = answer_accessible(t, at, member, &args, &out)
	case "org.a11y.atspi.Application":
		if known = member == "GetLocale"; known do put_string(&out, "")
	case:
		known = false
		if n == nil do break
		switch interface {
		case "org.a11y.atspi.Component":
			known, acted = answer_component(app, t, at, member, &args, &out)
		case "org.a11y.atspi.Action":
			known, acted = answer_action(n, member, &args, &out)
		case "org.a11y.atspi.Selection":
			known, acted = answer_selection(t, n, member, &args, &out)
		case "org.a11y.atspi.Table", "org.a11y.atspi.TableCell":
			known = answer_table(t, at, member, &args, &out)
		case "org.a11y.atspi.Text", "org.a11y.atspi.EditableText":
			if n.text != .None do known, acted = answer_text(app, n, member, &args, &out)
		}
	}
	if known {
		bus_send(access.bus, reply)
	} else {
		dbus.message_unref(reply)
		fail(call, "org.freedesktop.DBus.Error.UnknownMethod", "Not something it does")
	}
	return
}

@(private = "file")
answer_property :: proc(app: ^App, t: ^Tree, at: int, member: string, args, out: ^Message_Iter) -> bool {
	interface := take_string(args)
	switch member {
	case "Get":
		return put_property(app, t, at, interface, take_string(args), out)
	case "GetAll":
		table := put_open(out, 'a', "{sv}")
		for name in ([]string{"Name", "Description", "Parent", "ChildCount", "Locale", "AccessibleId", "HelpText", "ToolkitName", "Version", "ToolkitVersion", "AtspiVersion", "Id", "NActions", "CharacterCount", "CaretOffset", "NSelectedChildren", "NRows", "NColumns", "NSelectedRows", "NSelectedColumns", "Caption", "Summary", "ColumnSpan", "RowSpan", "Position", "Table"}) {
			if !has_property(interface, name) do continue
			entry := put_open(&table, 'e')
			put_string(&entry, name)
			put_property(app, t, at, interface, name, &entry)
			put_close(&table, &entry)
		}
		put_close(out, &table)
		return true
	case "Set":
		// The registry numbers the applications.
		if interface == "org.a11y.atspi.Application" && take_string(args) == "Id" {
			if value, ok := take_inside(args); ok do access.application = i32(take_int(&value))
			return true
		}
	}
	return false
}

@(private = "file")
has_property :: proc(interface, name: string) -> bool {
	switch name {
	case "Name", "Description", "Parent", "ChildCount", "Locale", "AccessibleId", "HelpText":
		return interface == "org.a11y.atspi.Accessible"
	case "ToolkitName", "Version", "ToolkitVersion", "AtspiVersion", "Id":
		return interface == "org.a11y.atspi.Application"
	case "NActions":
		return interface == "org.a11y.atspi.Action"
	case "CharacterCount", "CaretOffset":
		return interface == "org.a11y.atspi.Text"
	case "NSelectedChildren":
		return interface == "org.a11y.atspi.Selection"
	case "NRows", "NColumns", "NSelectedRows", "NSelectedColumns", "Caption", "Summary":
		return interface == "org.a11y.atspi.Table"
	case "ColumnSpan", "RowSpan", "Position", "Table":
		return interface == "org.a11y.atspi.TableCell"
	}
	return false
}

@(private = "file")
put_property :: proc(app: ^App, t: ^Tree, at: int, interface, name: string, out: ^Message_Iter) -> bool {
	if !has_property(interface, name) do return false
	text :: proc(out: ^Message_Iter, s: string) {
		value := put_open(out, 'v', "s")
		put_string(&value, s)
		put_close(out, &value)
	}
	number :: proc(out: ^Message_Iter, n: int) {
		value := put_open(out, 'v', "i")
		put_int(&value, n)
		put_close(out, &value)
	}
	node :: proc(out: ^Message_Iter, t: ^Tree, i: int) {
		value := put_open(out, 'v', "(so)")
		put_node(&value, t, i)
		put_close(out, &value)
	}
	switch name {
	case "Name":
		text(out, t.nodes[at].name if at >= 0 else strings.to_lower(APP_NAME, context.temp_allocator))
		return true
	case "ToolkitName":
		text(out, APP_NAME)
		return true
	case "Version", "ToolkitVersion":
		text(out, app_version())
		return true
	case "AtspiVersion":
		text(out, "2.1")
		return true
	case "Locale", "HelpText":
		text(out, "")
		return true
	case "Id":
		number(out, int(access.application))
		return true
	case "ChildCount":
		number(out, t.nodes[at].children if at >= 0 else 1)
		return true
	case "Parent":
		if at >= 0 {
			node(out, t, t.nodes[at].parent)
			return true
		}
		value := put_open(out, 'v', "(so)")
		put_object(&value, access.desktop[0], access.desktop[1])
		put_close(out, &value)
		return true
	case "Description", "AccessibleId":
		text(out, t.nodes[at].description if at >= 0 && name == "Description" else "")
		return true
	}
	if at < 0 do return false
	n := &t.nodes[at]
	switch name {
	case "NActions":
		number(out, 1 if n.clicks else 0)
	case "CharacterCount", "CaretOffset":
		if n.text == .None do return false
		d := box_document(app, n.text)
		s := doc_text(d)
		number(out, characters(s if name == "CharacterCount" else s[:d.focus]))
	case "NSelectedChildren":
		number(out, 1 if selected_child(t, n) != NONE else 0)
	case "NRows":
		number(out, n.size[0])
	case "NColumns":
		number(out, n.size[1])
	case "NSelectedRows", "NSelectedColumns":
		number(out, 0)
	case "ColumnSpan", "RowSpan":
		number(out, 1)
	case "Caption", "Summary":
		node(out, t, NONE)
	case "Table":
		node(out, t, table_of(t, at))
	case "Position":
		value := put_open(out, 'v', "(ii)")
		pair := put_open(&value, 'r')
		put_int(&pair, n.cell[0])
		put_int(&pair, n.cell[1])
		put_close(&value, &pair)
		put_close(out, &value)
	}
	return true
}

@(private = "file")
role_name :: proc(r: Role) -> string {
	if r == .Page_Tab_List do return "page tab list"
	b := strings.builder_make(context.temp_allocator)
	for letter in fmt.tprint(r) do strings.write_rune(&b, ' ' if letter == '_' else unicode.to_lower(letter))
	return strings.to_string(b)
}

@(private = "file")
answer_accessible :: proc(t: ^Tree, at: int, member: string, args, out: ^Message_Iter) -> bool {
	kids: []int
	if at >= 0 do kids = t.kids[t.nodes[at].first_child:][:t.nodes[at].children]
	else do kids = {0}
	role := t.nodes[at].role if at >= 0 else .Application
	switch member {
	case "GetChildAtIndex":
		i := take_int(args)
		put_node(out, t, kids[i] if i >= 0 && i < len(kids) else NONE)
	case "GetChildren":
		list := put_open(out, 'a', "(so)")
		for kid in kids do put_node(&list, t, kid)
		put_close(out, &list)
	case "GetIndexInParent":
		put_int(out, place_among(t, at) if at >= 0 else -1)
	case "GetRelationSet":
		list := put_open(out, 'a', "(ua(so))")
		put_close(out, &list)
	case "GetRole":
		put_uint(out, u32(role))
	case "GetRoleName", "GetLocalizedRoleName":
		put_string(out, role_name(role))
	case "GetState":
		states := transmute(u64)t.nodes[at].states if at >= 0 else 0
		list := put_open(out, 'a', "u")
		put_uint(&list, u32(states))
		put_uint(&list, u32(states >> 32))
		put_close(out, &list)
	case "GetAttributes":
		entries := make([dynamic][2]string, context.temp_allocator)
		if at >= 0 {
			n := t.nodes[at]
			if n.level > 0 do append(&entries, [2]string{"level", fmt.tprint(n.level)})
			if n.count > 0 do append(&entries, [2]string{"posinset", fmt.tprint(n.place)}, [2]string{"setsize", fmt.tprint(n.count)})
			if n.keys != "" do append(&entries, [2]string{"keyshortcuts", n.keys})
		}
		put_table(out, entries[:])
	case "GetApplication":
		put_node(out, t, -1)
	case "GetInterfaces":
		list := put_open(out, 'a', "s")
		for name in interfaces(t, at) do put_string(&list, name)
		put_close(out, &list)
	case:
		return false
	}
	return true
}

// ---- Places --------------------------------------------------------------------------------

// Where places are counted from: 0 the screen, 1 the window, 2 the parent. In pixels.
@(private = "file")
corner :: proc(t: ^Tree, at: int, counted_from: u32) -> [2]f32 {
	switch counted_from {
	case 0:
		return rl.GetWindowPosition()
	case 2:
		if parent := t.nodes[at].parent; parent >= 0 do return -{t.nodes[parent].r.x, t.nodes[parent].r.y} * ui_scale
	}
	return {}
}

@(private = "file")
put_rect :: proc(out: ^Message_Iter, r: Rect, corner: [2]f32) {
	q := px(r)
	put_int(out, int(q.x + corner.x))
	put_int(out, int(q.y + corner.y))
	put_int(out, int(q.width))
	put_int(out, int(q.height))
}

// Takes a place on the screen, the window or the parent, in points of the window.
@(private = "file")
take_place :: proc(t: ^Tree, at: int, args: ^Message_Iter) -> [2]f32 {
	x, y := f32(take_int(args)), f32(take_int(args))
	return ([2]f32{x, y} - corner(t, at, take_uint(args))) / ui_scale
}

@(private = "file")
holds :: proc(r: Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.x < r.x + r.width && p.y >= r.y && p.y < r.y + r.height
}

@(private = "file")
answer_component :: proc(app: ^App, t: ^Tree, at: int, member: string, args, out: ^Message_Iter) -> (known, acted: bool) {
	n := t.nodes[at]
	switch member {
	case "Contains":
		put_bool(out, holds(n.r, take_place(t, at, args)))
	case "GetAccessibleAtPoint":
		p := take_place(t, at, args)
		found := at if holds(n.r, p) else NONE
		// The last one drawn is on top; go down into it.
		for deeper := found != NONE; deeper; {
			deeper = false
			inside := t.nodes[found]
			#reverse for kid in t.kids[inside.first_child:][:inside.children] {
				if !holds(t.nodes[kid].r, p) || .Showing not_in t.nodes[kid].states do continue
				found, deeper = kid, true
				break
			}
		}
		put_node(out, t, found)
	case "GetExtents":
		box := put_open(out, 'r')
		put_rect(&box, n.r, corner(t, at, take_uint(args)))
		put_close(out, &box)
	case "GetPosition":
		q, from := px(n.r), corner(t, at, take_uint(args))
		put_int(out, int(q.x + from.x))
		put_int(out, int(q.y + from.y))
	case "GetSize":
		q := px(n.r)
		put_int(out, int(q.width))
		put_int(out, int(q.height))
	case "GetLayer":
		put_uint(out, 7 if n.role == .Frame else 3) // the window's own layer, or a widget's
	case "GetMDIZOrder":
		z: i16
		dbus.message_iter_append_basic(out, 'n', &z)
	case "GetAlpha":
		put_float(out, 1)
	case "GrabFocus":
		if .Focusable in n.states {
			set_focus(app, n.id)
			acted = true
		}
		put_bool(out, acted)
	case "ScrollTo", "ScrollToPoint":
		put_bool(out, false)
	case:
		return false, false
	}
	return true, acted
}

@(private = "file")
answer_action :: proc(n: ^Access_Node, member: string, args, out: ^Message_Iter) -> (known, acted: bool) {
	switch member {
	case "GetName", "GetLocalizedName":
		put_string(out, "click")
	case "GetDescription":
		put_string(out, "")
	case "GetKeyBinding":
		put_string(out, n.keys)
	case "GetActions":
		list := put_open(out, 'a', "(sss)")
		if n.clicks {
			action := put_open(&list, 'r')
			for words in ([]string{"click", "", n.keys}) do put_string(&action, words)
			put_close(&list, &action)
		}
		put_close(out, &list)
	case "DoAction":
		if n.clicks do access.pressed, acted = n.id, true
		put_bool(out, acted)
	case:
		return false, false
	}
	return true, acted
}

@(private = "file")
selected_child :: proc(t: ^Tree, n: ^Access_Node) -> int {
	for kid in t.kids[n.first_child:][:n.children] do if .Selected in t.nodes[kid].states do return kid
	return NONE
}

@(private = "file")
answer_selection :: proc(t: ^Tree, n: ^Access_Node, member: string, args, out: ^Message_Iter) -> (known, acted: bool) {
	kids := t.kids[n.first_child:][:n.children]
	switch member {
	case "GetSelectedChild":
		put_node(out, t, selected_child(t, n) if take_int(args) == 0 else NONE)
	case "IsChildSelected", "SelectChild":
		i := take_int(args)
		there := i >= 0 && i < len(kids)
		if member == "IsChildSelected" {
			put_bool(out, there && .Selected in t.nodes[kids[i]].states)
		} else {
			if there do access.pressed, acted = t.nodes[kids[i]].id, true
			put_bool(out, there)
		}
	case "DeselectSelectedChild", "DeselectChild", "SelectAll", "ClearSelection":
		put_bool(out, false)
	case:
		return false, false
	}
	return true, acted
}

@(private = "file")
table_of :: proc(t: ^Tree, at: int) -> int {
	for i := at; i >= 0; i = t.nodes[i].parent do if t.nodes[i].role == .Table do return i
	return NONE
}

@(private = "file")
answer_table :: proc(t: ^Tree, at: int, member: string, args, out: ^Message_Iter) -> bool {
	table := table_of(t, at)
	if table < 0 do return false
	size := t.nodes[table].size
	cell_at :: proc(t: ^Tree, table, row, column: int) -> int {
		for n, i in t.nodes[table:] {
			if (n.role == .Table_Cell || n.role == .Column_Header) && n.cell == {row, column} && table_of(t, table + i) == table do return table + i
		}
		return NONE
	}
	switch member {
	case "GetAccessibleAt":
		row := take_int(args)
		put_node(out, t, cell_at(t, table, row, take_int(args)))
	case "GetIndexAt":
		row := take_int(args)
		put_int(out, row * size[1] + take_int(args))
	case "GetRowAtIndex", "GetColumnAtIndex":
		i, columns := take_int(args), max(size[1], 1)
		put_int(out, i / columns if member == "GetRowAtIndex" else i % columns)
	case "GetRowExtentAt", "GetColumnExtentAt":
		put_int(out, 1)
	case "GetRowDescription", "GetColumnDescription":
		name := ""
		if member == "GetColumnDescription" {
			if i := cell_at(t, table, 0, take_int(args)); i >= 0 do name = t.nodes[i].name
		}
		put_string(out, name)
	case "GetRowHeader":
		put_node(out, t, NONE)
	case "GetColumnHeader":
		put_node(out, t, cell_at(t, table, 0, take_int(args)))
	case "GetSelectedRows", "GetSelectedColumns":
		list := put_open(out, 'a', "i")
		put_close(out, &list)
	case "IsRowSelected", "IsColumnSelected", "IsSelected", "AddRowSelection", "AddColumnSelection", "RemoveRowSelection", "RemoveColumnSelection":
		put_bool(out, false)
	case "GetRowColumnExtentsAtIndex":
		i, columns := take_int(args), max(size[1], 1)
		put_bool(out, i >= 0 && i < size[0] * size[1])
		for value in ([]int{i / columns, i % columns, 1, 1}) do put_int(out, value)
		put_bool(out, false)
	case "GetRowColumnSpan":
		cell := t.nodes[at].cell
		for value in ([]int{cell[0], cell[1], 1, 1}) do put_int(out, value)
	case "GetRowHeaderCells", "GetColumnHeaderCells":
		list := put_open(out, 'a', "(so)")
		if member == "GetColumnHeaderCells" && t.nodes[at].cell[0] > 0 do put_node(&list, t, cell_at(t, table, 0, t.nodes[at].cell[1]))
		put_close(out, &list)
	case:
		return false
	}
	return true
}

// ---- Text ----------------------------------------------------------------------------------

// Screen readers count characters; Ding counts bytes.
@(private = "file")
characters :: proc(text: string) -> int {
	return utf8.rune_count(text)
}

@(private = "file")
byte_at :: proc(text: string, character: int) -> int {
	if character < 0 do return len(text)
	left := character
	for _, at in text {
		if left == 0 do return at
		left -= 1
	}
	return len(text)
}

@(private = "file")
box_document :: proc(app: ^App, box: Text_Box) -> ^Document {
	switch box {
	case .None, .Document:
	case .Find:
		return &app.find.query
	case .Replace:
		return &app.find.replacement
	}
	return &app.doc
}

@(private = "file")
box_layout :: proc(app: ^App, box: Text_Box) -> ^Layout {
	if box == .Document do return editor_layout(app)
	return new_clone(label_layout(doc_text(box_document(app, box)), .Medium, CHROME), context.temp_allocator)
}

@(private = "file")
Unit :: enum {
	Character,
	Word,
	Sentence,
	Line,
	Paragraph,
}

// The unit of text around a byte: a word with what follows it, a line as it is wrapped.
@(private = "file")
unit_at :: proc(l: ^Layout, text: string, at: int, unit: Unit) -> Range {
	switch unit {
	case .Character:
		return {at, next_rune(text, at)}
	case .Word:
		lo, hi := at, at
		for lo > 0 && !is_word_rune(rune_at(text, lo) if lo < len(text) else ' ') do lo = prev_rune(text, lo)
		for lo > 0 && is_word_rune(rune_before(text, lo)) do lo = prev_rune(text, lo)
		for hi < len(text) && is_word_rune(rune_at(text, hi)) do hi = next_rune(text, hi)
		for hi < len(text) && !is_word_rune(rune_at(text, hi)) do hi = next_rune(text, hi)
		return {lo, hi}
	case .Sentence, .Paragraph:
		return {line_start(text, at), min(line_end(text, at) + 1, len(text))}
	case .Line:
		line := l.lines[layout_line(l, at)]
		return {line.start, line.end if line.soft else min(line.end + 1, len(text))}
	}
	return {}
}

@(private = "file")
answer_text :: proc(app: ^App, n: ^Access_Node, member: string, args, out: ^Message_Iter) -> (known, acted: bool) {
	d := box_document(app, n.text)
	text := doc_text(d)
	put_range :: proc(out: ^Message_Iter, text: string, r: Range) {
		put_string(out, text[r.lo:r.hi])
		put_int(out, characters(text[:r.lo]))
		put_int(out, characters(text[:r.hi]))
	}
	// Where a stretch of text is in the window; as wide as its lines when it takes several.
	extents :: proc(app: ^App, n: ^Access_Node, lo, hi: int) -> Rect {
		l := box_layout(app, n.text)
		first, last := layout_line(l, lo), layout_line(l, max(hi - 1, lo))
		left, right := max(f32), min(f32)
		for line in l.lines[first:last + 1] {
			spans := line_spans(l, line, max(lo, line.start), min(hi, line.end))
			for s in spans do left, right = min(left, s.x), max(right, s.y)
		}
		if left > right do left, right = 0, 0
		return {n.origin.x + left, n.origin.y + l.lines[first].y, right - left, l.lines[last].y + l.lines[last].h - l.lines[first].y}
	}
	changed :: proc(app: ^App, box: Text_Box) {
		app.resting = nil
		if box == .Document do app.reveal = .Caret
		if box == .Find do find_changed(app)
	}
	known = true
	switch member {
	case "GetText":
		lo := byte_at(text, max(take_int(args), 0))
		hi := byte_at(text, take_int(args))
		put_string(out, text[lo:max(lo, hi)])
	case "GetStringAtOffset":
		at := byte_at(text, take_int(args))
		unit := Unit(min(take_uint(args), u32(max(Unit))))
		put_range(out, text, unit_at(box_layout(app, n.text), text, at, unit))
	case "GetTextAtOffset", "GetTextBeforeOffset", "GetTextAfterOffset":
		at := byte_at(text, take_int(args))
		UNITS := [7]Unit{.Character, .Word, .Word, .Sentence, .Sentence, .Line, .Line}
		unit := UNITS[min(take_uint(args), 6)]
		l := box_layout(app, n.text)
		r := unit_at(l, text, at, unit)
		if member == "GetTextBeforeOffset" do r = unit_at(l, text, prev_rune(text, r.lo), unit) if r.lo > 0 else {0, 0}
		if member == "GetTextAfterOffset" do r = unit_at(l, text, r.hi, unit) if r.hi < len(text) else {len(text), len(text)}
		put_range(out, text, r)
	case "GetCharacterAtOffset":
		at := byte_at(text, take_int(args))
		put_int(out, int(rune_at(text, at)) if at < len(text) else 0)
	case "GetAttributeValue":
		put_string(out, "")
	case "GetAttributes", "GetAttributeRun":
		put_table(out, nil)
		put_int(out, 0)
		put_int(out, characters(text))
	case "GetDefaultAttributes", "GetDefaultAttributeSet":
		put_table(out, nil)
	case "GetCharacterExtents", "GetRangeExtents":
		lo := byte_at(text, take_int(args))
		hi := byte_at(text, take_int(args)) if member == "GetRangeExtents" else next_rune(text, lo)
		// A box fills the window's own places, so its parent's are the window's too.
		from := rl.GetWindowPosition() if take_uint(args) == 0 else [2]f32{}
		put_rect(out, extents(app, n, lo, max(lo, hi)), from)
	case "GetOffsetAtPoint":
		x, y := f32(take_int(args)), f32(take_int(args))
		p := [2]f32{x, y}
		if take_uint(args) == 0 do p -= rl.GetWindowPosition()
		p = p / ui_scale - n.origin
		put_int(out, characters(text[:layout_byte(box_layout(app, n.text), p.x, p.y)]))
	case "GetNSelections":
		put_int(out, 1 if d.anchor != d.focus else 0)
	case "GetSelection":
		lo, hi := doc_sel(d)
		put_int(out, characters(text[:lo]))
		put_int(out, characters(text[:hi]))
	case "SetCaretOffset", "AddSelection", "SetSelection", "RemoveSelection":
		if member == "SetSelection" do take_int(args) // which one; there is only one
		lo, hi := d.focus, d.focus
		if member != "RemoveSelection" {
			lo = byte_at(text, take_int(args))
			hi = lo if member == "SetCaretOffset" else byte_at(text, take_int(args))
		}
		doc_select(d, lo, hi)
		changed(app, n.text)
		acted = true
		put_bool(out, true)
	case "ScrollSubstringTo", "ScrollSubstringToPoint":
		put_bool(out, false)
	case "SetTextContents":
		doc_select(d, 0, len(text))
		doc_insert(d, take_string(args))
		changed(app, n.text)
		acted = true
		put_bool(out, true)
	case "InsertText":
		at := byte_at(text, take_int(args))
		doc_select(d, at, at)
		doc_insert(d, take_string(args))
		changed(app, n.text)
		acted = true
		put_bool(out, true)
	case "CopyText", "CutText", "DeleteText":
		lo := byte_at(text, take_int(args))
		hi := max(lo, byte_at(text, take_int(args)))
		if member != "DeleteText" do clipboard_set(text[lo:hi])
		if member == "CopyText" do break
		doc_delete(d, lo, hi)
		changed(app, n.text)
		acted = true
		put_bool(out, true)
	case "PasteText":
		at := byte_at(text, take_int(args))
		doc_select(d, at, at)
		doc_insert(d, clipboard_get())
		changed(app, n.text)
		acted = true
		put_bool(out, true)
	case:
		known = false
	}
	return
}
