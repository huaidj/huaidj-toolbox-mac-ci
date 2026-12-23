// Boundary for the bundled quality-check helper (macOS `huaidj-check` and Windows
// `QualityCheck.exe` share this exact file). The Swift/WPF UI already filters its queue;
// this repeats the known-library/database path guard and canonicalises aliases so direct
// CLI use cannot read a protected folder or a database disguised behind an audio suffix.
//
// fix4 (boundary v2): same rules as C# MediaBoundary.cs
//  * a directory component containing "rekordbox", an exact pioneer/alphatheta directory
//    name and database extensions remain blocked;
//  * an existing ordinary audio FILE may contain "rekordbox" in its own name;
//  * links are canonicalised and both spellings checked (no blanket alias reject);
//  * a renamed library root is detected from entry NAMES only (master.db, master.db-wal,
//    master.db-shm, rekordbox.xml, export.pdb); database content is never opened.
use std::fs::{self, File};
use std::io::Read;
use std::path::{Component, Path};

const AUDIO_EXT: &[&str] = &[
    "wav", "aif", "aiff", "mp3", "flac", "m4a", "ogg", "opus", "aac", "wma",
];
const LIBRARY_MARKERS: &[&str] = &[
    "master.db",
    "master.db-wal",
    "master.db-shm",
    "rekordbox.xml",
    "export.pdb",
];

fn clean_part(part: &str, leaf_audio: bool) -> bool {
    let s = part
        .trim_end_matches(|c| c == ' ' || c == '.')
        .to_ascii_lowercase();
    if s.is_empty() {
        return true;
    }
    if !leaf_audio {
        if s.contains("rekordbox") {
            return false;
        }
        if matches!(
            s.as_str(),
            "pioneer" | "pioneer dj" | "pioneerdj" | "alphatheta"
        ) {
            return false;
        }
    }
    let ext = s.rsplit_once('.').map(|(_, e)| e).unwrap_or("");
    !matches!(ext, "db" | "edb" | "pdb" | "sqlite" | "sqlite3" | "csv")
}

fn is_existing_audio_file(p: &Path) -> bool {
    let ext = p
        .extension()
        .map(|e| e.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();
    AUDIO_EXT.contains(&ext.as_str()) && fs::metadata(p).map(|m| m.is_file()).unwrap_or(false)
}

fn clean_path(check: &Path, leaf_audio: bool) -> bool {
    let parts: Vec<_> = check.components().collect();
    let last_normal = parts
        .iter()
        .rposition(|c| matches!(c, Component::Normal(_)))
        .unwrap_or(usize::MAX);
    parts.iter().enumerate().all(|(i, c)| match c {
        Component::Normal(os) => {
            clean_part(os.to_string_lossy().as_ref(), leaf_audio && i == last_normal)
        }
        _ => true,
    })
}

fn directory_has_marker(dir: &Path) -> bool {
    let Ok(entries) = fs::read_dir(dir) else {
        return false;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_ascii_lowercase();
        let name = name.trim_end_matches(|c| c == ' ' || c == '.');
        if LIBRARY_MARKERS.contains(&name) {
            return true;
        }
    }
    false
}

fn has_library_marker(check: &Path) -> bool {
    // Name-only probe of the path itself (when it is a directory) and every ancestor.
    // Database content is never opened; a directory that cannot be listed is not treated
    // as a marker (the later open would fail anyway).
    let mut cur = if check.is_dir() {
        Some(check)
    } else {
        check.parent()
    };
    while let Some(dir) = cur {
        if directory_has_marker(dir) {
            return true;
        }
        cur = dir.parent();
    }
    false
}

/// True when the helper must refuse to open the path.
pub fn refuse(path: &Path) -> bool {
    let base = if path.is_absolute() {
        path.to_path_buf()
    } else {
        match std::env::current_dir() {
            Ok(d) => d.join(path),
            Err(_) => return true,
        }
    };
    let raw = base.to_string_lossy();
    // UNC / device / extended-prefix paths are not ordinary local audio; reject before any
    // canonicalize call so a remote share is never touched.
    if raw.starts_with(r"\\") || raw.starts_with("//") {
        return true;
    }
    if !clean_path(&base, is_existing_audio_file(&base)) {
        return true;
    }
    // canonicalize resolves symlinks/junctions and 8.3 short names; check the result too so
    // an alias can neither hide a protected target nor smuggle a blocked component through.
    let canon = match fs::canonicalize(&base) {
        Ok(c) => c,
        Err(_) => {
            // An existing path that cannot be resolved fails closed; a missing path is
            // reported by the normal open below.
            if fs::symlink_metadata(&base).is_ok() {
                return true;
            }
            base.clone()
        }
    };
    if !clean_path(&canon, is_existing_audio_file(&canon)) {
        return true;
    }
    if has_library_marker(&base) || has_library_marker(&canon) {
        return true;
    }
    if let Ok(mut f) = File::open(&canon) {
        let mut head = [0u8; 64];
        let n = f.read(&mut head).unwrap_or(0);
        if n >= 16 && &head[..16] == b"SQLite format 3\x00" {
            return true;
        }
        if n >= 16 {
            // Plain-text/CSV/JSON behind an audio suffix: no NUL/control bytes in the header.
            let text = head[..n]
                .iter()
                .all(|&b| b == 9 || b == 10 || b == 12 || b == 13 || (b >= 0x20 && b != 0x7f));
            if text {
                return true;
            }
        }
    }
    false
}
