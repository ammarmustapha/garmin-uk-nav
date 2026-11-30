import Toybox.Lang;
import Toybox.Math;
import Toybox.Test;

// Unit tests for the pure navigation logic (NavLogic, NavPath, NavSteps).
// Compiled only into test builds: monkeyc --unit-test, run with monkeydo -t.

// Helpers (a test-only class, so the runner doesn't treat them as tests).
(:test)
class NavTestUtil {
// A straight 300 m walk north then 200 m east, near Oxford Circus.
static function path() as NavPath {
    var lat0 = 51.5150d;
    var lon0 = -0.1420d;
    var dLat = 300.0d / 111320.0d;
    var kx = 111320.0d * Math.cos(lat0 * Math.PI / 180.0d);
    var dLon = 200.0d / kx;
    return new NavPath([
        [lat0, lon0] as Array<Double>,
        [lat0 + dLat, lon0] as Array<Double>,
        [lat0 + dLat, lon0 + dLon] as Array<Double>
    ] as Array<Array<Double>>);
}

static function near(a as Float, b as Float, tol as Float) as Boolean {
    var d = a - b;
    return d <= tol && d >= -tol;
}
}

(:test)
function testDecodePoly(logger as Test.Logger) as Boolean {
    var pts = NavLogic.decodePoly([5151500, -14200, 10, -5, -3, 7]);
    Test.assertEqual(pts.size(), 3);
    Test.assert(NavTestUtil.near(pts[0][0].toFloat(), 51.515f, 0.00001f));
    Test.assert(NavTestUtil.near(pts[1][1].toFloat(), -0.14205f, 0.00001f));
    Test.assert(NavTestUtil.near(pts[2][0].toFloat(), 51.51507f, 0.00001f));
    return true;
}

(:test)
function testArrowChoice(logger as Test.Logger) as Boolean {
    Test.assertEqual(NavLogic.arrowFor("turn", "l"), NavLogic.ARROW_LEFT);
    Test.assertEqual(NavLogic.arrowFor("turn", "r"), NavLogic.ARROW_RIGHT);
    Test.assertEqual(NavLogic.arrowFor("turn", "sl"), NavLogic.ARROW_SLIGHT_LEFT);
    Test.assertEqual(NavLogic.arrowFor("turn", "shr"), NavLogic.ARROW_SHARP_RIGHT);
    Test.assertEqual(NavLogic.arrowFor("turn", "u"), NavLogic.ARROW_UTURN);
    Test.assertEqual(NavLogic.arrowFor("rb", "r"), NavLogic.ARROW_ROUNDABOUT);
    Test.assertEqual(NavLogic.arrowFor("arr", ""), NavLogic.ARROW_ARRIVE);
    Test.assertEqual(NavLogic.arrowFor("dep", "l"), NavLogic.ARROW_DEPART);
    Test.assertEqual(NavLogic.arrowFor("cont", "s"), NavLogic.ARROW_STRAIGHT);
    Test.assertEqual(NavLogic.arrowFor(null, null), NavLogic.ARROW_STRAIGHT);
    Test.assertEqual(NavLogic.angleForMod("l"), -90);
    Test.assertEqual(NavLogic.angleForMod("sr"), 45);
    Test.assertEqual(NavLogic.angleForMod("u"), 180);
    Test.assertEqual(NavLogic.angleForMod(null), 0);
    return true;
}

(:test)
function testFormatTurnDist(logger as Test.Logger) as Boolean {
    Test.assertEqual(NavLogic.formatTurnDist(118.0f), "120 m");
    Test.assertEqual(NavLogic.formatTurnDist(23.0f), "25 m");
    Test.assertEqual(NavLogic.formatTurnDist(-4.0f), "0 m");
    Test.assertEqual(NavLogic.formatTurnDist(1240.0f), "1.2 km");
    return true;
}

(:test)
function testDistanceToPolyline(logger as Test.Logger) as Boolean {
    var p = NavTestUtil.path();
    Test.assert(NavTestUtil.near(p.total, 500.0f, 1.0f));
    // 20 m east of the first segment, 100 m up it
    var perp = p.project(20.0f, 100.0f, 0);
    Test.assert(NavTestUtil.near(perp, 20.0f, 0.5f));
    Test.assert(NavTestUtil.near(p.lastAlong, 100.0f, 0.5f));
    Test.assertEqual(p.lastSeg, 0);
    // 15 m north of the second segment, 50 m along it
    perp = p.project(50.0f, 315.0f, 0);
    Test.assert(NavTestUtil.near(perp, 15.0f, 0.5f));
    Test.assert(NavTestUtil.near(p.lastAlong, 350.0f, 0.5f));
    Test.assertEqual(p.lastSeg, 1);
    // Beyond the end: distance to the end point
    perp = p.project(230.0f, 300.0f, 1);
    Test.assert(NavTestUtil.near(perp, 30.0f, 0.5f));
    Test.assert(NavTestUtil.near(p.lastAlong, 500.0f, 0.5f));
    // Bearings: north, then east
    Test.assert(NavTestUtil.near(p.bearingAt(0), 0.0f, 0.5f));
    Test.assert(NavTestUtil.near(p.bearingAt(1), 90.0f, 0.5f));
    return true;
}

(:test)
function testStepAdvanceByPassing(logger as Test.Logger) as Boolean {
    var p = NavTestUtil.path();
    var lat0 = 51.5150d;
    var dLat = 300.0d / 111320.0d;
    var kx = 111320.0d * Math.cos(lat0 * Math.PI / 180.0d);
    // Turns: depart, turn right at the corner, arrive
    var s = new NavSteps(p, [
        [lat0, -0.1420d] as Array<Double>,
        [lat0 + dLat, -0.1420d] as Array<Double>,
        [lat0 + dLat, -0.1420d + 200.0d / kx] as Array<Double>
    ] as Array<Array<Double>>);
    Test.assertEqual(s.count(), 3);
    Test.assertEqual(s.current, 1);
    Test.assert(NavTestUtil.near(s.distanceToCurrent(180.0f), 120.0f, 1.0f));
    // Not yet at the corner: no change
    Test.assert(!s.update(250.0f, 50.0f, 210.0f));
    Test.assertEqual(s.current, 1);
    // 10 m past the corner along the route: advance to arrive
    Test.assert(s.update(310.0f, 10.0f, 190.0f));
    Test.assertEqual(s.current, 2);
    Test.assertEqual(s.fired, 0);
    // Never past the last step
    Test.assert(!s.update(600.0f, 100.0f, -1.0f));
    Test.assertEqual(s.current, 2);
    return true;
}

(:test)
function testStepAdvanceCloserToNext(logger as Test.Logger) as Boolean {
    var p = NavTestUtil.path();
    var lat0 = 51.5150d;
    var dLat = 300.0d / 111320.0d;
    var kx = 111320.0d * Math.cos(lat0 * Math.PI / 180.0d);
    var s = new NavSteps(p, [
        [lat0, -0.1420d] as Array<Double>,
        [lat0 + dLat, -0.1420d] as Array<Double>,
        [lat0 + dLat, -0.1420d + 200.0d / kx] as Array<Double>
    ] as Array<Array<Double>>);
    // Cut the corner: along says 285 m (just before the turn) but straight-line
    // the next turn is closer than this one -> advance.
    Test.assert(s.update(285.0f, 40.0f, 30.0f));
    Test.assertEqual(s.current, 2);
    // Far before the turn, being "closer to next" (route doubles back) does not skip.
    var s2 = new NavSteps(p, [
        [lat0, -0.1420d] as Array<Double>,
        [lat0 + dLat, -0.1420d] as Array<Double>,
        [lat0 + dLat, -0.1420d + 200.0d / kx] as Array<Double>
    ] as Array<Array<Double>>);
    Test.assert(!s2.update(100.0f, 200.0f, 150.0f));
    Test.assertEqual(s2.current, 1);
    return true;
}

(:test)
function testAlerts(logger as Test.Logger) as Boolean {
    // Long approach: 100 m, then 25 m, then at the turn, each once
    Test.assertEqual(NavLogic.alertFor(140.0f, 0, 300.0f), 0);
    Test.assertEqual(NavLogic.alertFor(95.0f, 0, 300.0f), 1);
    Test.assertEqual(NavLogic.alertFor(80.0f, 1, 300.0f), 0);
    Test.assertEqual(NavLogic.alertFor(24.0f, 1, 300.0f), 2);
    Test.assertEqual(NavLogic.alertFor(8.0f, 2, 300.0f), 3);
    Test.assertEqual(NavLogic.alertFor(2.0f, 3, 300.0f), 0);
    // Short approach (60 m): no 100 m alert
    Test.assertEqual(NavLogic.alertFor(55.0f, 0, 60.0f), 0);
    // Jumping straight to the turn fires the strongest one
    Test.assertEqual(NavLogic.alertFor(5.0f, 0, 300.0f), 3);
    return true;
}

(:test)
function testOffRoute(logger as Test.Logger) as Boolean {
    // On route: timer cleared
    Test.assertEqual(NavLogic.offRouteSince(12.0f, 6.0f, -1, 1000), -1);
    // 50 m off with a good fix starts the timer
    var since = NavLogic.offRouteSince(50.0f, 6.0f, -1, 1000);
    Test.assertEqual(since, 1000);
    Test.assert(!NavLogic.isOffRoute(since, 6000));
    since = NavLogic.offRouteSince(55.0f, 6.0f, since, 11000);
    Test.assertEqual(since, 1000);
    Test.assert(NavLogic.isOffRoute(since, 11000));
    // Back on route resets
    Test.assertEqual(NavLogic.offRouteSince(10.0f, 6.0f, since, 12000), -1);
    Test.assert(!NavLogic.isOffRoute(-1, 12000));
    // Poor fix (40 m accuracy): 50 m off is still within the margin
    Test.assertEqual(NavLogic.offRouteSince(50.0f, 40.0f, -1, 1000), -1);
    return true;
}

(:test)
function testTileRule(logger as Test.Logger) as Boolean {
    // First tile: as soon as allowed
    Test.assert(NavLogic.needNewTile(false, 0.0f, 0.0f, 100000, false));
    // Never while a request is running
    Test.assert(!NavLogic.needNewTile(false, 0.0f, 0.0f, 100000, true));
    Test.assert(!NavLogic.needNewTile(true, 200.0f, 90.0f, 100000, true));
    // Not more than once every 8 s
    Test.assert(!NavLogic.needNewTile(true, 200.0f, 90.0f, 5000, false));
    // Moved 55 m or turned 35 degrees
    Test.assert(!NavLogic.needNewTile(true, 30.0f, 10.0f, 20000, false));
    Test.assert(NavLogic.needNewTile(true, 56.0f, 0.0f, 9000, false));
    Test.assert(NavLogic.needNewTile(true, 5.0f, -40.0f, 9000, false));
    // Heading wrap-around
    Test.assert(NavTestUtil.near(NavLogic.headingDelta(350.0f, 10.0f), 20.0f, 0.01f));
    Test.assert(NavTestUtil.near(NavLogic.headingDelta(10.0f, 350.0f), -20.0f, 0.01f));
    return true;
}

(:test)
function testStopsCountdown(logger as Test.Logger) as Boolean {
    // Timetable: 3 stops, 14:20 -> 14:26
    var dep = NavLogic.parseHHMM("14:20");
    var arr = NavLogic.parseHHMM("14:26");
    Test.assertEqual(dep, 860);
    Test.assertEqual(NavLogic.parseHHMM("bad"), -1);
    Test.assertEqual(NavLogic.stopsLeftByTimetable(3, dep, arr, 14 * 3600 + 19 * 60), 3);
    Test.assertEqual(NavLogic.stopsLeftByTimetable(3, dep, arr, 14 * 3600 + 22 * 60 + 30), 2);
    Test.assertEqual(NavLogic.stopsLeftByTimetable(3, dep, arr, 14 * 3600 + 24 * 60 + 30), 1);
    Test.assertEqual(NavLogic.stopsLeftByTimetable(3, dep, arr, 14 * 3600 + 27 * 60), 0);
    // Across midnight
    Test.assertEqual(NavLogic.minutesBetween(1435, 5), 10);
    // By GPS: stops at 800, 1600, 2500 m along the chain
    var along = [800.0f, 1600.0f, 2500.0f] as Array<Float>;
    Test.assertEqual(NavLogic.stopsLeftByAlong(along, 100.0f, 120.0f), 3);
    Test.assertEqual(NavLogic.stopsLeftByAlong(along, 700.0f, 120.0f), 2);
    Test.assertEqual(NavLogic.stopsLeftByAlong(along, 2390.0f, 120.0f), 0);
    return true;
}

(:test)
function testNiceName(logger as Test.Logger) as Boolean {
    Test.assertEqual(NavLogic.niceName("1 KING'S BOULEVARD, LONDON"), "1 King's Boulevard, London");
    Test.assertEqual(NavLogic.niceName("Oxford Circus"), "Oxford Circus");
    Test.assertEqual(NavLogic.niceName("EC2A 4EG"), "EC2A 4EG");
    Test.assertEqual(NavLogic.niceName("FLAT 2, 10 HIGH STREET"), "Flat 2, 10 High Street");
    return true;
}

(:test)
function testMapOfflineRule(logger as Test.Logger) as Boolean {
    // One failed nav-tile: retry in 3 s, map not offline yet.
    Test.assert(!NavLogic.mapOffline(0));
    Test.assert(!NavLogic.mapOffline(1));
    Test.assertEqual(NavLogic.tileRetryMs(0), 0);
    Test.assertEqual(NavLogic.tileRetryMs(1), 3000);
    // Second failure in a row: "Map offline", back off to 15 s.
    Test.assert(NavLogic.mapOffline(2));
    Test.assert(NavLogic.mapOffline(5));
    Test.assertEqual(NavLogic.tileRetryMs(2), 15000);
    Test.assertEqual(NavLogic.tileRetryMs(7), 15000);
    return true;
}
