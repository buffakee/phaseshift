import QtQuick
import QtTest
import ".."

// The To-do tile against a pretend service keeping the list like `todo.md`.
TestCase {
    id: test
    name: "Todo"
    width: 400; height: 400
    visible: true
    when: windowShown

    QtObject {
        id: service
        property bool ready: true
        property var todo: ({ items: [] })
        property var sent: []
        property bool refuse: false
        function reindex(list) { return list.map((i, n) => ({ index: n, text: i.text, done: i.done })); }
        function request(method, p, callback) {
            sent = sent.concat([method]);
            let items = todo.items.slice();
            if (refuse && method !== "todo_list") { callback({ ok: false, error: "conflict: the to-do list changed elsewhere; showing it again" }); return; }
            if (method === "todo_add") items.push({ text: p.text, done: false });
            else if (method === "todo_done") items[p.index] = { text: items[p.index].text, done: p.done };
            else if (method === "todo_edit") items[p.index] = { text: p.text, done: items[p.index].done };
            else if (method === "todo_delete") items.splice(p.index, 1);
            else if (method === "todo_clear_done") items = items.filter(i => !i.done);
            else if (method !== "todo_list") { callback({ ok: false, error: "unexpected" }); return; }
            callback({ ok: true, result: { items: reindex(items) } });
        }
    }
    Component {
        id: tileFactory
        TodoList {
            width: 280; height: 300
            bridge: service
            placement: ({ x: 0, y: 0, width: 280, height: 300 })
        }
    }
    function init() { service.todo = { items: [] }; service.sent = []; service.refuse = false; }
    function rows(tile) {
        const list = findChild(tile, "todoList");
        const out = [];
        for (let i = 0; i < list.count; ++i) {
            list.currentIndex = i;
            out.push(list.currentItem);
        }
        return out;
    }

    function test_add_tick_and_clear() {
        const tile = createTemporaryObject(tileFactory, test);
        waitForRendering(tile);
        const adder = findChild(tile, "todoAdd");
        adder.forceActiveFocus();
        keyClick("a"); keyClick(Qt.Key_Return);
        adder.text = "Call Sam";
        adder.accepted();
        compare(service.todo.items.map(i => i.text), ["a", "Call Sam"]);
        compare(adder.text, "");
        compare(tile.openCount, 2);
        // Tick the first: it moves below the open one, struck through.
        mouseClick(findChild(rows(tile)[0], "todoBox"));
        compare(service.todo.items[0].done, true);
        const shown = rows(tile);
        compare(findChild(shown[0], "todoText").text, "Call Sam");
        compare(findChild(shown[1], "todoText").font.strikeout, true);
        compare(tile.openCount, 1);
        verify(findChild(tile, "todoClearDone").tip.indexOf("1 still to do") >= 0);
        tile.clearDone();
        compare(service.todo.items.length, 1);
    }

    function test_edit_and_remove_name_the_item_they_change() {
        service.todo = { items: [{ index: 0, text: "one", done: false }, { index: 1, text: "two", done: false }] };
        const tile = createTemporaryObject(tileFactory, test);
        waitForRendering(tile);
        const second = rows(tile)[1];
        mouseDoubleClickSequence(findChild(second, "todoText"));
        const editor = findChild(second, "todoEditor");
        verify(editor.visible, "editor shown");
        verify(editor.activeFocus, "editor has the keyboard");
        editor.text = "two, changed";
        editor.accepted();
        compare(service.todo.items[1].text, "two, changed");
        tile.remove(service.todo.items[0]);
        compare(service.todo.items.map(i => i.text), ["two, changed"]);
    }

    function test_a_refused_change_shows_the_list_again() {
        service.todo = { items: [{ index: 0, text: "one", done: false }] };
        service.refuse = true;
        const tile = createTemporaryObject(tileFactory, test);
        tile.setDone(service.todo.items[0], true);
        verify(findChild(tile, "todoProblem").text.indexOf("changed elsewhere") >= 0);
        compare(service.sent[service.sent.length - 1], "todo_list");
    }

    function test_empty_list_says_so() {
        const tile = createTemporaryObject(tileFactory, test);
        compare(findChild(tile, "todoList").count, 0);
    }
}
