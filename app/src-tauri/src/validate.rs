// Checks every request from the window before it reaches the elevated engine
// (security review F11). Only known commands and parameters pass, and no
// value can be read by PowerShell as a parameter of its own.

const COMMANDS: &[&str] = &[
    "check", "install", "start", "stop", "status", "logs", "network", "autostart", "uninstall",
    "addresses", "settings", "users", "add-user", "set-password", "remove-user", "devices",
    "package", "clear-packages", "repair-address", "backup", "restore", "diagnostics",
    "update-check", "resume", "restart-pc", "ca-info",
];

/// Parameters that take a value.
const VALUE_PARAMETERS: &[&str] = &[
    "-NetworkMode", "-ServerName", "-Address", "-SaveTo", "-Version", "-AppPath", "-Lines",
];

/// Switch parameters (no value).
const SWITCHES: &[&str] = &["-Admin", "-Reinstall", "-IncludeServerLog"];

const MAX_LENGTH: usize = 1024;

/// `own_exe` is this app's path: the only program the resume task may start.
pub fn validate(args: &[String], own_exe: &str) -> Result<(), String> {
    let command = args.first().ok_or("No command given.")?;
    if !COMMANDS.contains(&command.as_str()) {
        return Err(format!("Unknown command: {command}"));
    }
    let mut i = 1;
    while i < args.len() {
        let arg = &args[i];
        check_text(arg)?;
        if arg.starts_with('-') {
            if SWITCHES.contains(&arg.as_str()) {
                i += 1;
                continue;
            }
            if !VALUE_PARAMETERS.contains(&arg.as_str()) {
                return Err(format!("Parameter not allowed: {arg}"));
            }
            let value = args.get(i + 1).ok_or_else(|| format!("{arg} needs a value."))?;
            check_text(value)?;
            check_value(value)?;
            if arg == "-AppPath" && !same_path(value, own_exe) {
                return Err("Only TAK Easy Server itself can be reopened after a restart.".into());
            }
            i += 2;
        } else {
            check_value(arg)?;
            i += 1;
        }
    }
    Ok(())
}

fn check_text(text: &str) -> Result<(), String> {
    if text.len() > MAX_LENGTH {
        return Err("A value is too long.".into());
    }
    if text.chars().any(|c| c == '\0' || c == '\r' || c == '\n') {
        return Err("A value contains a line break.".into());
    }
    Ok(())
}

fn check_value(value: &str) -> Result<(), String> {
    // PowerShell would read a value starting with '-' as a parameter name.
    if value.starts_with('-') {
        return Err(format!("Values cannot start with '-': {value}"));
    }
    Ok(())
}

fn same_path(a: &str, b: &str) -> bool {
    !b.is_empty() && a.eq_ignore_ascii_case(b)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(args: &[&str]) -> Result<(), String> {
        let owned: Vec<String> = args.iter().map(|s| s.to_string()).collect();
        validate(&owned, r"C:\Program Files\TAK Easy Server\tak-easy-server.exe")
    }

    #[test]
    fn accepts_what_the_app_sends() {
        assert!(v(&["status"]).is_ok());
        assert!(v(&["settings", "-ServerName", "Rescue Team North", "-Address", "192.168.1.42"]).is_ok());
        assert!(v(&["add-user", "alpha-1", "-Admin"]).is_ok());
        assert!(v(&["package", "alpha-1", "-SaveTo", r"C:\Users\Lei\Desktop"]).is_ok());
        assert!(v(&["backup", r"C:\Users\Lei\Documents\backup.tesbackup"]).is_ok());
        assert!(v(&["diagnostics", r"C:\x.zip", "-IncludeServerLog"]).is_ok());
        assert!(v(&["resume", "on", "-AppPath", r"C:\Program Files\TAK Easy Server\tak-easy-server.exe"]).is_ok());
        assert!(v(&["logs", "-Lines", "300"]).is_ok());
        assert!(v(&["install", "-NetworkMode", "Auto"]).is_ok());
    }

    #[test]
    fn refuses_unknown_commands_and_parameters() {
        assert!(v(&[]).is_err());
        assert!(v(&["Invoke-Expression"]).is_err());
        assert!(v(&["uninstall", "-Yes"]).is_err());
        assert!(v(&["status", "-Json"]).is_err());
        assert!(v(&["status", "-Verbose"]).is_err());
    }

    #[test]
    fn refuses_values_that_look_like_parameters() {
        assert!(v(&["settings", "-ServerName", "-Yes"]).is_err());
        assert!(v(&["add-user", "-Admin2"]).is_err());
        assert!(v(&["remove-user", "-administrator"]).is_err());
        assert!(v(&["settings", "-ServerName"]).is_err());
    }

    #[test]
    fn refuses_line_breaks_and_huge_values() {
        assert!(v(&["settings", "-ServerName", "a\nb"]).is_err());
        assert!(v(&["settings", "-ServerName", &"x".repeat(2000)]).is_err());
    }

    #[test]
    fn resume_only_reopens_this_app() {
        assert!(v(&["resume", "on", "-AppPath", r"C:\Users\Public\evil.exe"]).is_err());
        assert!(v(&["resume", "on", "-AppPath", r"c:\program files\tak easy server\TAK-EASY-SERVER.exe"]).is_ok());
    }
}
