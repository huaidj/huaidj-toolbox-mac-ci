use crate::{spectral,frames,facts,pcm,pcm::PcmAccumulator,probe,decode};
use serde_json::{json,Value};
use std::{path::{Path,PathBuf},sync::{Arc,atomic::{AtomicBool,Ordering}}};
fn analyze(p: &Path, c: &Arc<AtomicBool>, dir: &Path) -> Result<Value, &'static str> {
    let suffix = p
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if !matches!(
        suffix.as_str(),
        "wav" | "aif" | "aiff" | "mp3" | "flac" | "m4a" | "aac" | "ogg" | "opus"
    ) {
        return Err("仅接受普通本地音频，受保护内容不支持");
    }
    if p.to_string_lossy().starts_with(r"\\") {
        return Err("请选择本机文件");
    }
    if !p.is_absolute() || std::fs::symlink_metadata(p).map_err(|_|"文件不可读")?.file_type().is_symlink(){return Err("请选择本地普通文件")}
    let mut file=std::fs::File::open(p).map_err(|_|"无法打开文件")?;
    let info = file.metadata().map_err(|_| "无法读取文件大小")?;
    if !info.is_file() {
        return Err("请添加文件，不支持文件夹");
    }
    let size = info.len();
    if suffix == "wav" {
        facts::riff_integrity(&mut file, size)
            .map_err(|_| "WAV 声明长度异常，可能截断")?;
    }
    let s=probe(dir,p)?;
    let rate = s.sample_rate_hz;
    let ch = s.channels;
    if !(8000..=192000).contains(&rate) || !(1..=2).contains(&ch) {
        return Err("支持 8–192 kHz 单声道或立体声");
    }
    let length = crate::integrity::length(&mut file, &s.codec_name, &s.format_name, rate, ch);
    let coding = crate::integrity::encoding(&s.codec_name);
    let mut pcm = PcmAccumulator::new(
        rate,
        ch as u32,
        pcm::ORIGINAL_SAMPLE_LIMIT,
    )
    .map_err(|_| "不支持的音频规格")?;
    let mut sampler = spectral::Sampler::new(
        rate,
        ch,
        coding == crate::integrity::Encoding::Integer && rate >= 32000,
    );
    {
        let mut args = vec![
            "-nostdin",
            "-v",
            "error",
            "-xerror",
            "-threads",
            "1",
            "-protocol_whitelist",
            "file,pipe",
            "-format_whitelist",
            "wav,aiff,mp3,flac,mov,aac,ogg",
        ];
        if s.codec_name == "flac" {
            args.extend(["-err_detect", "crccheck+explode"]);
        }
        args.extend([
            "-i",
            p.to_str().ok_or("请检查文件名")?,
            "-map",
            "0:a:0",
        ]);
        // The WAV demuxer can repeat timestamps for GSM-MS blocks. Keep every decoded sample.
        if s.codec_name == "gsm_ms" { args.extend(["-af", "asetpts=N/SR/TB"]); }
        args.extend(["-f", "f64le", "-c:a", "pcm_f64le", "-"]);
        let argv: Vec<_> = args.into_iter().map(String::from).collect();
        decode(dir,&argv,c,|bytes|{
            pcm.push(bytes).map_err(|_|"PCM 数据无效")?;
            sampler.push(bytes);Ok(())
        })?;
    }
    let a = pcm.finish().map_err(|_| "PCM 不完整，无法判断")?;
    if let Some(delta) = length.mismatch(a.sample_frames) {
        return Ok(json!(["需复核",format!("FLAC · {rate} Hz · {ch} 声道"),
            "声明与解码长度不一致",delta,"请核对文件尾部及头部记录，不能据此断定原因。",
            {"pcm":a,"stream":s}]));
    }
    let findings = sampler.finish(a.sample_frames, s.declared_bits);
    let spec = findings.spec;
    let depth = findings.depth;
    let mut frame = String::new();
    if suffix == "mp3" {
        let stats = frames::analyze(&mut file, size, Default::default(), || {
            c.load(Ordering::Relaxed)
        })
        .map_err(|_| "MP3 帧边界无法核验")?;
        if !stats.full_frame_scan {
            return Err("MP3 帧检查异常或超出扫描上限");
        }
        frame = format!(" · {} 帧", stats.frame_count);
    }
    let wrapped = findings.wrapped;
    let grid = findings.grid;
    let grid_text = if grid > 0 {
        format!("样本步长约 2^−{}", grid)
    } else {
        "网格未判定".into()
    };
    let storage = coding.storage(s.declared_bits, &grid_text);
    let unknown_length = length == crate::integrity::Length::Unknown;
    let unknown_codec = coding == crate::integrity::Encoding::Unknown;
    let insufficient = findings.insufficient;
    let spectrum = findings.summary;
    let ext_issue =
        facts::container_consistency(&suffix, &s.format_name, &s.codec_name)
            == "extension_mismatch";
    let suspect = wrapped || a.clipped_samples > 0 || ext_issue;
    let tag = if a.decoded_seconds < 1.0 || a.silent {
        "无法判断"
    } else if suspect {
        "需复核"
    } else if unknown_length || unknown_codec || insufficient || spec["strong_bandwidth_drop_hz"].is_number() || depth["mixed"] == true
    {
        "无法判断"
    } else {
        "未见异常"
    };
    let mut reasons = vec![];
    if wrapped {
        reasons.push("多个有效时段仅见较粗网格，建议复核制作位深")
    }
    if a.clipped_samples > 0 {
        reasons.push("存在满幅样本，需试听确认失真")
    }
    if ext_issue {
        reasons.push("后缀与实际容器不一致")
    }
    if unknown_length {
        reasons.push("没有可核对的总帧数，无法确认尾部是否完整")
    }
    reasons.push(findings.reason);
    Ok(
        json!([tag,format!("{} · {} Hz · {} 声道 · {}",s.codec_name,rate,ch,storage),spectrum,
 format!("{} {:.2} 秒{} · {} 个满幅样本 · 峰值 {}",length.label(),a.decoded_seconds,frame,a.clipped_samples,a.peak_dbfs.map(|v|format!("{v:.1} dBFS")).unwrap_or("静音".into())),
 reasons.join("。"),{"spectrum":spec,"depth":depth,"pcm":a,"stream":s}]),
    )
}
pub fn inspect(p: &PathBuf, c: &Arc<AtomicBool>, dir: &Path) -> Value {
    match std::panic::catch_unwind(|| analyze(p, c, dir)) {
        Ok(Ok(v)) => v,
        Ok(Err(e)) => json!([
            "无法判断",
            e,
            "检测未完成",
            "请检查源文件",
            "不推断音源真伪"
        ]),
        Err(_) => json!(["无法判断", "分析中断", "未完成", "请复核文件", ""]),
    }
}
