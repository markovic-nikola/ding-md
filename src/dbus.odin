package ding

// D-Bus, through the system's libdbus, for screen readers and input methods. Loaded when first
// needed; without it, or without a bus, neither is there.

import "base:runtime"
import "core:c"
import "core:dynlib"
import "core:reflect"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"

Bus :: distinct rawptr
Message :: distinct rawptr

Message_Iter :: struct {
	opaque: [16]rawptr, // DBusMessageIter takes 14 at most
}

@(private = "file")
Dbus :: struct {
	threads_init_default:                 proc "c" () -> b32,
	bus_get_private:                      proc "c" (type: c.int, error: rawptr) -> Bus,
	bus_register:                         proc "c" (bus: Bus, error: rawptr) -> b32,
	bus_get_unique_name:                  proc "c" (bus: Bus) -> cstring,
	bus_add_match:                        proc "c" (bus: Bus, rule: cstring, error: rawptr),
	connection_open_private:              proc "c" (address: cstring, error: rawptr) -> Bus,
	connection_set_exit_on_disconnect:    proc "c" (bus: Bus, exits: b32),
	connection_get_is_connected:          proc "c" (bus: Bus) -> b32,
	connection_get_unix_fd:               proc "c" (bus: Bus, fd: ^c.int) -> b32,
	connection_read_write:                proc "c" (bus: Bus, milliseconds: c.int) -> b32,
	connection_pop_message:               proc "c" (bus: Bus) -> Message,
	connection_send:                      proc "c" (bus: Bus, m: Message, serial: ^u32) -> b32,
	connection_send_with_reply_and_block: proc "c" (bus: Bus, m: Message, milliseconds: c.int, error: rawptr) -> Message,
	connection_flush:                     proc "c" (bus: Bus),
	message_new_method_call:              proc "c" (name, path, interface, member: cstring) -> Message,
	message_new_method_return:            proc "c" (call: Message) -> Message,
	message_new_error:                    proc "c" (call: Message, name, words: cstring) -> Message,
	message_new_signal:                   proc "c" (path, interface, member: cstring) -> Message,
	message_unref:                        proc "c" (m: Message),
	message_get_type:                     proc "c" (m: Message) -> c.int,
	message_get_path:                     proc "c" (m: Message) -> cstring,
	message_get_interface:                proc "c" (m: Message) -> cstring,
	message_get_member:                   proc "c" (m: Message) -> cstring,
	message_iter_init:                    proc "c" (m: Message, it: ^Message_Iter) -> b32,
	message_iter_init_append:             proc "c" (m: Message, it: ^Message_Iter),
	message_iter_get_arg_type:            proc "c" (it: ^Message_Iter) -> c.int,
	message_iter_get_basic:               proc "c" (it: ^Message_Iter, value: rawptr),
	message_iter_next:                    proc "c" (it: ^Message_Iter) -> b32,
	message_iter_recurse:                 proc "c" (it, inside: ^Message_Iter),
	message_iter_append_basic:            proc "c" (it: ^Message_Iter, type: c.int, value: rawptr) -> b32,
	message_iter_open_container:          proc "c" (it: ^Message_Iter, type: c.int, signature: cstring, inside: ^Message_Iter) -> b32,
	message_iter_close_container:         proc "c" (it, inside: ^Message_Iter) -> b32,
	library:                              dynlib.Library,
}

dbus: Dbus

SESSION_BUS :: 0
METHOD_CALL, SIGNAL :: 1, 4

dbus_ready :: proc() -> bool {
	@(static) once: sync.Once
	@(static) ready: bool
	sync.once_do(&once, proc() {
		context = runtime.default_context()
		found, _ := dynlib.initialize_symbols(&dbus, "libdbus-1.so.3", "dbus_", "library")
		ready = found == len(reflect.struct_field_names(Dbus)) - 1 && bool(dbus.threads_init_default())
	})
	return ready
}

// ---- Writing -------------------------------------------------------------------------------

put_int :: proc(it: ^Message_Iter, n: int) {
	n := i32(n)
	dbus.message_iter_append_basic(it, 'i', &n)
}

put_uint :: proc(it: ^Message_Iter, n: u32) {
	n := n
	dbus.message_iter_append_basic(it, 'u', &n)
}

put_bool :: proc(it: ^Message_Iter, on: bool) {
	on := b32(on)
	dbus.message_iter_append_basic(it, 'b', &on)
}

put_float :: proc(it: ^Message_Iter, x: f64) {
	x := x
	dbus.message_iter_append_basic(it, 'd', &x)
}

put_string :: proc(it: ^Message_Iter, s: string) {
	// libdbus ends the program over text that isn't UTF-8.
	s := s
	if !utf8.valid_string(s) || strings.index_byte(s, 0) >= 0 {
		b := strings.builder_make(context.temp_allocator)
		for r in s do strings.write_rune(&b, r if r != 0 else utf8.RUNE_ERROR)
		s = strings.to_string(b)
	}
	text := strings.clone_to_cstring(s, context.temp_allocator)
	dbus.message_iter_append_basic(it, 's', &text)
}

put_path :: proc(it: ^Message_Iter, path: string) {
	text := strings.clone_to_cstring(path, context.temp_allocator)
	dbus.message_iter_append_basic(it, 'o', &text)
}

// A container is written between `put_open` and `put_close`; `signature` is of what's in it, for
// an array ('a') or a variant ('v'), and nil for a structure ('r') or an entry of a table ('e').
put_open :: proc(it: ^Message_Iter, type: rune, signature: cstring = nil) -> (inside: Message_Iter) {
	dbus.message_iter_open_container(it, c.int(type), signature, &inside)
	return
}

put_close :: proc(it: ^Message_Iter, inside: ^Message_Iter) {
	dbus.message_iter_close_container(it, inside)
}

put_table :: proc(it: ^Message_Iter, entries: [][2]string) {
	table := put_open(it, 'a', "{ss}")
	for e in entries {
		entry := put_open(&table, 'e')
		put_string(&entry, e[0])
		put_string(&entry, e[1])
		put_close(&table, &entry)
	}
	put_close(it, &table)
}

// ---- Reading -------------------------------------------------------------------------------

// Takes the next value, when it is of that type; the zero value otherwise.
take_basic :: proc(it: ^Message_Iter, type: rune, $T: typeid) -> (value: T) {
	if dbus.message_iter_get_arg_type(it) == c.int(type) do dbus.message_iter_get_basic(it, &value)
	dbus.message_iter_next(it)
	return
}

take_int :: proc(it: ^Message_Iter) -> int {return int(take_basic(it, 'i', i32))}
take_uint :: proc(it: ^Message_Iter) -> u32 {return take_basic(it, 'u', u32)}
take_bool :: proc(it: ^Message_Iter) -> bool {return bool(take_basic(it, 'b', b32))}

// Text lives as long as its message.
take_string :: proc(it: ^Message_Iter) -> string {return string(take_basic(it, 's', cstring))}
take_path :: proc(it: ^Message_Iter) -> string {return string(take_basic(it, 'o', cstring))}

// Steps into the next value, a structure, array or variant.
take_inside :: proc(it: ^Message_Iter) -> (inside: Message_Iter, ok: bool) {
	switch rune(dbus.message_iter_get_arg_type(it)) {
	case 'r', 'a', 'v', 'e':
		dbus.message_iter_recurse(it, &inside)
		ok = true
	}
	dbus.message_iter_next(it)
	return
}

// ---- Calling -------------------------------------------------------------------------------

Bus_Object :: struct {
	name, path, interface: cstring,
}

call_make :: proc(on: Bus_Object, member: cstring) -> (m: Message, it: Message_Iter) {
	m = dbus.message_new_method_call(on.name, on.path, on.interface, member)
	dbus.message_iter_init_append(m, &it)
	return
}

// Sends a call and waits for its answer, which the caller lets go of with `message_unref`; nil when
// none came.
call_wait :: proc(bus: Bus, m: Message, milliseconds := 3000) -> (answer: Message, it: Message_Iter) {
	answer = dbus.connection_send_with_reply_and_block(bus, m, c.int(milliseconds), nil)
	dbus.message_unref(m)
	if answer != nil do dbus.message_iter_init(answer, &it)
	return
}

bus_send :: proc(bus: Bus, m: Message) {
	dbus.connection_send(bus, m, nil)
	dbus.message_unref(m)
}
