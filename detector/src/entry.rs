use std::{ffi::OsStr, path::PathBuf, process::ExitCode};
fn main() -> ExitCode {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let gui=args.first().is_some_and(|v|v==OsStr::new("--inspect-gui"));
    if args.len()!=2 || (!gui && args[0]!=OsStr::new("--inspect")) || args[1].is_empty(){
        println!("{}",serde_json::json!({"status":"invalid_arguments","usage":"QualityCheck.exe --inspect <local-audio-file>"}));
        return ExitCode::from(2);
    }
    let target=PathBuf::from(&args[1]);
    if guard::refuse(&target) {
        println!("{}",serde_json::json!(["无法判断","已拒绝受保护路径","未读取该文件","请选择独立普通音频；已知曲库和数据库路径不会读取","不推断音源真伪"]));
        return ExitCode::SUCCESS;
    }
    // guard v2 already resolved and checked both spellings; analyse the canonical target so the
    // legacy "final path is a symlink" rule does not falsely reject a link to ordinary audio
    // (C# Local and the Windows helper accept the same resolved path).
    let target=std::fs::canonicalize(&target).unwrap_or(target);
    // std::fs::canonicalize on Windows yields a \\?\C:\... verbatim path; the analysis code
    // rejects \\ prefixes as non-local. Strip only that prefix (the path is still resolved).
    #[cfg(windows)]
    let target={
        let s=target.to_string_lossy();
        match s.strip_prefix(r"\\?\"){Some(rest)=>PathBuf::from(rest),None=>target}
    };
    let tools=std::env::current_exe().unwrap().parent().unwrap().to_owned();
    let stop=Arc::new(AtomicBool::new(false));
    if gui {
        let flag=stop.clone();
        std::thread::spawn(move||{
            let mut line=String::new();
            let _=std::io::stdin().read_line(&mut line);
            flag.store(true,Ordering::Relaxed);
        });
    }
    #[cfg(unix)]
    let Some(tools) = media_check::verified_tools(&tools) else {
        println!("{}",serde_json::json!(["无法判断","媒体组件校验失败","检测未完成","请重新安装完整应用","不推断音源真伪"]));
        return ExitCode::from(2);
    };
    let mut result=quality::inspect(&target,&stop,&tools);
    if gui && stop.load(Ordering::Relaxed) {
        println!("{}",serde_json::json!({"status":"cancelled"}));
        return ExitCode::from(3);
    }
    if let Some(fields)=result.as_array_mut(){fields.truncate(5);}
    println!("{}",result);
    ExitCode::SUCCESS
}
