//! Puck's launcher: the list of terminal apps shown in PhaseShift's terminal tile.
//!
//! This part only reads and checks the list; `main.rs` shows the menu and runs the
//! chosen app, `view.rs` draws it.
//!
//! The list is `~/.config/puck/launcher.toml` (see `apps/launcher.toml`, which is also
//! the list used while that file does not exist). Each app has a name, an optional
//! one-line description and a command. Nothing here runs anything.

pub mod view;

use serde::Deserialize;
use std::{
    env,
    path::{Path, PathBuf},
};

/// The starting list, also written out when you first edit the list.
pub const DEFAULT_LIST: &str = include_str!("../apps/launcher.toml");

/// One app in the menu.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct App {
    pub name: String,
    #[serde(default)]
    pub description: String,
    pub command: Vec<String>,
    /// `wait = true`: after the app ends, keep what it showed until Enter is pressed
    /// (for apps that print something and stop, such as fastfetch).
    #[serde(default)]
    pub wait: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ListFile {
    #[serde(default)]
    app: Vec<App>,
}

/// The menu's apps and where they came from.
#[derive(Debug)]
pub struct AppList {
    pub apps: Vec<App>,
    /// The file read, or `None` for the starting list.
    pub file: Option<PathBuf>,
    /// A plain-words problem with the file; the starting list is used meanwhile.
    pub problem: Option<String>,
}

/// Reads the list from `text`. An app needs a name and a command.
pub fn parse(text: &str) -> Result<Vec<App>, String> {
    let list: ListFile = toml::from_str(text).map_err(|e| e.message().to_string())?;
    for (i, app) in list.app.iter().enumerate() {
        if app.name.trim().is_empty() {
            return Err(format!("app {} has no name", i + 1));
        }
        if app.command.first().is_none_or(|p| p.trim().is_empty()) {
            return Err(format!("“{}” has no command", app.name));
        }
    }
    if list.app.is_empty() {
        return Err("the list has no apps".into());
    }
    Ok(list.app)
}

fn starting_list() -> Vec<App> {
    parse(DEFAULT_LIST).expect("the starting list is valid")
}

/// Reads the list file; without one, the starting list. A file that cannot be used
/// gives the starting list and says why, so the menu is never empty.
pub fn load(path: &Path) -> AppList {
    match std::fs::read_to_string(path) {
        Ok(text) => match parse(&text) {
            Ok(apps) => AppList {
                apps,
                file: Some(path.to_owned()),
                problem: None,
            },
            Err(e) => AppList {
                apps: starting_list(),
                file: Some(path.to_owned()),
                problem: Some(format!("{} not used: {e}", path.display())),
            },
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => AppList {
            apps: starting_list(),
            file: None,
            problem: None,
        },
        Err(e) => AppList {
            apps: starting_list(),
            file: Some(path.to_owned()),
            problem: Some(format!("{} could not be read: {e}", path.display())),
        },
    }
}

/// Puck's settings folder: `$XDG_CONFIG_HOME/puck`, else `~/.config/puck`.
pub fn config_dir() -> PathBuf {
    match env::var_os("XDG_CONFIG_HOME").filter(|v| !v.is_empty()) {
        Some(dir) => PathBuf::from(dir).join("puck"),
        None => home().join(".config/puck"),
    }
}

fn home() -> PathBuf {
    env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| "/".into())
}

/// One word of a command as it will be run: `~/` at the start is the home folder,
/// `$PUCK_CONFIG/` at the start is Puck's settings folder (see [`config_dir`]), and a
/// word that is only `$NAME` is that environment variable (`$SHELL` falls back to
/// `sh`; any other unset one becomes empty).
pub fn expand(
    word: &str,
    var: impl Fn(&str) -> Option<String>,
    home: &Path,
    puck: &Path,
) -> String {
    if let Some(rest) = word.strip_prefix("$PUCK_CONFIG/") {
        return puck.join(rest).to_string_lossy().into_owned();
    }
    if let Some(rest) = word.strip_prefix("~/") {
        return home.join(rest).to_string_lossy().into_owned();
    }
    if let Some(name) = word.strip_prefix('$')
        && !name.is_empty()
        && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
    {
        return var(name).filter(|v| !v.is_empty()).unwrap_or_else(|| {
            if name == "SHELL" {
                "sh".into()
            } else {
                String::new()
            }
        });
    }
    word.to_string()
}

/// The app's command with every word expanded, from this process's environment.
pub fn command_line(app: &App) -> Vec<String> {
    let (home, puck) = (home(), config_dir());
    app.command
        .iter()
        .map(|w| expand(w, |n| env::var(n).ok(), &home, &puck))
        .collect()
}

/// Where the program is: a path with a `/` as given, else the first match on `path`
/// (a `PATH`-style list). `None` when it is not there or cannot be run.
pub fn find_program(program: &str, path: &str) -> Option<PathBuf> {
    if program.is_empty() {
        return None;
    }
    let runnable = |p: &Path| {
        use std::os::unix::fs::PermissionsExt;
        p.metadata()
            .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
    };
    if program.contains('/') {
        let p = PathBuf::from(program);
        return runnable(&p).then_some(p);
    }
    path.split(':')
        .filter(|d| !d.is_empty())
        .map(|d| Path::new(d).join(program))
        .find(|p| runnable(p))
}

/// Where programs are looked for: the launcher's own folder first (Puck's own
/// programs, such as `puck-flights`, are installed beside it), then `PATH`.
pub fn search_path() -> String {
    let own = env::current_exe()
        .ok()
        .and_then(|e| e.parent().map(|d| d.display().to_string()));
    let path = env::var("PATH").unwrap_or_default();
    match own {
        Some(dir) if !dir.contains(':') => format!("{dir}:{path}"),
        _ => path,
    }
}

/// Whether the app's program is installed (see [`search_path`]).
pub fn installed(app: &App) -> bool {
    let words = command_line(app);
    words
        .first()
        .and_then(|p| find_program(p, &search_path()))
        .is_some()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn starting_list_has_shell_opencode_the_visualisers_and_the_suggested_apps() {
        let list = starting_list();
        let names: Vec<_> = list.iter().map(|a| a.name.as_str()).collect();
        assert_eq!(
            names[..5],
            [
                "Shell",
                "opencode",
                "Flight tracker",
                "Satellite tracker",
                "Ambient"
            ]
        );
        assert_eq!(list.len(), 20);
        let programs: Vec<_> = list.iter().map(|a| a.command[0].as_str()).collect();
        for p in [
            "astroterm",
            "asciiquarium",
            "cbonsai",
            "yazi",
            "fastfetch",
            "glow",
            "ncspot",
        ] {
            assert!(programs.contains(&p), "{p} missing");
        }
        // Each fits the terminal tile (about 45 columns, with a 2-column indent).
        for app in &list {
            assert!(app.description.chars().count() <= 40, "{}", app.name);
        }
        // Only fastfetch, which prints and stops, waits for Enter.
        let waiting: Vec<_> = list
            .iter()
            .filter(|a| a.wait)
            .map(|a| a.name.as_str())
            .collect();
        assert_eq!(waiting, ["System summary"]);
    }

    #[test]
    fn wait_is_optional_and_off_unless_set() {
        let apps = parse("[[app]]\nname = \"A\"\ncommand = [\"a\"]\n\n[[app]]\nname = \"B\"\ncommand = [\"b\"]\nwait = true").unwrap();
        assert!(!apps[0].wait);
        assert!(apps[1].wait);
    }

    #[test]
    fn problems_are_said_plainly() {
        assert_eq!(parse("").unwrap_err(), "the list has no apps");
        assert_eq!(
            parse("[[app]]\nname = \"\"\ncommand = [\"x\"]").unwrap_err(),
            "app 1 has no name"
        );
        assert_eq!(
            parse("[[app]]\nname = \"A\"\ncommand = []").unwrap_err(),
            "“A” has no command"
        );
        assert!(parse("[[app]]\nname = \"A\"\ncommand = [\"x\"]\ncolour = 1").is_err());
        let apps = parse("[[app]]\nname = \"A\"\ncommand = [\"x\", \"-y\"]").unwrap();
        assert_eq!(apps[0].description, "");
    }

    #[test]
    fn a_broken_file_keeps_the_starting_list_and_says_why() {
        let dir = tempfile();
        let path = dir.join("launcher.toml");
        assert!(load(&path).problem.is_none());
        assert!(load(&path).file.is_none());
        std::fs::write(&path, "[[app]]\nname = 3").unwrap();
        let list = load(&path);
        assert_eq!(list.apps, starting_list());
        assert!(list.problem.unwrap().contains("not used"));
        std::fs::write(&path, "[[app]]\nname = \"Top\"\ncommand = [\"top\"]").unwrap();
        let list = load(&path);
        assert_eq!(list.apps[0].name, "Top");
        assert_eq!(list.file.as_deref(), Some(path.as_path()));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn words_expand_home_puck_folder_and_whole_variables_only() {
        let (home, puck) = (Path::new("/home/me"), Path::new("/cfg/puck"));
        let var = |n: &str| (n == "EDITOR").then(|| "zed".to_string());
        let x = |w| expand(w, var, home, puck);
        assert_eq!(x("~/a/b.toml"), "/home/me/a/b.toml");
        assert_eq!(
            x("$PUCK_CONFIG/launcher/f.toml"),
            "/cfg/puck/launcher/f.toml"
        );
        assert_eq!(x("$EDITOR"), "zed");
        assert_eq!(x("$SHELL"), "sh");
        assert_eq!(x("$UNSET"), "");
        assert_eq!(x("a$EDITOR"), "a$EDITOR");
        assert_eq!(x("~user"), "~user");
        assert_eq!(x("$"), "$");
    }

    #[test]
    fn the_visualisers_are_puck_programs_and_the_launcher_looks_beside_itself() {
        let list = starting_list();
        let programs: Vec<_> = list[2..5].iter().map(|a| a.command[0].as_str()).collect();
        assert_eq!(
            programs,
            ["puck-flights", "puck-satellites", "puck-ambient"]
        );
        let own = env::current_exe().unwrap();
        let first = search_path().split(':').next().unwrap().to_string();
        assert_eq!(Path::new(&first), own.parent().unwrap());
    }

    #[test]
    fn programs_are_found_on_the_path_only_when_runnable() {
        let dir = tempfile();
        let tool = dir.join("tool");
        std::fs::write(&tool, "#!/bin/sh\n").unwrap();
        let path = format!("/nonexistent:{}", dir.display());
        assert_eq!(find_program("tool", &path), None, "not runnable yet");
        std::fs::set_permissions(&tool, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(find_program("tool", &path), Some(tool.clone()));
        assert_eq!(find_program(tool.to_str().unwrap(), ""), Some(tool));
        assert_eq!(find_program("missing", &path), None);
        assert_eq!(find_program("", &path), None);
        std::fs::remove_dir_all(dir).unwrap();
    }

    fn tempfile() -> PathBuf {
        use std::sync::atomic::{AtomicU32, Ordering};
        static N: AtomicU32 = AtomicU32::new(0);
        let dir = env::temp_dir().join(format!(
            "puck-launch-test-{}-{}",
            std::process::id(),
            N.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }
}
