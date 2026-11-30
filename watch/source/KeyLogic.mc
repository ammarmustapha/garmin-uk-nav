import Toybox.Lang;
import Toybox.Math;

// Pure logic for the search keyboard (no drawing, no I/O), so it can be unit
// tested: key layout for a round screen, hit-testing, text editing, the
// recents list and /api/suggest parsing.
//
// Layout is designed on the 454 px Venu 3 and scaled for other round touch
// screens >= 360 px. Smaller or button-only watches keep the native TextPicker.
//
//   y  30.. 74  text line
//   y  78..204  up to 3 suggestion rows (42 px)
//   y 208..408  4 key rows (50 px): QWERTYUIOP / ASDFGHJKL / ZXCVBNM / 123 space ⌫ Go
//
// Each row is as wide as the circle allows at its narrower edge, so the outer
// keys are tucked in on the curve; keys are capped at 44 px wide.
module KeyLogic {
    const BASE = 454;
    const TEXT_Y = 52;
    const SUG_TOP = 78;
    const SUG_H = 42;
    const SUG_ROWS = 3;
    const KB_TOP = 208;
    const ROW_H = 50;
    const KEY_MAX_W = 44;
    const FN_MAX_W = 60;
    const EDGE_MARGIN = 6;
    const MAX_TEXT = 40;
    const MIN_QUERY = 2;
    const SUGGEST_MAX = 4;
    const RECENTS_MAX = 5;
    const DEBOUNCE_MS = 400;
    const MIN_TOUCH_W = 360;

    // Special key codes; every other code is the literal character it types.
    const K_NUM = "#123";
    const K_ABC = "#abc";
    const K_SPACE = "#sp";
    const K_BACK = "#bs";
    const K_GO = "#go";

    const PAGE_ABC = 0;
    const PAGE_NUM = 1;

    function rowsFor(page as Number) as Array<Array<String>> {
        if (page == PAGE_NUM) {
            return [
                ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                ["-", "'", "&", ".", ",", "/", "(", ")"],
                ["#", "+", "!", "?", ":", "@"],
                [K_ABC, K_SPACE, K_BACK, K_GO]
            ] as Array<Array<String>>;
        }
        return [
            ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
            ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
            ["z", "x", "c", "v", "b", "n", "m"],
            [K_NUM, K_SPACE, K_BACK, K_GO]
        ] as Array<Array<String>>;
    }

    // What a key shows.
    function keyLabel(code as String) as String {
        if (code.equals(K_NUM)) {
            return "123";
        } else if (code.equals(K_ABC)) {
            return "ABC";
        } else if (code.equals(K_SPACE)) {
            return "space";
        } else if (code.equals(K_BACK)) {
            return "<";
        } else if (code.equals(K_GO)) {
            return "Go";
        }
        return code.toUpper();
    }

    // Relative width of a key (space is wider on the bottom row).
    function keyWeight(code as String) as Float {
        return code.equals(K_SPACE) ? 1.5f : 1.0f;
    }

    function scaled(v as Number, w as Number) as Number {
        return (v * w + BASE / 2) / BASE;
    }

    // Half the chord of a circle of diameter w at height y.
    function halfChord(w as Number, y as Number) as Float {
        var r = w / 2.0f;
        var d = y - r;
        var s = r * r - d * d;
        return (s > 0.0f) ? Math.sqrt(s).toFloat() : 0.0f;
    }

    // Key rectangles for a w x w round screen:
    // an Array of [x, y, kw, kh, code] (one per key, row by row).
    function layout(page as Number, w as Number) as Array<Array> {
        var rows = rowsFor(page);
        var out = [] as Array<Array>;
        var rowH = scaled(ROW_H, w);
        var top = scaled(KB_TOP, w);
        var margin = scaled(EDGE_MARGIN, w);
        var maxW = scaled(KEY_MAX_W, w);
        for (var r = 0; r < rows.size(); r++) {
            var row = rows[r];
            var y0 = top + r * rowH;
            // The narrower edge of the row (farther from the centre) limits it.
            var c = w / 2;
            var worst = ((y0 - c).abs() > (y0 + rowH - c).abs()) ? y0 : (y0 + rowH);
            var avail = 2.0f * halfChord(w, worst) - 2.0f * margin;
            var units = 0.0f;
            for (var i = 0; i < row.size(); i++) {
                units += keyWeight(row[i]);
            }
            // Letter keys share one width; the function row (123, space, <, Go)
            // takes what the curve leaves, up to FN_MAX_W, so its labels fit.
            var cap = (r == rows.size() - 1) ? scaled(FN_MAX_W, w) : maxW;
            var unit = avail / units;
            if (unit > cap) {
                unit = cap.toFloat();
            }
            var rowW = unit * units;
            var x = (w - rowW) / 2.0f;
            for (var i = 0; i < row.size(); i++) {
                var kw = unit * keyWeight(row[i]);
                var x0 = Math.round(x).toNumber();
                var x1 = Math.round(x + kw).toNumber();
                out.add([x0, y0, x1 - x0, rowH, row[i]]);
                x += kw;
            }
        }
        return out;
    }

    // Index of the key under (x, y), or -1. A row's first and last keys also
    // take taps out to the screen edge, so a slightly wide tap still lands.
    function hitKey(keys as Array<Array>, x as Number, y as Number) as Number {
        for (var i = 0; i < keys.size(); i++) {
            var k = keys[i];
            var ky = k[1] as Number;
            if (y < ky || y >= ky + (k[3] as Number)) {
                continue;
            }
            var kx = k[0] as Number;
            var kw = k[2] as Number;
            var first = (i == 0) || ((keys[i - 1][1] as Number) != ky);
            var last = (i == keys.size() - 1) || ((keys[i + 1][1] as Number) != ky);
            var left = first ? 0 : kx;
            var right = last ? 100000 : (kx + kw);
            if (x >= left && x < right) {
                return i;
            }
        }
        return -1;
    }

    // Suggestion row under (x, y), or -1 (only rows that are showing).
    function hitSuggestion(w as Number, count as Number, x as Number, y as Number) as Number {
        var top = scaled(SUG_TOP, w);
        var rh = scaled(SUG_H, w);
        if (y < top || x < 0 || x >= w) {
            return -1;
        }
        var row = (y - top) / rh;
        var shown = (count < SUG_ROWS) ? count : SUG_ROWS;
        return (row < shown) ? row : -1;
    }

    // --- Text editing ---

    function isSpecial(code as String) as Boolean {
        return code.length() > 1 && (code.substring(0, 1) as String).equals("#");
    }

    // Apply a typing key to the text. Page, Go and unknown keys leave it unchanged.
    function applyKey(text as String, code as String) as String {
        if (code.equals(K_BACK)) {
            var n = text.length();
            return (n > 0) ? (text.substring(0, n - 1) as String) : text;
        }
        if (code.equals(K_SPACE)) {
            // No leading or double spaces.
            var n = text.length();
            if (n == 0 || (text.substring(n - 1, n) as String).equals(" ") || n >= MAX_TEXT) {
                return text;
            }
            return text + " ";
        }
        if (isSpecial(code) || text.length() >= MAX_TEXT) {
            return text;
        }
        return text + code;
    }

    // How typed text is shown and sent: each word capitalised, and any word with
    // a digit in full capitals (postcodes: "ec2a 4" -> "EC2A 4").
    function pretty(text as String) as String {
        var out = "";
        var word = "";
        var chars = text.toCharArray();
        for (var i = 0; i <= chars.size(); i++) {
            if (i == chars.size() || chars[i] == ' ') {
                out += prettyWord(word);
                if (i < chars.size()) {
                    out += " ";
                }
                word = "";
            } else {
                word += chars[i].toString();
            }
        }
        return out;
    }

    function prettyWord(w as String) as String {
        if (w.length() == 0) {
            return w;
        }
        var chars = w.toCharArray();
        for (var i = 0; i < chars.size(); i++) {
            if (chars[i] >= '0' && chars[i] <= '9') {
                return w.toUpper();
            }
        }
        return (w.substring(0, 1) as String).toUpper() + (w.substring(1, w.length()) as String).toLower();
    }

    // The query to send, or "" when it is too short to ask for suggestions.
    function suggestQuery(text as String) as String {
        var q = Config.trim(pretty(text));
        return (q.length() >= MIN_QUERY) ? q : "";
    }

    // --- /api/suggest ---

    // {s:[{l,q,k}]} -> Array of [label, query, kind]; drops malformed items.
    function parseSuggestions(data as Dictionary or String or Null) as Array<Array<String>> {
        var out = [] as Array<Array<String>>;
        if (!(data instanceof Dictionary)) {
            return out;
        }
        var s = (data as Dictionary)["s"];
        if (!(s instanceof Array)) {
            return out;
        }
        var arr = s as Array;
        for (var i = 0; i < arr.size() && out.size() < SUGGEST_MAX; i++) {
            var it = arr[i];
            if (!(it instanceof Dictionary)) {
                continue;
            }
            var d = it as Dictionary;
            var l = d["l"];
            var q = d["q"];
            if (!(l instanceof String) || !(q instanceof String)) {
                continue;
            }
            if ((l as String).length() == 0 || (q as String).length() == 0) {
                continue;
            }
            var k = (d["k"] instanceof String) ? (d["k"] as String) : "o";
            out.add([l as String, q as String, k]);
        }
        return out;
    }

    // --- Recents: newest first, unique by query (case-insensitive), at most 5 ---

    function addRecent(list as Array, label as String, query as String) as Array<Array<String>> {
        var out = [[label, query] as Array<String>] as Array<Array<String>>;
        var key = query.toLower();
        for (var i = 0; i < list.size() && out.size() < RECENTS_MAX; i++) {
            var it = list[i];
            if (!(it instanceof Array) || (it as Array).size() < 2) {
                continue;
            }
            var a = it as Array;
            if (!(a[0] instanceof String) || !(a[1] instanceof String)) {
                continue;
            }
            if ((a[1] as String).toLower().equals(key)) {
                continue;
            }
            out.add([a[0] as String, a[1] as String] as Array<String>);
        }
        return out;
    }
}
