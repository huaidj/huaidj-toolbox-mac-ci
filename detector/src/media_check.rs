use std::{path::{Path, PathBuf}, fs};
use sha2::{Digest, Sha256};
include!("media_pins.rs");

// Resolve the enclosing install directory once. Never canonicalize through
// Contents/Helpers, tools, Frameworks or a pinned file to establish trust.
pub fn verified_tools(tools: &Path) -> Option<PathBuf> {
    let root = tools.parent()?.parent()?;
    if !tools.is_absolute() || tools != root.join("Helpers/tools") { return None; }
    let root = root.parent()?.canonicalize().ok()?.join(root.file_name()?);
    for (name, expected) in PINS {
        let file = root.join(name);
        if !file.is_file() || file.canonicalize().ok()? != file { return None; }
        let data = fs::read(&file).ok()?;
        if format!("{:X}", Sha256::digest(data)) != *expected { return None; }
    }
    Some(root.join("Helpers/tools"))
}
