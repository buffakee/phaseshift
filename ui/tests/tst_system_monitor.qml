import QtQuick
import QtTest
import ".."
import "../SystemStats.js" as Stats

// The System monitor: reading the kernel's numbers from made-up text, and the
// tile drawing them, against a pretend `stats` object.
TestCase {
    id: test
    name: "SystemMonitor"
    width: 300; height: 600
    visible: true
    when: windowShown

    readonly property string reading1: "@stat\ncpu  100 0 100 800 0 0 0 0 0 0\n"
        + "@mem\nMemTotal:       16000000 kB\nMemFree:         1000000 kB\nMemAvailable:    4000000 kB\n"
        + "@net\nInter-|   Receive\n face |bytes\n    lo: 999999 1 0 0 0 0 0 0 999999 1 0 0 0 0 0 0\n"
        + "  wlp2s0: 1000000 10 0 0 0 0 0 0 500000 5 0 0 0 0 0 0\n"
        + "  veth1: 7777 1 0 0 0 0 0 0 7777 1 0 0 0 0 0 0\n"
        + "@temp\nnvme 41850\nacpitz 50000\nk10temp 62125\nk10temp 70000\n"
        + "@disk\n/dev/nvme0n1p3 500000000000 200000000000 250000000000 45% /\n"
    readonly property string reading2: reading1
        .replace("cpu  100 0 100 800", "cpu  200 0 200 1400")
        .replace("wlp2s0: 1000000", "wlp2s0: 3000000")

    function test_sections_and_each_number() {
        const s = Stats.sections(reading1);
        compare(s.stat.length, 1);
        const cpu1 = Stats.cpuTimes(s.stat[0]);
        compare(cpu1.total, 1000);
        compare(cpu1.idle, 800);
        const cpu2 = Stats.cpuTimes(Stats.sections(reading2).stat[0]);
        // 800 more ticks, 600 of them idle: a quarter in use.
        compare(Stats.cpuUse(cpu1, cpu2), 0.25);
        compare(Stats.cpuUse(null, cpu2), null);
        const mem = Stats.memory(s.mem);
        compare(mem.total, 16000000 * 1024);
        compare(mem.fraction, 0.75);
        // Loopback and container interfaces do not count.
        const net = Stats.networkBytes(s.net);
        compare(net.rx, 1000000);
        compare(net.tx, 500000);
        const rate = Stats.networkRate(net, Stats.networkBytes(Stats.sections(reading2).net), 2);
        compare(rate.down, 1000000);
        compare(rate.up, 0);
        // The processor's own sensor, its first input.
        compare(Stats.cpuTemperature(s.temp), 62.125);
        compare(Stats.cpuTemperature(["acpitz 48000", "nvme 41000"]), 48);
        compare(Stats.cpuTemperature([]), null);
        const d = Stats.disk(s.disk);
        compare(d.size, 500000000000);
        fuzzyCompare(d.fraction, 200 / 450, 0.0001);
        compare(Stats.bytes(1500000), "1.5 MB");
        compare(Stats.bytes(999), "999 B");
        compare(Stats.bytes(null), "–");
    }

    QtObject {
        id: pretend
        property var cpu: 0.42
        property var temperature: 63.4
        property var memory: ({ total: 16e9, used: 12e9, fraction: 0.75 })
        property var disk: ({ size: 5e11, used: 4.6e11, fraction: 0.92 })
        property var network: ({ down: 1500000, up: 20000 })
        property string problem: ""
    }
    Component {
        id: tileFactory
        SystemMonitor {
            width: 140; height: 420
            stats: pretend
            placement: ({ x: 0, y: 0, width: 140, height: 420 })
        }
    }

    function test_the_tile_shows_each_value_and_fits() {
        const tile = createTemporaryObject(tileFactory, test);
        waitForRendering(tile);
        const texts = ["gauge_cpu", "gauge_temperature", "gauge_memory", "gauge_disk"]
            .map(name => findChild(findChild(tile, name), "gaugeText").text);
        compare(texts, ["42 %", "63 °C", "75 %", "92 %"]);
        compare(findChild(tile, "networkDown").text, "1.5 MB/s");
        compare(findChild(tile, "networkUp").text, "20 kB/s");
        // Nothing outside the card, at the column's usual and smallest sizes.
        for (const size of [[140, 420], [120, 300], [200, 560]]) {
            tile.width = size[0]; tile.height = size[1];
            waitForRendering(tile);
            const row = findChild(tile, "networkRow");
            const bottom = row.mapToItem(tile, 0, row.height).y;
            verify(bottom <= tile.height + 0.5, size + ": network line ends at " + bottom);
            const disk = findChild(tile, "gauge_disk");
            verify(disk.mapToItem(tile, disk.width, 0).x <= tile.width + 0.5, size + ": ring off the card");
        }
    }

    // Its own settings: which gauges, in a fixed order, and the network line.
    function test_options_choose_the_gauges_and_the_network_line() {
        const tile = createTemporaryObject(tileFactory, test, { options: { gauges: ["memory", "cpu"], network: false } });
        waitForRendering(tile);
        compare(findChild(tile, "gauge_temperature"), null);
        compare(findChild(tile, "gauge_disk"), null);
        verify(findChild(tile, "gauge_memory") !== null && findChild(tile, "gauge_cpu") !== null);
        compare(findChild(tile, "networkRow").visible, false);
        // Two gauges get bigger rings than four in the same space.
        const two = tile.ring;
        tile.options = ({});
        waitForRendering(tile);
        verify(findChild(tile, "networkRow").visible);
        verify(two > tile.ring, two + " vs " + tile.ring);
    }

    function test_unknown_values_show_a_dash() {
        pretend.cpu = null; pretend.temperature = null; pretend.network = null;
        const tile = createTemporaryObject(tileFactory, test);
        compare(findChild(findChild(tile, "gauge_cpu"), "gaugeText").text, "–");
        compare(findChild(findChild(tile, "gauge_temperature"), "gaugeText").text, "–");
        compare(findChild(tile, "networkDown").text, "–");
        pretend.cpu = 0.42; pretend.temperature = 63.4;
        pretend.network = { down: 1500000, up: 20000 };
    }
}
