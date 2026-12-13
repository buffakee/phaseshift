import QtQuick
import Quickshell
import Quickshell.Services.Mpris

// The live state and actions behind the now-playing widget, from any media
// player that speaks MPRIS (Spotify, browsers, mpv, …) through Quickshell's Mpris
// service. NowPlaying.qml only reads these properties and calls these functions, so
// its tests use a pretend object with the same names.
//
// Which player: one that is playing; else the one that played last; else the first.
//
// PUCK_SYSTEM_DRY_RUN=1 (the automated host check) records actions in `ran` instead.
Item {
    id: controls
    readonly property bool dryRun: Quickshell.env("PUCK_SYSTEM_DRY_RUN") === "1"
    property var ran: []

    readonly property var players: Mpris.players.values || []
    property string lastPlaying: ""
    readonly property var player: {
        const list = players;
        const playing = list.find(p => p.isPlaying);
        if (playing) return playing;
        return list.find(p => p.dbusName === lastPlaying) || (list.length > 0 ? list[0] : null);
    }
    onPlayerChanged: if (player && player.isPlaying) lastPlaying = player.dbusName

    readonly property bool available: !!player
    readonly property string title: player ? player.trackTitle : ""
    readonly property string artist: player ? player.trackArtist : ""
    readonly property string identity: player ? player.identity : ""
    readonly property string artUrl: player ? player.trackArtUrl : ""
    readonly property bool playing: !!player && player.isPlaying
    readonly property bool canToggle: !!player && player.canTogglePlaying
    readonly property bool canNext: !!player && player.canGoNext
    readonly property bool canPrevious: !!player && player.canGoPrevious

    function record(what) {
        if (!dryRun) return false;
        ran = ran.concat([what]);
        return true;
    }
    function toggle() { if (!record("media toggle") && player) player.togglePlaying(); }
    function next() { if (!record("media next") && player) player.next(); }
    function previous() { if (!record("media previous") && player) player.previous(); }
}
