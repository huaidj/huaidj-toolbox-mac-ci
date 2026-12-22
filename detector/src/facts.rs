use std::io::{Read,Seek,SeekFrom};use crate::{error,JobError,ErrorCode};
fn compression(codec: &str) -> &'static str {
    match codec {
        "flac" | "ape" | "alac" | "wmalossless" | "pcm_s8" | "pcm_u8" | "pcm_s16le" | "pcm_s16be" | "pcm_s24le" | "pcm_s24be"
        | "pcm_s32le" | "pcm_s32be" | "pcm_f32le" | "pcm_f32be" | "pcm_f64le" | "pcm_f64be" => {
            "lossless_family"
        }
        "mp3" | "mp2" | "aac" | "opus" | "vorbis" | "wmav1" | "wmav2" | "wmapro" | "wmavoice" | "pcm_mulaw" | "pcm_alaw" => "lossy_family",
        c if c.starts_with("adpcm_") => "lossy_family",
        "wavpack" => "lossless_or_hybrid_family",
        _ => "unknown",
    }
}
pub fn container_consistency(ext: &str, container: &str, codec: &str) -> &'static str {
    let ext = ext.to_ascii_lowercase();
    let expected = match ext.as_str() {
        "wav" | "wave" => "wav",
        "flac" => "flac",
        "mp3" => "mp3",
        "aac" => "aac",
        "m4a" | "mp4" => "m4a",
        "aif" | "aiff" | "aifc" => "aiff",
        "ogg" | "opus" => "ogg",
        "wma" | "asf" => "asf",
        "wv" => "wv",
        "caf" => "caf",
        "ape" => "ape",
        _ => return "unchecked",
    };
    if !container.split(',').any(|s| s == expected) {
        return "extension_mismatch";
    }
    match compression(codec) {
        "lossy_family" if matches!(expected, "wav" | "flac" | "aiff") => "lossy_codec_in_lossless_container",
        "lossy_family" => "lossy_codec_in_native_container",
        "lossless_family" => "consistent",
        _ => "unchecked",
    }
}
pub fn riff_integrity<R: Read + Seek>(r: &mut R, size: u64) -> Result<&'static str, JobError> {
    r.seek(SeekFrom::Start(0))
        .map_err(|_| error(ErrorCode::Io, "cannot seek source header"))?;
    if size < 12 {
        return Ok("not_riff");
    }
    let mut header = [0; 12];
    r.read_exact(&mut header)
        .map_err(|_| error(ErrorCode::Io, "cannot read source header"))?;
    if &header[..4] != b"RIFF" || &header[8..] != b"WAVE" {
        return Ok("not_riff");
    }
    let end = 8 + u64::from(u32::from_le_bytes(
        header[4..8].try_into().expect("fixed slice"),
    ));
    if end < 12 || end > size {
        return Err(error(
            ErrorCode::IntegrityFailure,
            "RIFF declared length exceeds supplied bytes",
        ));
    }
    let mut offset = 12;
    for _ in 0..8192 {
        if offset == end {
            return Ok("bounded_riff_lengths");
        }
        if end - offset < 8 {
            return Err(error(
                ErrorCode::IntegrityFailure,
                "incomplete RIFF chunk header",
            ));
        }
        r.seek(SeekFrom::Start(offset))
            .map_err(|_| error(ErrorCode::Io, "cannot seek RIFF chunk"))?;
        let mut chunk = [0; 8];
        r.read_exact(&mut chunk)
            .map_err(|_| error(ErrorCode::Io, "cannot read RIFF chunk"))?;
        let len = u64::from(u32::from_le_bytes(
            chunk[4..].try_into().expect("fixed slice"),
        ));
        offset = offset + 8 + len + (len % 2);
        if offset > end {
            return Err(error(
                ErrorCode::IntegrityFailure,
                "RIFF chunk exceeds declared container boundary",
            ));
        }
    }
    Err(error(
        ErrorCode::LimitExceeded,
        "RIFF has more than 8192 chunks",
    ))
}
