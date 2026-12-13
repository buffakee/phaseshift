//! What Puck's URL bar does with what was typed: a web address as it is, something
//! that looks like a site name with `https://` in front, anything else as a search.

/// The search used for typed text that is not an address (default in this
/// build: DuckDuckGo, chosen for its privacy stance; easy to
/// change).
pub const DEFAULT_SEARCH: &str = "https://duckduckgo.com/?q=";

/// The address to open for `typed`, or `None` when nothing was typed.
///
/// - `http://`, `https://`, `file://` and `about:` addresses are used as typed.
/// - A single word with a dot in its first part (`example.org`, `en.wikipedia.org/wiki/Puck`)
///   gets `https://`; `localhost` and numeric addresses get `http://`.
/// - Anything else (several words, other schemes such as `javascript:`) is searched for.
pub fn address_for(typed: &str, search: &str) -> Option<String> {
    let text = typed.trim();
    if text.is_empty() {
        return None;
    }
    let lower = text.to_ascii_lowercase();
    if ["http://", "https://", "file://", "about:"]
        .iter()
        .any(|scheme| lower.starts_with(scheme))
    {
        return Some(text.to_string());
    }
    if !text.chars().any(char::is_whitespace) && !lower.contains(':')
        || looks_like_host_port(&lower)
    {
        let host = lower.split(['/', '?', '#']).next().unwrap_or("");
        let name = host.split(':').next().unwrap_or("");
        let local = name == "localhost" || is_ipv4(name);
        let dotted = name.contains('.') && !name.starts_with('.') && !name.ends_with('.');
        if local {
            return Some(format!("http://{text}"));
        }
        if dotted {
            return Some(format!("https://{text}"));
        }
    }
    Some(format!("{search}{}", encode(text)))
}

/// `localhost:8080/...` or `example.org:8443`: a host with a port number.
fn looks_like_host_port(lower: &str) -> bool {
    let host = lower.split(['/', '?', '#']).next().unwrap_or("");
    match host.split_once(':') {
        Some((name, port)) => {
            !name.is_empty()
                && !port.is_empty()
                && port.chars().all(|c| c.is_ascii_digit())
                && !lower.chars().any(char::is_whitespace)
        }
        None => false,
    }
}

fn is_ipv4(name: &str) -> bool {
    let parts: Vec<_> = name.split('.').collect();
    parts.len() == 4 && parts.iter().all(|p| p.parse::<u8>().is_ok())
}

/// Percent-encoding for a search query: letters, digits and `-._~` stay as they are.
fn encode(text: &str) -> String {
    let mut out = String::new();
    for byte in text.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                out.push(byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn go(typed: &str) -> Option<String> {
        address_for(typed, "S?q=")
    }

    #[test]
    fn addresses_site_names_and_searches() {
        assert_eq!(go("  "), None);
        assert_eq!(
            go("https://example.org/a?b"),
            Some("https://example.org/a?b".into())
        );
        assert_eq!(go("HTTP://Example.org"), Some("HTTP://Example.org".into()));
        assert_eq!(go("about:blank"), Some("about:blank".into()));
        assert_eq!(go("example.org"), Some("https://example.org".into()));
        assert_eq!(
            go("en.wikipedia.org/wiki/Puck"),
            Some("https://en.wikipedia.org/wiki/Puck".into())
        );
        assert_eq!(
            go("localhost:8080/x"),
            Some("http://localhost:8080/x".into())
        );
        assert_eq!(go("127.0.0.1"), Some("http://127.0.0.1".into()));
        assert_eq!(
            go("example.org:8443"),
            Some("https://example.org:8443".into())
        );
        assert_eq!(go("puck dota"), Some("S?q=puck%20dota".into()));
        assert_eq!(go("weather"), Some("S?q=weather".into()));
        assert_eq!(go("1+1=2"), Some("S?q=1%2B1%3D2".into()));
        assert_eq!(
            go("javascript:alert(1)"),
            Some("S?q=javascript%3Aalert%281%29".into())
        );
        assert_eq!(go(".hidden"), Some("S?q=.hidden".into()));
        assert_eq!(go("café"), Some("S?q=caf%C3%A9".into()));
    }
}
