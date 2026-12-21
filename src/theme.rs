//! Ding's palette and type: cool paper, blue-black ink, graphite for everything that should
//! recede, and one brass accent (the typewriter's bell) for caret, selection and state.
//! Every colour and type size the app draws comes from here.

use rune::tok::TextStyle;
use rune::{Color, hex};
use rune_kit::{Kit, MarkdownStyle, PaletteSeed};

#[derive(Clone, Copy)]
pub struct Palette {
    /// The window and page.
    pub paper: Color,
    /// A slightly lifted band: prompts and notices.
    pub raised: Color,
    /// Body text.
    pub ink: Color,
    /// Secondary text and Markdown syntax marks.
    pub graphite: Color,
    /// Hairlines.
    pub rule: Color,
    /// The accent: caret, unsaved dot, active mode, links.
    pub brass: Color,
    /// Selection behind ink.
    pub selection: Color,
    /// Hover wash on quiet controls.
    pub hover: Color,
}

fn c(s: &str) -> Color {
    hex(s).expect("palette colours are valid hex")
}

pub fn palette(dark: bool) -> Palette {
    if dark {
        Palette {
            paper: c("#171A21"),
            raised: c("#1E222B"),
            ink: c("#E4E7EC"),
            graphite: c("#6F7787"),
            rule: c("#272C36"),
            brass: c("#D9A441"),
            selection: c("#D9A44138"),
            hover: c("#FFFFFF0D"),
        }
    } else {
        Palette {
            paper: c("#F5F6F8"),
            raised: c("#ECEEF2"),
            ink: c("#1B2230"),
            graphite: c("#8A92A0"),
            rule: c("#E1E4EA"),
            brass: c("#A87916"),
            selection: c("#C8961F33"),
            hover: c("#1B22300D"),
        }
    }
}

// ---- Type ----------------------------------------------------------------------------------

/// The writing desk: IBM Plex Mono (bundled with Rune).
pub const EDITOR: TextStyle = TextStyle::new(14.5, 400.0).mono().lh(25.0);
/// Window chrome: file name, modes.
pub const CHROME: TextStyle = TextStyle::new(13.0, 500.0);
/// The quietest text: word count, hints.
pub const QUIET: TextStyle = TextStyle::new(11.5, 400.0);

/// Preview type is Rune's Markdown at this multiple of its base size (about 15 pt body).
const PREVIEW_SCALE: f32 = 1.15;

/// The printed page: Inter, generous leading, modest heading steps, brass links.
pub fn markdown(p: &Palette) -> MarkdownStyle {
    let mut kit = Kit::from_palette(PaletteSeed { bg: p.paper, fg: p.ink, accent: p.brass })
        .with_text_scale(PREVIEW_SCALE);
    // Code blocks sit on the same lifted paper as the app's bars, not a derived tint.
    kit.c.layer_01 = p.raised;
    kit.c.border_muted = p.rule;
    let heading = |size: f32, lh: f32| TextStyle::new(kit.text_size(size), 600.0).lh(kit.text_size(lh));
    MarkdownStyle::from_kit(&kit)
        .heading_font(1, heading(24.0, 32.0))
        .heading_font(2, heading(18.0, 26.0))
        .heading_font(3, heading(15.0, 22.0))
        .heading_margin(1, 0.0, 14.0)
        .heading_margin(2, 28.0, 10.0)
        .heading_margin(3, 20.0, 8.0)
        .link(p.brass)
        .quote(p.brass, 2.0, 16.0, p.ink)
        .table(p.rule, p.paper)
        .table_outline(None)
        .table_flush_left(true)
}
