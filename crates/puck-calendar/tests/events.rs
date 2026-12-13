//! Upcoming events from synthetic calendar files (no real calendar is read).
use puck_calendar::{
    Config, Source, address_hint, fetch, normalise,
    time::{Civil, Zone, parse_posix},
    upcoming,
};

/// The desktop's zone in these tests: London's rule, without needing zone files.
fn london() -> Zone {
    Zone::from_rule(parse_posix("GMT0BST,M3.5.0/1,M10.5.0").unwrap())
}
fn utc(y: i64, mo: u32, d: u32, h: u32, mi: u32) -> i64 {
    Civil {
        year: y,
        month: mo,
        day: d,
        hour: h,
        minute: mi,
        second: 0,
    }
    .as_seconds()
}

const CALENDAR: &str = "BEGIN:VCALENDAR\r
VERSION:2.0\r
BEGIN:VTIMEZONE\r
TZID:W. Europe Standard Time\r
BEGIN:STANDARD\r
DTSTART:16010101T030000\r
TZOFFSETFROM:+0200\r
TZOFFSETTO:+0100\r
RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10\r
END:STANDARD\r
BEGIN:DAYLIGHT\r
DTSTART:16010101T020000\r
TZOFFSETFROM:+0100\r
TZOFFSETTO:+0200\r
RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=3\r
END:DAYLIGHT\r
END:VTIMEZONE\r
BEGIN:VEVENT\r
UID:standup\r
SUMMARY:Stand-up\r
DTSTART;TZID=W. Europe Standard Time:20261130T093000\r
DTEND;TZID=W. Europe Standard Time:20261130T094500\r
RRULE:FREQ=WEEKLY;BYDAY=MO,WE\r
EXDATE;TZID=W. Europe Standard Time:20261209T093000\r
END:VEVENT\r
BEGIN:VEVENT\r
UID:standup\r
RECURRENCE-ID;TZID=W. Europe Standard Time:20261214T093000\r
SUMMARY:Stand-up (moved)\r
DTSTART;TZID=W. Europe Standard Time:20261214T110000\r
DTEND;TZID=W. Europe Standard Time:20261214T111500\r
END:VEVENT\r
BEGIN:VEVENT\r
UID:holiday\r
SUMMARY:Day off\\, finally\r
LOCATION:Home\r
DTSTART;VALUE=DATE:20261211\r
DTEND;VALUE=DATE:20261212\r
END:VEVENT\r
BEGIN:VEVENT\r
UID:call\r
SUMMARY:Call with New York\r
DTSTART;TZID=America/New_York:20261208T120000\r
DURATION:PT30M\r
END:VEVENT\r
BEGIN:VEVENT\r
UID:gone\r
SUMMARY:Cancelled thing\r
STATUS:CANCELLED\r
DTSTART:20261208T100000Z\r
END:VEVENT\r
BEGIN:VEVENT\r
UID:past\r
SUMMARY:Long ago\r
DTSTART:20200101T100000Z\r
END:VEVENT\r
END:VCALENDAR\r
";

#[test]
fn the_next_week_of_a_typical_calendar() {
    let from = utc(2026, 12, 7, 0, 0);
    let to = utc(2026, 12, 15, 0, 0);
    let events = upcoming(CALENDAR, "Work", from, to, &london());
    let summary: Vec<(String, i64)> = events.iter().map(|e| (e.title.clone(), e.start)).collect();
    // Stand-up 09:30 Central European time = 08:30 UTC in December.
    let mut expected = vec![
        ("Stand-up".to_string(), utc(2026, 12, 7, 8, 30)),
        // 9 December is excluded.
        ("Day off, finally".to_string(), utc(2026, 12, 11, 0, 0)),
        // 14 December moved to 11:00.
        ("Stand-up (moved)".to_string(), utc(2026, 12, 14, 10, 0)),
    ];
    if Zone::named("America/New_York").is_some() {
        expected.insert(
            1,
            ("Call with New York".to_string(), utc(2026, 12, 8, 17, 0)),
        );
    }
    assert_eq!(summary, expected);
    let off = events
        .iter()
        .find(|e| e.title.starts_with("Day off"))
        .unwrap();
    assert!(off.all_day);
    assert_eq!(off.location, "Home");
    assert_eq!(off.end - off.start, 86400);
    assert!(events.iter().all(|e| e.calendar == "Work"));
}

#[test]
fn summer_time_in_a_described_zone_and_an_event_in_progress() {
    // In July, 09:30 Central European Summer Time is 07:30 UTC.
    let from = utc(2027, 7, 5, 7, 40); // during the stand-up
    let events = upcoming(CALENDAR, "Work", from, from + 3600, &london());
    assert_eq!(events.len(), 1);
    assert_eq!(events[0].start, utc(2027, 7, 5, 7, 30));
}

#[test]
fn addresses_are_checked_and_shown_without_their_secret() {
    assert_eq!(
        normalise("webcal://example.com/a.ics").unwrap(),
        "https://example.com/a.ics"
    );
    assert!(normalise("ftp://example.com/x").is_err());
    assert!(normalise("relative.ics").is_err());
    assert_eq!(
        address_hint("https://calendar.google.com/calendar/ical/secret/basic.ics"),
        "calendar.google.com"
    );
    assert_eq!(address_hint("/home/x/my.ics"), "my.ics");
}

#[test]
fn files_are_read_and_settings_kept_private() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("cal.ics");
    std::fs::write(&file, CALENDAR).unwrap();
    assert!(
        fetch(&file.display().to_string())
            .unwrap()
            .contains("Stand-up")
    );
    std::fs::write(&file, "not a calendar").unwrap();
    assert!(fetch(&file.display().to_string()).is_err());
    let settings = dir.path().join("puck/calendars.json");
    assert_eq!(Config::load(&settings).unwrap(), Config::default());
    let config = Config {
        calendars: vec![Source {
            name: "Personal".into(),
            address: "https://x/y.ics".into(),
        }],
    };
    config.save(&settings).unwrap();
    assert_eq!(Config::load(&settings).unwrap(), config);
    let mode = std::fs::metadata(&settings).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode, 0o600);
    std::fs::write(&settings, "{broken").unwrap();
    assert!(Config::load(&settings).is_err());
}
