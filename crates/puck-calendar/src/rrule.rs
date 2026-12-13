//! Repeating events (RFC 5545 `RRULE`): the wall-clock starts of every occurrence.
//!
//! Supported: `FREQ` DAILY, WEEKLY, MONTHLY, YEARLY; `INTERVAL`, `COUNT`, `UNTIL`;
//! `BYDAY` (with positions such as `2TU` or `-1FR` for monthly and yearly rules),
//! `BYMONTHDAY` (negative counts from the month's end), `BYMONTH` and `BYSETPOS`.
//! Weeks start on Monday (`WKST` is not read). Hourly and finer rules, `BYYEARDAY`,
//! `BYWEEKNO`, `BYHOUR` and the like are not supported: such an event shows its
//! first occurrence only (the caller is told, see [`expand`]).
use crate::time::{Civil, civil_from_days, days_from_civil, days_in_month, weekday};

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Rule {
    pub freq: Freq,
    pub interval: u32,
    pub count: Option<u32>,
    /// The raw `UNTIL` value; the caller turns it into an instant.
    pub until: Option<String>,
    /// (position, weekday 0 Monday…6 Sunday); position 0 means every such day.
    pub by_day: Vec<(i32, u32)>,
    pub by_month_day: Vec<i32>,
    pub by_month: Vec<u32>,
    pub by_set_pos: Vec<i32>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Freq {
    Daily,
    Weekly,
    Monthly,
    #[default]
    Yearly,
}

fn weekday_of(code: &str) -> Option<u32> {
    Some(match code {
        "MO" => 0,
        "TU" => 1,
        "WE" => 2,
        "TH" => 3,
        "FR" => 4,
        "SA" => 5,
        "SU" => 6,
        _ => return None,
    })
}

/// Reads an `RRULE` value. None for rules Puck cannot follow.
pub fn parse(value: &str) -> Option<Rule> {
    let mut rule = Rule {
        interval: 1,
        ..Default::default()
    };
    let mut freq = None;
    for part in value.trim().split(';').filter(|p| !p.is_empty()) {
        let (key, val) = part.split_once('=')?;
        let list = || val.split(',').map(str::trim);
        match key.trim().to_ascii_uppercase().as_str() {
            "FREQ" => {
                freq = Some(match val.trim().to_ascii_uppercase().as_str() {
                    "DAILY" => Freq::Daily,
                    "WEEKLY" => Freq::Weekly,
                    "MONTHLY" => Freq::Monthly,
                    "YEARLY" => Freq::Yearly,
                    _ => return None,
                })
            }
            "INTERVAL" => rule.interval = val.trim().parse().ok().filter(|n| *n > 0)?,
            "COUNT" => rule.count = Some(val.trim().parse().ok()?),
            "UNTIL" => rule.until = Some(val.trim().to_string()),
            "BYDAY" => {
                for item in list() {
                    let item = item.to_ascii_uppercase();
                    let split = item.len().checked_sub(2)?;
                    let day = weekday_of(&item[split..])?;
                    let position = if split == 0 {
                        0
                    } else {
                        item[..split].trim_start_matches('+').parse().ok()?
                    };
                    rule.by_day.push((position, day));
                }
            }
            "BYMONTHDAY" => {
                for item in list() {
                    rule.by_month_day.push(item.parse().ok()?);
                }
            }
            "BYMONTH" => {
                for item in list() {
                    rule.by_month
                        .push(item.parse().ok().filter(|m| (1..=12).contains(m))?);
                }
            }
            "BYSETPOS" => {
                for item in list() {
                    rule.by_set_pos.push(item.parse().ok()?);
                }
            }
            "WKST" => {}
            // Anything else changes which days match: not followed.
            _ => return None,
        }
    }
    rule.freq = freq?;
    Some(rule)
}

/// Days of a month that match the rule's BYMONTHDAY / BYDAY (day numbers from 1970).
fn days_in_month_matching(rule: &Rule, year: i64, month: u32, start_day: u32) -> Vec<i64> {
    let length = days_in_month(year, month);
    let first = days_from_civil(year, month, 1);
    let mut days: Vec<i64> = Vec::new();
    if !rule.by_month_day.is_empty() {
        for &d in &rule.by_month_day {
            let day = if d > 0 { d } else { length as i32 + d + 1 };
            if day >= 1 && day <= length as i32 {
                days.push(first + day as i64 - 1);
            }
        }
        if !rule.by_day.is_empty() {
            days.retain(|&d| rule.by_day.iter().any(|&(_, wd)| weekday(d) == wd));
        }
    } else if !rule.by_day.is_empty() {
        for &(position, wd) in &rule.by_day {
            let matching: Vec<i64> = (0..length as i64)
                .map(|i| first + i)
                .filter(|&d| weekday(d) == wd)
                .collect();
            match position {
                0 => days.extend(matching),
                p if p > 0 => days.extend(matching.get(p as usize - 1)),
                p => days.extend(
                    matching
                        .len()
                        .checked_sub((-p) as usize)
                        .and_then(|i| matching.get(i)),
                ),
            }
        }
    } else if start_day <= length {
        days.push(first + start_day as i64 - 1);
    }
    days.sort_unstable();
    days.dedup();
    days
}

fn apply_set_pos(rule: &Rule, days: Vec<i64>) -> Vec<i64> {
    if rule.by_set_pos.is_empty() {
        return days;
    }
    let mut out: Vec<i64> = rule
        .by_set_pos
        .iter()
        .filter_map(|&p| {
            if p > 0 {
                days.get(p as usize - 1).copied()
            } else {
                days.len()
                    .checked_sub((-p) as usize)
                    .and_then(|i| days.get(i).copied())
            }
        })
        .collect();
    out.sort_unstable();
    out.dedup();
    out
}

/// The wall-clock starts of the occurrences (the first is `start` itself) from
/// `from_wall` up to `until_wall` (both inclusive), at most `limit` of them. Earlier
/// occurrences are still counted for `COUNT`. `ends` says when the rule's own `UNTIL`
/// has passed for a wall-clock time (the caller knows the zone).
pub fn expand(
    rule: &Rule,
    start: Civil,
    from_wall: Civil,
    until_wall: Civil,
    limit: usize,
    ends: &dyn Fn(Civil) -> bool,
) -> Vec<Civil> {
    let mut out = Vec::new();
    if start >= from_wall && start <= until_wall {
        out.push(start);
    }
    let start_day = start.days();
    let horizon = until_wall.days();
    let mut produced: u32 = 1;
    let done = |produced: u32, out: &Vec<Civil>| {
        rule.count.is_some_and(|c| produced >= c) || out.len() >= limit
    };
    if done(produced, &out) {
        return out;
    }
    let interval = rule.interval.max(1) as i64;
    let month_ok =
        |d: i64| rule.by_month.is_empty() || rule.by_month.contains(&civil_from_days(d).1);
    // Periods (days, weeks, months or years) from the start's, `interval` apart.
    for period in 0..50_000i64 {
        let candidates: Vec<i64> = match rule.freq {
            Freq::Daily => {
                let d = start_day + period * interval;
                let mut ok = month_ok(d);
                if !rule.by_month_day.is_empty() {
                    let (y, m, day) = civil_from_days(d);
                    let len = days_in_month(y, m) as i32;
                    ok &= rule
                        .by_month_day
                        .iter()
                        .any(|&x| (if x > 0 { x } else { len + x + 1 }) == day as i32);
                }
                if !rule.by_day.is_empty() {
                    ok &= rule.by_day.iter().any(|&(_, wd)| weekday(d) == wd);
                }
                if ok { vec![d] } else { vec![] }
            }
            Freq::Weekly => {
                let monday = start_day - weekday(start_day) as i64 + period * interval * 7;
                let wanted: Vec<u32> = if rule.by_day.is_empty() {
                    vec![weekday(start_day)]
                } else {
                    rule.by_day.iter().map(|&(_, wd)| wd).collect()
                };
                let mut days: Vec<i64> = (0..7)
                    .map(|i| monday + i)
                    .filter(|&d| wanted.contains(&weekday(d)) && month_ok(d))
                    .collect();
                days.sort_unstable();
                apply_set_pos(rule, days)
            }
            Freq::Monthly => {
                let index = start.year * 12 + start.month as i64 - 1 + period * interval;
                let (year, month) = (index.div_euclid(12), index.rem_euclid(12) as u32 + 1);
                if !rule.by_month.is_empty() && !rule.by_month.contains(&month) {
                    vec![]
                } else {
                    apply_set_pos(rule, days_in_month_matching(rule, year, month, start.day))
                }
            }
            Freq::Yearly => {
                let year = start.year + period * interval;
                let months: Vec<u32> = if rule.by_month.is_empty() {
                    vec![start.month]
                } else {
                    rule.by_month.clone()
                };
                let mut days: Vec<i64> = if rule.by_month.is_empty()
                    && rule.by_month_day.is_empty()
                    && rule.by_day.iter().any(|&(p, _)| p != 0)
                {
                    // "The 20th Monday of the year": positions count through the year.
                    let first = days_from_civil(year, 1, 1);
                    let last = days_from_civil(year, 12, 31);
                    let mut found = vec![];
                    for &(position, wd) in &rule.by_day {
                        let matching: Vec<i64> =
                            (first..=last).filter(|&d| weekday(d) == wd).collect();
                        let pick = if position > 0 {
                            matching.get(position as usize - 1)
                        } else if position < 0 {
                            matching
                                .len()
                                .checked_sub((-position) as usize)
                                .and_then(|i| matching.get(i))
                        } else {
                            None
                        };
                        found.extend(pick.copied());
                    }
                    found
                } else {
                    months
                        .iter()
                        .flat_map(|&m| days_in_month_matching(rule, year, m, start.day))
                        .collect()
                };
                days.sort_unstable();
                days.dedup();
                apply_set_pos(rule, days)
            }
        };
        let mut past_horizon = false;
        for day in candidates {
            if day <= start_day {
                continue;
            }
            if day > horizon {
                past_horizon = true;
                break;
            }
            let occurrence = start.on_day(day);
            if ends(occurrence) {
                return out;
            }
            if occurrence >= from_wall {
                out.push(occurrence);
            }
            produced += 1;
            if done(produced, &out) {
                return out;
            }
        }
        // Periods only move forward, so once one passes the horizon all later do.
        let period_start = match rule.freq {
            Freq::Daily => start_day + period * interval,
            Freq::Weekly => start_day - weekday(start_day) as i64 + period * interval * 7,
            Freq::Monthly => {
                let index = start.year * 12 + start.month as i64 - 1 + period * interval;
                days_from_civil(index.div_euclid(12), index.rem_euclid(12) as u32 + 1, 1)
            }
            Freq::Yearly => days_from_civil(start.year + period * interval, 1, 1),
        };
        if past_horizon || period_start > horizon {
            break;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(y: i64, m: u32, d: u32) -> Civil {
        Civil {
            hour: 9,
            ..Civil::date(y, m, d)
        }
    }
    fn dates(v: &[Civil]) -> Vec<(i64, u32, u32)> {
        v.iter().map(|c| (c.year, c.month, c.day)).collect()
    }
    fn never(_: Civil) -> bool {
        false
    }

    #[test]
    fn weekly_on_chosen_days_with_count() {
        let rule = parse("FREQ=WEEKLY;BYDAY=MO,WE;COUNT=4").unwrap();
        let got = expand(
            &rule,
            at(2026, 12, 7),
            at(2026, 12, 7),
            at(2027, 12, 31),
            100,
            &never,
        );
        assert_eq!(
            dates(&got),
            vec![(2026, 12, 7), (2026, 12, 9), (2026, 12, 14), (2026, 12, 16)]
        );
        assert_eq!(got[1].hour, 9);
    }

    #[test]
    fn every_other_week_until() {
        let rule = parse("FREQ=WEEKLY;INTERVAL=2;UNTIL=20270110T000000Z").unwrap();
        let ends = |c: Civil| c > Civil::date(2027, 1, 10);
        let got = expand(
            &rule,
            at(2026, 12, 3),
            at(2026, 12, 3),
            at(2027, 12, 31),
            100,
            &ends,
        );
        assert_eq!(
            dates(&got),
            vec![(2026, 12, 3), (2026, 12, 17), (2026, 12, 31)]
        );
    }

    #[test]
    fn monthly_by_position_and_month_end() {
        let second_tuesday = parse("FREQ=MONTHLY;BYDAY=2TU").unwrap();
        let got = expand(
            &second_tuesday,
            at(2026, 12, 8),
            at(2026, 12, 8),
            at(2027, 3, 1),
            100,
            &never,
        );
        assert_eq!(
            dates(&got),
            vec![(2026, 12, 8), (2027, 1, 12), (2027, 2, 9)]
        );
        let last_day = parse("FREQ=MONTHLY;BYMONTHDAY=-1").unwrap();
        let got = expand(
            &last_day,
            at(2027, 1, 31),
            at(2027, 1, 31),
            at(2027, 4, 1),
            100,
            &never,
        );
        assert_eq!(
            dates(&got),
            vec![(2027, 1, 31), (2027, 2, 28), (2027, 3, 31)]
        );
        // The 31st skips months without one.
        let plain = parse("FREQ=MONTHLY").unwrap();
        let got = expand(
            &plain,
            at(2027, 1, 31),
            at(2027, 1, 31),
            at(2027, 6, 1),
            100,
            &never,
        );
        assert_eq!(
            dates(&got),
            vec![(2027, 1, 31), (2027, 3, 31), (2027, 5, 31)]
        );
        let last_workday = parse("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1").unwrap();
        let got = expand(
            &last_workday,
            at(2026, 12, 31),
            at(2026, 12, 31),
            at(2027, 2, 1),
            100,
            &never,
        );
        assert_eq!(dates(&got), vec![(2026, 12, 31), (2027, 1, 29)]);
    }

    #[test]
    fn yearly_birthdays_and_daily_limits() {
        let yearly = parse("FREQ=YEARLY").unwrap();
        let got = expand(
            &yearly,
            at(2020, 2, 29),
            at(2020, 2, 29),
            at(2028, 12, 31),
            100,
            &never,
        );
        assert_eq!(
            dates(&got),
            vec![(2020, 2, 29), (2024, 2, 29), (2028, 2, 29)]
        );
        let thanksgiving = parse("FREQ=YEARLY;BYMONTH=11;BYDAY=4TH").unwrap();
        let got = expand(
            &thanksgiving,
            at(2026, 11, 26),
            at(2026, 11, 26),
            at(2027, 12, 31),
            100,
            &never,
        );
        assert_eq!(dates(&got), vec![(2026, 11, 26), (2027, 11, 25)]);
        let daily = parse("FREQ=DAILY;BYDAY=SA,SU").unwrap();
        let got = expand(
            &daily,
            at(2026, 12, 5),
            at(2026, 12, 5),
            at(2026, 12, 14),
            100,
            &never,
        );
        assert_eq!(
            dates(&got),
            vec![(2026, 12, 5), (2026, 12, 6), (2026, 12, 12), (2026, 12, 13)]
        );
        let long = parse("FREQ=DAILY").unwrap();
        assert_eq!(
            expand(
                &long,
                at(2000, 1, 1),
                at(2000, 1, 1),
                at(2030, 1, 1),
                10,
                &never
            )
            .len(),
            10
        );
        // Counting starts at the first occurrence, before the window.
        let counted = parse("FREQ=DAILY;COUNT=5").unwrap();
        let got = expand(
            &counted,
            at(2026, 12, 1),
            at(2026, 12, 4),
            at(2027, 1, 1),
            100,
            &never,
        );
        assert_eq!(dates(&got), vec![(2026, 12, 4), (2026, 12, 5)]);
        assert!(parse("FREQ=HOURLY").is_none());
        assert!(parse("FREQ=DAILY;BYHOUR=9").is_none());
    }
}
