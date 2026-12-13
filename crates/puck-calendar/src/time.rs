//! Dates, times and time zones, without outside libraries.
//!
//! Calendar files give times as a wall-clock time in a named time zone ("09:00 in
//! Europe/Paris"), in UTC, or "floating" (the same wall-clock time wherever you are).
//! Puck turns every one into an instant (seconds since 1970, UTC); the dashboard then
//! shows it in the desktop's own time zone.
//!
//! Named zones are read from the system's time-zone files (`/usr/share/zoneinfo`,
//! the TZif format every Linux system ships), including the rule at their end for
//! dates past their table. Floating times use the system's own zone
//! (`/etc/localtime`). A zone the system does not know (Outlook's Windows names, for
//! example) is read from the calendar file's own VTIMEZONE description instead
//! (see `lib.rs`).
use std::path::Path;

/// A wall-clock date and time with no zone attached.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Civil {
    pub year: i64,
    pub month: u32,
    pub day: u32,
    pub hour: u32,
    pub minute: u32,
    pub second: u32,
}

/// Days from 1970-01-01 to a date (proleptic Gregorian; Howard Hinnant's method).
pub fn days_from_civil(year: i64, month: u32, day: u32) -> i64 {
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let m = month as i64;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + day as i64 - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

/// The date of a day number from 1970-01-01.
pub fn civil_from_days(days: i64) -> (i64, u32, u32) {
    let z = days + 719468;
    let era = z.div_euclid(146097);
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let month = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let year = yoe + era * 400 + if month <= 2 { 1 } else { 0 };
    (year, month, day)
}

/// 0 Monday … 6 Sunday.
pub fn weekday(days: i64) -> u32 {
    (days + 3).rem_euclid(7) as u32
}

pub fn days_in_month(year: i64, month: u32) -> u32 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        _ if (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 => 29,
        _ => 28,
    }
}

impl Civil {
    pub fn date(year: i64, month: u32, day: u32) -> Self {
        Self {
            year,
            month,
            day,
            hour: 0,
            minute: 0,
            second: 0,
        }
    }
    pub fn days(&self) -> i64 {
        days_from_civil(self.year, self.month, self.day)
    }
    /// Seconds since 1970 as if this wall-clock time were in UTC.
    pub fn as_seconds(&self) -> i64 {
        self.days() * 86400 + (self.hour * 3600 + self.minute * 60 + self.second) as i64
    }
    pub fn from_seconds(seconds: i64) -> Self {
        let (year, month, day) = civil_from_days(seconds.div_euclid(86400));
        let rest = seconds.rem_euclid(86400) as u32;
        Self {
            year,
            month,
            day,
            hour: rest / 3600,
            minute: rest / 60 % 60,
            second: rest % 60,
        }
    }
    /// The same time of day on another day.
    pub fn on_day(&self, days: i64) -> Self {
        let (year, month, day) = civil_from_days(days);
        Self {
            year,
            month,
            day,
            ..*self
        }
    }
}

/// A transition rule from the end of a TZif file or a POSIX `TZ` value, for example
/// `CET-1CEST,M3.5.0,M10.5.0/3`: standard offset, and optionally a summer offset
/// with the days and times it starts and ends.
#[derive(Clone, Debug, PartialEq)]
pub struct PosixRule {
    /// Seconds east of UTC.
    pub std_offset: i64,
    pub dst: Option<(i64, RuleDay, i64, RuleDay, i64)>,
}

/// When a summer-time change happens.
#[derive(Clone, Debug, PartialEq)]
pub enum RuleDay {
    /// `Mm.w.d`: day `d` (0 Sunday) of week `w` (5: last) of month `m`.
    MonthWeekDay(u32, u32, u32),
    /// `Jn`: day n of the year, 1–365, never counting 29 February.
    Julian1(u32),
    /// `n`: day n of the year, 0–365, counting 29 February.
    Julian0(u32),
}

impl RuleDay {
    fn days_in(&self, year: i64) -> i64 {
        let jan1 = days_from_civil(year, 1, 1);
        match *self {
            RuleDay::MonthWeekDay(month, week, day) => {
                let first = days_from_civil(year, month, 1);
                // weekday(): 0 Monday; POSIX: 0 Sunday.
                let first_dow = (weekday(first) + 1) % 7;
                let mut date = first + ((day + 7 - first_dow) % 7) as i64 + 7 * (week as i64 - 1);
                let last = first + days_in_month(year, month) as i64 - 1;
                while date > last {
                    date -= 7;
                }
                date
            }
            RuleDay::Julian1(n) => {
                let leap = days_in_month(year, 2) == 29;
                jan1 + n as i64 - 1 + if leap && n >= 60 { 1 } else { 0 }
            }
            RuleDay::Julian0(n) => jan1 + n as i64,
        }
    }
}

/// Parses a POSIX `TZ` rule. None when it cannot be read.
pub fn parse_posix(text: &str) -> Option<PosixRule> {
    let mut rest = text.trim();
    fn name(s: &str) -> Option<&str> {
        if let Some(inner) = s.strip_prefix('<') {
            let end = inner.find('>')?;
            Some(&inner[end + 1..])
        } else {
            let end = s
                .find(|c: char| !c.is_ascii_alphabetic())
                .unwrap_or(s.len());
            (end >= 3).then(|| &s[end..])
        }
    }
    // [+-]hh[:mm[:ss]], returned as seconds (POSIX sign: west positive).
    fn offset(s: &str) -> Option<(i64, &str)> {
        let (sign, s) = match s.as_bytes().first() {
            Some(b'-') => (-1, &s[1..]),
            Some(b'+') => (1, &s[1..]),
            _ => (1, s),
        };
        let end = s
            .find(|c: char| !(c.is_ascii_digit() || c == ':'))
            .unwrap_or(s.len());
        let mut parts = s[..end].split(':').map(|p| p.parse::<i64>());
        let h = parts.next()?.ok()?;
        let m = parts.next().transpose().ok()?.unwrap_or(0);
        let sec = parts.next().transpose().ok()?.unwrap_or(0);
        Some((sign * (h * 3600 + m * 60 + sec), &s[end..]))
    }
    fn rule_day(s: &str) -> Option<(RuleDay, i64, &str)> {
        let end = s.find(',').unwrap_or(s.len());
        let (part, rest) = (&s[..end], &s[end..]);
        let (date, time) = match part.split_once('/') {
            Some((d, t)) => (d, offset(t)?.0),
            None => (part, 7200),
        };
        let day = if let Some(m) = date.strip_prefix('M') {
            let mut f = m.split('.').map(|x| x.parse::<u32>().ok());
            RuleDay::MonthWeekDay(f.next()??, f.next()??, f.next()??)
        } else if let Some(j) = date.strip_prefix('J') {
            RuleDay::Julian1(j.parse().ok()?)
        } else {
            RuleDay::Julian0(date.parse().ok()?)
        };
        Some((day, time, rest))
    }
    rest = name(rest)?;
    let (std_west, after) = offset(rest)?;
    rest = after;
    let std_offset = -std_west;
    if rest.is_empty() {
        return Some(PosixRule {
            std_offset,
            dst: None,
        });
    }
    rest = name(rest)?;
    let mut dst_offset = std_offset + 3600;
    if !rest.starts_with(',') && !rest.is_empty() {
        let (west, after) = offset(rest)?;
        dst_offset = -west;
        rest = after;
    }
    let rest = rest.strip_prefix(',')?;
    let (start, start_time, rest) = rule_day(rest)?;
    let rest = rest.strip_prefix(',')?;
    let (end, end_time, _) = rule_day(rest)?;
    Some(PosixRule {
        std_offset,
        dst: Some((dst_offset, start, start_time, end, end_time)),
    })
}

impl PosixRule {
    /// The offset (seconds east of UTC) in effect at an instant.
    pub fn offset_at(&self, utc: i64) -> i64 {
        let Some((dst_offset, start, start_time, end, end_time)) = &self.dst else {
            return self.std_offset;
        };
        let year = Civil::from_seconds(utc + self.std_offset).year;
        // Change times are wall-clock times in the offset in effect before the change.
        let begins = start.days_in(year) * 86400 + start_time - self.std_offset;
        let ends = end.days_in(year) * 86400 + end_time - dst_offset;
        let summer = if begins < ends {
            utc >= begins && utc < ends
        } else {
            // Southern hemisphere: summer spans the new year.
            utc >= begins || utc < ends
        };
        if summer { *dst_offset } else { self.std_offset }
    }
}

/// A time zone: offsets from a TZif table, then its closing rule.
#[derive(Clone, Debug, Default)]
pub struct Zone {
    /// (instant of change, offset from then on), in order.
    transitions: Vec<(i64, i64)>,
    /// Offset before the first change.
    initial: i64,
    rule: Option<PosixRule>,
}

impl Zone {
    pub fn utc() -> Self {
        Self::default()
    }

    pub fn fixed(offset: i64) -> Self {
        Self {
            initial: offset,
            ..Self::default()
        }
    }

    pub fn from_rule(rule: PosixRule) -> Self {
        Self {
            initial: rule.std_offset,
            rule: Some(rule),
            ..Self::default()
        }
    }

    /// Reads a TZif file (version 2 or later; version 1 files are read from their
    /// 32-bit table). None for anything else.
    pub fn from_tzif(bytes: &[u8]) -> Option<Self> {
        fn be32(b: &[u8]) -> i64 {
            i32::from_be_bytes(b[..4].try_into().unwrap()) as i64
        }
        fn be64(b: &[u8]) -> i64 {
            i64::from_be_bytes(b[..8].try_into().unwrap())
        }
        struct Header {
            isut: usize,
            isstd: usize,
            leap: usize,
            time: usize,
            types: usize,
            chars: usize,
        }
        fn header(b: &[u8]) -> Option<Header> {
            if b.len() < 44 || &b[..4] != b"TZif" {
                return None;
            }
            let n = |i: usize| be32(&b[20 + 4 * i..]) as usize;
            Some(Header {
                isut: n(0),
                isstd: n(1),
                leap: n(2),
                time: n(3),
                types: n(4),
                chars: n(5),
            })
        }
        fn block_len(h: &Header, time_size: usize) -> usize {
            h.time * time_size
                + h.time
                + h.types * 6
                + h.chars
                + h.leap * (time_size + 4)
                + h.isstd
                + h.isut
        }
        let first = header(bytes)?;
        let version = bytes[4];
        let (h, data, time_size) = if version >= b'2' {
            let second_at = 44 + block_len(&first, 4);
            let second = header(bytes.get(second_at..)?)?;
            (second, bytes.get(second_at + 44..)?, 8)
        } else {
            (first, bytes.get(44..)?, 4)
        };
        if data.len() < block_len(&h, time_size) {
            return None;
        }
        let times = &data[..h.time * time_size];
        let indices = &data[h.time * time_size..h.time * time_size + h.time];
        let infos = &data[h.time * time_size + h.time..][..h.types * 6];
        if h.types == 0 {
            return None;
        }
        let offset_of = |i: usize| -> Option<i64> { infos.get(i * 6..i * 6 + 4).map(be32) };
        let mut transitions = Vec::with_capacity(h.time);
        for i in 0..h.time {
            let at = if time_size == 8 {
                be64(&times[i * 8..])
            } else {
                be32(&times[i * 4..])
            };
            transitions.push((at, offset_of(indices[i] as usize)?));
        }
        // The offset before the first change: the first type that is not summer time
        // (RFC 8536 §3.2), else type 0.
        let initial = (0..h.types)
            .find(|&i| infos[i * 6 + 4] == 0)
            .and_then(offset_of)
            .or_else(|| offset_of(0))?;
        let rule = if version >= b'2' {
            let footer = &data[block_len(&h, time_size)..];
            std::str::from_utf8(footer)
                .ok()
                .and_then(|s| s.trim_matches('\n').lines().next())
                .and_then(parse_posix)
        } else {
            None
        };
        Some(Self {
            transitions,
            initial,
            rule,
        })
    }

    /// A zone by its IANA name ("Europe/Paris") from the system's zone files.
    pub fn named(name: &str) -> Option<Self> {
        let name = name.trim().trim_matches('"').trim_start_matches('/');
        if name.is_empty()
            || name.contains("..")
            || !name
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || "/_-+".contains(c))
        {
            return None;
        }
        if name.eq_ignore_ascii_case("UTC") || name.eq_ignore_ascii_case("Etc/UTC") {
            return Some(Self::utc());
        }
        let bytes = std::fs::read(Path::new("/usr/share/zoneinfo").join(name)).ok()?;
        Self::from_tzif(&bytes)
    }

    /// The system's own zone (`/etc/localtime`), or UTC if it cannot be read.
    pub fn local() -> Self {
        std::fs::read("/etc/localtime")
            .ok()
            .and_then(|b| Self::from_tzif(&b))
            .unwrap_or_default()
    }

    /// The offset (seconds east of UTC) in effect at an instant.
    pub fn offset_at(&self, utc: i64) -> i64 {
        match self.transitions.iter().rposition(|(at, _)| *at <= utc) {
            None => {
                // Before the table (or no table at all).
                if self.transitions.is_empty()
                    && let Some(rule) = &self.rule
                {
                    return rule.offset_at(utc);
                }
                self.initial
            }
            Some(i) if i + 1 == self.transitions.len() => match &self.rule {
                Some(rule) => rule.offset_at(utc),
                None => self.transitions[i].1,
            },
            Some(i) => self.transitions[i].1,
        }
    }

    /// The instant of a wall-clock time in this zone. In the hour skipped when the
    /// clocks go forward, the time is taken as in the offset before the change; in
    /// the hour repeated when they go back, the first of the two.
    pub fn to_utc(&self, local: Civil) -> i64 {
        let wall = local.as_seconds();
        // Offsets a day either side cover any single change.
        let before = self.offset_at(wall - 86400);
        let after = self.offset_at(wall + 86400);
        let fits = |offset: i64| self.offset_at(wall - offset) == offset;
        match (fits(before), fits(after)) {
            (true, true) => (wall - before).min(wall - after),
            (true, false) => wall - before,
            (false, true) => wall - after,
            // The skipped hour.
            (false, false) => wall - before,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn day_numbers_and_weekdays() {
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(civil_from_days(days_from_civil(2026, 12, 7)), (2026, 12, 7));
        assert_eq!(weekday(days_from_civil(2026, 12, 7)), 0, "a Monday");
        assert_eq!(days_in_month(2028, 2), 29);
        assert_eq!(days_in_month(2100, 2), 28);
        let t = Civil {
            year: 2026,
            month: 3,
            day: 29,
            hour: 1,
            minute: 30,
            second: 5,
        };
        assert_eq!(Civil::from_seconds(t.as_seconds()), t);
    }

    #[test]
    fn posix_rules_give_summer_time() {
        let paris = parse_posix("CET-1CEST,M3.5.0,M10.5.0/3").unwrap();
        assert_eq!(paris.std_offset, 3600);
        let winter = Civil::date(2040, 1, 15).as_seconds();
        let summer = Civil::date(2040, 7, 15).as_seconds();
        assert_eq!(paris.offset_at(winter), 3600);
        assert_eq!(paris.offset_at(summer), 7200);
        // 2040: summer time starts Sunday 25 March at 01:00 UTC.
        let change = Civil {
            year: 2040,
            month: 3,
            day: 25,
            hour: 1,
            minute: 0,
            second: 0,
        }
        .as_seconds();
        assert_eq!(paris.offset_at(change - 1), 3600);
        assert_eq!(paris.offset_at(change), 7200);
        let sydney = parse_posix("AEST-10AEDT,M10.1.0,M4.1.0/3").unwrap();
        assert_eq!(
            sydney.offset_at(winter),
            11 * 3600,
            "January is summer there"
        );
        assert_eq!(sydney.offset_at(summer), 10 * 3600);
        assert_eq!(
            parse_posix("<+0530>-5:30").unwrap().std_offset,
            5 * 3600 + 1800
        );
        assert_eq!(parse_posix("EST5").unwrap().std_offset, -5 * 3600);
    }

    #[test]
    fn system_zone_files_are_read_when_present() {
        // Skipped quietly on a system without zone files.
        let Some(london) = Zone::named("Europe/London") else {
            return;
        };
        let july = Civil {
            year: 2026,
            month: 7,
            day: 1,
            hour: 9,
            minute: 0,
            second: 0,
        };
        assert_eq!(london.to_utc(july), july.as_seconds() - 3600);
        let january = Civil { month: 1, ..july };
        assert_eq!(london.to_utc(january), january.as_seconds());
        // Far past the table: the closing rule.
        let later = Civil { year: 2090, ..july };
        assert_eq!(london.to_utc(later), later.as_seconds() - 3600);
        if let Some(new_york) = Zone::named("America/New_York") {
            assert_eq!(new_york.to_utc(january), january.as_seconds() + 5 * 3600);
        }
        assert!(Zone::named("../../etc/passwd").is_none());
        assert!(Zone::named("W. Europe Standard Time").is_none());
    }
}
