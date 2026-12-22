use std::{ffi::OsStr, path::PathBuf, process::ExitCode};
fn main() -> ExitCode {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let gui=args.first().is_some_and(|v|v==OsStr::new("--inspect-gui"));
    if args.len()!=2 || (!gui && args[0]!=OsStr::new("--inspect")) || args[1].is_empty(){
        println!("{}",serde_json::json!({"status":"invalid_arguments","usage":"QualityCheck.exe --inspect <local-audio-file>"}));
        return ExitCode::from(2);
    }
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
    let mut result=quality::inspect(&PathBuf::from(&args[1]),&stop,&tools);
    if gui && stop.load(Ordering::Relaxed) {
        println!("{}",serde_json::json!({"status":"cancelled"}));
        return ExitCode::from(3);
    }
    if let Some(fields)=result.as_array_mut(){fields.truncate(5);}
    println!("{}",result);
    ExitCode::SUCCESS
}
