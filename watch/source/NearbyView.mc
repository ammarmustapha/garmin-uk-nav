import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Timer;
import Toybox.WatchUi;

class NearbyView extends WatchUi.View {
    private var _gps as GpsTracker;
    private var _status as String = "Finding nearby stops...";
    private var _stops as Array<Dictionary> = [] as Array<Dictionary>;
    private var _index as Number = 0;
    private var _mq as Marquee = new Marquee();
    private var _gpsTimer as Timer.Timer? = null;
    private var _gpsWaitTicks as Number = 0;

    function initialize(gps as GpsTracker) {
        View.initialize();
        _gps = gps;
    }

    function onShow() as Void {
        _mq.start();
        _gps.refresh();
        refresh();
    }

    function onHide() as Void {
        _mq.stop();
        stopGpsWait();
    }

    private function stopGpsWait() as Void {
        if (_gpsTimer != null) {
            (_gpsTimer as Timer.Timer).stop();
            _gpsTimer = null;
        }
    }

    function onGpsWait() as Void {
        if (_gps.hasFix) {
            stopGpsWait();
            refresh();
            return;
        }
        _gpsWaitTicks++;
        if (_gpsWaitTicks % 5 == 0) {
            _gps.refresh();
        }
    }

    function refresh() as Void {
        if (!_gps.hasFix) {
            // Never look up stops around the built-in default position.
            _status = "Waiting for GPS...";
            WatchUi.requestUpdate();
            if (_gpsTimer == null) {
                _gpsWaitTicks = 0;
                _gps.refresh();
                var t = new Timer.Timer();
                t.start(method(:onGpsWait), 1000, true);
                _gpsTimer = t;
            }
            return;
        }
        _status = "Loading departures...";
        WatchUi.requestUpdate();
        ApiClient.fetchNearby(_gps.lat, _gps.lon, method(:onNearbyResponse));
    }

    function nextStop() as Void {
        if (_stops.size() > 0) {
            _index = (_index + 1) % _stops.size();
            WatchUi.requestUpdate();
        }
    }

    function prevStop() as Void {
        if (_stops.size() > 0) {
            _index = (_index - 1 + _stops.size()) % _stops.size();
            WatchUi.requestUpdate();
        }
    }

    function onNearbyResponse(code as Number, data as Dictionary or String or Null) as Void {
        if (code == 200 && data instanceof Dictionary) {
            var d = data as Dictionary;
            if (d["stops"] instanceof Array) {
                _stops = d["stops"] as Array<Dictionary>;
                _index = 0;
                _status = (_stops.size() == 0) ? "No stops nearby" : "";
            } else {
                _status = "No stops nearby";
            }
        } else {
            _status = ApiClient.describeError(code);
        }
        WatchUi.requestUpdate();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        if (_stops.size() == 0) {
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            _mq.drawCentered(dc, 1, h / 2 - dc.getFontHeight(Graphics.FONT_SMALL) / 2, Graphics.FONT_SMALL, _status);
            return;
        }

        var stop = _stops[_index] as Dictionary;
        var name = (stop["n"] instanceof String) ? (stop["n"] as String) : "Stop";
        var dist = GeoMath.isNum(stop["dist"]) ? GeoMath.formatDist(stop["dist"] as Numeric) : "";
        var header = (_index + 1).toString() + "/" + _stops.size().toString() + " · " + dist;

        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 10) / 100, Graphics.FONT_XTINY, header, Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        // Long stop names ("Northumberland Avenue / Trafalgar Square") scroll.
        _mq.drawCentered(dc, 2, (h * 19) / 100, Graphics.FONT_SMALL, name);

        var deps = stop["deps"];
        if (!(deps instanceof Array) || (deps as Array).size() == 0) {
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w / 2, h / 2, Graphics.FONT_SMALL, "No live departures", Graphics.TEXT_JUSTIFY_CENTER);
            return;
        }

        var depArr = deps as Array;
        var maxRows = depArr.size() < 3 ? depArr.size() : 3;
        var rowH = (h * 18) / 100;
        var startY = (h * 34) / 100;
        var padX = (w * 12) / 100;

        for (var i = 0; i < maxRows; i++) {
            var dep = depArr[i] as Dictionary;
            var y = startY + i * rowH;
            var col = GeoMath.parseHexColor(dep["c"] as String?, 0x0098D4);

            // Coloured vertical bar
            dc.setColor(col, Graphics.COLOR_TRANSPARENT);
            dc.fillRoundedRectangle(padX, y + 4, 8, rowH - 12, 3);

            var ln = (dep["ln"] instanceof String) ? (dep["ln"] as String) : "";
            var dir = (dep["dir"] instanceof String) ? (dep["dir"] as String) : "";
            var mins = GeoMath.isNum(dep["min"]) ? (dep["min"] as Numeric).toNumber() : 0;
            var minStr = (mins <= 0) ? "Due" : (mins.toString() + "m");

            // Text column runs from the bar to just left of the countdown.
            var textX = padX + 16;
            var minW = dc.getTextWidthInPixels(minStr, Graphics.FONT_SMALL);
            var textW = (w - padX - minW - 8) - textX;

            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            _mq.drawInBox(dc, 10 + i * 2, textX, y + 2, textW, Graphics.FONT_TINY, ln, Graphics.TEXT_JUSTIFY_LEFT, textX);

            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            _mq.drawInBox(dc, 11 + i * 2, textX, y + (rowH / 2), textW, Graphics.FONT_XTINY, dir, Graphics.TEXT_JUSTIFY_LEFT, textX);

            dc.setColor(0x22C55E, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w - padX, y + (rowH / 4), Graphics.FONT_SMALL, minStr, Graphics.TEXT_JUSTIFY_RIGHT);
        }
    }
}

class NearbyDelegate extends WatchUi.BehaviorDelegate {
    private var _view as NearbyView;

    function initialize(view as NearbyView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onNextPage() as Boolean {
        _view.nextStop();
        return true;
    }

    function onPreviousPage() as Boolean {
        _view.prevStop();
        return true;
    }

    function onSelect() as Boolean {
        _view.refresh();
        return true;
    }
}
