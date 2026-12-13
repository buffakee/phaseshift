import QtQuick
import Quickshell
import Quickshell.Io

// Small site icons for links in the clipboard (only the site icon is fetched).
// For a link's site, Puck downloads that site's own icon (`/favicon.ico`)
// once, with `curl`, and keeps it in ~/.cache/puck/site-icons/; copying another link
// from the same site uses the saved one and contacts nothing. Only the site's name is
// sent (the address it asks for is https://SITE/favicon.ico, never the link copied),
// without cookies. Local addresses (localhost, numbers) are never fetched. Until an
// icon is there, or when a site has none, the row shows a plain link icon.
// Off with PUCK_SITE_ICONS=0, and in the automated checks (PUCK_SYSTEM_DRY_RUN=1).
Item {
    id: icons
    readonly property bool enabled: Quickshell.env("PUCK_SITE_ICONS") !== "0"
        && Quickshell.env("PUCK_SYSTEM_DRY_RUN") !== "1"
    readonly property string folder: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache"))
        + "/puck/site-icons"
    // host → "file://…" once its icon is saved; changes as icons arrive.
    property var ready: ({})
    property var asked: ({})

    // The site part of a link ("www.example.org"), or "" for anything else.
    function hostOf(address) {
        const m = /^https?:\/\/([^\/?#:@\s]+)/i.exec(String(address || "").trim());
        if (!m) return "";
        const host = m[1].toLowerCase();
        if (host === "localhost" || /^[0-9.]+$/.test(host) || host.indexOf(".") < 0) return "";
        return host;
    }
    // The saved icon for a link, as a file address, or "" (and fetch it once).
    function iconFor(address) {
        const host = hostOf(address);
        if (!enabled || host === "") return "";
        if (ready[host]) return ready[host];
        if (!asked[host]) {
            const next = Object.assign({}, asked);
            next[host] = true;
            asked = next;
            const file = folder + "/" + host + ".ico";
            fetcher.createObject(icons, { host: host, file: file }).running = true;
        }
        return "";
    }
    Component {
        id: fetcher
        Process {
            property string host
            property string file
            // Present already, or fetched now (at most 200 KB, 6 seconds, redirects
            // followed, an empty answer refused).
            command: ["sh", "-c",
                "[ -s \"$2\" ] && exit 0; mkdir -p \"$1\" && curl -sfL --proto '=https,http' --max-time 6 "
                + "--max-filesize 200000 -o \"$2.part\" \"https://$3/favicon.ico\" && [ -s \"$2.part\" ] "
                + "&& mv \"$2.part\" \"$2\" || { rm -f \"$2.part\"; exit 1; }",
                "sh", icons.folder, file, host]
            onExited: code => {
                if (code === 0) {
                    const next = Object.assign({}, icons.ready);
                    next[host] = "file://" + file;
                    icons.ready = next;
                }
                destroy();
            }
        }
    }
}
