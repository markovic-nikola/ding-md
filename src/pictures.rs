//! Images in Live mode: the files a document's `![alt](source)` names, loaded in the background
//! and shown under their lines. Only local files: web addresses stay as their alt text.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use rune::image::Image;
use rune::{ImageCache, Waker};

use crate::doc::Document;
use crate::marks::Mark;

#[derive(Default)]
pub struct Pictures {
    cache: Option<ImageCache>,
    loaded: HashMap<PathBuf, Image>,
    /// The text and file the pictures were loaded for.
    loaded_for: Option<(Arc<str>, Option<PathBuf>)>,
    /// How many had decoded at the last look: a decode finishing wakes `poll`, and the view
    /// must then draw again.
    ready: usize,
}

impl Pictures {
    /// Starts loading; until then documents show alt text only.
    pub fn start(&mut self, waker: Waker) {
        self.cache = Some(ImageCache::new(waker));
        self.loaded_for = None;
    }

    /// Loads what the document names now and lets go of the rest. Cheap when nothing changed;
    /// true when it did, or when another picture finished decoding.
    pub fn follow(&mut self, doc: &Document) -> bool {
        let Some(cache) = &self.cache else { return false };
        let ready = self.loaded.values().filter(|i| i.is_ready()).count();
        let decoded = std::mem::replace(&mut self.ready, ready) != ready;
        if self.loaded_for.as_ref().is_some_and(|(text, path)| Arc::ptr_eq(text, &doc.text) && *path == doc.path) {
            return decoded;
        }
        self.loaded_for = Some((doc.text.clone(), doc.path.clone()));
        let mut keep = HashMap::new();
        for (r, mark) in &doc.marks {
            let Some(path) = (*mark == Mark::Image).then(|| resolve(doc.path.as_deref(), &doc.text[r.clone()])).flatten() else {
                continue;
            };
            let image = self.loaded.remove(&path).unwrap_or_else(|| {
                // Decode now: the view needs the size before it draws anything.
                let image = cache.file(&path, 640.0, 2.0);
                image.warm();
                image
            });
            keep.insert(path, image);
        }
        self.loaded = keep;
        true
    }

    /// The picture for an image's markup, once it has decoded, with its own size in points
    /// (a photo's pixels; an SVG's declared size).
    pub fn get(&self, doc: &Document, markup: &str) -> Option<(&Image, [f32; 2])> {
        let image = self.loaded.get(&resolve(doc.path.as_deref(), markup)?)?;
        image.intrinsic_size().filter(|[w, h]| *w > 0.0 && *h > 0.0).map(|size| (image, size))
    }
}

/// The local file `![alt](source "title")` names, relative to the document's folder.
fn resolve(doc: Option<&Path>, markup: &str) -> Option<PathBuf> {
    let inner = &markup[markup.find("](")? + 2..markup.rfind(')')?];
    // `<…>` holds a source with spaces; otherwise it ends at the first space (a title follows).
    let source = match inner.strip_prefix('<') {
        Some(rest) => &rest[..rest.find('>')?],
        None => inner.split_whitespace().next()?,
    };
    local_file(doc, source)
}

/// The file an image source names, for a document at `doc`: relative sources sit beside it.
/// None for web addresses and inline data.
pub fn local_file(doc: Option<&Path>, source: &str) -> Option<PathBuf> {
    let source = source.strip_prefix("file://").unwrap_or(source);
    if source.contains("://") || source.starts_with("data:") {
        return None;
    }
    let path = Path::new(source);
    Some(match doc.and_then(Path::parent) {
        Some(dir) if path.is_relative() => dir.join(path),
        _ => path.to_path_buf(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sources_resolve_beside_the_document() {
        let doc = Some(Path::new("/notes/today.md"));
        assert_eq!(resolve(doc, "![a](img/cat.png)"), Some(PathBuf::from("/notes/img/cat.png")));
        assert_eq!(resolve(doc, "![a](/abs/cat.png \"A cat\")"), Some(PathBuf::from("/abs/cat.png")));
        assert_eq!(resolve(None, "![a](cat.png)"), Some(PathBuf::from("cat.png")));
        assert_eq!(resolve(doc, "![a](https://example.com/cat.png)"), None);
        assert_eq!(resolve(doc, "![a](<images/my cat.png> \"A cat\")"), Some(PathBuf::from("/notes/images/my cat.png")));
    }
}
