import Toybox.Lang;
import Toybox.Math;
import Toybox.Test;

// Unit tests for the search keyboard's pure logic (KeyLogic).

(:test)
class KeyTestUtil {
// Every key rectangle lies inside the round screen (with a little margin).
static function allInsideCircle(keys as Array<Array>, w as Number) as Boolean {
    var r = w / 2.0f;
    for (var i = 0; i < keys.size(); i++) {
        var k = keys[i];
        var x0 = (k[0] as Number).toFloat();
        var y0 = (k[1] as Number).toFloat();
        var x1 = x0 + (k[2] as Number);
        var y1 = y0 + (k[3] as Number);
        var cs = [[x0, y0], [x1, y0], [x0, y1], [x1, y1]] as Array<Array<Float>>;
        for (var j = 0; j < 4; j++) {
            var dx = cs[j][0] - r;
            var dy = cs[j][1] - r;
            if (Math.sqrt(dx * dx + dy * dy) > r - 1.0f) {
                return false;
            }
        }
    }
    return true;
}

static function find(keys as Array<Array>, code as String) as Number {
    for (var i = 0; i < keys.size(); i++) {
        if ((keys[i][4] as String).equals(code)) {
            return i;
        }
    }
    return -1;
}

static function type(text as String, codes as Array<String>) as String {
    for (var i = 0; i < codes.size(); i++) {
        text = KeyLogic.applyKey(text, codes[i]);
    }
    return text;
}
}

(:test)
function testKeyLayoutVenu3(logger as Test.Logger) as Boolean {
    var keys = KeyLogic.layout(KeyLogic.PAGE_ABC, 454);
    Test.assertEqual(keys.size(), 10 + 9 + 7 + 4);
    Test.assert(KeyTestUtil.allInsideCircle(keys, 454));
    for (var i = 0; i < keys.size(); i++) {
        // Big enough to tap: >= 38 px each way.
        Test.assert((keys[i][2] as Number) >= 38);
        Test.assert((keys[i][3] as Number) >= 38);
    }
    // Outer keys are tucked in: the bottom rows are narrower than the top row.
    var q = KeyTestUtil.find(keys, "q");
    var z = KeyTestUtil.find(keys, "z");
    var num = KeyTestUtil.find(keys, KeyLogic.K_NUM);
    Test.assert((keys[z][0] as Number) > (keys[q][0] as Number));
    Test.assert((keys[num][0] as Number) > (keys[z][0] as Number));
    // Space is the widest key.
    var sp = KeyTestUtil.find(keys, KeyLogic.K_SPACE);
    var go = KeyTestUtil.find(keys, KeyLogic.K_GO);
    Test.assert((keys[sp][2] as Number) > (keys[go][2] as Number));
    // The function row uses the room the curve leaves (wider than letter keys).
    Test.assert((keys[go][2] as Number) >= 50);
    Test.assert((keys[num][2] as Number) > (keys[z][2] as Number));
    var numKeys = KeyLogic.layout(KeyLogic.PAGE_NUM, 454);
    Test.assert(KeyTestUtil.allInsideCircle(numKeys, 454));
    Test.assert(KeyTestUtil.find(numKeys, "0") >= 0);
    Test.assert(KeyTestUtil.find(numKeys, KeyLogic.K_ABC) >= 0);
    return true;
}

(:test)
function testKeyLayoutOtherScreens(logger as Test.Logger) as Boolean {
    var sizes = [390, 416, 454] as Array<Number>;
    for (var s = 0; s < sizes.size(); s++) {
        var w = sizes[s];
        for (var page = 0; page < 2; page++) {
            var keys = KeyLogic.layout(page, w);
            Test.assert(KeyTestUtil.allInsideCircle(keys, w));
            for (var i = 0; i < keys.size(); i++) {
                // Scaled 38 px minimum.
                Test.assert((keys[i][2] as Number) * 454 >= 38 * w);
            }
        }
    }
    return true;
}

(:test)
function testKeyHitTest(logger as Test.Logger) as Boolean {
    var keys = KeyLogic.layout(KeyLogic.PAGE_ABC, 454);
    // Centre of every key hits that key.
    for (var i = 0; i < keys.size(); i++) {
        var k = keys[i];
        var cx = (k[0] as Number) + (k[2] as Number) / 2;
        var cy = (k[1] as Number) + (k[3] as Number) / 2;
        Test.assertEqual(KeyLogic.hitKey(keys, cx, cy), i);
    }
    // Left of "a" (outside its rect) still types "a"; right of "l" types "l".
    var a = KeyTestUtil.find(keys, "a");
    var l = KeyTestUtil.find(keys, "l");
    Test.assertEqual(KeyLogic.hitKey(keys, (keys[a][0] as Number) - 5, (keys[a][1] as Number) + 10), a);
    Test.assertEqual(KeyLogic.hitKey(keys, (keys[l][0] as Number) + (keys[l][2] as Number) + 5, (keys[l][1] as Number) + 10), l);
    // Above the keyboard and below it: no key.
    Test.assertEqual(KeyLogic.hitKey(keys, 227, 150), -1);
    Test.assertEqual(KeyLogic.hitKey(keys, 227, 440), -1);
    // Suggestions: rows 78..204 at 42 px, only the ones showing.
    Test.assertEqual(KeyLogic.hitSuggestion(454, 3, 227, 80), 0);
    Test.assertEqual(KeyLogic.hitSuggestion(454, 3, 227, 130), 1);
    Test.assertEqual(KeyLogic.hitSuggestion(454, 3, 227, 200), 2);
    Test.assertEqual(KeyLogic.hitSuggestion(454, 2, 227, 200), -1);
    Test.assertEqual(KeyLogic.hitSuggestion(454, 4, 227, 60), -1);
    Test.assertEqual(KeyLogic.hitSuggestion(454, 0, 227, 100), -1);
    return true;
}

(:test)
function testKeyTyping(logger as Test.Logger) as Boolean {
    var t = KeyTestUtil.type("", ["v", "i", "c", "t"] as Array<String>);
    Test.assertEqual(t, "vict");
    Test.assertEqual(KeyLogic.pretty(t), "Vict");
    // No leading or double spaces; backspace removes one char, and is safe on "".
    t = KeyTestUtil.type("", [KeyLogic.K_SPACE, "e", "c", "2", "a", KeyLogic.K_SPACE, KeyLogic.K_SPACE, "4"] as Array<String>);
    Test.assertEqual(t, "ec2a 4");
    Test.assertEqual(KeyLogic.pretty(t), "EC2A 4");
    Test.assertEqual(KeyLogic.applyKey("ab", KeyLogic.K_BACK), "a");
    Test.assertEqual(KeyLogic.applyKey("", KeyLogic.K_BACK), "");
    // Page and Go keys don't type.
    Test.assertEqual(KeyLogic.applyKey("ab", KeyLogic.K_NUM), "ab");
    Test.assertEqual(KeyLogic.applyKey("ab", KeyLogic.K_GO), "ab");
    Test.assertEqual(KeyLogic.pretty("king's cross"), "King's Cross");
    // Length cap.
    var long = "";
    for (var i = 0; i < 50; i++) {
        long = KeyLogic.applyKey(long, "x");
    }
    Test.assertEqual(long.length(), KeyLogic.MAX_TEXT);
    // Suggestions only from 2 characters.
    Test.assertEqual(KeyLogic.suggestQuery("v"), "");
    Test.assertEqual(KeyLogic.suggestQuery("v "), "");
    Test.assertEqual(KeyLogic.suggestQuery("vi"), "Vi");
    Test.assertEqual(KeyLogic.keyLabel("q"), "Q");
    Test.assertEqual(KeyLogic.keyLabel(KeyLogic.K_NUM), "123");
    return true;
}

(:test)
function testSuggestParse(logger as Test.Logger) as Boolean {
    var data = {
        "s" => [
            { "l" => "Victoria", "q" => "51.49650,-0.14390", "k" => "t" },
            { "l" => "EC2A 4EG", "q" => "EC2A 4EG", "k" => "p" },
            { "l" => 5, "q" => "bad" },
            "junk",
            { "l" => "", "q" => "x" },
            { "l" => "Victoria Park", "q" => "51.536,-0.04" },
            { "l" => "E", "q" => "e", "k" => "o" },
            { "l" => "F", "q" => "f", "k" => "o" }
        ]
    };
    var s = KeyLogic.parseSuggestions(data);
    Test.assertEqual(s.size(), KeyLogic.SUGGEST_MAX);
    Test.assertEqual(s[0][0], "Victoria");
    Test.assertEqual(s[0][2], "t");
    Test.assertEqual(s[1][1], "EC2A 4EG");
    Test.assertEqual(s[2][0], "Victoria Park");
    Test.assertEqual(s[2][2], "o");
    Test.assertEqual(KeyLogic.parseSuggestions(null).size(), 0);
    Test.assertEqual(KeyLogic.parseSuggestions("oops").size(), 0);
    Test.assertEqual(KeyLogic.parseSuggestions({ "s" => "x" }).size(), 0);
    return true;
}

(:test)
function testRecents(logger as Test.Logger) as Boolean {
    var r = KeyLogic.addRecent([], "Victoria", "51.4965,-0.1439");
    r = KeyLogic.addRecent(r, "EC2A 4EG", "EC2A 4EG");
    Test.assertEqual(r.size(), 2);
    Test.assertEqual(r[0][0], "EC2A 4EG");
    // Same query again (any case) moves to the front instead of duplicating.
    r = KeyLogic.addRecent(r, "Ec2a 4eg", "ec2a 4eg");
    Test.assertEqual(r.size(), 2);
    Test.assertEqual(r[0][1], "ec2a 4eg");
    Test.assertEqual(r[1][0], "Victoria");
    // At most 5, newest first.
    for (var i = 0; i < 7; i++) {
        r = KeyLogic.addRecent(r, "P" + i, "q" + i);
    }
    Test.assertEqual(r.size(), KeyLogic.RECENTS_MAX);
    Test.assertEqual(r[0][0], "P6");
    Test.assertEqual(r[4][0], "P2");
    // Malformed stored entries are dropped.
    r = KeyLogic.addRecent([["A"], 5, ["B", "b"], [1, 2]], "C", "c");
    Test.assertEqual(r.size(), 2);
    Test.assertEqual(r[1][0], "B");
    return true;
}
