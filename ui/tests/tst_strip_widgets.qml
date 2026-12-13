import QtQuick
import QtTest
import ".."

// The bottom strip's widgets: the Pomodoro focus timer (phases, keeping real
// time through sleep and restarts, saving through the service, telling the user when
// a phase ends) and the now-playing widget, against a pretend service, clock and
// media player.
TestCase {
    id: test
    name: "StripWidgets"
    width: 900; height: 400
    visible: true
    when: windowShown

    readonly property real minute: 60000
    property real fakeNow: 1000000000000

    // A pretend service keeping widget states like `widgets.json`.
    QtObject {
        id: service
        property bool ready: true
        property var states: ({})
        property int saves: 0
        function request(method, p, callback) {
            if (method === "widget_state") callback({ ok: true, result: { state: states[p.module] || {} } });
            else if (method === "save_widget_state") {
                const next = Object.assign({}, states);
                next[p.module] = JSON.parse(JSON.stringify(p.state));
                states = next;
                saves += 1;
                callback({ ok: true, result: { saved: true } });
            } else callback({ ok: false, error: "unexpected " + method });
        }
    }
    Component {
        id: timerFactory
        FocusTimer {
            width: 320; height: 120
            placement: ({ x: 0, y: 0, width: 320, height: 120 })
            bridge: service
            moduleId: "timer"
            clock: function() { return test.fakeNow; }
        }
    }
    SignalSpy { id: finishedSpy; signalName: "finished" }

    function init() {
        service.states = {};
        service.saves = 0;
        fakeNow = 1000000000000;
        finishedSpy.clear();
    }
    function makeTimer() {
        const t = createTemporaryObject(timerFactory, test);
        finishedSpy.target = t;
        tryVerify(() => t.loaded);
        return t;
    }

    function test_starts_as_a_fresh_25_minute_focus_session() {
        const t = makeTimer();
        compare(t.phase, "focus");
        compare(t.running, false);
        compare(t.timeText, "25:00");
        compare(findChild(t, "timerPhase").text, "Focus");
        compare(findChild(t, "timerReset").enabled, false);       // nothing to reset yet
    }

    function test_the_digits_never_cover_the_buttons() {
        const t = makeTimer();
        for (const size of [[320, 120], [284, 140], [500, 180], [200, 80]]) {
            t.width = size[0]; t.height = size[1];
            wait(0);
            const time = findChild(t, "timerTime"), start = findChild(t, "timerStart"), skip = findChild(t, "timerSkip");
            const timeBottom = time.mapToItem(t, 0, time.height).y, startTop = start.mapToItem(t, 0, 0).y;
            verify(timeBottom <= startTop + 0.5, size + ": digits end at " + timeBottom + ", buttons start at " + startTop);
            verify(skip.mapToItem(t, skip.width, 0).x <= t.width + 0.5, size + ": buttons off the card");
            // The digits use the card's width: larger than the buttons' text.
            if (size[1] >= 100) verify(time.contentHeight > 24, size + ": digits " + time.contentHeight);
        }
    }

    function test_start_pause_and_reset_follow_the_clock() {
        const t = makeTimer();
        mouseClick(findChild(t, "timerStart"));
        verify(t.running);
        fakeNow += 10 * minute + 30000;
        t.check();
        compare(t.timeText, "14:30");
        mouseClick(findChild(t, "timerStart"));                   // pause
        compare(t.running, false);
        fakeNow += 60 * minute;                                   // paused time does not count
        t.check();
        compare(t.timeText, "14:30");
        verify(findChild(t, "timerReset").enabled);
        mouseClick(findChild(t, "timerReset"));
        compare(t.timeText, "25:00");
        compare(finishedSpy.count, 0);
    }

    function test_a_finished_focus_session_says_so_and_the_break_waits_for_start() {
        const t = makeTimer();
        t.start();
        fakeNow += 25 * minute;
        t.check();
        compare(finishedSpy.count, 1);
        compare(finishedSpy.signalArguments[0][0], "Focus session done");
        compare(t.phase, "short_break");
        compare(t.running, false);
        compare(t.timeText, "5:00");
        compare(t.focusDone, 1);
        t.start();
        fakeNow += 5 * minute;
        t.check();
        compare(finishedSpy.signalArguments[1][0], "Break over");
        compare(t.phase, "focus");
    }

    function test_every_fourth_break_is_long_and_skipping_does_not_count() {
        const t = makeTimer();
        t.skip();                                                 // skipped focus: not counted
        compare(t.phase, "short_break");
        compare(t.focusDone, 0);
        t.skip();
        for (let i = 0; i < 4; ++i) {
            compare(t.phase, "focus");
            t.start(); fakeNow += 25 * minute; t.check();
            compare(t.phase, i === 3 ? "long_break" : "short_break", "round " + i);
            if (i < 3) t.skip();
        }
        compare(t.timeText, "15:00");
        compare(t.focusDone, 4);
        compare(finishedSpy.count, 4);
    }

    function test_real_time_passes_during_sleep_and_restarts() {
        let t = makeTimer();
        t.start();
        fakeNow += 3 * minute;
        t.check();
        // Puck restarts: the new timer reads the saved state and carries on.
        verify(service.states.timer.running);
        t.destroy();
        wait(0);
        fakeNow += 2 * minute;
        t = makeTimer();
        verify(t.running);
        compare(t.timeText, "20:00");
        // The laptop sleeps past the end: reported as soon as the timer looks again.
        fakeNow += 40 * minute;
        t.check();
        compare(finishedSpy.count, 1);
        compare(t.phase, "short_break");
        // A phase that ended while Puck was not running is reported once on start.
        t.start();
        t.destroy();
        wait(0);
        fakeNow += 30 * minute;
        finishedSpy.clear();
        t = makeTimer();
        compare(finishedSpy.count, 1);
        compare(finishedSpy.signalArguments[0][0], "Break over");
        compare(t.phase, "focus");
        compare(t.running, false);
    }

    function test_a_broken_saved_state_starts_fresh() {
        service.states = { timer: { version: 1, phase: "nap", running: true, ends_at: "soon" } };
        const t = makeTimer();
        compare(t.phase, "focus");
        compare(t.running, false);
        compare(t.timeText, "25:00");
    }

    // --- Now playing --------------------------------------------------------------
    QtObject {
        id: player
        property bool available: true
        property string title: "Synthetic Song"
        property string artist: "Test Band"
        property string identity: "Fake Player"
        property string artUrl: ""
        property bool playing: false
        property bool canToggle: true
        property bool canNext: true
        property bool canPrevious: false
        property var ran: []
        function toggle() { ran = ran.concat(["toggle"]); playing = !playing; }
        function next() { ran = ran.concat(["next"]); }
        function previous() { ran = ran.concat(["previous"]); }
    }
    Component {
        id: mediaFactory
        NowPlaying { width: 360; height: 120; placement: ({ x: 0, y: 0, width: 360, height: 120 }) }
    }

    function test_now_playing_shows_the_track_and_controls_it() {
        player.ran = [];
        player.playing = false;
        const w = createTemporaryObject(mediaFactory, test, { media: player });
        compare(findChild(w, "mediaTitle").text, "Synthetic Song");
        compare(findChild(w, "mediaArtist").text, "Test Band");
        compare(findChild(w, "mediaPlayPause").Accessible.name, "Play");
        compare(findChild(w, "mediaPrevious").enabled, false);
        mouseClick(findChild(w, "mediaPlayPause"));
        mouseClick(findChild(w, "mediaNext"));
        compare(player.ran, ["toggle", "next"]);
        compare(findChild(w, "mediaPlayPause").Accessible.name, "Pause");
        verify(findChild(w, "tileCard"));
    }

    // No album art; title and artist centred; the waveform's bars follow the
    // spectrum only while something plays.
    function test_now_playing_layout_and_waveform() {
        player.playing = true;
        const fake = { bars: [] };
        const w = createTemporaryObject(mediaFactory, test, { media: player, spectrum: fake });
        compare(findChild(w, "mediaArt"), null);
        compare(findChild(w, "mediaTitle").horizontalAlignment, Text.AlignHCenter);
        const wave = findChild(w, "mediaWaveform");
        verify(wave.visible);
        // Drawn as Noctalia's bar visualiser. 16 bands mirrored into 32 bars, the
        // lowest pitch in the middle; square; bar and gap 2 : 1; centred on the line.
        const values = [0.9];
        for (let i = 1; i < 16; ++i) values.push(0);
        w.spectrum = { bars: values, count: 16, mirrored: true, centered: true, color1: "primary", color2: "tertiary" };
        let bars = findAllBars(wave);
        compare(bars.length, 32);
        bars.sort((a, b) => a.x - b.x);
        tryVerify(() => bars[15].height >= Math.floor(wave.height * 0.9) - 1, 1000, "the lowest band, left of the middle");
        verify(bars[16].height >= Math.floor(wave.height * 0.9) - 1, "and its mirror, right of the middle");
        verify(bars[0].height <= 2 && bars[31].height <= 2, "the highest at the edges, flat");
        compare(bars[0].radius, 0);
        const gap = bars[1].x - (bars[0].x + bars[0].width);
        compare(gap, Math.max(1, Math.floor(bars[0].width * 0.5)));
        verify(Math.abs((bars[15].y + bars[15].height / 2) - wave.height / 2) <= 1, "centred on the line");
        const left = bars[0].x, right = wave.width - (bars[31].x + bars[31].width);
        verify(Math.abs(left - right) <= 1.5, "the row is centred: " + left + " vs " + right);
        // Coloured along the row, from color_1 to color_2.
        compare(String(bars[0].color), String(w.theme.primary));
        compare(String(bars[31].color), String(w.theme.tertiary));
        // Not mirrored: 16 bars, the lowest pitch on the left.
        w.spectrum = { bars: values, count: 16, mirrored: false, centered: true, color1: "primary", color2: "primary" };
        bars = findAllBars(wave).sort((a, b) => a.x - b.x);
        compare(bars.length, 16);
        verify(bars[0].height > wave.height * 0.8);
        // Paused: flat.
        w.spectrum = { bars: values, count: 16, mirrored: true, centered: true, color1: "primary", color2: "primary" };
        player.playing = false;
        tryVerify(() => findAllBars(wave).every(b => b.height <= 2), 1000, "flat while paused");
        const play = findChild(w, "mediaPlayPause");
        const prev = findChild(w, "mediaPrevious");
        verify(play.width > prev.width, "play-pause is the big button");
    }
    function findAllBars(item) {
        let found = [];
        for (let i = 0; i < item.children.length; ++i) {
            const c = item.children[i];
            if (c.objectName === "mediaBar") found.push(c);
            found = found.concat(findAllBars(c));
        }
        return found;
    }

    function test_now_playing_without_a_player() {
        const w = createTemporaryObject(mediaFactory, test, { media: null });
        compare(findChild(w, "mediaTitle").text, "Nothing playing");
        compare(findChild(w, "mediaPlayPause").visible, false);
        compare(w.Accessible.name, "Nothing playing");
    }
}
