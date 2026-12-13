//! The To-do list: one readable Markdown checklist, `todo.md` in Puck's
//! folder, beside the notes folder.
//!
//! ```text
//! - [ ] Buy stamps
//! - [x] Call the garage
//! ```
//!
//! Each `- [ ]` or `- [x]` line is an item (`*` and `+` work too, as do indented
//! items and `[X]`). Every other line (headings, blank lines, plain text written in
//! another editor) is kept exactly as it is. The file is read again before every
//! change, so edits made elsewhere are never lost; a change is refused when the item
//! it names is no longer where the dashboard saw it.
use crate::{
    Error, Result,
    storage::{Store, read_optional, replace_file},
};
use serde::Serialize;
use std::path::PathBuf;

/// Largest accepted item text, in bytes (one line).
pub const MAX_ITEM_BYTES: usize = 2000;
/// Largest list file Puck will change, in bytes.
pub const MAX_TODO_BYTES: usize = 512 * 1024;

/// One checklist item as the dashboard sees it.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct TodoItem {
    /// Its place among the items, from 0 (lines that are not items do not count).
    pub index: usize,
    pub text: String,
    pub done: bool,
}

/// A line of the file: an item (with what comes before its box kept as written), or
/// any other line.
enum Line {
    Item {
        prefix: String,
        done: bool,
        text: String,
    },
    Other(String),
}

fn parse_line(line: &str) -> Line {
    let indent = line.len() - line.trim_start().len();
    let rest = &line[indent..];
    let bullet = rest.chars().next();
    if matches!(bullet, Some('-' | '*' | '+')) {
        let after = &rest[1..];
        for (mark, done) in [(" [ ] ", false), (" [x] ", true), (" [X] ", true)] {
            if let Some(text) = after.strip_prefix(mark) {
                return Line::Item {
                    prefix: line[..indent + 1].to_string(),
                    done,
                    text: text.to_string(),
                };
            }
            // An empty item: "- [ ]" with nothing after it.
            if after == mark.trim_end() {
                return Line::Item {
                    prefix: line[..indent + 1].to_string(),
                    done,
                    text: String::new(),
                };
            }
        }
    }
    Line::Other(line.to_string())
}

fn render(lines: &[Line]) -> String {
    let mut out = String::new();
    for line in lines {
        match line {
            Line::Item { prefix, done, text } => {
                out.push_str(prefix);
                out.push_str(if *done { " [x]" } else { " [ ]" });
                if !text.is_empty() {
                    out.push(' ');
                    out.push_str(text);
                }
            }
            Line::Other(text) => out.push_str(text),
        }
        out.push('\n');
    }
    out
}

fn items_of(lines: &[Line]) -> Vec<TodoItem> {
    lines
        .iter()
        .filter_map(|line| match line {
            Line::Item { done, text, .. } => Some((text.clone(), *done)),
            Line::Other(_) => None,
        })
        .enumerate()
        .map(|(index, (text, done))| TodoItem { index, text, done })
        .collect()
}

/// Item text is one line: line breaks become spaces, and the ends are trimmed.
fn clean(text: &str) -> Result<String> {
    let one_line = text.replace(['\r', '\n'], " ").trim().to_string();
    if one_line.is_empty() {
        return Err(Error::Invalid("a to-do item needs some text".into()));
    }
    if one_line.len() > MAX_ITEM_BYTES {
        return Err(Error::Invalid(format!(
            "a to-do item is limited to {MAX_ITEM_BYTES} bytes"
        )));
    }
    Ok(one_line)
}

/// A change to the list.
pub enum TodoChange {
    /// A new item, at the end of the list (after the last item).
    Add { text: String },
    /// Tick or untick an item.
    Done { index: usize, done: bool },
    /// Change an item's text.
    Edit { index: usize, text: String },
    /// Take an item out of the list.
    Delete { index: usize },
    /// Take every ticked item out of the list.
    ClearDone,
}

impl Store {
    pub fn todo_path(&self) -> PathBuf {
        self.root().join("todo.md")
    }

    fn todo_lines(&self) -> Result<Vec<Line>> {
        let text = match read_optional(&self.todo_path())? {
            Some(bytes) => String::from_utf8(bytes)
                .map_err(|_| Error::Invalid("todo.md is not UTF-8 text".into()))?,
            None => String::new(),
        };
        Ok(text.lines().map(parse_line).collect())
    }

    /// The items, in the order of the file.
    pub fn todo_items(&self) -> Result<Vec<TodoItem>> {
        Ok(items_of(&self.todo_lines()?))
    }

    /// Apply one change and return the new items. `expected` is the item's text as
    /// the dashboard showed it: if the file now has something else at that place
    /// (edited elsewhere meanwhile), nothing is written.
    pub fn change_todo(&self, change: TodoChange, expected: Option<&str>) -> Result<Vec<TodoItem>> {
        let mut lines = self.todo_lines()?;
        // Where the n-th item is among the lines.
        let at = |lines: &[Line], index: usize| -> Result<usize> {
            let position = lines
                .iter()
                .enumerate()
                .filter(|(_, l)| matches!(l, Line::Item { .. }))
                .nth(index)
                .map(|(i, _)| i)
                .ok_or_else(|| Error::Conflict("that to-do item is no longer there".into()))?;
            if let (Some(expected), Line::Item { text, .. }) = (expected, &lines[position])
                && text != expected
            {
                return Err(Error::Conflict(
                    "the to-do list changed elsewhere; showing it again".into(),
                ));
            }
            Ok(position)
        };
        match change {
            TodoChange::Add { text } => {
                let text = clean(&text)?;
                let last_item = lines.iter().rposition(|l| matches!(l, Line::Item { .. }));
                let item = Line::Item {
                    prefix: "-".into(),
                    done: false,
                    text,
                };
                match last_item {
                    Some(i) => lines.insert(i + 1, item),
                    None => lines.push(item),
                }
            }
            TodoChange::Done { index, done } => {
                let position = at(&lines, index)?;
                if let Line::Item { done: d, .. } = &mut lines[position] {
                    *d = done;
                }
            }
            TodoChange::Edit { index, text } => {
                let text = clean(&text)?;
                let position = at(&lines, index)?;
                if let Line::Item { text: t, .. } = &mut lines[position] {
                    *t = text;
                }
            }
            TodoChange::Delete { index } => {
                let position = at(&lines, index)?;
                lines.remove(position);
            }
            TodoChange::ClearDone => {
                lines.retain(|l| !matches!(l, Line::Item { done: true, .. }));
            }
        }
        let text = render(&lines);
        if text.len() > MAX_TODO_BYTES {
            return Err(Error::Invalid(
                "the to-do list is too long to change here".into(),
            ));
        }
        replace_file(&self.todo_path(), text.as_bytes())?;
        Ok(items_of(&lines))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn items_and_other_lines_are_read_and_written_back_unchanged() {
        let text =
            "# Week\n\n- [ ] one\n  * [X] two\n+ [x] three\nplain line\n- not an item\n- [ ]\n";
        let lines: Vec<Line> = text.lines().map(parse_line).collect();
        assert_eq!(
            render(&lines).replace("[X]", "[x]"),
            text.replace("[X]", "[x]")
        );
        let items = items_of(&lines);
        assert_eq!(items.len(), 4);
        assert_eq!(items[0].text, "one");
        assert!(!items[0].done);
        assert!(items[1].done && items[2].done);
        assert_eq!(items[3].text, "");
    }

    #[test]
    fn text_is_one_trimmed_line_and_not_empty() {
        assert_eq!(clean("  a\nb  ").unwrap(), "a b");
        assert!(clean("   \n").is_err());
        assert!(clean(&"x".repeat(MAX_ITEM_BYTES + 1)).is_err());
    }
}
