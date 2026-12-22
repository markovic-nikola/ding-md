//! Export: the document as a web page or a PDF, in Read mode's type and Ding's colours. Both
//! come from one HTML rendering; the PDF lays that page out on A4 sheets.

use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::Path;

use base64::Engine as _;
use pulldown_cmark::{CowStr, Event, Options, Parser, Tag, TagEnd, html};

use crate::pictures::local_file;
use crate::theme::{Palette, palette};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Export {
    Html,
    Pdf,
}

impl Export {
    pub const ALL: [Export; 2] = [Export::Html, Export::Pdf];

    pub fn extension(self) -> &'static str {
        match self {
            Export::Html => "html",
            Export::Pdf => "pdf",
        }
    }

    /// The name people know the format by.
    pub fn name(self) -> &'static str {
        match self {
            Export::Html => "HTML",
            Export::Pdf => "PDF",
        }
    }

    /// The document `text` (titled `title`, saved at `doc`) in this format.
    pub fn render(self, text: &str, title: &str, doc: Option<&Path>) -> Result<Vec<u8>, String> {
        match self {
            Export::Html => Ok(web_page(text, title, doc).into_bytes()),
            Export::Pdf => pdf(text, title, doc),
        }
    }
}

/// A4, in millimetres, and the margins around the words.
const PAGE: (f32, f32) = (210.0, 297.0);
const MARGIN: (f32, f32) = (20.0, 22.0);
/// The widest a picture gets on a PDF page, in CSS pixels (96 to the inch): the space between
/// the margins.
const PDF_PICTURE_W: f32 = (PAGE.0 - 2.0 * MARGIN.1) / 25.4 * 96.0;

/// A web page that stands on its own: local pictures are carried inside it, and it follows the
/// reader's light or dark setting.
pub fn web_page(text: &str, title: &str, doc: Option<&Path>) -> String {
    let body = body(text, |source, alt| {
        let src = match local_file(doc, source).and_then(|path| Some((std::fs::read(&path).ok()?, path))) {
            Some((bytes, path)) => format!("data:{};base64,{}", mime(&path), base64::engine::general_purpose::STANDARD.encode(bytes)),
            None => source.to_string(),
        };
        format!(r#"<img src="{}" alt="{}">"#, escape(&src), escape(alt))
    });
    let css = format!(
        "{TYPE}{SCREEN}{}\n@media (prefers-color-scheme: dark) {{\n{}}}\n",
        colours(&palette(false), false),
        colours(&palette(true), false)
    );
    page(title, &css, &body)
}

/// A PDF of the document on A4 pages, numbered.
pub fn pdf(text: &str, title: &str, doc: Option<&Path>) -> Result<Vec<u8>, String> {
    use printpdf::{Base64OrRaw, GeneratePdfOptions, PdfDocument, PdfSaveOptions, RawImage};

    let mut images = BTreeMap::new();
    let body = body(text, |source, alt| {
        let Some(path) = local_file(doc, source) else { return escape(alt) };
        let Ok(bytes) = std::fs::read(&path) else { return escape(alt) };
        let Ok(decoded) = RawImage::decode_from_bytes(&bytes, &mut Vec::new()) else { return escape(alt) };
        // The layout needs each picture's size: its own, shrunk to fit the page.
        let (w, h) = (decoded.width as f32, decoded.height as f32);
        let scale = (PDF_PICTURE_W / w).min(crate::view::PICTURE_MAX_H / h).min(1.0);
        let key = format!("picture-{}", images.len());
        images.insert(key.clone(), Base64OrRaw::Raw(bytes));
        format!(r#"<img src="{key}" alt="{}" style="width: {:.0}px; height: {:.0}px;">"#, escape(alt), w * scale, h * scale)
    });
    let css = format!("{TYPE}{PRINT}{}", colours(&palette(false), true));
    let html = page(title, &css, &body);
    let options = GeneratePdfOptions {
        page_width: Some(PAGE.0),
        page_height: Some(PAGE.1),
        margin_top: Some(MARGIN.0),
        margin_bottom: Some(MARGIN.0),
        margin_left: Some(MARGIN.1),
        margin_right: Some(MARGIN.1),
        show_page_numbers: Some(true),
        ..GeneratePdfOptions::default()
    };
    let fonts = BTreeMap::from([("IBM Plex Mono".to_string(), Base64OrRaw::Raw(CODE_FONT.to_vec()))]);
    let mut document = PdfDocument::from_html(&html, &images, &fonts, &options, &mut Vec::new())?;
    document.metadata.info.document_title = title.to_string();
    Ok(document.save(&PdfSaveOptions::default(), &mut Vec::new()))
}

/// The document's body as HTML. `picture` turns an image's source and alt text into what
/// stands in its place. Tasks show as boxes, ticked when done.
fn body(text: &str, mut picture: impl FnMut(&str, &str) -> String) -> String {
    let options = Options::ENABLE_TABLES | Options::ENABLE_TASKLISTS | Options::ENABLE_STRIKETHROUGH;
    let mut events: Vec<Event> = Vec::new();
    let mut image: Option<(CowStr, String)> = None;
    for event in Parser::new_ext(text, options) {
        match (event, &mut image) {
            (Event::Start(Tag::Image { dest_url, .. }), None) => image = Some((dest_url, String::new())),
            (Event::End(TagEnd::Image), Some(_)) => {
                let (source, alt) = image.take().expect("inside an image");
                events.push(Event::Html(picture(&source, &alt).into()));
            }
            (Event::Text(t) | Event::Code(t), Some((_, alt))) => alt.push_str(&t),
            (_, Some(_)) => {}
            (Event::TaskListMarker(done), None) => {
                if matches!(events.last(), Some(Event::Start(Tag::Item))) {
                    events.pop();
                    events.push(Event::Html(r#"<li class="task">"#.into()));
                }
                let mark = if done { r#"<span class="box done">☑</span> "# } else { r#"<span class="box">☐</span> "# };
                events.push(Event::Html(mark.into()));
            }
            (event, None) => events.push(event),
        }
    }
    let mut out = String::new();
    html::push_html(&mut out, events.into_iter());
    out
}

fn page(title: &str, css: &str, body: &str) -> String {
    format!(
        "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<meta name=\"generator\" content=\"Ding\">\n<title>{}</title>\n<style>\n{css}</style>\n</head>\n<body>\n<main>\n{body}</main>\n</body>\n</html>\n",
        escape(title)
    )
}

/// The colour rules, from Ding's palette. On paper the page stays white: the PDF layout gives
/// a coloured page a blank extra sheet.
fn colours(p: &Palette, print: bool) -> String {
    let c = |c: rune::Color| {
        let hex = c.hex();
        if hex.ends_with("ff") { hex[..7].to_string() } else { hex }
    };
    let paper = if print { String::new() } else { format!("background: {}; ", c(p.paper)) };
    let mut out = String::new();
    let _ = write!(
        out,
        "body {{ {paper}color: {ink}; }}\n\
         a {{ color: {brass}; }}\n\
         h1, h2, h3, h4, h5, h6 {{ color: {ink}; }}\n\
         blockquote {{ border-left-color: {brass}; }}\n\
         code, pre {{ background: {raised}; }}\n\
         hr {{ border-top-color: {rule}; }}\n\
         th, td {{ border-color: {rule}; }}\n\
         .box {{ color: {graphite}; }}\n\
         .box.done {{ color: {brass}; }}\n",
        ink = c(p.ink),
        brass = c(p.brass),
        raised = c(p.raised),
        rule = c(p.rule),
        graphite = c(p.graphite),
    );
    out
}

/// Type and spacing shared by both formats.
const TYPE: &str = r#"body { line-height: 1.6; }
code, pre { font-family: "IBM Plex Mono", ui-monospace, monospace; }
h1 { font-size: 1.9em; line-height: 1.25; margin: 0.2em 0 0.6em; }
h2 { font-size: 1.4em; line-height: 1.3; margin: 1.4em 0 0.5em; }
h3 { font-size: 1.15em; margin: 1.2em 0 0.4em; }
code, pre { font-size: 0.9em; }
code { padding: 0.1em 0.3em; border-radius: 3px; }
pre { padding: 0.8em 1em; border-radius: 6px; overflow-x: auto; }
pre code { padding: 0; background: none; }
blockquote { margin: 1em 0; padding-left: 1em; border-left: 2px solid; }
hr { border: none; border-top: 1px solid; margin: 2em 0; }
table { border-collapse: collapse; margin: 1em 0; }
th, td { border: 1px solid; padding: 0.35em 0.7em; text-align: left; }
th { font-weight: bold; }
li.task { list-style: none; }
img { max-width: 100%; border-radius: 6px; }
"#;

/// On screen, Ding's own faces where the reader has them.
const SCREEN: &str = r#"body { font-family: Inter, system-ui, sans-serif; }
main { max-width: 40rem; margin: 3rem auto 5rem; padding: 0 1.5rem; }
body { font-size: 17px; margin: 0; }
li.task .box { margin-left: -1.3em; }
"#;

/// On paper, the system's sans-serif for prose and Ding's own copy of IBM Plex Mono for code,
/// handed to the PDF layout as [`CODE_FONT`].
const PRINT: &str = r#"body { font-family: sans-serif; font-size: 11pt; margin: 0; }
"#;

/// The face Ding's editor writes in, kept in Ding (Rune's copy isn't public), so PDFs show code
/// in it whatever the system has.
const CODE_FONT: &[u8] = include_bytes!("../assets/fonts/IBMPlexMono-Regular.ttf");

/// The MIME type for a picture file, by its extension.
fn mime(path: &Path) -> &'static str {
    match path.extension().and_then(|e| e.to_str()).map(str::to_ascii_lowercase).as_deref() {
        Some("jpg" | "jpeg") => "image/jpeg",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("svg") => "image/svg+xml",
        Some("bmp") => "image/bmp",
        _ => "image/png",
    }
}

fn escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            c => out.push(c),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_body_has_boxes_for_tasks_and_pictures_in_place() {
        let html = body("- [x] done\n- [ ] open\n\n![A *cat*](cat.png)\n", |source, alt| format!("[{alt} from {source}]"));
        assert!(html.contains(r#"<li class="task"><span class="box done">☑</span> done</li>"#), "{html}");
        assert!(html.contains(r#"<li class="task"><span class="box">☐</span> open</li>"#), "{html}");
        assert!(html.contains("[A cat from cat.png]"), "{html}");
    }

    #[test]
    fn a_web_page_carries_its_pictures() {
        let dir = std::env::temp_dir().join(format!("ding-web-page-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("dot.png"), b"\x89PNG fake").unwrap();
        let page = web_page("# Hi & bye\n\n![dot](dot.png)\n", "Hi & bye", Some(&dir.join("doc.md")));
        assert!(page.contains("<title>Hi &amp; bye</title>"));
        assert!(page.contains(r#"<img src="data:image/png;base64,iVBORyBmYWtl" alt="dot">"#), "{page}");
        assert!(page.contains("prefers-color-scheme: dark"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_pdf_comes_out() {
        let bytes = pdf("# Title\n\nSome **words**.\n\n| A | B |\n|-|-|\n| 1 | 2 |\n", "Title", None).unwrap();
        assert!(bytes.starts_with(b"%PDF-"));
    }
}
