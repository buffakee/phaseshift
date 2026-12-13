import QtQuick
import QtTest
import ".."
import "../CalcEngine.js" as Calc

// The Calculator: the arithmetic, and the tile (typing, keeping a sum, carrying
// on from the answer, the keypad on a tall tile).
TestCase {
    id: test
    name: "Calculator"
    width: 400; height: 500
    visible: true
    when: windowShown

    function value(text, ans) { return Calc.evaluate(text, ans); }
    function problem(text) {
        try { Calc.evaluate(text); return ""; } catch (e) { return e.message; }
    }

    function test_arithmetic() {
        compare(value("1+2*3"), 7);
        compare(value("(1+2)*3"), 9);
        compare(value("12×(3+4)"), 84);
        compare(value("10 ÷ 4"), 2.5);
        compare(value("3,5 + 1"), 4.5);
        compare(value("2^3^2"), 512);         // right to left
        compare(value("-2^2"), -4);
        compare(value("2(3+4)"), 14);
        compare(value("2 x 3"), 6);
        compare(value("1e3 + 1"), 1001);
        compare(value("(1+2"), 3);            // missing bracket at the end
        compare(value("ans * 2", 21), 42);
    }

    function test_percentages_like_a_phone_calculator() {
        compare(value("50%"), 0.5);
        compare(value("200 + 10%"), 220);
        compare(value("200 - 25%"), 150);
        compare(value("200 * 10%"), 20);
    }

    function test_functions_and_constants() {
        fuzzyCompare(value("sin 30"), 0.5, 1e-12);
        fuzzyCompare(value("sin(30)^2"), 0.25, 1e-12);
        compare(value("√16 + 1"), 5);
        compare(value("sqrt(9)"), 3);
        compare(value("log 1000"), 3);
        fuzzyCompare(value("ln e"), 1, 1e-12);
        fuzzyCompare(value("2π"), 2 * Math.PI, 1e-12);
        compare(value("abs(-3)"), 3);
    }

    function test_plain_problems() {
        compare(problem("1/0"), "cannot divide by zero");
        compare(problem("sqrt(-1)"), "no square root of a negative number");
        compare(problem("2+"), "the sum ends too early");
        compare(problem("2)"), "there is a closing bracket too many");
        verify(problem("alert(1)").indexOf("alert") >= 0);
        verify(problem("2 $ 3").indexOf("$") >= 0);
        compare(problem("10^400"), "the answer is too large");
    }

    function test_formatting() {
        compare(Calc.format(0.1 + 0.2), "0.3");
        compare(Calc.format(1 / 3), "0.333333333333");
        compare(Calc.format(2.5, ","), "2,5");
        compare(Calc.format(1e20), "1e20");
        compare(Calc.format(-0), "0");
        compare(Calc.format(123456789012), "123456789012");
    }

    Component {
        id: tileFactory
        Calculator {
            width: 240; height: 220
            placement: ({ x: 0, y: 0, width: 240, height: 220 })
        }
    }

    function test_typing_keeping_and_carrying_on() {
        const tile = createTemporaryObject(tileFactory, test);
        const input = findChild(tile, "calcInput");
        input.forceActiveFocus();
        keyClick("1"); keyClick("2"); keyClick(Qt.Key_Asterisk); keyClick("2");
        compare(findChild(tile, "calcAnswer").text, "= 24");
        keyClick(Qt.Key_Return);
        compare(input.text, "");
        compare(tile.history.length, 1);
        compare(tile.history[0].answer, "24");
        // An operator first carries on from the answer.
        keyClick(Qt.Key_Plus); keyClick("1");
        compare(input.text, "ans+1");
        compare(findChild(tile, "calcAnswer").text, "= 25");
        keyClick(Qt.Key_Escape);
        compare(input.text, "");
        // A problem is said plainly; Enter keeps nothing.
        input.text = "2+";
        compare(findChild(tile, "calcAnswer").text, "the sum ends too early");
        keyClick(Qt.Key_Return);
        compare(tile.history.length, 1);
        verify(findChild(tile, "calcKeypad").visible, "keys on an ordinary tile");
    }

    function test_keys_work_like_a_calculator() {
        const tile = createTemporaryObject(tileFactory, test, { height: 300 });
        const input = findChild(tile, "calcInput");
        for (const k of ["( )", "2", "+", "3", "( )", "×", "4", "="]) tile.press(k);
        compare(tile.history[0].sum, "(2+3)×4");
        compare(tile.history[0].answer, "20");
        compare(findChild(tile, "calcHistory").text, "(2+3)×4 = 20");
        // An operator key on an empty display carries on from the answer.
        tile.press("−"); tile.press("5");
        compare(input.text, "ans−5");
        compare(findChild(tile, "calcAnswer").text, "= 15");
        tile.press("⌫");
        compare(input.text, "ans−");
        tile.press("C");
        compare(input.text, "");
        // The answer is in the accent colour; = is a solid accent key.
        tile.press("7");
        compare(findChild(tile, "calcAnswer").color, tile.theme.primary);
        verify(findChild(tile, "calcKeypad").visible);
    }

    function test_no_keys_on_a_tiny_tile() {
        const tile = createTemporaryObject(tileFactory, test, { height: 120 });
        verify(!findChild(tile, "calcKeypad").visible);
    }

    // The keys stay inside the tile at every size, or are not shown.
    function test_the_keypad_never_spills_out() {
        const tile = createTemporaryObject(tileFactory, test, {});
        const pad = findChild(tile, "calcKeypad");
        let shown = 0;
        for (let h = 100; h <= 330; h += 10) {
            tile.height = h;
            wait(20);
            if (!pad.visible) continue;
            ++shown;
            verify(pad.mapToItem(tile, 0, pad.height).y <= h, h + ": " + pad.mapToItem(tile, 0, pad.height).y);
            verify(pad.implicitHeight <= pad.height + 1, h);
        }
        verify(shown > 5);
    }
    function test_the_keypad_on_a_tall_tile() {
        const tile = createTemporaryObject(tileFactory, test, { height: 330 });
        verify(findChild(tile, "calcKeypad").visible);
        tile.press("7"); tile.press("×"); tile.press("6");
        compare(findChild(tile, "calcInput").text, "7×6");
        tile.press("=");
        compare(tile.history[0].answer, "42");
    }
}
