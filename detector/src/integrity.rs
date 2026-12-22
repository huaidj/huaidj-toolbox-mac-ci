// SPDX-License-Identifier: GPL-3.0-or-later
//! Cross-platform evidence only. No duration estimate, audio mutation or repair.
use std::io::{Read, Seek, SeekFrom};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Length {
    Other,
    Unknown,
    Declared(u64),
}

// STREAMINFO stores a 36-bit per-channel sample count (one interleaved
// sample frame per tick). Do not compare bytes, channel samples or floats.
pub fn length<R: Read + Seek>(
    file: &mut R,
    codec: &str,
    format: &str,
    rate: u32,
    channels: usize,
) -> Length {
    if codec != "flac" {
        return Length::Other;
    }
    if format != "flac" {
        return Length::Unknown;
    }
    let mut h = [0u8; 42];
    if file.seek(SeekFrom::Start(0)).is_err() || file.read_exact(&mut h).is_err() {
        return Length::Unknown;
    }
    // Only a native FLAC beginning with the marker has this layout.
    // Prefixed tags or foreign wrappers are not evidence of damage.
    if &h[..4] != b"fLaC" || h[4] & 127 != 0 || h[5..8] != [0, 0, 34] {
        return Length::Unknown;
    }
    let word = u64::from_be_bytes(h[18..26].try_into().unwrap());
    let count = word & ((1u64 << 36) - 1);
    if count == 0 || (word >> 44) != u64::from(rate) || ((word >> 41) & 7) + 1 != channels as u64 {
        Length::Unknown
    } else {
        Length::Declared(count)
    }
}

impl Length {
    pub fn mismatch(self, actual: u64) -> Option<String> {
        let Self::Declared(expected) = self else {
            return None;
        };
        if actual == expected {
            return None;
        }
        let delta = if actual < expected { "少" } else { "多" };
        Some(format!(
            "声明 {expected} 帧，实解码 {actual} 帧，{delta} {} 帧",
            actual.abs_diff(expected)
        ))
    }
    pub fn label(self) -> &'static str {
        match self {
            Self::Other => "完整解码",
            Self::Declared(_) => "帧数吻合，已解码",
            Self::Unknown => "总帧数未知，已解码",
        }
    }
}

pub fn decode_error(stderr: &[u8]) -> &'static str {
    let e = String::from_utf8_lossy(stderr).to_ascii_lowercase();
    if e.contains("crc error") || e.contains("crc mismatch") {
        "音频帧 CRC 校验失败，请复核源文件"
    } else {
        "解码报错，请复核文件完整性"
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Encoding {
    Integer,
    Float,
    Lossy,
    MuLaw,
    ALaw,
    Unknown,
}
pub fn encoding(codec: &str) -> Encoding {
    use Encoding::*;
    match codec {
        "pcm_mulaw" => MuLaw,
        "pcm_alaw" => ALaw,
        "pcm_f32le" | "pcm_f32be" | "pcm_f64le" | "pcm_f64be" => Float,
        "flac" | "alac" | "pcm_s8" | "pcm_u8" | "pcm_s16le" | "pcm_s16be" | "pcm_s24le"
        | "pcm_s24be" | "pcm_s32le" | "pcm_s32be" | "pcm_s16le_planar" | "pcm_s24le_planar"
        | "pcm_s32le_planar" | "pcm_s16be_planar" => Integer,
        "mp3" | "mp2" | "mp1" | "aac" | "ac3" | "eac3" | "opus" | "vorbis" | "speex" | "gsm"
        | "gsm_ms" | "adpcm_ms" | "adpcm_ima_wav" | "adpcm_yamaha" | "adpcm_ima_qt" => Lossy,
        _ => Unknown,
    }
}
impl Encoding {
    pub fn storage(self, bits: Option<u32>, grid: &str) -> String {
        match self {
            Self::MuLaw => "μ-law 有损压扩 · 8 位码字，不代表线性 PCM 精度".into(),
            Self::ALaw => "A-law 有损压扩 · 8 位码字，不代表线性 PCM 精度".into(),
            Self::Lossy => "有损编码 · 位深不适用".into(),
            Self::Unknown => "编码类别未确认 · 不推断位深".into(),
            Self::Float | Self::Integer => format!(
                "{} · {}",
                bits.map(|v| format!("标称 {v} 位"))
                    .unwrap_or("位深未知".into()),
                grid
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;
    fn header(count: u64) -> Vec<u8> {
        let mut h = vec![0; 42];
        h[..4].copy_from_slice(b"fLaC");
        h[4] = 128;
        h[7] = 34;
        h[18..26]
            .copy_from_slice(&((48000u64 << 44) | (1 << 41) | (15 << 36) | count).to_be_bytes());
        h
    }
    fn read(h: Vec<u8>) -> Length {
        length(&mut Cursor::new(h), "flac", "flac", 48000, 2)
    }
    #[test]
    fn all_count_bits_and_frame_units() {
        for count in [1, 96000, (1u64 << 32) + 5, (1u64 << 36) - 1] {
            let n = read(header(count));
            assert_eq!(n, Length::Declared(count));
            assert!(n.mismatch(count).is_none());
            assert!(n.mismatch(count - 1).unwrap().contains("少 1 帧"));
            assert!(n.mismatch(count + 1).unwrap().contains("多 1 帧"));
        }
    }
    #[test]
    fn unknown_is_not_short() {
        let mut invalid = header(1000);
        invalid[7] = 33;
        for h in [header(0), invalid, header(500)[..41].to_vec(), vec![0; 42]] {
            assert_eq!(read(h), Length::Unknown)
        }
        let mut h = Cursor::new(header(1000));
        assert_eq!(length(&mut h, "flac", "flac", 48000, 1), Length::Unknown);
        assert_eq!(length(&mut h, "flac", "flac", 44100, 2), Length::Unknown);
        assert_eq!(length(&mut h, "flac", "ogg", 48000, 2), Length::Unknown);
        assert_eq!(length(&mut h, "aac", "mov", 48000, 2), Length::Other);
        assert!(Length::Unknown.mismatch(1).is_none());
    }
    #[test]
    fn unknown_is_not_lossy_or_pcm() {
        assert_eq!(encoding("pcm_unlisted"), Encoding::Unknown);
        assert_eq!(encoding("unknown"), Encoding::Unknown);
        assert_eq!(encoding("pcm_mulaw"), Encoding::MuLaw);
        assert_eq!(encoding("pcm_alaw"), Encoding::ALaw);
        assert_eq!(encoding("pcm_f32le"), Encoding::Float);
        assert_eq!(encoding("pcm_s24be"), Encoding::Integer);
    }
}
