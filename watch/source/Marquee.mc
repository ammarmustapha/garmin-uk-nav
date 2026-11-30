import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// Reusable marquee text for round screens.
//
// Text that fits its box is drawn still (centred, or with the requested
// justification). Text that is wider than the usable width (the screen chord at
// that height, optionally narrowed by a box) is clipped to that width and
// scrolled: hold START_HOLD_MS at the start, scroll at SPEED_PX_S, hold
// END_HOLD_MS at the end, then jump back and loop.
//
// Battery: one Timer per view, created only while the view is visible AND at
// least one text on screen overflows. Each tick only calls requestUpdate(); if
// a frame draws no overflowing text the timer stops itself. Offsets are
// computed from System.getTimer(), so a slow frame never speeds text up.
//
// Usage in a view:
//   private var _mq as Marquee = new Marquee();
//   function onShow() { _mq.start(); }
//   function onHide() { _mq.stop(); }
//   in onUpdate: _mq.drawCentered(dc, 1, y, Graphics.FONT_SMALL, text);
// Each piece of text uses its own slot id so it keeps its own scroll position.
class Marquee {
    const SPEED_PX_S = 36;
    const START_HOLD_MS = 1000;
    const END_HOLD_MS = 1200;
    const TICK_MS = 100;
    const EDGE_PAD = 6;

    private var _visible as Boolean = false;
    private var _timer as Timer.Timer? = null;
    private var _overflowSinceTick as Boolean = false;
    // slot id -> [text, firstSeenMs]
    private var _slots as Dictionary<Number, Array> = {} as Dictionary<Number, Array>;

    function initialize() {
    }

    // Call from View.onShow(). Scrolling restarts from the beginning.
    function start() as Void {
        _visible = true;
        _slots = {} as Dictionary<Number, Array>;
    }

    // Call from View.onHide(). Always stops the timer.
    function stop() as Void {
        _visible = false;
        stopTimer();
    }

    // Draw text centred horizontally on the screen at top y, using the chord
    // width of a round screen at that height.
    function drawCentered(dc as Graphics.Dc, slot as Number, y as Number, font as Graphics.FontType, text as String) as Void {
        var w = dc.getWidth();
        var bounds = chordBounds(dc, y, dc.getFontHeight(font));
        drawInBox(dc, slot, bounds[0], y, bounds[1] - bounds[0], font, text, Graphics.TEXT_JUSTIFY_CENTER, w / 2);
    }

    // Draw text inside [x, x + maxW] (also limited to the screen chord at y).
    // justify is TEXT_JUSTIFY_LEFT, _CENTER or _RIGHT and applies when it fits.
    function drawInBox(
        dc as Graphics.Dc,
        slot as Number,
        x as Number,
        y as Number,
        maxW as Number,
        font as Graphics.FontType,
        text as String,
        justify as Graphics.TextJustification,
        centerX as Number
    ) as Void {
        if (text.length() == 0) {
            return;
        }
        var fh = dc.getFontHeight(font);
        var chord = chordBounds(dc, y, fh);
        var left = (x > chord[0]) ? x : chord[0];
        var right = ((x + maxW) < chord[1]) ? (x + maxW) : chord[1];
        var boxW = right - left;
        if (boxW < 8) {
            return;
        }
        var tw = dc.getTextWidthInPixels(text, font);

        if (tw <= boxW) {
            forget(slot);
            var tx = left;
            if (justify == Graphics.TEXT_JUSTIFY_CENTER) {
                // Keep the requested centre if the text still fits around it.
                tx = centerX - tw / 2;
                if (tx < left) { tx = left; }
                if (tx + tw > right) { tx = right - tw; }
            } else if (justify == Graphics.TEXT_JUSTIFY_RIGHT) {
                tx = right - tw;
            }
            dc.drawText(tx, y, font, text, Graphics.TEXT_JUSTIFY_LEFT);
            return;
        }

        // Overflowing: clip and scroll.
        var overflow = tw - boxW;
        var offset = scrollOffset(slot, text, overflow);
        dc.setClip(left, y, boxW, fh);
        dc.drawText(left - offset, y, font, text, Graphics.TEXT_JUSTIFY_LEFT);
        dc.clearClip();

        _overflowSinceTick = true;
        ensureTimer();
    }

    // Horizontal [left, right] usable at a text row from y to y + h.
    // Round screens: the chord at the row edge farthest from the centre.
    function chordBounds(dc as Graphics.Dc, y as Number, h as Number) as [Number, Number] {
        var w = dc.getWidth();
        var sh = dc.getHeight();
        if (System.getDeviceSettings().screenShape != System.SCREEN_SHAPE_ROUND) {
            return [EDGE_PAD, w - EDGE_PAD];
        }
        var r = w / 2.0;
        var cy = sh / 2.0;
        var dTop = (y - cy).abs();
        var dBot = (y + h - cy).abs();
        var d = (dTop > dBot) ? dTop : dBot;
        if (d >= r) {
            return [w / 2, w / 2];
        }
        var half = Math.sqrt(r * r - d * d).toNumber() - EDGE_PAD;
        if (half < 0) {
            half = 0;
        }
        return [w / 2 - half, w / 2 + half];
    }

    private function scrollOffset(slot as Number, text as String, overflow as Number) as Number {
        var now = System.getTimer();
        var entry = _slots[slot];
        var since = now;
        if (entry != null && (entry[0] as String).equals(text)) {
            since = entry[1] as Number;
        } else {
            _slots[slot] = [text, now];
        }
        var scrollMs = (overflow * 1000) / SPEED_PX_S;
        var cycle = START_HOLD_MS + scrollMs + END_HOLD_MS;
        var t = (now - since) % cycle;
        if (t < START_HOLD_MS) {
            return 0;
        }
        t -= START_HOLD_MS;
        if (t < scrollMs) {
            return (t * SPEED_PX_S) / 1000;
        }
        return overflow;
    }

    private function forget(slot as Number) as Void {
        if (_slots.hasKey(slot)) {
            _slots.remove(slot);
        }
    }

    private function ensureTimer() as Void {
        if (!_visible || _timer != null) {
            return;
        }
        var t = new Timer.Timer();
        t.start(method(:onTick), TICK_MS, true);
        _timer = t;
    }

    private function stopTimer() as Void {
        var t = _timer;
        if (t != null) {
            t.stop();
        }
        _timer = null;
    }

    function onTick() as Void {
        if (!_visible || !_overflowSinceTick) {
            // Nothing overflowed since the last tick: go idle until a frame needs us.
            stopTimer();
            return;
        }
        _overflowSinceTick = false;
        WatchUi.requestUpdate();
    }
}
