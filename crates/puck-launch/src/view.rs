//! The menu itself: what the keys do and how it is drawn. No terminal handling here
//! (that is `main.rs`), so both can be checked in tests.
//!
//! Colours are the terminal's own (bold, dim and reversed text only), so the menu
//! follows whatever theme the terminal has, as PhaseShift follows the desktop's.

use crate::AppList;
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use ratatui::{
    Frame,
    layout::{Constraint, Layout, Margin},
    style::{Modifier, Style, Stylize},
    text::{Line, Span, Text},
    widgets::{List, ListItem, ListState, Paragraph, Wrap},
};

/// A line under the list: what happened to the last app, or a problem.
#[derive(Clone, Debug, PartialEq)]
pub struct Message {
    pub text: String,
    pub problem: bool,
}

/// The menu's state.
pub struct Menu {
    pub list: AppList,
    /// Whether each app's program is installed, in list order.
    pub installed: Vec<bool>,
    pub state: ListState,
    pub message: Option<Message>,
}

/// What a key asks for.
#[derive(Debug, PartialEq)]
pub enum Action {
    Nothing,
    Run(usize),
    Edit,
    Reload,
    Quit,
}

impl Menu {
    pub fn new(list: AppList, installed: Vec<bool>) -> Self {
        let message = list.problem.clone().map(|text| Message {
            text,
            problem: true,
        });
        Self {
            list,
            installed,
            state: ListState::default().with_selected(Some(0)),
            message,
        }
    }

    /// Takes a new list (after editing), keeping the choice where it still fits.
    pub fn replace(&mut self, list: AppList, installed: Vec<bool>) {
        let selected = self.selected().min(list.apps.len().saturating_sub(1));
        if let Some(text) = list.problem.clone() {
            self.message = Some(Message {
                text,
                problem: true,
            });
        }
        self.list = list;
        self.installed = installed;
        self.state.select(Some(selected));
    }

    pub fn selected(&self) -> usize {
        self.state.selected().unwrap_or(0)
    }

    pub fn key(&mut self, key: KeyEvent) -> Action {
        let count = self.list.apps.len();
        let ctrl = key.modifiers.contains(KeyModifiers::CONTROL);
        match key.code {
            KeyCode::Char('c' | 'd') if ctrl => Action::Quit,
            KeyCode::Char('q') => Action::Quit,
            KeyCode::Up | KeyCode::Char('k') => {
                self.state
                    .select(Some((self.selected() + count - 1) % count));
                Action::Nothing
            }
            KeyCode::Down | KeyCode::Char('j') | KeyCode::Tab => {
                self.state.select(Some((self.selected() + 1) % count));
                Action::Nothing
            }
            KeyCode::Home => {
                self.state.select(Some(0));
                Action::Nothing
            }
            KeyCode::End => {
                self.state.select(Some(count - 1));
                Action::Nothing
            }
            KeyCode::Enter => self.run(self.selected()),
            KeyCode::Char(c @ '1'..='9') => {
                let i = c as usize - '1' as usize;
                if i < count {
                    self.state.select(Some(i));
                    self.run(i)
                } else {
                    Action::Nothing
                }
            }
            KeyCode::Char('e') => Action::Edit,
            KeyCode::Char('r') => Action::Reload,
            _ => Action::Nothing,
        }
    }

    /// Runs the app, or says it is not installed.
    fn run(&mut self, i: usize) -> Action {
        if self.installed.get(i).copied().unwrap_or(false) {
            return Action::Run(i);
        }
        let app = &self.list.apps[i];
        let program = app.command.first().map(String::as_str).unwrap_or("");
        self.message = Some(Message {
            text: format!("{} is not installed (no “{program}” found)", app.name),
            problem: true,
        });
        Action::Nothing
    }
}

/// Draws the menu over the whole terminal.
pub fn draw(frame: &mut Frame, menu: &mut Menu) {
    let area = frame.area().inner(Margin::new(1, 0));
    let message_lines = match &menu.message {
        Some(m) if area.width > 0 => (m.text.chars().count() as u16).div_ceil(area.width).min(3),
        _ => 0,
    };
    let [title, _, list, message, hints] = Layout::vertical([
        Constraint::Length(1),
        Constraint::Length(1),
        Constraint::Fill(1),
        Constraint::Length(message_lines),
        Constraint::Length(1),
    ])
    .areas(area);

    frame.render_widget(Line::from("Apps".bold()), title);

    let items: Vec<ListItem> = menu
        .list
        .apps
        .iter()
        .enumerate()
        .map(|(i, app)| {
            let installed = menu.installed.get(i).copied().unwrap_or(false);
            let number = if i < 9 {
                format!("{} ", i + 1)
            } else {
                "  ".into()
            };
            let mut first = vec![Span::from(number).dim()];
            if installed {
                first.push(app.name.clone().bold());
            } else {
                first.push(app.name.clone().dim());
                first.push(" · not installed".dim().italic());
            }
            let mut lines = vec![Line::from(first)];
            if !app.description.is_empty() {
                lines.push(Line::from(format!("  {}", app.description)).dim());
            }
            ListItem::new(Text::from(lines))
        })
        .collect();
    let list_widget = List::new(items)
        .highlight_style(Style::new().add_modifier(Modifier::REVERSED))
        .highlight_spacing(ratatui::widgets::HighlightSpacing::Never);
    frame.render_stateful_widget(list_widget, list, &mut menu.state);

    if let Some(m) = &menu.message {
        let style = if m.problem {
            Style::new().red()
        } else {
            Style::new().dim()
        };
        frame.render_widget(
            Paragraph::new(m.text.as_str())
                .style(style)
                .wrap(Wrap { trim: true }),
            message,
        );
    }

    let hint = if hints.width >= 46 {
        "↑↓ choose · Enter open · e edit list · q quit"
    } else {
        "Enter open · e edit · q quit"
    };
    frame.render_widget(Line::from(hint).dim(), hints);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{App, AppList};
    use ratatui::{Terminal, backend::TestBackend};

    fn app(name: &str, description: &str) -> App {
        App {
            name: name.into(),
            description: description.into(),
            command: vec!["x".into()],
            wait: false,
        }
    }

    fn menu() -> Menu {
        let list = AppList {
            apps: vec![
                app("Shell", "Your usual terminal"),
                app("Flight tracker", "Aircraft"),
            ],
            file: None,
            problem: None,
        };
        Menu::new(list, vec![true, false])
    }

    fn press(code: KeyCode) -> KeyEvent {
        KeyEvent::new(code, KeyModifiers::NONE)
    }

    fn screen(menu: &mut Menu, width: u16, height: u16) -> String {
        let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
        terminal.draw(|f| draw(f, menu)).unwrap();
        let buffer = terminal.backend().buffer();
        (0..height)
            .map(|y| {
                (0..width)
                    .map(|x| buffer[(x, y)].symbol())
                    .collect::<String>()
                    .trim_end()
                    .to_string()
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    #[test]
    fn keys_move_run_and_quit() {
        let mut m = menu();
        assert_eq!(m.key(press(KeyCode::Enter)), Action::Run(0));
        assert_eq!(m.key(press(KeyCode::Down)), Action::Nothing);
        assert_eq!(m.selected(), 1);
        assert_eq!(m.key(press(KeyCode::Down)), Action::Nothing);
        assert_eq!(m.selected(), 0, "wraps round");
        assert_eq!(m.key(press(KeyCode::Up)), Action::Nothing);
        assert_eq!(m.selected(), 1);
        assert_eq!(m.key(press(KeyCode::Char('1'))), Action::Run(0));
        assert_eq!(m.key(press(KeyCode::Char('9'))), Action::Nothing);
        assert_eq!(m.key(press(KeyCode::Char('e'))), Action::Edit);
        assert_eq!(m.key(press(KeyCode::Char('r'))), Action::Reload);
        assert_eq!(m.key(press(KeyCode::Char('q'))), Action::Quit);
        assert_eq!(
            m.key(KeyEvent::new(KeyCode::Char('c'), KeyModifiers::CONTROL)),
            Action::Quit
        );
        assert_eq!(
            m.key(press(KeyCode::Esc)),
            Action::Nothing,
            "Esc never closes the tile"
        );
    }

    #[test]
    fn an_app_not_installed_is_not_run_and_says_why() {
        let mut m = menu();
        assert_eq!(m.key(press(KeyCode::Char('2'))), Action::Nothing);
        let message = m.message.clone().unwrap();
        assert!(message.problem);
        assert_eq!(
            message.text,
            "Flight tracker is not installed (no “x” found)"
        );
    }

    #[test]
    fn draws_names_descriptions_and_hints() {
        let mut m = menu();
        let text = screen(&mut m, 50, 10);
        assert!(text.contains("Apps"), "{text}");
        assert!(text.contains("1 Shell"), "{text}");
        assert!(text.contains("Your usual terminal"), "{text}");
        assert!(text.contains("2 Flight tracker · not installed"), "{text}");
        assert!(text.contains("e edit list · q quit"), "{text}");
    }

    #[test]
    fn the_full_starting_list_scrolls_in_the_tile() {
        let apps = crate::parse(crate::DEFAULT_LIST).unwrap();
        let n = apps.len();
        let mut m = Menu::new(
            AppList {
                apps,
                file: None,
                problem: None,
            },
            vec![true; n],
        );
        let top = screen(&mut m, 46, 30);
        assert!(top.contains("1 Shell"), "{top}");
        assert!(!top.contains("Spotify"), "{top}");
        m.key(press(KeyCode::End));
        let bottom = screen(&mut m, 46, 30);
        assert!(bottom.contains("Spotify"), "{bottom}");
        assert!(bottom.contains("Enter open · e edit · q quit"), "{bottom}");
    }

    #[test]
    fn fits_a_narrow_tile_with_a_message() {
        let mut m = menu();
        m.message = Some(Message {
            text: "Flight tracker ended (exit status 1)".into(),
            problem: true,
        });
        let text = screen(&mut m, 30, 10);
        assert!(text.contains("Enter open · e edit · q quit"), "{text}");
        assert!(text.contains("Flight tracker ended"), "{text}");
        assert!(text.lines().all(|l| l.chars().count() <= 30));
    }

    #[test]
    fn a_new_list_keeps_the_choice_where_it_fits() {
        let mut m = menu();
        m.key(press(KeyCode::End));
        let one = AppList {
            apps: vec![app("Only", "")],
            file: None,
            problem: Some("bad".into()),
        };
        m.replace(one, vec![true]);
        assert_eq!(m.selected(), 0);
        assert_eq!(m.message.as_ref().unwrap().text, "bad");
    }
}
