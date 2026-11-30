import Toybox.Attention;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// Full-screen turn-by-turn guidance for a whole trip: walking legs with a
// banner + following map, transit legs with a stop countdown, then arrival.
//
// Battery: continuous GPS (gps.hold) and the 1 s timer exist only while this
// view is visible; both stop in onHide.
class NavigateView extends WatchUi.View {
    // Colours (our own palette: navy banner, cyan route, amber warnings)
    const C_BANNER = 0x0B1324;
    const C_STRIP = 0x0B1324;
    const C_ROUTE = 0x22D3EE;
    const C_ROUTE_CASE = 0x001018;
    const C_ME = 0x3B82F6;
    const C_WARN = 0xF59E0B;
    const C_OK = 0x22C55E;
    const C_DIM = 0x94A3B8;

    const NAV_Z = 17;
    const WALK_MPS = 1.3f;

    var trip as Dictionary;
    var legIndex as Number = 0;
    private var _gps as GpsTracker;
    private var _legs as Array<Dictionary> = [] as Array<Dictionary>;
    private var _tripId as String? = null;
    private var _navSig as String? = null;

    // Current leg
    private var _isWalk as Boolean = true;
    private var _path as NavPath? = null;
    private var _steps as NavSteps? = null;
    private var _turns as Array = [] as Array;
    private var _legEnd as Array<Double>? = null;
    private var _seg as Number = 0;
    private var _along as Float = 0.0f;
    private var _perp as Float = 0.0f;
    private var _distToTurn as Float = -1.0f;
    private var _offSince as Number = -1;
    private var _frameHdg as Float = 0.0f;
    private var _userHdg as Float = 0.0f;

    // Transit leg
    private var _stops as Array = [] as Array;
    private var _stopPath as NavPath? = null;
    private var _stopAlong as Array<Float> = [] as Array<Float>;
    private var _stopsLeft as Number = 0;
    private var _stopsByGps as Boolean = false;
    private var _transitAlerted as Number = 0;
    private var _depMin as Number = -1;
    private var _legStartMs as Number = 0;
    private var _arrMin as Number = -1;

    // Flow
    private var _arrived as Boolean = false;
    private var _arrivedAt as String = "";
    private var _rerouting as Boolean = false;
    private var _lastRerouteMs as Number = -100000;
    private var _offMsg as String = "";
    private var _showPreview as Boolean = false;
    private var _flash as String = "";
    private var _flashUntil as Number = 0;

    // Following map tile
    private var _tile as WatchUi.BitmapResource or Graphics.BitmapReference or Null = null;
    private var _tileStatic as Boolean = false;
    private var _tileBbox as Array<Numeric>? = null;
    private var _tileLat as Double = 0.0d;
    private var _tileLon as Double = 0.0d;
    private var _tileHdg as Float = 0.0f;
    private var _pendLat as Double = 0.0d;
    private var _pendLon as Double = 0.0d;
    private var _pendHdg as Float = 0.0f;
    private var _pendLeg as Number = -1;
    private var _tileInFlight as Boolean = false;
    private var _lastTileReqMs as Number = -100000;
    private var _tileRetryAt as Number = 0;
    private var _tileFails as Number = 0;
    private var _forceTile as Boolean = false;
    var tilesLoaded as Number = 0;

    private var _visible as Boolean = false;
    private var _timer as Timer.Timer? = null;
    private var _mq as Marquee = new Marquee();

    // Layout
    private var _w as Number = 454;
    private var _h as Number = 454;
    private var _bannerH as Number = 130;
    private var _bandTop as Number = 130;
    private var _bandBot as Number = 364;
    private var _ax as Number = 227;
    private var _ay as Number = 316;

    function initialize(tripData as Dictionary, gps as GpsTracker, startLeg as Number) {
        View.initialize();
        trip = tripData;
        _gps = gps;
        if (trip["legs"] instanceof Array) {
            _legs = trip["legs"] as Array<Dictionary>;
        }
        _tripId = (trip["id"] instanceof String) ? (trip["id"] as String) : null;
        _navSig = (trip["nt"] instanceof String) ? (trip["nt"] as String) : null;
        legIndex = (startLeg >= 0 && startLeg < _legs.size()) ? startLeg : 0;
        enterLeg();
    }

    function onLayout(dc as Graphics.Dc) as Void {
        _w = dc.getWidth();
        _h = dc.getHeight();
        _bannerH = (_h * 36) / 100;
        _bandTop = _bannerH;
        _bandBot = (_h * 76) / 100;
        _ax = _w / 2;
        _ay = _bandTop + ((_bandBot - _bandTop) * 78) / 100;
    }

    function onShow() as Void {
        _visible = true;
        _mq.start();
        // Navigate does its own alerts; silence the journey screen's waypoint buzz.
        _gps.setNextWaypoint("", null, null);
        _gps.setListener(method(:onGps));
        _gps.hold();
        var t = new Timer.Timer();
        t.start(method(:onTick), 1000, true);
        _timer = t;
        _forceTile = true;
        update();
        WatchUi.requestUpdate();
    }

    function onHide() as Void {
        _visible = false;
        _mq.stop();
        var t = _timer;
        if (t != null) {
            t.stop();
        }
        _timer = null;
        _gps.setListener(null);
        _gps.release();
        // Free the bitmap while hidden.
        _tile = null;
        _tileStatic = false;
    }

    function onGps() as Void {
        if (_visible) {
            update();
        }
    }

    function onTick() as Void {
        if (_visible) {
            update();
            WatchUi.requestUpdate();
        }
    }

    // ------------------------------------------------------------------
    // Leg setup
    // ------------------------------------------------------------------

    private function currentLeg() as Dictionary? {
        if (legIndex < 0 || legIndex >= _legs.size()) {
            return null;
        }
        return _legs[legIndex];
    }

    private function enterLeg() as Void {
        _path = null;
        _steps = null;
        _turns = [] as Array;
        _legEnd = null;
        _seg = 0;
        _along = 0.0f;
        _perp = 0.0f;
        _distToTurn = -1.0f;
        _offSince = -1;
        _offMsg = "";
        _stopPath = null;
        _stopAlong = [] as Array<Float>;
        _stops = [] as Array;
        _transitAlerted = 0;
        _stopsByGps = false;
        _forceTile = true;
        _tile = null;
        _tileStatic = false;
        _legStartMs = System.getTimer();

        var leg = currentLeg();
        if (leg == null) {
            return;
        }
        var m = (leg["m"] instanceof String) ? (leg["m"] as String) : "walk";
        _isWalk = m.equals("walk") || m.equals("cycle");

        var pts = [] as Array<Array<Double>>;
        if (leg["p"] instanceof Array) {
            pts = NavLogic.decodePoly(leg["p"] as Array);
        }
        if (leg["turns"] instanceof Array) {
            _turns = leg["turns"] as Array;
        }

        if (_isWalk) {
            if (pts.size() < 2) {
                pts = turnPoints();
            }
            if (pts.size() >= 2) {
                var path = new NavPath(pts);
                _path = path;
                _legEnd = pts[pts.size() - 1];
                var tp = turnPoints();
                if (tp.size() == 0) {
                    tp = [pts[pts.size() - 1]] as Array<Array<Double>>;
                    _turns = [[pts[pts.size() - 1][0], pts[pts.size() - 1][1], "Arrive", 0, "arr", "", legTo()]] as Array;
                }
                _steps = new NavSteps(path, tp);
            }
        } else {
            if (leg["stops"] instanceof Array) {
                _stops = leg["stops"] as Array;
            }
            _depMin = NavLogic.parseHHMM(leg["dep"] as String?);
            _arrMin = NavLogic.parseHHMM(leg["arr"] as String?);
            _stopsLeft = _stops.size();
            setUpStopChain(leg, pts);
        }
    }

    private function turnPoints() as Array<Array<Double>> {
        var out = [] as Array<Array<Double>>;
        for (var i = 0; i < _turns.size(); i++) {
            var t = _turns[i];
            if (t instanceof Array && (t as Array).size() >= 2) {
                var ta = t as Array;
                out.add([(ta[0] as Numeric).toDouble(), (ta[1] as Numeric).toDouble()] as Array<Double>);
            }
        }
        return out;
    }

    // Boarding point + each stop's coordinates, for counting stops from GPS.
    private function setUpStopChain(leg as Dictionary, legPts as Array<Array<Double>>) as Void {
        if (!(leg["sp"] instanceof Array)) {
            return;
        }
        var sp = NavLogic.decodePoly(leg["sp"] as Array);
        if (sp.size() == 0 || sp.size() != _stops.size()) {
            return; // incomplete: timetable only
        }
        // Prefer the train's own route: TfL stop coordinates can be a station
        // hub centroid hundreds of metres from the platforms, so project each
        // stop onto the line and end the last stop at the line's end.
        if (legPts.size() >= 2) {
            var lp = new NavPath(legPts);
            var hint = 0;
            var prevA = 0.0f;
            for (var k = 0; k < sp.size(); k++) {
                var a = (k == sp.size() - 1) ? lp.total : lp.alongOf(sp[k][0], sp[k][1], hint);
                hint = lp.lastSeg;
                if (a < prevA) { a = prevA; }
                prevA = a;
                _stopAlong.add(a);
            }
            _stopPath = lp;
            return;
        }
        var board = null as Array<Double>?;
        if (legPts.size() > 0) {
            board = legPts[0];
        } else if (legIndex > 0) {
            var prev = _legs[legIndex - 1];
            if (prev["p"] instanceof Array) {
                var pp = NavLogic.decodePoly(prev["p"] as Array);
                if (pp.size() > 0) {
                    board = pp[pp.size() - 1];
                }
            }
        }
        var chain = [] as Array<Array<Double>>;
        if (board != null) {
            chain.add(board);
        }
        for (var i = 0; i < sp.size(); i++) {
            chain.add(sp[i]);
        }
        if (chain.size() < 2) {
            return;
        }
        var path = new NavPath(chain);
        _stopPath = path;
        var offset = (board != null) ? 1 : 0;
        for (var j = 0; j < sp.size(); j++) {
            _stopAlong.add(path.cum[j + offset]);
        }
    }

    private function legTo() as String {
        var leg = currentLeg();
        if (leg != null && leg["to"] instanceof String) {
            return NavLogic.niceName(leg["to"] as String);
        }
        return (trip["to"] instanceof String) ? NavLogic.niceName(trip["to"] as String) : "Destination";
    }

    // ------------------------------------------------------------------
    // Navigation update (GPS callback and 1 s tick)
    // ------------------------------------------------------------------

    function update() as Void {
        if (_arrived) {
            return;
        }
        var now = System.getTimer();
        var fix = _gps.hasGoodFix(now);
        if (_isWalk) {
            updateWalk(now, fix);
        } else {
            updateTransit(now, fix);
        }
    }

    private function updateWalk(now as Number, fix as Boolean) as Void {
        var path = _path;
        var steps = _steps;
        if (path == null || steps == null) {
            return;
        }
        if (!fix) {
            // No position yet: show the streets around the start of the walk
            // (route-up) instead of a black map, then follow once a fix arrives.
            _frameHdg = path.bearingAt(_seg);
            maybeFetchTile(now, path.lat0, path.lon0);
            return;
        }
        var xy = path.toXY(_gps.lat, _gps.lon);
        _perp = path.project(xy[0], xy[1], _seg);
        _seg = path.lastSeg;
        _along = path.lastAlong;

        // Steps
        var cur = steps.current;
        var dCur = turnDistance(cur);
        var dNext = (cur + 1 < steps.count()) ? turnDistance(cur + 1) : -1.0f;
        if (steps.update(_along, dCur, dNext)) {
            _showPreview = false;
        }
        cur = steps.current;
        _distToTurn = (_perp < 25.0f) ? steps.distanceToCurrent(_along) : turnDistance(cur);

        var lvl = NavLogic.alertFor(_distToTurn, steps.fired, steps.approachLength());
        if (lvl > 0) {
            steps.fired = lvl;
            // Arrival turn has its own (leg) alert below.
            if (!isArriveTurn(cur) || lvl < 3) {
                alert(lvl);
            }
        }

        // End of the walking leg
        var endD = 1.0e9f;
        var end = _legEnd;
        if (end != null) {
            endD = GeoMath.haversineMeters(_gps.lat, _gps.lon, end[0], end[1]);
        }
        // Not in the first seconds of a leg (e.g. still at a station's hub
        // coordinate right after the train), unless the walk is tiny.
        var settled = (now - _legStartMs) > 15000 || path.total < 40.0f;
        if (settled && ((path.total - _along <= NavLogic.ARRIVE_M && _perp < 30.0f) || endD <= NavLogic.ARRIVE_M)) {
            finishLeg();
            return;
        }

        // Heading-up frame: follow the route when on it (steadier than GPS course at walking pace).
        var gpsHdg = _gps.headingDeg();
        var moving = _gps.speed > 0.6f;
        if (_perp < 25.0f) {
            // On the route: snap to it (GPS course at walking pace is noisy).
            _frameHdg = path.bearingAt(_seg);
            _userHdg = _frameHdg;
        } else {
            if (moving) {
                _frameHdg = gpsHdg;
            }
            _userHdg = moving ? gpsHdg : _frameHdg;
        }

        // Off route
        _offSince = NavLogic.offRouteSince(_perp, _gps.accuracyMeters(), _offSince, now);
        if (NavLogic.isOffRoute(_offSince, now)) {
            if (!_rerouting && (now - _lastRerouteMs) > 20000) {
                startReroute(now);
            }
        } else if (_offSince < 0) {
            _offMsg = "";
        }

        maybeFetchTile(now, _gps.lat, _gps.lon);
    }

    private function updateTransit(now as Number, fix as Boolean) as Void {
        var n = _stops.size();
        var left = n;
        _stopsByGps = false;
        var sp = _stopPath;
        if (fix && sp != null && _stopAlong.size() == n) {
            var xy = sp.toXY(_gps.lat, _gps.lon);
            var perp = sp.project(xy[0], xy[1], 0);
            if (perp < 600.0f) {
                left = NavLogic.stopsLeftByAlong(_stopAlong, sp.lastAlong, 120.0f);
                _stopsByGps = true;
            }
        }
        if (!_stopsByGps) {
            left = NavLogic.stopsLeftByTimetable(n, _depMin, _arrMin, nowSec());
        }
        _stopsLeft = left;

        if (n > 1 && left == 1 && _transitAlerted < 1) {
            _transitAlerted = 1;
            alert(4);
            flash("Next stop: get off", 6000);
        } else if (left == 0 && _transitAlerted < 2) {
            _transitAlerted = 2;
            alert(4);
            flash("Get off now", 8000);
        }

        // Carry on into the next leg once off the train: by GPS near the next
        // walk, or by the clock 2 min after the timetabled arrival.
        if (left == 0) {
            var nextReady = false;
            if (fix && _gps.speed < 3.0f && legIndex + 1 < _legs.size()) {
                var next = _legs[legIndex + 1];
                if (next["p"] instanceof Array) {
                    var np = NavLogic.decodePoly(next["p"] as Array);
                    if (np.size() > 0) {
                        var d = GeoMath.haversineMeters(_gps.lat, _gps.lon, np[0][0], np[0][1]);
                        nextReady = d < 150.0f;
                    }
                }
            }
            if (!nextReady && _arrMin >= 0) {
                nextReady = NavLogic.minutesBetween(_arrMin, nowSec() / 60) >= 2;
            }
            if (nextReady || legIndex + 1 >= _legs.size()) {
                finishLeg();
            }
        }
    }

    private function turnDistance(i as Number) as Float {
        if (i < 0 || i >= _turns.size()) {
            return -1.0f;
        }
        var t = _turns[i] as Array;
        return GeoMath.haversineMeters(_gps.lat, _gps.lon, (t[0] as Numeric).toDouble(), (t[1] as Numeric).toDouble());
    }

    private function isArriveTurn(i as Number) as Boolean {
        return "arr".equals(turnField(i, 4));
    }

    private function turnField(i as Number, f as Number) as String? {
        if (i < 0 || i >= _turns.size()) {
            return null;
        }
        var t = _turns[i];
        if (!(t instanceof Array) || (t as Array).size() <= f) {
            return null;
        }
        var v = (t as Array)[f];
        return (v instanceof String) ? (v as String) : null;
    }

    private function finishLeg() as Void {
        if (legIndex + 1 < _legs.size()) {
            legIndex += 1;
            enterLeg();
            alert(4);
            var leg = currentLeg();
            if (leg != null) {
                flash(_isWalk ? "Walk to " + legTo() : "Board " + lineName(leg), 5000);
            }
        } else {
            _arrived = true;
            var ct = System.getClockTime();
            _arrivedAt = ct.hour.format("%02d") + ":" + ct.min.format("%02d");
            alert(5);
            _tile = null;
        }
        WatchUi.requestUpdate();
    }

    // Swipe up / down: skip forward or back a leg (e.g. already on the train).
    function manualLeg(delta as Number) as Void {
        var next = legIndex + delta;
        if (_arrived && delta < 0) {
            _arrived = false;
            next = legIndex;
        }
        if (next < 0 || next >= _legs.size()) {
            return;
        }
        legIndex = next;
        enterLeg();
        update();
        WatchUi.requestUpdate();
    }

    function togglePreview() as Void {
        _showPreview = !_showPreview;
        WatchUi.requestUpdate();
    }

    private function flash(text as String, ms as Number) as Void {
        _flash = text;
        _flashUntil = System.getTimer() + ms;
    }

    private function nowSec() as Number {
        var ct = System.getClockTime();
        return ct.hour * 3600 + ct.min * 60 + ct.sec;
    }

    // ------------------------------------------------------------------
    // Alerts
    // ------------------------------------------------------------------

    // 1: ~100 m, 2: ~25 m, 3: at the turn, 4: strong (stop / leg change), 5: arrival
    private function alert(kind as Number) as Void {
        var vibes = [new Attention.VibeProfile(60, 150)] as Array<Attention.VibeProfile>;
        var tone = Attention.TONE_ALERT_LO;
        if (kind == 2) {
            vibes = [new Attention.VibeProfile(80, 180), new Attention.VibeProfile(0, 120), new Attention.VibeProfile(80, 180)] as Array<Attention.VibeProfile>;
            tone = Attention.TONE_ALERT_HI;
        } else if (kind == 3) {
            vibes = [new Attention.VibeProfile(100, 450)] as Array<Attention.VibeProfile>;
            tone = Attention.TONE_LOUD_BEEP;
        } else if (kind == 4) {
            vibes = [
                new Attention.VibeProfile(100, 400), new Attention.VibeProfile(0, 150),
                new Attention.VibeProfile(100, 400), new Attention.VibeProfile(0, 150),
                new Attention.VibeProfile(100, 400)
            ] as Array<Attention.VibeProfile>;
            tone = Attention.TONE_INTERVAL_ALERT;
        } else if (kind == 5) {
            vibes = [new Attention.VibeProfile(100, 300), new Attention.VibeProfile(0, 100), new Attention.VibeProfile(100, 600)] as Array<Attention.VibeProfile>;
            tone = Attention.TONE_SUCCESS;
        }
        if (Attention has :vibrate) {
            Attention.vibrate(vibes);
        }
        if (Attention has :playTone) {
            try {
                Attention.playTone(tone);
            } catch (e) {
            }
        }
        if (Attention has :backlight) {
            try {
                Attention.backlight(true);
            } catch (e2) {
                // BacklightOnTooLongException: the screen is on anyway.
            }
        }
    }

    // ------------------------------------------------------------------
    // Reroute
    // ------------------------------------------------------------------

    private function startReroute(now as Number) as Void {
        var end = _legEnd;
        if (end == null) {
            return;
        }
        if (!ApiClient.isPhoneConnected()) {
            _offMsg = "Off route · no phone";
            _lastRerouteMs = now;
            return;
        }
        _rerouting = true;
        _lastRerouteMs = now;
        ApiClient.reroute(_gps.lat, _gps.lon, end[0], end[1], _tripId, legIndex, legTo(), method(:onReroute));
        WatchUi.requestUpdate();
    }

    function onReroute(code as Number, data as Dictionary or String or Null) as Void {
        _rerouting = false;
        _lastRerouteMs = System.getTimer();
        var leg = currentLeg();
        if (code == 200 && data instanceof Dictionary && leg != null && _isWalk) {
            var d = data as Dictionary;
            if (d["turns"] instanceof Array && d["p"] instanceof Array) {
                leg["turns"] = d["turns"];
                leg["p"] = d["p"];
                if (d["dist"] != null) { leg["dist"] = d["dist"]; }
                if (d["mins"] != null) { leg["mins"] = d["mins"]; }
                enterLeg();
                flash("New route", 3000);
                alert(1);
                update();
            }
        } else {
            _offMsg = "Off route";
        }
        WatchUi.requestUpdate();
    }

    // ------------------------------------------------------------------
    // Following map tiles
    // ------------------------------------------------------------------

    // cLat/cLon: the map centre (the position, or the walk's start before a fix).
    private function maybeFetchTile(now as Number, cLat as Double, cLon as Double) as Void {
        if (!_isWalk || !_visible || _tileInFlight || now < _tileRetryAt) {
            return;
        }
        if (!ApiClient.isPhoneConnected()) {
            useStaticTile();
            return;
        }
        var live = _tile != null && !_tileStatic;
        var moved = live ? GeoMath.haversineMeters(_tileLat, _tileLon, cLat, cLon) : 0.0f;
        var turned = live ? NavLogic.headingDelta(_tileHdg, _frameHdg) : 0.0f;
        var since = now - _lastTileReqMs;
        var want = NavLogic.needNewTile(live, moved, turned, since, _tileInFlight);
        if (_forceTile && since >= 3000) {
            want = true;
        }
        if (!want) {
            return;
        }
        _forceTile = false;
        _tileInFlight = true;
        _lastTileReqMs = now;
        // Round the heading so small wobbles reuse server-side work.
        var hdg = (Math.round(_frameHdg / 5.0f) * 5.0f).toFloat();
        _pendLat = cLat;
        _pendLon = cLon;
        _pendHdg = hdg;
        _pendLeg = legIndex;
        var bandH = _bandBot - _bandTop;
        var params = {
            "lat" => _pendLat.format("%.5f"),
            "lon" => _pendLon.format("%.5f"),
            "hdg" => hdg.toNumber().toString(),
            "z" => NAV_Z.toString(),
            "w" => _w.toString(),
            "h" => bandH.toString(),
            "ay" => (_ay - _bandTop).toString(),
            "sw" => _w.toString(),
            "top" => _bandTop.toString(),
            "leg" => legIndex.toString()
        };
        ApiClient.fetchNavTile(params, _tripId, _navSig, _w, bandH, method(:onTile));
    }

    function onTile(code as Number, data as WatchUi.BitmapResource or Graphics.BitmapReference or Null) as Void {
        _tileInFlight = false;
        if (code == 200 && data != null) {
            _tileFails = 0;
            if (_visible && _pendLeg == legIndex && _isWalk) {
                _tile = data;
                _tileStatic = false;
                _tileLat = _pendLat;
                _tileLon = _pendLon;
                _tileHdg = _pendHdg;
                tilesLoaded++;
            }
        } else {
            // Failed (HTTP error, timeout or an image the watch couldn't decode).
            // Retry soon once; from the second failure the map is "offline": drop
            // the stale heading-up tile so the route and arrow keep turning with
            // the walker, drawn natively (over the saved trip map if there is one).
            _tileFails++;
            _tileRetryAt = System.getTimer() + NavLogic.tileRetryMs(_tileFails);
            if (NavLogic.mapOffline(_tileFails) && _tile != null && !_tileStatic) {
                _tile = null;
            }
            if (_tile == null) {
                useStaticTile();
            }
        }
        WatchUi.requestUpdate();
    }

    // Offline: the north-up map saved with the trip for this leg, if any.
    private function useStaticTile() as Void {
        if (_tile != null || _tripId == null) {
            return;
        }
        var tiles = trip["tiles"];
        if (!(tiles instanceof Array)) {
            return;
        }
        var arr = tiles as Array;
        for (var i = 0; i < arr.size(); i++) {
            var t = arr[i];
            if (!(t instanceof Dictionary)) {
                continue;
            }
            var td = t as Dictionary;
            if (td["leg"] == legIndex && td["bbox"] instanceof Array && td["id"] instanceof String) {
                var bmp = OfflineStore.loadTileBitmap(_tripId as String, td["id"] as String);
                if (bmp != null) {
                    _tile = bmp;
                    _tileStatic = true;
                    _tileBbox = td["bbox"] as Array<Numeric>;
                }
                return;
            }
        }
    }

    // ------------------------------------------------------------------
    // Drawing
    // ------------------------------------------------------------------

    function onUpdate(dc as Graphics.Dc) as Void {
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();
        if (_legs.size() == 0) {
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.drawText(_w / 2, _h / 2, Graphics.FONT_SMALL, "No route", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            return;
        }
        if (_arrived) {
            drawArrival(dc);
            return;
        }
        if (_isWalk) {
            drawWalkMap(dc);
            drawWalkBanner(dc);
            drawBottomStrip(dc);
        } else {
            drawTransit(dc);
        }
        if (_flash.length() > 0 && System.getTimer() < _flashUntil) {
            var fy = _isWalk ? _bandTop + 26 : (_h * 80) / 100;
            drawPill(dc, 7, _w / 2, fy, _flash, Graphics.COLOR_WHITE, 0x1E293B);
        }
    }

    // Metres per screen pixel for the frame in use.
    private function framePixelScale(lat as Double) as Float {
        var mpp = (156543.03392d * Math.cos(lat * Math.PI / 180.0d) / Math.pow(2, NAV_Z)).toFloat();
        if (_tileStatic && _tileBbox != null) {
            var bb = _tileBbox as Array<Numeric>;
            var lonSpan = (bb[3] as Numeric).toFloat() - (bb[1] as Numeric).toFloat();
            mpp = (lonSpan * NavLogic.M_PER_DEG_LAT * Math.cos(lat * Math.PI / 180.0d) / _w).toFloat();
        }
        return mpp;
    }

    // Position on screen of (lat, lon) with the walker at (_ax, _ay), heading `hdg` up.
    private function toScreen(lat as Double, lon as Double, cLat as Double, cLon as Double, hdg as Float, mpp as Float) as Array<Number> {
        var kx = (NavLogic.M_PER_DEG_LAT * Math.cos(cLat * Math.PI / 180.0d)).toFloat();
        var e = ((lon - cLon) * kx).toFloat();
        var n = ((lat - cLat) * NavLogic.M_PER_DEG_LAT).toFloat();
        var r = hdg * Math.PI / 180.0f;
        var c = Math.cos(r).toFloat();
        var s = Math.sin(r).toFloat();
        var x = (e * c - n * s) / mpp;
        var y = -(e * s + n * c) / mpp;
        return [_ax + x.toNumber(), _ay + y.toNumber()] as Array<Number>;
    }

    private function drawWalkMap(dc as Graphics.Dc) as Void {
        var now = System.getTimer();
        var fix = _gps.hasGoodFix(now);
        var cLat = _gps.lat;
        var cLon = _gps.lon;
        var path = _path;
        if (!fix && path != null) {
            // No position yet: show the route from its start.
            cLat = path.lat0;
            cLon = path.lon0;
        }
        var hdg = _frameHdg;
        if (_tile != null) {
            hdg = _tileStatic ? 0.0f : _tileHdg;
        }
        var mpp = framePixelScale(cLat);

        dc.setClip(0, _bandTop, _w, _bandBot - _bandTop);

        // Base map
        var tile = _tile;
        if (tile != null) {
            if (_tileStatic) {
                var bb = _tileBbox as Array<Numeric>;
                var pt = GeoMath.projectToTile(cLat, cLon, bb, _w, _h);
                dc.drawBitmap(_ax - pt[0], _ay - pt[1], tile);
            } else {
                var anchor = toScreen(_tileLat, _tileLon, cLat, cLon, hdg, mpp);
                dc.drawBitmap(anchor[0] - _w / 2, anchor[1] - (_ay - _bandTop), tile);
            }
        }

        // Route ahead, drawn natively so it moves smoothly between tiles
        if (path != null && path.size() >= 2) {
            var kx = path.kx;
            var startI = (_seg > 0) ? _seg : 0;
            var pts = [] as Array<Array<Number>>;
            if (fix && _perp < 25.0f) {
                // Start at the walker's point on the route.
                pts.add([_ax, _ay] as Array<Number>);
                startI = _seg + 1;
            }
            for (var i = startI; i < path.size(); i++) {
                var lat = path.lat0 + (path.ys[i] / NavLogic.M_PER_DEG_LAT).toDouble();
                var lon = path.lon0 + (path.xs[i] / kx).toDouble();
                pts.add(toScreen(lat, lon, cLat, cLon, hdg, mpp));
            }
            for (var pass = 0; pass < 2; pass++) {
                dc.setPenWidth(pass == 0 ? 13 : 8);
                dc.setColor(pass == 0 ? C_ROUTE_CASE : C_ROUTE, Graphics.COLOR_TRANSPARENT);
                for (var j = 1; j < pts.size(); j++) {
                    var a0 = pts[j - 1];
                    var q = pts[j];
                    dc.drawLine(a0[0], a0[1], q[0], q[1]);
                }
            }
            dc.setPenWidth(1);

            // Next turn marker
            var steps = _steps;
            if (steps != null && steps.current < _turns.size()) {
                var t = _turns[steps.current] as Array;
                var tp = toScreen((t[0] as Numeric).toDouble(), (t[1] as Numeric).toDouble(), cLat, cLon, hdg, mpp);
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(tp[0], tp[1], 7);
                dc.setColor(C_ROUTE_CASE, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(tp[0], tp[1], 3);
            }
        }

        // Walker arrow, fixed in the lower middle
        if (fix) {
            drawMe(dc, _ax, _ay, _userHdg - hdg, true);
        }
        dc.clearClip();

        // Map status
        if (!fix) {
            drawPill(dc, 8, _w / 2, _bandBot - 24, "Waiting for GPS", C_WARN, 0x1E293B);
        } else if (_tile == null && !ApiClient.isPhoneConnected()) {
            drawPill(dc, 8, _w / 2, _bandBot - 24, "No phone · route only", C_DIM, 0x1E293B);
        } else if (NavLogic.mapOffline(_tileFails)) {
            drawPill(dc, 8, _w / 2, _bandBot - 24, "Map offline", C_DIM, 0x1E293B);
        }
    }

    private function drawMe(dc as Graphics.Dc, x as Number, y as Number, relDeg as Float, good as Boolean) as Void {
        var r = relDeg * Math.PI / 180.0f;
        var s = 17.0f;
        var pts = [[0.0f, -s * 1.2f], [s * 0.8f, s * 0.9f], [0.0f, s * 0.45f], [-s * 0.8f, s * 0.9f]];
        var c = Math.cos(r).toFloat();
        var sn = Math.sin(r).toFloat();
        var outer = [] as Array<[Numeric, Numeric]>;
        var inner = [] as Array<[Numeric, Numeric]>;
        for (var i = 0; i < pts.size(); i++) {
            var px = pts[i][0];
            var py = pts[i][1];
            var rx = px * c - py * sn;
            var ry = px * sn + py * c;
            outer.add([x + (rx * 1.3f).toNumber(), y + (ry * 1.3f).toNumber()]);
            inner.add([x + rx.toNumber(), y + ry.toNumber()]);
        }
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon(outer);
        dc.setColor(good ? C_ME : 0x64748B, Graphics.COLOR_TRANSPARENT);
        dc.fillPolygon(inner);
    }

    private function drawWalkBanner(dc as Graphics.Dc) as Void {
        dc.setColor(C_BANNER, C_BANNER);
        dc.fillRectangle(0, 0, _w, _bannerH);
        dc.setColor(C_ROUTE, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(0, _bannerH - 3, _w, 3);

        var steps = _steps;
        var cur = (steps != null) ? steps.current : 0;
        var typ = turnField(cur, 4);
        var mod = turnField(cur, 5);
        var street = turnField(cur, 6);
        if (typ == null) {
            // Turn from an older server: no type, use the text.
            typ = "turn";
            street = turnField(cur, 2);
        }
        var kind = NavLogic.arrowFor(typ, mod);

        // Row 1: arrow + distance, centred as a pair; row 2: street, full width.
        var iconCx = (_w * 33) / 100;
        var iconCy = (_bannerH * 42) / 100;
        var iconS = (_bannerH * 19) / 100;
        drawManeuver(dc, kind, NavLogic.angleForMod(mod), iconCx, iconCy, iconS, Graphics.COLOR_WHITE);

        var textX = (_w * 46) / 100;
        var distText = "--";
        if (_rerouting) {
            distText = "...";
        } else if (_distToTurn >= 0.0f && _gps.hasGoodFix(System.getTimer())) {
            distText = NavLogic.formatTurnDist(_distToTurn);
        }
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(textX, iconCy, Graphics.FONT_LARGE, distText, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

        var line2 = "";
        var col = C_ROUTE;
        if (_rerouting) {
            line2 = "Rerouting...";
            col = C_WARN;
        } else if (_offMsg.length() > 0) {
            line2 = _offMsg;
            col = C_WARN;
        } else if (kind == NavLogic.ARROW_ARRIVE) {
            line2 = arriveText();
        } else if ("Station entrance".equals(street)) {
            line2 = "Enter the station";
        } else if (street != null && street.length() > 0) {
            line2 = (kind == NavLogic.ARROW_DEPART || kind == NavLogic.ARROW_STRAIGHT) ? ("on " + street) : ("onto " + street);
        } else {
            var txt = turnField(cur, 2);
            line2 = (txt != null) ? txt : "";
        }
        // Largest font in which the whole street fits the circle, bottom-aligned
        // in the banner; scroll (never clip) only if even XTINY is too wide.
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        var fonts = [Graphics.FONT_SMALL, Graphics.FONT_TINY, Graphics.FONT_XTINY] as Array<Graphics.FontType>;
        var drawn = false;
        for (var i = 0; i < fonts.size() && !drawn; i++) {
            var fh = dc.getFontHeight(fonts[i]);
            var y2 = _bannerH - fh - 8;
            if (_mq.fitsAt(dc, y2, fh, fonts[i], line2)) {
                _mq.drawFirstFitting(dc, 1, y2, fonts[i], [line2] as Array<String>);
                drawn = true;
            }
        }
        if (!drawn) {
            var fhx = dc.getFontHeight(Graphics.FONT_XTINY);
            _mq.drawCentered(dc, 1, _bannerH - fhx - 8, Graphics.FONT_XTINY, line2);
        }
    }

    // "Oxford Circus, then Victoria line" when the walk ends at a station.
    private function arriveText() as String {
        var to = legTo();
        if (legIndex + 1 < _legs.size()) {
            var next = _legs[legIndex + 1];
            var nm = (next["m"] instanceof String) ? (next["m"] as String) : "";
            if (!nm.equals("walk") && !nm.equals("cycle")) {
                return to + ", then " + lineName(next);
            }
        }
        return to;
    }

    private function lineName(leg as Dictionary) as String {
        var ln = (leg["ln"] instanceof String) ? (leg["ln"] as String) : "";
        var m = (leg["m"] instanceof String) ? (leg["m"] as String) : "";
        if (m.equals("tube") && ln.find("line") == null) {
            return ln + " line";
        }
        if (m.equals("bus")) {
            return "bus " + ln;
        }
        return ln;
    }

    private function drawBottomStrip(dc as Graphics.Dc) as Void {
        dc.setColor(C_STRIP, C_STRIP);
        dc.fillRectangle(0, _bandBot, _w, _h - _bandBot);
        var y1 = _bandBot + 4;
        var fh = dc.getFontHeight(Graphics.FONT_TINY) - 2;

        // Arrival time · time left · distance left
        var rem = remaining();
        var secLeft = rem[0];
        var distLeft = rem[1].toFloat();
        var ct = System.getClockTime();
        var etaSec = ct.hour * 3600 + ct.min * 60 + secLeft;
        var etaH = (etaSec / 3600) % 24;
        var etaM = (etaSec % 3600) / 60;
        var hhmm = etaH.format("%02d") + ":" + etaM.format("%02d");
        var line1 = hhmm + " · " + ((secLeft + 59) / 60).toString() + " min";
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        _mq.drawFirstFitting(dc, 2, y1, Graphics.FONT_TINY, [line1, hhmm] as Array<String>);
        var distTxt = GeoMath.formatDist(distLeft);

        var line2 = "";
        var short2 = "";
        var short3 = "";
        var col = C_DIM;
        var steps = _steps;
        if (_showPreview && steps != null && steps.current + 1 < _turns.size()) {
            var ni = steps.current + 1;
            var st = turnField(ni, 6);
            var txt = turnField(ni, 2);
            line2 = "Then " + ((txt != null) ? txt : ((st != null) ? st : ""));
            if (txt != null && st != null && st.length() > 0) {
                short2 = "Then " + st;
            }
            col = C_ROUTE;
        } else if (legIndex + 1 < _legs.size()) {
            var next = _legs[legIndex + 1];
            var nm = (next["m"] instanceof String) ? (next["m"] as String) : "";
            if (!nm.equals("walk") && !nm.equals("cycle")) {
                line2 = "Then " + lineName(next);
                short3 = lineName(next);
                var dir = (next["dir"] instanceof String) ? (next["dir"] as String) : "";
                if (dir.length() > 0) {
                    line2 = line2 + " to " + dir;
                }
                short2 = line2;
                var plat = (next["plat"] instanceof String) ? (next["plat"] as String) : "";
                if (plat.length() > 0) {
                    line2 = line2 + " · " + plat;
                }
                col = GeoMath.parseHexColor(next["c"] as String?, C_DIM);
                if (col == 0x000000 || col == 0x00782A) {
                    col = C_DIM;
                }
            }
        }
        // Longest wording that fits the narrowing circle down here: with the
        // distance and platform, then without the distance, then without the
        // platform; scroll only the shortest if even that is too wide.
        var cands = [] as Array<String>;
        if (line2.length() == 0 && !_showPreview) {
            cands.add(distTxt + " left");
        } else {
            cands.add(distTxt + " · " + line2);
            cands.add(line2);
            if (short2.length() > 0 && !short2.equals(line2)) {
                cands.add(short2);
            }
            if (short3.length() > 0) {
                cands.add("Then " + short3);
                cands.add(short3);
            }
        }
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        _mq.drawFirstFitting(dc, 3, y1 + fh, Graphics.FONT_XTINY, cands);
    }

    // [seconds left, metres left] for the whole trip from here.
    private function remaining() as Array<Number> {
        var sec = 0;
        var dist = 0;
        var leg = currentLeg();
        if (leg != null) {
            if (_isWalk) {
                var path = _path;
                var left = (path != null) ? (path.total - _along) : 0.0f;
                if (left < 0.0f) { left = 0.0f; }
                if (path == null && GeoMath.isNum(leg["dist"])) {
                    left = (leg["dist"] as Numeric).toFloat();
                }
                sec += (left / WALK_MPS).toNumber();
                dist += left.toNumber();
            } else {
                if (_arrMin >= 0) {
                    var mins = NavLogic.minutesBetween(nowSec() / 60, _arrMin);
                    sec += (mins > 0) ? mins * 60 : 0;
                }
                if (GeoMath.isNum(leg["dist"]) && _stops.size() > 0) {
                    dist += ((leg["dist"] as Numeric).toFloat() * _stopsLeft / _stops.size()).toNumber();
                }
            }
        }
        for (var i = legIndex + 1; i < _legs.size(); i++) {
            var l = _legs[i];
            if (GeoMath.isNum(l["mins"])) {
                sec += (l["mins"] as Numeric).toNumber() * 60;
            }
            if (GeoMath.isNum(l["dist"])) {
                dist += (l["dist"] as Numeric).toNumber();
            }
        }
        return [sec, dist] as Array<Number>;
    }

    private function drawTransit(dc as Graphics.Dc) as Void {
        var leg = currentLeg();
        if (leg == null) {
            return;
        }
        var col = GeoMath.parseHexColor(leg["c"] as String?, 0x0098D4);
        var n = _stops.size();
        var dest = (n > 0 && _stops[n - 1] instanceof String) ? (_stops[n - 1] as String) : legTo();
        var dir = (leg["dir"] instanceof String) ? (leg["dir"] as String) : "";

        // Line badge
        var pillW = (_w * 60) / 100;
        var pillH = (_h * 10) / 100;
        var pillY = (_h * 12) / 100;
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle((_w - pillW) / 2, pillY, pillW, pillH, pillH / 2);
        var tc = (col == 0xFFD300 || col == 0xF3A9BB || col == 0xA0A5A9 || col == 0x95CDBA) ? Graphics.COLOR_BLACK : Graphics.COLOR_WHITE;
        dc.setColor(tc, Graphics.COLOR_TRANSPARENT);
        var badge = lineName(leg);
        if (dir.length() > 0) {
            badge = badge + " to " + dir;
        }
        var bf = Graphics.FONT_TINY;
        _mq.drawInBox(dc, 4, (_w - pillW) / 2 + pillH / 2, pillY + (pillH - dc.getFontHeight(bf)) / 2, pillW - pillH, bf, badge, Graphics.TEXT_JUSTIFY_CENTER, _w / 2);

        // Big countdown
        var big = "";
        var sub = "";
        var bigCol = Graphics.COLOR_WHITE;
        var waiting = _depMin >= 0 && NavLogic.minutesBetween(nowSec() / 60, _depMin) > 0 && !_stopsByGps && _stopsLeft == n;
        if (waiting) {
            big = "Board";
            sub = "Dep " + (leg["dep"] as String) + ((leg["plat"] instanceof String && (leg["plat"] as String).length() > 0) ? " · " + (leg["plat"] as String) : "") + " · ride " + n.toString() + (n == 1 ? " stop" : " stops");
        } else if (_stopsLeft <= 0) {
            big = "Get off";
            sub = "at " + dest;
            bigCol = C_OK;
        } else if (_stopsLeft == 1) {
            big = "Next stop";
            sub = "get off at " + dest;
            bigCol = C_WARN;
        } else {
            big = _stopsLeft.toString() + " stops";
            sub = "get off at " + dest;
        }
        dc.setColor(bigCol, Graphics.COLOR_TRANSPARENT);
        var bigY = (_h * 24) / 100;
        dc.drawText(_w / 2, bigY, Graphics.FONT_LARGE, big, Graphics.TEXT_JUSTIFY_CENTER);
        var subY = bigY + dc.getFontHeight(Graphics.FONT_LARGE);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        _mq.drawCentered(dc, 5, subY, Graphics.FONT_TINY, sub);

        // Remaining stops, top to bottom, ending at the stop to get off
        var listTop = subY + dc.getFontHeight(Graphics.FONT_TINY) + 26;
        var listBot = (_h * 77) / 100;
        var firstIdx = n - _stopsLeft;
        if (firstIdx < 0) { firstIdx = 0; }
        var shown = n - firstIdx;
        if (shown > 4) { shown = 4; }
        var lineX = (_w * 30) / 100;
        if (shown > 0) {
            var gap = (shown > 1) ? (listBot - listTop) / (shown - 1) : 0;
            var ys = [] as Array<Number>;
            for (var k = 0; k < shown; k++) {
                ys.add((shown > 1) ? listTop + k * gap : (listTop + listBot) / 2);
            }
            dc.setColor(col, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(8);
            dc.drawLine(lineX, ys[0] - 14, lineX, ys[shown - 1]);
            dc.setPenWidth(1);
            for (var k2 = 0; k2 < shown; k2++) {
                // When more than 4 remain, the last row is the stop to get off.
                var si = (k2 == shown - 1) ? n - 1 : firstIdx + k2;
                var isDest = si == n - 1;
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(lineX, ys[k2], isDest ? 11 : 7);
                dc.setColor(isDest ? col : C_BANNER, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(lineX, ys[k2], isDest ? 6 : 3);
                var nm = (_stops[si] instanceof String) ? (_stops[si] as String) : "";
                if (k2 == shown - 2 && n - firstIdx > 4) {
                    nm = "... " + nm;
                }
                dc.setColor(isDest ? Graphics.COLOR_WHITE : C_DIM, Graphics.COLOR_TRANSPARENT);
                var f = isDest ? Graphics.FONT_TINY : Graphics.FONT_XTINY;
                var fh = dc.getFontHeight(f);
                var b = _mq.chordBounds(dc, ys[k2] - fh / 2, fh);
                _mq.drawInBox(dc, 10 + k2, lineX + 22, ys[k2] - fh / 2, b[1] - lineX - 28, f, nm, Graphics.TEXT_JUSTIFY_LEFT, lineX + 22);
            }
        }

        // Footer: arrival + how we count
        dc.setColor(C_STRIP, C_STRIP);
        dc.fillRectangle(0, (_h * 84) / 100, _w, _h);
        var arr = (leg["arr"] instanceof String) ? (leg["arr"] as String) : "";
        var foot = "Arr " + arr + (_stopsByGps ? " · GPS" : " · by timetable");
        dc.setColor(C_DIM, Graphics.COLOR_TRANSPARENT);
        _mq.drawCentered(dc, 6, (_h * 86) / 100, Graphics.FONT_XTINY, foot);
    }

    private function drawArrival(dc as Graphics.Dc) as Void {
        var cx = _w / 2;
        var cy = (_h * 34) / 100;
        var r = (_h * 13) / 100;
        dc.setColor(C_OK, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(cx, cy, r);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(r / 4);
        dc.drawLine(cx - r / 2, cy, cx - r / 8, cy + r * 2 / 5);
        dc.drawLine(cx - r / 8, cy + r * 2 / 5, cx + r / 2, cy - r * 2 / 5);
        dc.setPenWidth(1);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (_h * 52) / 100, Graphics.FONT_MEDIUM, "You've arrived", Graphics.TEXT_JUSTIFY_CENTER);
        var to = (trip["to"] instanceof String) ? (trip["to"] as String) : legTo();
        dc.setColor(C_ROUTE, Graphics.COLOR_TRANSPARENT);
        _mq.drawCentered(dc, 9, (_h * 64) / 100, Graphics.FONT_SMALL, to);
        dc.setColor(C_DIM, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (_h * 76) / 100, Graphics.FONT_TINY, "at " + _arrivedAt + " · Back to exit", Graphics.TEXT_JUSTIFY_CENTER);
    }

    private function drawPill(dc as Graphics.Dc, slot as Number, cx as Number, cy as Number, text as String, fg as Number, bg as Number) as Void {
        var font = Graphics.FONT_XTINY;
        var fh = dc.getFontHeight(font);
        var ph = fh + 8;
        var chord = _mq.chordBounds(dc, cy - ph / 2, ph);
        var maxPw = chord[1] - chord[0];
        var pw = dc.getTextWidthInPixels(text, font) + 24;
        if (pw > maxPw) {
            pw = maxPw;
        }
        dc.setColor(bg, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(cx - pw / 2, cy - ph / 2, pw, ph, ph / 2);
        dc.setColor(fg, Graphics.COLOR_TRANSPARENT);
        _mq.drawInBox(dc, slot, cx - pw / 2 + 12, cy - fh / 2, pw - 24, font, text, Graphics.TEXT_JUSTIFY_CENTER, cx);
    }

    // Turn icon: a stem from below plus an arm at the turn angle, ending in a head.
    private function drawManeuver(dc as Graphics.Dc, kind as Number, angle as Number, cx as Number, cy as Number, s as Number, color as Number) as Void {
        var pw = s / 4;
        if (pw < 4) { pw = 4; }
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(pw);
        if (kind == NavLogic.ARROW_ARRIVE) {
            dc.fillCircle(cx, cy, s * 7 / 10);
            dc.setColor(C_BANNER, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(cx, cy, s * 45 / 100);
            dc.setColor(C_OK, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(cx, cy, s * 25 / 100);
            dc.setPenWidth(1);
            return;
        }
        if (kind == NavLogic.ARROW_UTURN) {
            var rx = s * 4 / 10;
            dc.drawLine(cx + rx, cy + s, cx + rx, cy - s / 4);
            dc.drawArc(cx, cy - s / 4, rx, Graphics.ARC_COUNTER_CLOCKWISE, 0, 180);
            dc.drawLine(cx - rx, cy - s / 4, cx - rx, cy + s / 3);
            drawHead(dc, cx - rx, cy + s / 3, 180, s);
            dc.setPenWidth(1);
            return;
        }
        if (kind == NavLogic.ARROW_ROUNDABOUT) {
            var rr = s * 35 / 100;
            var rcy = cy - s / 10;
            dc.drawCircle(cx, rcy, rr);
            dc.drawLine(cx, cy + s, cx, rcy + rr);
            var a = angle * Math.PI / 180.0f;
            var sx = cx + (Math.sin(a) * rr).toNumber();
            var sy = rcy - (Math.cos(a) * rr).toNumber();
            var ex = cx + (Math.sin(a) * (rr + s * 0.55f)).toNumber();
            var ey = rcy - (Math.cos(a) * (rr + s * 0.55f)).toNumber();
            dc.drawLine(sx, sy, ex, ey);
            drawHead(dc, ex, ey, angle, s);
            dc.setPenWidth(1);
            return;
        }
        if (kind == NavLogic.ARROW_STRAIGHT || kind == NavLogic.ARROW_DEPART) {
            dc.drawLine(cx, cy + s, cx, cy - s / 2);
            drawHead(dc, cx, cy - s / 2, 0, s);
            if (kind == NavLogic.ARROW_DEPART) {
                dc.fillCircle(cx, cy + s, pw);
            }
            dc.setPenWidth(1);
            return;
        }
        // Turns: stem up to the corner, then the arm
        var corner = cy - s / 6;
        dc.drawLine(cx, cy + s, cx, corner);
        var ang = angle * Math.PI / 180.0f;
        var len = s * 0.75f;
        var ex2 = cx + (Math.sin(ang) * len).toNumber();
        var ey2 = corner - (Math.cos(ang) * len).toNumber();
        dc.drawLine(cx, corner, ex2, ey2);
        dc.fillCircle(cx, corner, pw / 2);
        drawHead(dc, ex2, ey2, angle, s);
        dc.setPenWidth(1);
    }

    // Filled arrow head at (x, y) pointing `deg` (clockwise from up).
    private function drawHead(dc as Graphics.Dc, x as Number, y as Number, deg as Number, s as Number) as Void {
        var a = deg * Math.PI / 180.0f;
        var dx = Math.sin(a).toFloat();
        var dy = -Math.cos(a).toFloat();
        var hl = s * 0.55f;
        var hw = s * 0.42f;
        var tipX = x + dx * hl * 0.8f;
        var tipY = y + dy * hl * 0.8f;
        var bx = x - dx * hl * 0.2f;
        var by = y - dy * hl * 0.2f;
        dc.fillPolygon([
            [tipX.toNumber(), tipY.toNumber()],
            [(bx - dy * hw).toNumber(), (by + dx * hw).toNumber()],
            [(bx + dy * hw).toNumber(), (by - dx * hw).toNumber()]
        ]);
    }
}

class NavigateDelegate extends WatchUi.BehaviorDelegate {
    private var _view as NavigateView;

    function initialize(view as NavigateView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    // Tap anywhere: toggle the next-turn preview in the bottom strip.
    function onTap(evt as WatchUi.ClickEvent) as Boolean {
        _view.togglePreview();
        return true;
    }

    function onSelect() as Boolean {
        _view.togglePreview();
        return true;
    }

    // Swipe up / down: next / previous leg (e.g. already on the train).
    function onNextPage() as Boolean {
        _view.manualLeg(1);
        return true;
    }

    function onPreviousPage() as Boolean {
        _view.manualLeg(-1);
        return true;
    }
}
