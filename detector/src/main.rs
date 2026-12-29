#[cfg(unix)]
mod media_check;
mod integrity;
mod dsp;
mod spectral;
mod frames;
mod pcm;
mod facts;
mod quality;
mod guard;
use std::{path::Path,sync::{Arc,atomic::{AtomicBool,Ordering}},time::{Duration,Instant},process::{Command,Stdio},io::Read};
use serde_json::Value;
#[derive(Debug,Clone,Copy)]enum ErrorCode{Cancelled,Io,IntegrityFailure,InvalidRequest,LimitExceeded,Unknown}
#[derive(Debug,Clone)]struct JobError{code:ErrorCode,detail:String}
fn error(code:ErrorCode,detail:&str)->JobError{JobError{code,detail:detail.into()}}
#[derive(serde::Serialize)]
struct Stream{codec_name:String,format_name:String,sample_rate_hz:u32,channels:usize,declared_bits:Option<u32>}
fn tool(dir:&Path,name:&str)->Command{
    let mut cmd=Command::new(dir.join(format!("{}{}",name,std::env::consts::EXE_SUFFIX)));
    #[cfg(unix)]
    for key in std::env::vars_os().map(|(k,_)|k) {
        if key.as_encoded_bytes().starts_with(b"DYLD_") || key.as_encoded_bytes().starts_with(b"LD_") { cmd.env_remove(key); }
    }
    cmd.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).env_remove("FFREPORT");
    #[cfg(windows)] {use std::os::windows::process::CommandExt;cmd.creation_flags(0x08000000);}
    cmd
}
fn probe(dir:&Path,path:&Path)->Result<Stream,&'static str>{
    let out=tool(dir,"ffprobe").args(["-v","error","-protocol_whitelist","file,pipe","-format_whitelist","wav,aiff,mp3,flac,mov,aac,ogg","-select_streams","a:0","-show_entries","stream=sample_rate,channels,codec_name,bits_per_raw_sample,bits_per_sample:format=format_name","-of","json"]).arg(path).output().map_err(|_|"工具缺失")?;
    if !out.status.success(){return Err("音频头无效")}
    let j:Value=serde_json::from_slice(&out.stdout).map_err(|_|"无法识别音频")?;
    let a=&j["streams"][0];
    let num=|v:&Value|v.as_u64().map(|i|i as u32).or_else(||v.as_str()?.parse::<u32>().ok()).unwrap_or(0);
    let codec=a["codec_name"].as_str().ok_or("无音轨")?.to_owned();
    let bits=num(&a["bits_per_raw_sample"]).max(num(&a["bits_per_sample"]));
    Ok(Stream{sample_rate_hz:num(&a["sample_rate"]),channels:num(&a["channels"])as usize,format_name:j["format"]["format_name"].as_str().unwrap_or("").to_owned(),declared_bits:if bits==0{None}else{Some(bits)},codec_name:codec})
}
fn decode(dir:&Path,args:&[String],cancel:&AtomicBool,mut consume:impl FnMut(&[u8])->Result<(),&'static str>)->Result<(),&'static str>{
    let mut child=tool(dir,"ffmpeg").args(args).stderr(Stdio::piped()).spawn().map_err(|_|"解码工具缺失")?;
    // Drain concurrently, keeping only a bounded prefix. A zero exit alone
    // does not establish successful decoding with -v error.
    let mut stderr=child.stderr.take().unwrap();
    let diagnostic=std::thread::spawn(move|| -> std::io::Result<Vec<u8>> {
        let mut kept=Vec::new();
        (&mut stderr).take(65536).read_to_end(&mut kept)?;
        std::io::copy(&mut stderr,&mut std::io::sink())?;
        Ok(kept)
    });
    let mut pipe=child.stdout.take().unwrap();
    let (tx,rx)=std::sync::mpsc::sync_channel(3);
    let reader=std::thread::spawn(move||loop{
        let mut b=vec![0;65536];
        match pipe.read(&mut b){Ok(0)=>return true,Ok(n)=>{b.truncate(n);if tx.send(b).is_err(){return false}},Err(_)=>return false}
    });
    let start=Instant::now();
    let status=loop{
        if cancel.load(Ordering::Relaxed)||start.elapsed()>Duration::from_secs(900){break Err("取消或超时")}
        match rx.recv_timeout(Duration::from_millis(40)){
            Ok(b)=>if let Err(e)=consume(&b){break Err(e)},
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected)=>break Ok(()),
            Err(_)=>{}
        }
    };
    drop(rx);
    if status.is_err(){let _=child.kill();}
    let finished=reader.join().unwrap_or(false);
    let ok=child.wait().is_ok_and(|s|s.success());
    let errors=diagnostic.join().ok().and_then(Result::ok).ok_or("未收到解码状态")?;
    status?;
    if !ok || !errors.is_empty(){return Err(integrity::decode_error(&errors))}
    if finished{Ok(())}else{Err("解码未完成")}
}
include!("entry.rs");
