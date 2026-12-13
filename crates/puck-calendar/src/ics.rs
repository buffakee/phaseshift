//! Reading iCalendar text (RFC 5545), the `.ics` format calendar services publish:
//! components (`BEGIN:VEVENT` … `END:VEVENT`) holding properties
//! (`DTSTART;TZID=Europe/Paris:20261208T090000`).
use crate::time::Civil;

#[derive(Clone, Debug, PartialEq)]
pub struct Property {
    /// Upper case, e.g. `DTSTART`.
    pub name: String,
    /// Parameters, names upper case, e.g. `("TZID", "Europe/Paris")`.
    pub params: Vec<(String, String)>,
    pub value: String,
}

impl Property {
    pub fn param(&self, name: &str) -> Option<&str> {
        self.params
            .iter()
            .find(|(n, _)| n == name)
            .map(|(_, v)| v.as_str())
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Component {
    /// Upper case, e.g. `VEVENT`.
    pub name: String,
    pub properties: Vec<Property>,
    pub children: Vec<Component>,
}

impl Component {
    pub fn get(&self, name: &str) -> Option<&Property> {
        self.properties.iter().find(|p| p.name == name)
    }
    pub fn all<'a>(&'a self, name: &'a str) -> impl Iterator<Item = &'a Property> + 'a {
        self.properties.iter().filter(move |p| p.name == name)
    }
    /// Every component of a kind at any depth.
    pub fn find_all<'a>(&'a self, name: &str, out: &mut Vec<&'a Component>) {
        for child in &self.children {
            if child.name == name {
                out.push(child);
            }
            child.find_all(name, out);
        }
    }
}

/// Lines joined back where they were folded (a line starting with a space or tab
/// continues the one before).
fn unfold(text: &str) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    for raw in text.split('\n') {
        let raw = raw.strip_suffix('\r').unwrap_or(raw);
        if let Some(rest) = raw.strip_prefix([' ', '\t'])
            && let Some(last) = lines.last_mut()
        {
            last.push_str(rest);
        } else if !raw.is_empty() {
            lines.push(raw.to_string());
        }
    }
    lines
}

/// One content line: `NAME;PARAM=value;PARAM="quoted":VALUE`.
fn parse_property(line: &str) -> Option<Property> {
    // The value starts at the first ':' outside quotes.
    let mut in_quotes = false;
    let mut colon = None;
    for (i, c) in line.char_indices() {
        match c {
            '"' => in_quotes = !in_quotes,
            ':' if !in_quotes => {
                colon = Some(i);
                break;
            }
            _ => {}
        }
    }
    let colon = colon?;
    let (head, value) = (&line[..colon], &line[colon + 1..]);
    let mut parts = Vec::new();
    let mut current = String::new();
    in_quotes = false;
    for c in head.chars() {
        match c {
            '"' => in_quotes = !in_quotes,
            ';' if !in_quotes => parts.push(std::mem::take(&mut current)),
            c => current.push(c),
        }
    }
    parts.push(current);
    let mut parts = parts.into_iter();
    let name = parts.next()?.trim().to_ascii_uppercase();
    if name.is_empty() {
        return None;
    }
    let params = parts
        .filter_map(|p| {
            let (n, v) = p.split_once('=')?;
            Some((n.trim().to_ascii_uppercase(), v.to_string()))
        })
        .collect();
    Some(Property {
        name,
        params,
        value: value.to_string(),
    })
}

/// The whole text as one root component (its children are usually one `VCALENDAR`).
/// Lines that cannot be read are skipped; unbalanced ends are tolerated.
pub fn parse(text: &str) -> Component {
    let mut stack = vec![Component::default()];
    for line in unfold(text) {
        let Some(property) = parse_property(&line) else {
            continue;
        };
        match property.name.as_str() {
            "BEGIN" => stack.push(Component {
                name: property.value.trim().to_ascii_uppercase(),
                ..Default::default()
            }),
            "END" => {
                if stack.len() > 1 {
                    let done = stack.pop().unwrap();
                    stack.last_mut().unwrap().children.push(done);
                }
            }
            _ => stack.last_mut().unwrap().properties.push(property),
        }
    }
    while stack.len() > 1 {
        let done = stack.pop().unwrap();
        stack.last_mut().unwrap().children.push(done);
    }
    stack.pop().unwrap()
}

/// Text values with their escapes undone (`\n`, `\,`, `\;`, `\\`).
pub fn unescape(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    let mut chars = value.chars();
    while let Some(c) = chars.next() {
        if c == '\\' {
            match chars.next() {
                Some('n' | 'N') => out.push('\n'),
                Some(other) => out.push(other),
                None => {}
            }
        } else {
            out.push(c);
        }
    }
    out
}

/// A date or date-time value as written: `20261208`, `20261208T090000` or
/// `20261208T090000Z`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Stamp {
    pub civil: Civil,
    pub date_only: bool,
    pub utc: bool,
}

pub fn parse_stamp(value: &str) -> Option<Stamp> {
    let v = value.trim();
    let digits = |s: &str| -> Option<u32> {
        (!s.is_empty() && s.chars().all(|c| c.is_ascii_digit()))
            .then(|| s.parse().ok())
            .flatten()
    };
    if v.len() < 8 {
        return None;
    }
    let year = digits(&v[..4])? as i64;
    let month = digits(&v[4..6])?;
    let day = digits(&v[6..8])?;
    if !(1..=12).contains(&month) || day == 0 || day > crate::time::days_in_month(year, month) {
        return None;
    }
    let mut civil = Civil::date(year, month, day);
    if v.len() == 8 {
        return Some(Stamp {
            civil,
            date_only: true,
            utc: false,
        });
    }
    let time = v.get(8..)?.strip_prefix('T')?;
    let (time, utc) = match time.strip_suffix('Z') {
        Some(t) => (t, true),
        None => (time, false),
    };
    if time.len() < 6 {
        return None;
    }
    civil.hour = digits(&time[..2])?.min(23);
    civil.minute = digits(&time[2..4])?.min(59);
    civil.second = digits(&time[4..6])?.min(59);
    Some(Stamp {
        civil,
        date_only: false,
        utc,
    })
}

/// A duration (`P1D`, `PT1H30M`, `-P2W`) in seconds.
pub fn parse_duration(value: &str) -> Option<i64> {
    let v = value.trim();
    let (sign, v) = match v.as_bytes().first() {
        Some(b'-') => (-1, &v[1..]),
        Some(b'+') => (1, &v[1..]),
        _ => (1, v),
    };
    let v = v.strip_prefix('P')?;
    let mut total = 0i64;
    let mut number = String::new();
    let mut in_time = false;
    for c in v.chars() {
        match c {
            'T' => in_time = true,
            c if c.is_ascii_digit() => number.push(c),
            unit => {
                let n: i64 = number.parse().ok()?;
                number.clear();
                total += n * match (unit, in_time) {
                    ('W', false) => 7 * 86400,
                    ('D', false) => 86400,
                    ('H', true) => 3600,
                    ('M', true) => 60,
                    ('S', true) => 1,
                    _ => return None,
                };
            }
        }
    }
    number.is_empty().then_some(sign * total)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folded_lines_quoted_parameters_and_nesting() {
        let text = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:Long \r\n title\\, with comma\r\n\
                    DTSTART;TZID=\"America/New_York\";X=\"a:b\":20261208T090000\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
        let root = parse(text);
        let mut events = vec![];
        root.find_all("VEVENT", &mut events);
        assert_eq!(events.len(), 1);
        assert_eq!(
            unescape(&events[0].get("SUMMARY").unwrap().value),
            "Long title, with comma"
        );
        let start = events[0].get("DTSTART").unwrap();
        assert_eq!(start.param("TZID"), Some("America/New_York"));
        assert_eq!(start.param("X"), Some("a:b"));
        assert_eq!(start.value, "20261208T090000");
    }

    #[test]
    fn stamps_and_durations() {
        let day = parse_stamp("20261208").unwrap();
        assert!(day.date_only);
        let t = parse_stamp("20261208T093000Z").unwrap();
        assert!(t.utc && !t.date_only);
        assert_eq!((t.civil.hour, t.civil.minute), (9, 30));
        assert!(parse_stamp("20260230").is_none());
        assert!(parse_stamp("nonsense").is_none());
        assert_eq!(parse_duration("PT1H30M"), Some(5400));
        assert_eq!(parse_duration("P1W"), Some(604800));
        assert_eq!(parse_duration("-P1DT1S"), Some(-86401));
        assert_eq!(parse_duration("P1H"), None);
    }
}
