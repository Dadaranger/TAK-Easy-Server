// TAK Easy Server desktop app.
//
// The window shows the setup wizard and control panel (../ui). Every action
// runs the PowerShell engine (engine/tes.ps1, shipped as a resource) with
// TES_MACHINE=1 and reads its TES-* output lines:
//   TES-STEP <text>    progress step, sent to the window as an event
//   TES-LOG <text>     detail line, sent to the window as an event
//   TES-RESULT <json>  the command's result
//   TES-ERROR <json>   {"message": "..."}
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod validate;

use serde::Serialize;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use tauri::{AppHandle, Emitter, Manager};

#[derive(Clone, Serialize)]
struct EngineLine {
    job: String,
    kind: String,
    text: String,
}

fn engine_script(app: &AppHandle) -> Result<PathBuf, String> {
    let dir = app.path().resource_dir().map_err(|e| e.to_string())?;
    let script = dir.join("engine").join("tes.ps1");
    if script.exists() {
        Ok(script)
    } else {
        Err(format!("The engine is missing ({}). Reinstall TAK Easy Server.", script.display()))
    }
}

fn own_exe() -> String {
    std::env::current_exe().map(|p| p.display().to_string()).unwrap_or_default()
}

fn run_engine(app: &AppHandle, job: &str, args: &[String], input: Option<String>) -> Result<Value, String> {
    validate::validate(args, &own_exe())?;
    let script = engine_script(app)?;
    let mut command = Command::new("powershell.exe");
    command
        .args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
        .arg(&script)
        .args(args)
        .env("TES_MACHINE", "1")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NO_WINDOW);
    }

    let mut child = command
        .spawn()
        .map_err(|e| format!("Could not start PowerShell: {e}"))?;

    // Passwords travel on standard input, never on the command line.
    if let Some(mut stdin) = child.stdin.take() {
        if let Some(text) = input {
            let _ = writeln!(stdin, "{text}");
        }
    }

    let stderr = child.stderr.take();
    let stderr_reader = std::thread::spawn(move || {
        let mut text = String::new();
        if let Some(mut pipe) = stderr {
            let mut bytes = Vec::new();
            let _ = pipe.read_to_end(&mut bytes);
            text = String::from_utf8_lossy(&bytes).into_owned();
        }
        text
    });

    let mut result: Option<Value> = None;
    let mut error: Option<String> = None;
    let mut last_lines: Vec<String> = Vec::new();

    if let Some(stdout) = child.stdout.take() {
        let mut reader = BufReader::new(stdout);
        let mut buffer = Vec::new();
        loop {
            buffer.clear();
            match reader.read_until(b'\n', &mut buffer) {
                Ok(0) => break,
                Ok(_) => {}
                Err(_) => break,
            }
            let line = String::from_utf8_lossy(&buffer).trim_end_matches(['\r', '\n']).to_string();
            let (kind, text) = if let Some(rest) = line.strip_prefix("TES-RESULT ") {
                result = serde_json::from_str(rest).ok();
                continue;
            } else if let Some(rest) = line.strip_prefix("TES-ERROR ") {
                error = serde_json::from_str::<Value>(rest)
                    .ok()
                    .and_then(|v| v.get("message").and_then(|m| m.as_str()).map(String::from))
                    .or_else(|| Some(rest.to_string()));
                continue;
            } else if let Some(rest) = line.strip_prefix("TES-STEP ") {
                ("step", rest.to_string())
            } else if let Some(rest) = line.strip_prefix("TES-LOG ") {
                ("log", rest.to_string())
            } else if line.trim().is_empty() {
                continue;
            } else {
                ("log", line.clone())
            };
            last_lines.push(text.clone());
            if last_lines.len() > 20 {
                last_lines.remove(0);
            }
            let _ = app.emit(
                "engine-line",
                EngineLine { job: job.to_string(), kind: kind.to_string(), text },
            );
        }
    }

    let status = child.wait().map_err(|e| e.to_string())?;
    let stderr_text = stderr_reader.join().unwrap_or_default();

    if let Some(message) = error {
        return Err(message);
    }
    if status.code() == Some(3010) {
        return Ok(result.unwrap_or_else(|| json!({ "RestartRequired": true })));
    }
    match result {
        Some(value) if status.success() => Ok(value),
        Some(value) => Ok(value),
        None => {
            let mut detail = stderr_text.trim().to_string();
            if detail.is_empty() {
                detail = last_lines.join("\n");
            }
            Err(format!(
                "The engine stopped without an answer (exit code {}).\n{}",
                status.code().unwrap_or(-1),
                detail
            ))
        }
    }
}

#[tauri::command]
async fn engine(app: AppHandle, job: String, args: Vec<String>, input: Option<String>) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || run_engine(&app, &job, &args, input))
        .await
        .map_err(|e| e.to_string())?
}

#[tauri::command]
fn app_info(app: AppHandle) -> Value {
    let exe = own_exe();
    let resumed = std::env::args().any(|a| a == "--resume");
    json!({
        "version": app.package_info().version.to_string(),
        "exe": exe,
        "resumed": resumed,
    })
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .invoke_handler(tauri::generate_handler![engine, app_info])
        .run(tauri::generate_context!())
        .expect("error while running TAK Easy Server");
}
