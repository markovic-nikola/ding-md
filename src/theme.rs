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
    /// Find matches, and the current one.
    pub match_other: Color,
    pub match_current: Color,
    /// Text outside the paragraph being written, in focus mode.
    pub dim: Color,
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
            match_other: c("#D9A44133"),
            match_current: c("#D9A44180"),
            dim: c("#E4E7EC47"),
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
            match_other: c("#C8961F30"),
            match_current: c("#C8961F70"),
            dim: c("#1B22304D"),
        }
    }
}

// ---- Type ----------------------------------------------------------------------------------

/// The writing desk: IBM Plex Mono (bundled with Rune), at `zoom` times its size.
pub fn editor(zoom: f32) -> TextStyle {
    TextStyle::new(14.5 * zoom, 400.0).mono().lh(25.0 * zoom)
}
/// Window chrome: file name, modes.
pub const CHROME: TextStyle = TextStyle::new(13.0, 500.0);
/// The quietest text: word count, hints.
pub const QUIET: TextStyle = TextStyle::new(11.5, 400.0);

/// Preview type is Rune's Markdown at this multiple of its base size (about 15 pt body).
const PREVIEW_SCALE: f32 = 1.15;
/// Heading levels 1–3 as (size, line height) before scaling; deeper levels use level 3.
const HEADINGS: [(f32, f32); 3] = [(24.0, 32.0), (18.0, 26.0), (15.0, 22.0)];

/// The window's own controls, such as menus: their type doesn't zoom.
pub fn chrome_kit(p: &Palette) -> Kit {
    let mut kit = Kit::from_palette(PaletteSeed { bg: p.paper, fg: p.ink, accent: p.brass });
    kit.c.border_muted = p.rule;
    kit
}

/// The page at `zoom` times its size.
fn kit(p: &Palette, zoom: f32) -> Kit {
    let mut kit = chrome_kit(p).with_text_scale(PREVIEW_SCALE * zoom);
    // Code blocks sit on the same lifted paper as the app's bars, not a derived tint.
    kit.c.layer_01 = p.raised;
    kit
}

fn heading(kit: &Kit, level: u8) -> TextStyle {
    let (size, lh) = HEADINGS[usize::from(level.clamp(1, 3)) - 1];
    TextStyle::new(kit.text_size(size), 600.0).lh(kit.text_size(lh))
}

/// The printed page: Inter, generous leading, modest heading steps, brass links.
pub fn markdown(p: &Palette, zoom: f32) -> MarkdownStyle {
    let kit = kit(p, zoom);
    MarkdownStyle::from_kit(&kit)
        .heading_font(1, heading(&kit, 1))
        .heading_font(2, heading(&kit, 2))
        .heading_font(3, heading(&kit, 3))
        .heading_margin(1, 0.0, 14.0 * zoom)
        .heading_margin(2, 28.0 * zoom, 10.0 * zoom)
        .heading_margin(3, 20.0 * zoom, 8.0 * zoom)
        .link(p.brass)
        .quote(p.brass, 2.0, 16.0, p.ink)
        .table(p.rule, p.paper)
        .table_outline(None)
        .table_flush_left(true)
}

/// Live mode's type: the preview's page, so text looks the same whichever way you read it.
pub struct Page {
    pub body: TextStyle,
    headings: [TextStyle; 3],
    /// Inline code and code blocks.
    pub code_size: f32,
}

impl Page {
    pub fn heading(&self, level: u8) -> TextStyle {
        self.headings[usize::from(level.clamp(1, 3)) - 1]
    }
}

pub fn page(p: &Palette, zoom: f32) -> Page {
    let kit = kit(p, zoom);
    let body = MarkdownStyle::from_kit(&kit).body_text_style();
    Page { body, headings: [1, 2, 3].map(|l| heading(&kit, l)), code_size: body.size * 0.9 }
}
