package ding

// The desktop: its file dialogs, through zenity, opening links, and which app opens Markdown. A dialog
// is another process, checked on each frame, so the window keeps drawing while it is open.

import "core:fmt"
import "core:os"
import "core:strings"

Dialog_Kind :: enum {
	Open,
	Save,
	Export,
}

// What Ding opens, from a dialog or dropped on the window.
MARKDOWN_EXTENSIONS :: []string{".md", ".markdown", ".mdown", ".mkd", ".txt"}

is_markdown :: proc(path: string) -> bool {
	return has_extension(path, MARKDOWN_EXTENSIONS)
}

Dialog :: struct {
	kind:    Dialog_Kind,
	format:  Export, // for an export's
	process: os.Process,
	output:  ^os.File,
}

dialog_start :: proc(kind: Dialog_Kind, suggested: string, format := Export.HTML) -> (d: Dialog, ok: bool) {
	args := make([dynamic]string, context.temp_allocator)
	append(&args, "zenity", "--file-selection")
	filter := fmt.tprintf("--file-filter=Markdown | *%s", strings.join(MARKDOWN_EXTENSIONS, " *", context.temp_allocator))
	switch kind {
	case .Open:
		append(&args, "--title=Open", filter)
	case .Save:
		append(&args, "--title=Save As", "--save", "--confirm-overwrite", filter)
	case .Export:
		append(&args, fmt.tprintf("--title=Export as %v", format), "--save", "--confirm-overwrite")
		append(&args, fmt.tprintf("--file-filter=%v | *%s", format, EXPORT_EXTENSIONS[format]))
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
	return {kind, format, process, r}, true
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
	if is_web_address(url) do open_with_desktop(url)
}

// Opens a file or address in the app the desktop picks for it.
open_with_desktop :: proc(target: string) -> (problem: string) {
	process, err := os.process_start({command = {"xdg-open", target}})
	if err != nil do return os.error_string(err)
	_, _ = os.process_wait(process, 0) // not waited for
	return
}

// ---- Being the default ---------------------------------------------------------------------

APP_ID :: "md.ding.Ding.odin"
MIME_TYPES :: []string{"text/markdown", "text/x-markdown"}

// Whether double-clicking a Markdown file opens another app. False when the desktop can't say, or
// when Ding isn't installed for it to pick.
another_app_opens_markdown :: proc() -> bool {
	state, out, _, err := os.process_exec({command = {"xdg-mime", "query", "default", MIME_TYPES[0]}}, context.temp_allocator)
	return err == nil && state.exit_code == 0 && strings.trim_space(string(out)) != APP_ID + ".desktop"
}

make_default :: proc() -> (problem: string) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, "xdg-mime", "default", APP_ID + ".desktop")
	append(&command, ..MIME_TYPES)
	state, _, _, err := os.process_exec({command = command[:]}, context.temp_allocator)
	if err != nil do return fmt.tprintf("couldn't run xdg-mime: %s", os.error_string(err))
	if state.exit_code != 0 do return fmt.tprintf("xdg-mime failed (exit code %d)", state.exit_code)
	return
}
