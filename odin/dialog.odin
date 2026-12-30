package ding

// The desktop's own file dialogs, through zenity, and opening links. The dialog is another
// process, checked on each frame, so the window keeps drawing while it is open.

import "core:os"
import "core:strings"
import "core:fmt"

Dialog_Kind :: enum {
	Open,
	Save,
}

Dialog :: struct {
	kind:    Dialog_Kind,
	process: os.Process,
	output:  ^os.File,
}

dialog_start :: proc(kind: Dialog_Kind, suggested: string) -> (d: Dialog, ok: bool) {
	args := make([dynamic]string, context.temp_allocator)
	append(&args, "zenity", "--file-selection")
	switch kind {
	case .Open:
		append(&args, "--title=Open", "--file-filter=Markdown | *.md *.markdown *.mdown *.txt", "--file-filter=All files | *")
	case .Save:
		append(&args, "--title=Save as", "--save", "--confirm-overwrite")
	}
	if suggested != "" do append(&args, fmt.tprintf("--filename=%s", suggested))
	r, w, pipe_err := os.pipe()
	if pipe_err != nil do return
	defer os.close(w)
	process, err := os.process_start({command = args[:], stdout = w})
	if err != nil {
		os.close(r)
		return
	}
	return {kind, process, r}, true
}

// The path chosen, once the dialog has closed; "" when it was cancelled.
dialog_poll :: proc(d: ^Dialog) -> (path: string, done: bool) {
	state, err := os.process_wait(d.process, 0)
	if err != nil do return "", false
	defer os.close(d.output)
	data, _ := os.read_entire_file(d.output, context.temp_allocator)
	if state.exit_code != 0 do return "", true
	return strings.trim_right(string(data), "\r\n"), true
}

// Opens a web or mail address in the app the desktop picks. Anything else in a document's link is
// left alone, so reading a file can't start a program.
open_address :: proc(url: string) {
	if !is_web_address(url) do return
	process, err := os.process_start({command = {"xdg-open", url}})
	if err == nil do _, _ = os.process_wait(process, 0) // not waited for
}
