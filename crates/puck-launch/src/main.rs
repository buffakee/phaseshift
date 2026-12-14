//! `puck-launch [--config FILE] [--run NAME]`: the app launcher in PhaseShift's terminal
//! tile.
//!
//! Shows the menu (`view.rs`) of the apps in `~/.config/puck/launcher.toml` (the list
//! is read in `lib.rs`). Choosing one hands the whole terminal to it; when it ends the
//! menu comes back with a line saying how it ended. `e` opens the list in a text
//! editor; the menu also notices when the file changes. `q` closes the launcher, and
//! with it the terminal tile's window ("Open the terminal" brings it back).
//!
//! `--run NAME` opens that app straight away (for a shortcut, and for tests); the menu
//! follows when it ends.

use crossterm::{
    cursor,
    event::{self, Event, KeyEventKind},
    execute,
    terminal::{self, EnterAlternateScreen, LeaveAlternateScreen},
};
use puck_launch::{
    AppList, DEFAULT_LIST, command_line, config_dir, find_program, installed, load, search_path,
    view::{self, Action, Menu, Message},
};
use ratatui::{Terminal, backend::CrosstermBackend};
use std::{
    io::{self, BufRead, Write},
    path::{Path, PathBuf},
    process::{Command, ExitCode},
    time::{Duration, Instant, SystemTime},
};

/// An app that fails sooner than this keeps its last words on screen until Enter,
/// so a message like Cybercenter's "each dashboard requires twelve positions" is seen.
const QUICK_FAILURE: Duration = Duration::from_secs(5);

const USAGE: &str = "usage: puck-launch [--config FILE] [--run NAME]\n\n\
    Puck's app launcher for PhaseShift's terminal tile. The apps are listed in\n\
    $XDG_CONFIG_HOME/puck/launcher.toml (else ~/.config/puck/launcher.toml);\n\
    without that file a starting list is shown. Keys: arrows choose, Enter or a\n\
    number opens, e edits the list, r reads it again, q closes.";

fn main() -> ExitCode {
    match start() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("puck-launch: {e}");
            ExitCode::FAILURE
        }
    }
}

fn start() -> Result<(), String> {
    let mut list_path = None;
    let mut run_first = None;
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--config" => list_path = Some(PathBuf::from(args.next().ok_or(USAGE)?)),
            "--run" => run_first = Some(args.next().ok_or(USAGE)?),
            "--help" | "-h" => {
                println!("{USAGE}");
                return Ok(());
            }
            _ => return Err(USAGE.into()),
        }
    }
    let dir = config_dir();
    let list_path = list_path.unwrap_or_else(|| dir.join("launcher.toml"));
    let saved = Termios::save().ok_or("needs to run in a terminal")?;
    ignore_job_signals();

    let mut menu = Menu::new(load(&list_path), Vec::new());
    menu.installed = menu.list.apps.iter().map(installed).collect();
    if let Some(name) = run_first {
        match menu
            .list
            .apps
            .iter()
            .position(|a| a.name.eq_ignore_ascii_case(&name))
        {
            Some(i) if menu.installed[i] => menu.message = Some(run_app(&menu.list, i, &saved)),
            Some(_) | None => {
                menu.message = Some(Message {
                    text: format!("no installed app called “{name}”"),
                    problem: true,
                })
            }
        }
    }
    let result = menu_loop(&mut menu, &list_path, &saved);
    saved.restore();
    result.map_err(|e| e.to_string())
}

fn menu_loop(menu: &mut Menu, list_path: &Path, saved: &Termios) -> io::Result<()> {
    let mut terminal = enter()?;
    let mut seen = modified(list_path);
    loop {
        terminal.draw(|f| view::draw(f, menu))?;
        // Wake once a second to notice a changed list file.
        if !event::poll(Duration::from_secs(1))? {
            let now = modified(list_path);
            if now != seen {
                seen = now;
                reload(menu, list_path);
            }
            continue;
        }
        let action = match event::read()? {
            Event::Key(key) if key.kind != KeyEventKind::Release => menu.key(key),
            _ => Action::Nothing,
        };
        match action {
            Action::Nothing => {}
            Action::Quit => break,
            Action::Reload => {
                reload(menu, list_path);
                menu.message = menu.message.take().filter(|m| m.problem).or(Some(Message {
                    text: "List read again".into(),
                    problem: false,
                }));
            }
            Action::Run(i) => {
                leave(&mut terminal)?;
                menu.message = Some(run_app(&menu.list, i, saved));
                terminal = enter()?;
            }
            Action::Edit => {
                leave(&mut terminal)?;
                menu.message = edit(list_path, saved);
                terminal = enter()?;
                seen = modified(list_path);
                reload(menu, list_path);
            }
        }
    }
    leave(&mut terminal)
}

type Screen = Terminal<CrosstermBackend<io::Stdout>>;

fn enter() -> io::Result<Screen> {
    terminal::enable_raw_mode()?;
    execute!(io::stdout(), EnterAlternateScreen, cursor::Hide)?;
    let mut screen = Terminal::new(CrosstermBackend::new(io::stdout()))?;
    screen.clear()?;
    Ok(screen)
}

fn leave(screen: &mut Screen) -> io::Result<()> {
    execute!(screen.backend_mut(), LeaveAlternateScreen, cursor::Show)?;
    terminal::disable_raw_mode()
}

fn reload(menu: &mut Menu, list_path: &Path) {
    let list = load(list_path);
    let found = list.apps.iter().map(installed).collect();
    menu.replace(list, found);
}

fn modified(path: &Path) -> Option<SystemTime> {
    path.metadata().and_then(|m| m.modified()).ok()
}

/// Runs app `i` in this terminal and says how it ended.
fn run_app(list: &AppList, i: usize, saved: &Termios) -> Message {
    let app = &list.apps[i];
    run(&app.name, &command_line(app), app.wait, saved)
}

/// Runs `words` in this terminal. With `hold` (the list's `wait`), what the app showed stays on screen
/// until Enter, however it ended.
fn run(name: &str, words: &[String], hold: bool, saved: &Termios) -> Message {
    saved.restore();
    print!("\x1b[H\x1b[2J");
    let _ = io::stdout().flush();
    let started = Instant::now();
    // Puck's own programs are found beside the launcher, others on PATH.
    let program = find_program(&words[0], &search_path())
        .map(|p| p.into_os_string())
        .unwrap_or_else(|| words[0].clone().into());
    let child = match Command::new(program).args(&words[1..]).spawn() {
        Ok(child) => child,
        Err(e) => {
            return Message {
                text: format!("{name} could not start: {e}"),
                problem: true,
            };
        }
    };
    let ended = wait(child.id() as libc::pid_t);
    // Whatever the app did to the terminal, put it back as it was.
    saved.restore();
    let message = match ended {
        Ended::Exited(0) => {
            if hold {
                print!("\r\n\nPress Enter to go back to the apps.");
                let _ = io::stdout().flush();
                let _ = io::stdin().lock().read_line(&mut String::new());
            }
            return Message {
                text: format!("{name} closed"),
                problem: false,
            };
        }
        Ended::Exited(code) => format!("{name} ended (exit status {code})"),
        Ended::Signal(signal) => format!("{name} was stopped (signal {signal})"),
        Ended::Lost => format!("{name}: lost track of it"),
    };
    if hold || started.elapsed() < QUICK_FAILURE {
        print!("\r\n{message}. Press Enter to go back to the apps.");
        let _ = io::stdout().flush();
        let _ = io::stdin().lock().read_line(&mut String::new());
    }
    Message {
        text: message,
        problem: true,
    }
}

/// Opens the list in your text editor ($VISUAL, $EDITOR, else nano or vi),
/// writing the starting list first when there is no file yet.
fn edit(list_path: &Path, saved: &Termios) -> Option<Message> {
    if !list_path.exists() {
        let written = list_path
            .parent()
            .map_or(Ok(()), std::fs::create_dir_all)
            .and_then(|()| std::fs::write(list_path, DEFAULT_LIST));
        if let Err(e) = written {
            return Some(Message {
                text: format!("could not write {}: {e}", list_path.display()),
                problem: true,
            });
        }
    }
    let path = std::env::var("PATH").unwrap_or_default();
    let editor = ["VISUAL", "EDITOR"]
        .iter()
        .filter_map(|v| std::env::var(v).ok())
        .find(|e| !e.trim().is_empty())
        .map(|e| e.split_whitespace().map(String::from).collect::<Vec<_>>())
        .or_else(|| {
            ["nano", "vi"]
                .iter()
                .find(|p| find_program(p, &path).is_some())
                .map(|p| vec![p.to_string()])
        });
    let Some(mut words) = editor else {
        return Some(Message {
            text: format!(
                "no text editor found; edit {} in any editor",
                list_path.display()
            ),
            problem: true,
        });
    };
    words.push(list_path.to_string_lossy().into_owned());
    let message = run("The editor", &words, false, saved);
    message.problem.then_some(message)
}

enum Ended {
    Exited(i32),
    Signal(i32),
    Lost,
}

/// Waits for the app to end. An app stopped by Ctrl+Z is let go on at once: nothing
/// here could bring it back to the front later, and the tile would look frozen.
fn wait(pid: libc::pid_t) -> Ended {
    loop {
        let mut status = 0;
        // SAFETY: waitpid on our own child, with a valid pointer to `status`.
        let r = unsafe { libc::waitpid(pid, &mut status, libc::WUNTRACED) };
        if r < 0 {
            if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            return Ended::Lost;
        }
        if libc::WIFSTOPPED(status) {
            // SAFETY: sends SIGCONT to our own child.
            unsafe { libc::kill(pid, libc::SIGCONT) };
            continue;
        }
        if libc::WIFEXITED(status) {
            return Ended::Exited(libc::WEXITSTATUS(status));
        }
        if libc::WIFSIGNALED(status) {
            return Ended::Signal(libc::WTERMSIG(status));
        }
    }
}

extern "C" fn take_no_notice(_: libc::c_int) {}

/// Ctrl+C, Ctrl+\ and Ctrl+Z while an app runs are for the app, not the launcher. A
/// handler that does nothing (rather than ignoring the signal) is reset when an app
/// starts, so apps still get the usual behaviour.
fn ignore_job_signals() {
    for signal in [libc::SIGINT, libc::SIGQUIT, libc::SIGTSTP] {
        // SAFETY: installs a handler that does nothing, which is async-signal-safe.
        unsafe { libc::signal(signal, take_no_notice as *const () as libc::sighandler_t) };
    }
}

/// The terminal's settings when the launcher started, put back after each app and
/// on leaving, so an app that crashes in raw mode does not leave the tile unusable.
struct Termios(libc::termios);

impl Termios {
    fn save() -> Option<Self> {
        // SAFETY: tcgetattr fills the zeroed struct for standard input.
        let mut t: libc::termios = unsafe { std::mem::zeroed() };
        (unsafe { libc::tcgetattr(0, &mut t) } == 0).then_some(Self(t))
    }

    fn restore(&self) {
        // SAFETY: sets standard input's settings from a struct tcgetattr filled.
        unsafe { libc::tcsetattr(0, libc::TCSADRAIN, &self.0) };
    }
}
