package ding

// The menus: the file's, the view's, and the text's own.

import "core:fmt"
import "core:path/filepath"
import rl "vendor:raylib"

@(private = "file")
Item :: struct {
	label, detail, keys: string,
	action:              Action,
	arg:                 int,
	kind:                enum {
		Item,
		Label,
		Separator,
	},
	check:               enum {
		None,
		Tick,
		Dot,
	},
	disabled:            bool,
	checks:              bool, // it can have a check, now or not
}

menu_id :: proc(i: int) -> Id {
	return id("menu-item", i)
}

menu_items :: proc(app: ^App) -> []Item {
	items := make([dynamic]Item, context.temp_allocator)
	action :: proc(label: string, action: Action, detail := "") -> Item {
		return {label = label, action = action, keys = shortcut_label(action), detail = detail}
	}
	toggle :: proc(label: string, action: Action, on: bool) -> Item {
		return {label = label, action = action, keys = shortcut_label(action), check = .Tick if on else .None, checks = true}
	}
	LINE :: Item{kind = .Separator}
	o := &app.settings
	switch app.popup {
	case .None:
		return nil
	case .File:
		recent := recent_files(app)
		append(&items, Item{label = "Recent" if len(recent) > 0 else "No recent files yet", kind = .Label})
		for i in recent {
			path := o.recent[i]
			append(&items, Item{label = filepath.base(path), detail = home_relative(filepath.dir(path)), action = .Open_Recent, arg = i})
		}
		append(&items, LINE, action("Open…", .Open), action("New", .New), LINE)
		for format in Export do append(&items, Item{label = fmt.tprintf("Export as %v…", format), action = .Export, arg = int(format)})
	case .View:
		append(&items, toggle("Outline", .Outline, o.outline), toggle("Focus on the paragraph", .Focus_Mode, o.focus))
		append(&items, toggle("Check spelling", .Spelling, o.spellcheck), LINE)
		append(&items, action("Bigger text", .Zoom_In), action("Smaller text", .Zoom_Out))
		append(&items, action("Actual size", .Zoom_Reset, detail = fmt.tprintf("Now %.0f%%", o.zoom * 100)), LINE)
		append(&items, Item{label = "Line width", kind = .Label})
		for width in Width {
			append(&items, Item{label = fmt.tprint(width), action = .Set_Width, arg = int(width), checks = true, check = .Dot if o.width == width else .None})
		}
	case .Edit:
		if app.menu_word.hi > app.menu_word.lo {
			suggestions := spell_suggest(doc_text(&app.doc)[app.menu_word.lo:app.menu_word.hi])
			if len(suggestions) == 0 do append(&items, Item{label = "No Guesses Found", disabled = true})
			for s, i in suggestions do append(&items, Item{label = s, action = .Suggestion, arg = i})
			append(&items, LINE, Item{label = "Add to Dictionary", action = .Add_Word}, LINE)
		}
		lo, hi := doc_sel(focused_text(app))
		append(&items, Item{label = "Cut", action = .Cut, disabled = lo == hi}, Item{label = "Copy", action = .Copy, disabled = lo == hi})
		append(&items, Item{label = "Paste", action = .Paste}, Item{label = "Select All", action = .Select_All})
		append(&items, LINE, Item{label = "Spellcheck", action = .Spelling, checks = true, check = .Tick if o.spellcheck else .None})
		return items[:]
	}
	if app.elsewhere {
		append(&items, LINE, Item{label = "Open Markdown files with " + APP_NAME, detail = "When you double-click them", action = .Make_Default})
	}
	append(&items, LINE, Item{label = fmt.tprintf("%s %s", APP_NAME, app_version()), kind = .Label})
	return items[:]
}

MENU_TOP :: f32(45)

// Draws the open menu and answers the mouse and the keys; returns where it is. `answers` is false
// in the frame that opens it, so the click that did so doesn't choose or close anything.
draw_menu :: proc(app: ^App, anchors: [Popup]f32, w, h: f32, answers: bool, p: Palette) -> (r: Rect) {
	items := menu_items(app)
	PAD :: f32(4)
	LEFT, RIGHT :: f32(12), f32(6) // inside a row
	MARK :: f32(16) // the ticks' column, at the right
	item_height :: proc(i: Item) -> f32 {
		switch i.kind {
		case .Item:
			return 42 if i.detail != "" else 28
		case .Label:
			return 26
		case .Separator:
			return 9
		}
		return 0
	}
	height := 2 * PAD
	natural: f32
	for i in items {
		height += item_height(i)
		row := max(text_width(i.label, .Medium, CHROME), text_width(i.detail, .Regular, MENU_SMALL))
		if i.keys != "" do row += 24 + text_width(i.keys, .Medium, MENU_SMALL)
		natural = max(natural, row + LEFT + RIGHT + MARK + 8)
	}
	narrowest := [Popup]f32{.None = 0, .File = 300, .View = 260, .Edit = 180}
	width := clamp(natural, narrowest[app.popup], 420)
	x, y := anchors[app.popup], MENU_TOP
	if app.popup == .Edit {
		x, y = app.menu_place.x, app.menu_place.y
		if y + height > h - 8 do y -= height
	}
	r = {clamp(x, 8, max(w - width - 8, 8)), clamp(y, 8, max(h - height - 8, 8)), width, height}
	fill_panel(r, 6, p)

	access_open(.Menu, id("menu"), "", r)
	defer access_close()

	step := 0
	enter := false
	if answers {
		for k in ui.keys {
			#partial switch k.key {
			case .DOWN:
				step = 1
			case .UP:
				step = -1
			case .HOME:
				app.menu_at, step = -1, 1
			case .END:
				app.menu_at, step = len(items), -1
			case .ENTER, .KP_ENTER:
				enter = true
			}
		}
	}
	if step != 0 {
		at := app.menu_at
		if at < 0 && step < 0 do at = 0
		for _ in items {
			at = (at + step + len(items)) %% len(items)
			if items[at].kind == .Item && !items[at].disabled do break
		}
		app.menu_at = at
	}

	chosen := -1
	y = r.y + PAD
	for item, i in items {
		ih := item_height(item)
		row := Rect{r.x + PAD, y, r.width - 2 * PAD, ih}
		y += ih
		text_x := r.x + PAD + LEFT - 2
		switch item.kind {
		case .Separator:
			fill_rect({r.x, row.y + 4, r.width, 1}, p.rule)
			access_add(.Separator, menu_id(i), "", row)
			continue
		case .Label:
			draw_text(item.label, text_x, row.y + ih / 2, .Regular, MENU_SMALL, p.graphite)
			access_add(.Label, menu_id(i), item.label, row)
			continue
		case .Item:
		}
		told := access_add(.Menu_Item, menu_id(i), item.label, row, clicks = !item.disabled)
		told.description, told.keys = item.detail, item.keys
		told.states += {.Focusable}
		if item.disabled do told.states -= {.Enabled, .Sensitive}
		if item.checks || item.check != .None {
			told.role = .Radio_Menu_Item if item.action == .Set_Width else .Check_Menu_Item
			told.states += {.Checkable}
			if item.check != .None do told.states += {.Checked}
		}
		if access_pressed(menu_id(i)) do chosen = i
		if inside(row) && !item.disabled {
			ui.pointer = .POINTING_HAND
			if rl.GetMouseDelta() != {} do app.menu_at = i
			if answers && ui.released do chosen = i
		}
		if app.menu_at == i {
			fill_round(row, 4, p.hover)
			if enter do chosen = i
		}
		mark_x := row.x + row.width - RIGHT - MARK
		label_y := row.y + (ih / 2 if item.detail == "" else 14)
		keys_w := text_width(item.keys, .Medium, MENU_SMALL)
		room := mark_x - 6 - text_x - (keys_w + 12 if keys_w > 0 else 0)
		draw_text_fit(item.label, text_x, label_y, room, .Medium, CHROME, p.graphite if item.disabled else p.ink)
		if item.detail != "" do draw_text_fit(item.detail, text_x, row.y + 30, room, .Regular, MENU_SMALL, p.graphite)
		draw_text(item.keys, mark_x - 6 - keys_w, label_y, .Medium, MENU_SMALL, p.graphite)
		cx, cy := mark_x + MARK / 2, label_y
		switch item.check {
		case .None:
		case .Tick:
			stroke_line(cx - 4, cy + 0.5, cx - 1.4, cy + 3.2, 1.5, p.brass)
			stroke_line(cx - 1.4, cy + 3.2, cx + 4.2, cy - 3.2, 1.5, p.brass)
		case .Dot:
			fill_circle(cx, cy, 3, p.brass)
		}
	}
	if chosen >= 0 {
		later(app, items[chosen].action, items[chosen].arg)
	} else if answers && (ui.pressed || ui.right_pressed) && !inside(r) {
		app.popup = .None
	}
	return
}

@(private = "file")
MENU_SMALL :: f32(11)
