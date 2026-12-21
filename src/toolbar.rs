//! Live mode's formatting toolbar, and the shortcuts it shows: the single table of tools,
//! their labels and keys.

use rune::{El, Icon, KeyEvent, Span, Tx, el, icon, row, text};
use rune::tok::TextStyle;

use crate::app::State;
use crate::format::{self, Format};
use crate::theme::Palette;

/// What a tool's button shows.
enum Face {
    /// Letters, styled as what they do: bold B, italic I…
    Letters(&'static str, fn(El) -> El),
    Icon(&'static Icon),
}

struct Tool {
    format: Format,
    name: &'static str,
    face: Face,
    /// Ctrl plus this letter, and Shift when the flag is set.
    key: Option<(char, bool)>,
}

/// In toolbar order; `None` separates groups.
const TOOLS: &[Option<Tool>] = &[
    Some(Tool { format: Format::Heading(1), name: "Heading 1", face: Face::Letters("H1", |t| t), key: None }),
    Some(Tool { format: Format::Heading(2), name: "Heading 2", face: Face::Letters("H2", |t| t), key: None }),
    Some(Tool { format: Format::Heading(3), name: "Heading 3", face: Face::Letters("H3", |t| t), key: None }),
    None,
    Some(Tool { format: Format::Bold, name: "Bold", face: Face::Letters("B", |t| t.spans([Span::new(0, 1).weight(750.0)])), key: Some(('b', false)) }),
    Some(Tool { format: Format::Italic, name: "Italic", face: Face::Letters("I", |t| t.spans([Span::new(0, 1).italic()])), key: Some(('i', false)) }),
    Some(Tool { format: Format::Strike, name: "Strikethrough", face: Face::Letters("S", |t| t.strike(0, 1, None)), key: Some(('x', true)) }),
    Some(Tool { format: Format::Code, name: "Code", face: Face::Icon(&CODE), key: Some(('e', false)) }),
    Some(Tool { format: Format::Link, name: "Link", face: Face::Icon(&LINK), key: Some(('k', false)) }),
    None,
    Some(Tool { format: Format::Bullets, name: "Bulleted list", face: Face::Icon(&BULLETS), key: None }),
    Some(Tool { format: Format::Numbers, name: "Numbered list", face: Face::Icon(&NUMBERS), key: None }),
    Some(Tool { format: Format::Tasks, name: "Task list", face: Face::Icon(&TASKS), key: None }),
    Some(Tool { format: Format::Quote, name: "Quote", face: Face::Icon(&QUOTE), key: None }),
    Some(Tool { format: Format::CodeBlock, name: "Code block", face: Face::Icon(&CODE_BLOCK), key: None }),
];

const BUTTON: f32 = 30.0;
const LETTERS: TextStyle = TextStyle::new(13.0, 600.0);

/// The format a key event asks for, if it is one of the toolbar's shortcuts.
pub fn shortcut(ev: &KeyEvent) -> Option<Format> {
    TOOLS
        .iter()
        .flatten()
        .find(|t| t.key.is_some_and(|(c, shift)| ev.is_command(c) && ev.mods.shift == shift))
        .map(|t| t.format)
}

/// The toolbar; a tool turns brass while the selection already has its format.
pub fn toolbar(s: &State, p: &Palette) -> El {
    let doc = &s.doc;
    let sel = doc.edit.range();
    let mut bar = row().key("toolbar").role("toolbar").label("Formatting").items_center().gap(2.0);
    for tool in TOOLS {
        let Some(tool) = tool else {
            bar = bar.child(el().a11y_hidden().w(1.0).h(16.0).mx(8.0).fill(p.rule));
            continue;
        };
        let on = format::active(&doc.text, sel, &doc.marks, tool.format);
        let ink = if on { p.brass } else { p.graphite };
        let face = match tool.face {
            Face::Letters(letters, style) => style(text(letters).font(LETTERS).color(ink)),
            Face::Icon(glyph) => icon(glyph, 16.0).color(ink),
        };
        let format = tool.format;
        let mut button = el()
            .key(format!("tool-{}", tool.name))
            .role("button")
            .label(tool.name)
            .checked(on)
            .size(BUTTON, BUTTON)
            .center()
            .radius(6.0)
            .hover_fill(p.hover)
            .help(tool.name)
            .on_press(move |s: &mut State, tx: &mut Tx| s.format(format, tx))
            .child(face);
        if let Some((c, shift)) = tool.key {
            let letter = c.to_ascii_uppercase().to_string();
            let keys: Vec<String> = ["Ctrl"].into_iter().chain(shift.then_some("Shift")).map(String::from).chain([letter]).collect();
            button = button.shortcut_hint(keys.join("+")).help_keys(keys);
        }
        bar = bar.child(button);
    }
    // Pressing a tool leaves the caret in the editor.
    bar.preserve_focus_on_press(true)
}

// ---- Icons: a 16-unit grid, 1.3 strokes, drawn to sit with Inter at 13 pt ------------------

static CODE: Icon = Icon {
    name: "ding-code",
    view: 16.0,
    body: r#"<path d="M5.5 4.5L2 8l3.5 3.5M10.5 4.5L14 8l-3.5 3.5" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/>"#,
};
static LINK: Icon = Icon {
    name: "ding-link",
    view: 16.0,
    body: r#"<g transform="rotate(-45 8 8)" fill="none" stroke="currentColor" stroke-width="1.3"><rect x="1.25" y="6" width="7.5" height="4" rx="2"/><rect x="7.25" y="6" width="7.5" height="4" rx="2"/></g>"#,
};
static BULLETS: Icon = Icon {
    name: "ding-bullets",
    view: 16.0,
    body: r#"<g fill="currentColor"><circle cx="3" cy="4" r="1.1"/><circle cx="3" cy="8" r="1.1"/><circle cx="3" cy="12" r="1.1"/></g><path d="M6.5 4h7M6.5 8h7M6.5 12h7" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/>"#,
};
static NUMBERS: Icon = Icon {
    name: "ding-numbers",
    view: 16.0,
    body: r#"<path d="M2.4 3.1l1.1-.6v3.6M2.2 9.9c.3-.7 2.1-.8 2.1.3 0 .9-2.1 1.5-2.1 2.7h2.2" fill="none" stroke="currentColor" stroke-width="1" stroke-linecap="round" stroke-linejoin="round"/><path d="M7 4.3h6.5M7 8h6.5M7 11.7h6.5" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/>"#,
};
static TASKS: Icon = Icon {
    name: "ding-tasks",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round"><rect x="1.75" y="2.25" width="3.5" height="3.5" rx="0.8" stroke-width="1.1"/><rect x="1.75" y="10.25" width="3.5" height="3.5" rx="0.8" stroke-width="1.1"/><path d="M2.6 4l.7.7 1.2-1.5" stroke-width="1"/><path d="M7.5 4h6M7.5 12h6" stroke-width="1.3"/></g>"#,
};
static QUOTE: Icon = Icon {
    name: "ding-quote",
    view: 16.0,
    body: r#"<path d="M3 3v10" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/><path d="M6.5 5h7M6.5 8h7M6.5 11h4.5" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/>"#,
};
static CODE_BLOCK: Icon = Icon {
    name: "ding-code-block",
    view: 16.0,
    body: r#"<rect x="1.75" y="2.75" width="12.5" height="10.5" rx="2" fill="none" stroke="currentColor" stroke-width="1.3"/><path d="M6.5 6.25L4.75 8l1.75 1.75M9.5 6.25L11.25 8 9.5 9.75" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linecap="round" stroke-linejoin="round"/>"#,
};
