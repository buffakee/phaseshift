// The Calculator's arithmetic. Typed text is read by this small parser, never
// run as code. Pure functions, tested in ui/tests/tst_calculator.qml.
//
// Understood:
//   numbers          12, 3.5, 3,5 (a comma also works as the decimal mark), 1e6
//   + − × ÷ ^        also - * / and x between numbers; ^ is "to the power of"
//   ( )              brackets; a missing closing bracket at the end is added
//   %                50% is 0.5; after + or −, a share of what comes before it:
//                    200 + 10% is 220, as on a phone calculator
//   √ sqrt sin cos tan asin acos atan log ln abs round
//                    sin, cos and tan take degrees (an everyday calculator's
//                    convention); log is base 10, ln the natural logarithm
//   π pi e ans       ans is the last result
//   2(3+4), 2π       a number before a bracket or a name multiplies
.pragma library

function tokenize(text) {
    var s = String(text || "")
        .replace(/[×✕✖]/g, "*").replace(/[÷∶]/g, "/").replace(/[−–—]/g, "-")
        .replace(/π/g, " pi ").replace(/√/g, " sqrt ");
    var tokens = [];
    var i = 0;
    while (i < s.length) {
        var c = s[i];
        if (/\s/.test(c)) { i++; continue; }
        var number = /^(\d+(?:[.,]\d*)?|[.,]\d+)(?:[eE][+-]?\d+)?/.exec(s.slice(i));
        if (number) {
            tokens.push({ type: "num", value: Number(number[0].replace(",", ".")) });
            i += number[0].length;
            continue;
        }
        var name = /^[A-Za-z]+/.exec(s.slice(i));
        if (name) {
            var word = name[0].toLowerCase();
            // "x" between two numbers means times.
            if (word === "x") tokens.push({ type: "op", value: "*" });
            else tokens.push({ type: "name", value: word });
            i += name[0].length;
            continue;
        }
        if ("+-*/^%()".indexOf(c) >= 0) { tokens.push({ type: "op", value: c }); i++; continue; }
        throw new Error("“" + c + "” is not something the calculator understands");
    }
    return tokens;
}

var constants = { pi: Math.PI, e: Math.E };
var degrees = Math.PI / 180;
var functions = {
    sqrt: function(x) { if (x < 0) throw new Error("no square root of a negative number"); return Math.sqrt(x); },
    sin: function(x) { return Math.sin(x * degrees); },
    cos: function(x) { return Math.cos(x * degrees); },
    tan: function(x) {
        if (Math.abs(((x % 180) + 180) % 180 - 90) < 1e-12) throw new Error("tan is not defined there");
        return Math.tan(x * degrees);
    },
    asin: function(x) { return Math.asin(x) / degrees; },
    acos: function(x) { return Math.acos(x) / degrees; },
    atan: function(x) { return Math.atan(x) / degrees; },
    log: function(x) { if (x <= 0) throw new Error("log needs a number above 0"); return Math.log10(x); },
    ln: function(x) { if (x <= 0) throw new Error("ln needs a number above 0"); return Math.log(x); },
    abs: Math.abs,
    round: Math.round
};

// The value of `text`. `ans`: the last result. Throws an Error with a plain message.
function evaluate(text, ans) {
    var tokens = tokenize(text);
    if (tokens.length === 0) throw new Error("nothing to work out");
    var pos = 0;
    function peek() { return tokens[pos]; }
    function isOp(t, v) { return t && t.type === "op" && t.value === v; }
    function startsValue(t) {
        return t && (t.type === "num" || t.type === "name" || isOp(t, "("));
    }
    // A value, and whether it was written as a percentage (for "200 + 10%").
    function primary() {
        var t = tokens[pos];
        if (!t) throw new Error("the sum ends too early");
        if (t.type === "num") { pos++; return t.value; }
        if (isOp(t, "(")) {
            pos++;
            var inner = expression();
            if (isOp(peek(), ")")) pos++;
            else if (pos < tokens.length) throw new Error("a bracket is not closed");
            return inner.value;
        }
        if (t.type === "name") {
            pos++;
            if (t.value === "ans") return ans === undefined || ans === null ? 0 : ans;
            if (constants.hasOwnProperty(t.value)) return constants[t.value];
            if (functions.hasOwnProperty(t.value)) {
                // sin(30)^2 is (sin 30)², so a bracket right after the name is its
                // whole argument; without one, the next value is (sin 30 + 1).
                var argument = isOp(peek(), "(") ? primary() : unary().value;
                return functions[t.value](argument);
            }
            throw new Error("“" + t.value + "” is not something the calculator knows");
        }
        throw new Error("“" + t.value + "” is in the wrong place");
    }
    // Powers bind tighter than a leading minus (-2^2 is -4) and go right to left.
    function power() {
        var base = primary();
        if (isOp(peek(), "^")) {
            pos++;
            var exponent = unary().value;
            base = Math.pow(base, exponent);
        }
        return base;
    }
    function postfix() {
        var value = power();
        var percent = false;
        while (isOp(peek(), "%")) { pos++; value = value / 100; percent = true; }
        return { value: value, percent: percent };
    }
    function unary() {
        if (isOp(peek(), "-")) { pos++; var v = unary(); return { value: -v.value, percent: v.percent }; }
        if (isOp(peek(), "+")) { pos++; return unary(); }
        return postfix();
    }
    function term() {
        var left = unary();
        for (;;) {
            var t = peek();
            if (isOp(t, "*") || isOp(t, "/")) {
                pos++;
                var right = unary();
                if (t.value === "/" && right.value === 0) throw new Error("cannot divide by zero");
                left = { value: t.value === "*" ? left.value * right.value : left.value / right.value, percent: false };
            } else if (startsValue(t)) {
                // 2(3+4), 2pi: multiplication without a sign.
                left = { value: left.value * unary().value, percent: false };
            } else return left;
        }
    }
    function expression() {
        var left = term();
        for (;;) {
            var t = peek();
            if (!isOp(t, "+") && !isOp(t, "-")) return left;
            pos++;
            var right = term();
            // A percentage after + or − is a share of the left side.
            var amount = right.percent ? left.value * right.value : right.value;
            left = { value: t.value === "+" ? left.value + amount : left.value - amount, percent: false };
        }
    }
    var result = expression();
    if (pos < tokens.length) {
        if (isOp(peek(), ")")) throw new Error("there is a closing bracket too many");
        throw new Error("“" + peek().value + "” is in the wrong place");
    }
    if (!isFinite(result.value)) throw new Error("the answer is too large");
    return result.value;
}

// A result for showing: up to 12 significant digits, no trailing zeros, exponent
// form only for very large or very small numbers; `point` is the decimal mark.
function format(value, point) {
    if (value === null || value === undefined || isNaN(value)) return "";
    if (Object.is(value, -0) || Math.abs(value) < 1e-15) value = 0;
    var abs = Math.abs(value);
    var text;
    if (abs !== 0 && (abs >= 1e15 || abs < 1e-9)) {
        text = value.toExponential(8).replace(/\.?0+e/, "e").replace("e+", "e");
    } else {
        text = String(Number(value.toPrecision(12)));
        if (/e/.test(text)) text = Number(value.toPrecision(12)).toFixed(12).replace(/\.?0+$/, "");
    }
    return point && point !== "." ? text.replace(".", point) : text;
}
