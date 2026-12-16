import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

class MapNavView extends WatchUi.View {
    private var _trip as Dictionary;
    private var _gps as GpsTracker;
    private var _tiles as Array<Dictionary> = [] as Array<Dictionary>;
    private var _tileIdx as Number = 0;

    // Single active bitmap in RAM at any time
    private var _bitmap as Graphics.BitmapReference or WatchUi.BitmapResource or Null = null;
    private var _status as String = "";
    private var _mq as Marquee = new Marquee();
    private var _retries as Number = 0;
    private var _retryTimer as Timer.Timer? = null;
    private var _visible as Boolean = false;
    private var _inFlight as Boolean = false;
    private var _reqTileIdx as Number = -1;
    private var _pendingLoad as Boolean = false;

    function initialize(tripData as Dictionary, gpsTracker as GpsTracker, initialLeg as Number) {
        View.initialize();
        _trip = tripData;
        _gps = gpsTracker;
        if (tripData["tiles"] instanceof Array) {
            _tiles = tripData["tiles"] as Array<Dictionary>;
        }
        // Jump to the tile matching the current leg if one exists, else Overview (0)
        for (var i = 0; i < _tiles.size(); i++) {
            var t = _tiles[i] as Dictionary;
            if (t["leg"] != null && (t["leg"] as Number) == initialLeg) {
                _tileIdx = i;
                break;
            }
        }
    }

    function onShow() as Void {
        _visible = true;
        _mq.start();
        _gps.hold();
        _retries = 0;
        loadActiveTile();
    }

    function onHide() as Void {
        _visible = false;
        _mq.stop();
        _gps.release();
        cancelRetry();
        // Release active bitmap to keep RAM free
        _bitmap = null;
    }

    function nextTile() as Void {
        if (_tiles.size() > 1) {
            _tileIdx = (_tileIdx + 1) % _tiles.size();
            _retries = 0;
            loadActiveTile();
        }
    }

    function prevTile() as Void {
        if (_tiles.size() > 1) {
            _tileIdx = (_tileIdx - 1 + _tiles.size()) % _tiles.size();
            _retries = 0;
            loadActiveTile();
        }
    }

    function reloadTile() as Void {
        loadActiveTile();
    }

    private function loadActiveTile() as Void {
        cancelRetry();
        _bitmap = null;
        if (_tiles.size() == 0) {
            _status = "Vector mode";
            WatchUi.requestUpdate();
            return;
        }

        var tile = _tiles[_tileIdx] as Dictionary;
        var tripId = _trip["id"] as String;
        var tileId = tile["id"] as String;

        // 1. Check local offline storage first (instant & works underground!)
        if (tripId != null && tileId != null) {
            var cached = OfflineStore.loadTileBitmap(tripId, tileId);
            if (cached != null) {
                _bitmap = cached;
                _status = "Offline map";
                WatchUi.requestUpdate();
                return;
            }
        }

        // 2. Otherwise fetch live over Garmin Connect HTTPS bridge (at most one in flight)
        if (tile["url"] instanceof String) {
            _status = "Loading map...";
            WatchUi.requestUpdate();
            if (_inFlight) {
                _pendingLoad = true;
                return;
            }
            _inFlight = true;
            _reqTileIdx = _tileIdx;
            _pendingLoad = false;
            ApiClient.fetchMapTile(tile["url"] as String, method(:onTileLoaded));
        } else {
            _status = "Vector mode";
            WatchUi.requestUpdate();
        }
    }

    function onTileLoaded(code as Number, data as WatchUi.BitmapResource or Graphics.BitmapReference or Null) as Void {
        _inFlight = false;
        if (!_visible) {
            _pendingLoad = false;
            return;
        }
        // Discard stale response if the user swiped to another tile while this download ran.
        if (_pendingLoad || _reqTileIdx != _tileIdx) {
            _pendingLoad = false;
            loadActiveTile();
            return;
        }
        if (code == 200 && data != null) {
            _bitmap = data;
            _status = "";
        } else {
            _bitmap = null;
            // A failed map used to stay blank (route on black) with the error
            // hidden under the distance pill: retry twice, then say why.
            if (_retries < 2) {
                _retries += 1;
                _status = "Map failed · retrying";
                var t = new Timer.Timer();
                t.start(method(:onRetry), 3000 * _retries, false);
                _retryTimer = t;
            } else {
                _status = "No map (" + ApiClient.describeError(code) + ")";
            }
        }
        WatchUi.requestUpdate();
    }

    function onRetry() as Void {
        _retryTimer = null;
        if (_visible) {
            loadActiveTile();
        }
    }

    private function cancelRetry() as Void {
        var t = _retryTimer;
        if (t != null) {
            t.stop();
        }
        _retryTimer = null;
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        var bbox = getActiveBbox();

        if (_bitmap != null) {
            dc.drawBitmap(0, 0, _bitmap);
        } else if (bbox != null) {
            // Crisp offline fallback: draw vector polyline from saved trip coordinates
            drawVectorFallback(dc, bbox, w, h);
        }

        // Overlay live GPS dot + heading cone
        var goodFix = _gps.hasGoodFix(System.getTimer());
        if (goodFix && bbox != null && GeoMath.isInsideBbox(_gps.lat, _gps.lon, bbox)) {
            var pt = GeoMath.projectToTile(_gps.lat, _gps.lon, bbox, w, h);
            var px = pt[0];
            var py = pt[1];

            // Direction tick
            var hx = px + Math.round(Math.sin(_gps.headingRad) * 16.0).toNumber();
            var hy = py - Math.round(Math.cos(_gps.headingRad) * 16.0).toNumber();
            dc.setColor(0x2FD38F, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(3);
            dc.drawLine(px, py, hx, hy);

            // Outer white halo + inner emerald GPS dot
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(px, py, 8);
            dc.setColor(0x2FD38F, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(px, py, 5);
        }

        // Top: distance to the next turn, only from a fresh usable fix
        var distNext = _gps.getDistanceToTarget();
        var topText = (distNext != null) ? ("Next: " + GeoMath.formatDist(distNext)) : (goodFix ? "" : "Waiting for GPS");
        if (topText.length() > 0) {
            drawOverlayPill(dc, 1, w / 2, (h * 11) / 100, topText, goodFix ? Graphics.COLOR_WHITE : 0xF59E0B);
        }
        // Map status (loading / failed) gets its own pill so it is never hidden
        if (_status.length() > 0 && _bitmap == null) {
            drawOverlayPill(dc, 3, w / 2, (h * 21) / 100, _status, 0xCBD5E1);
        }

        // Bottom tile indicator pill
        if (_tiles.size() > 0) {
            var tile = _tiles[_tileIdx] as Dictionary;
            var lbl = (tile["lbl"] instanceof String) ? (tile["lbl"] as String) : "Map";
            var botText = lbl + " (" + (_tileIdx + 1).toString() + "/" + _tiles.size().toString() + ")";
            drawOverlayPill(dc, 2, w / 2, (h * 86) / 100, botText, 0xE8EAED);
        }
    }

    private function getActiveBbox() as Array<Numeric>? {
        if (_tiles.size() > 0) {
            var tile = _tiles[_tileIdx] as Dictionary;
            if (tile["bbox"] instanceof Array && (tile["bbox"] as Array).size() == 4) {
                return tile["bbox"] as Array<Numeric>;
            }
        }
        // Compute bbox from saved polyline if no tiles exist
        var poly = _trip["poly"];
        if (poly instanceof Array && (poly as Array).size() >= 2) {
            var arr = poly as Array;
            var first = arr[0] as Array;
            var minLat = (first[0] as Numeric).toDouble();
            var maxLat = minLat;
            var minLon = (first[1] as Numeric).toDouble();
            var maxLon = minLon;
            for (var i = 1; i < arr.size(); i++) {
                var p = arr[i] as Array;
                var la = (p[0] as Numeric).toDouble();
                var lo = (p[1] as Numeric).toDouble();
                if (la < minLat) { minLat = la; }
                if (la > maxLat) { maxLat = la; }
                if (lo < minLon) { minLon = lo; }
                if (lo > maxLon) { maxLon = lo; }
            }
            var padLat = (maxLat - minLat) * 0.15d + 0.001d;
            var padLon = (maxLon - minLon) * 0.15d + 0.001d;
            return [minLat - padLat, minLon - padLon, maxLat + padLat, maxLon + padLon];
        }
        return null;
    }

    private function drawVectorFallback(dc as Graphics.Dc, bbox as Array<Numeric>, w as Number, h as Number) as Void {
        var poly = _trip["poly"];
        if (!(poly instanceof Array) || (poly as Array).size() < 2) {
            return;
        }
        var arr = poly as Array;
        dc.setColor(0x2FD38F, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(4);
        var prev = arr[0] as Array;
        var p0 = GeoMath.projectToTile((prev[0] as Numeric).toDouble(), (prev[1] as Numeric).toDouble(), bbox, w, h);
        for (var i = 1; i < arr.size(); i++) {
            var cur = arr[i] as Array;
            var p1 = GeoMath.projectToTile((cur[0] as Numeric).toDouble(), (cur[1] as Numeric).toDouble(), bbox, w, h);
            dc.drawLine(p0[0], p0[1], p1[0], p1[1]);
            p0 = p1;
        }
        dc.setPenWidth(1);
    }

    // Pill sized to the text but never wider than the round screen allows at
    // that height; longer text scrolls inside it.
    private function drawOverlayPill(dc as Graphics.Dc, slot as Number, cx as Number, cy as Number, text as String, color as Number) as Void {
        var font = Graphics.FONT_XTINY;
        var fh = dc.getFontHeight(font);
        var ph = fh + 8;
        var chord = _mq.chordBounds(dc, cy - ph / 2, ph);
        var maxPw = chord[1] - chord[0];
        var pw = dc.getTextWidthInPixels(text, font) + 22;
        if (pw > maxPw) {
            pw = maxPw;
        }
        dc.setColor(0x1C2128, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(cx - pw / 2, cy - ph / 2, pw, ph, ph / 2);
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        _mq.drawInBox(dc, slot, cx - pw / 2 + 11, cy - fh / 2, pw - 22, font, text, Graphics.TEXT_JUSTIFY_CENTER, cx);
    }
}

class MapNavDelegate extends WatchUi.BehaviorDelegate {
    private var _view as MapNavView;

    function initialize(view as MapNavView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onNextPage() as Boolean {
        _view.nextTile();
        return true;
    }

    function onPreviousPage() as Boolean {
        _view.prevTile();
        return true;
    }

    function onSelect() as Boolean {
        _view.nextTile();
        return true;
    }
}
