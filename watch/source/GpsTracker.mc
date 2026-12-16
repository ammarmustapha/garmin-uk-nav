import Toybox.Application.Storage;
import Toybox.Attention;
import Toybox.Lang;
import Toybox.Math;
import Toybox.Position;
import Toybox.Sensor;
import Toybox.System;
import Toybox.WatchUi;

// Fast multi-GNSS lock + live compass heading:
// Pre-warms continuous All-Systems GNSS (GPS + GLONASS + Galileo + BeiDou) as
// soon as the app opens so GPS is already locked by the time you start a route,
// caches the last real coordinate in Storage for instant indoor map anchoring,
// and smoothly reads the built-in magnetometer compass at corners.
class GpsTracker {
    const KEY_LAST_FIX = "vektor_last_fix";

    var hasFix as Boolean = false;
    var lat as Double = 51.5074d;
    var lon as Double = -0.1278d;
    var headingRad as Float = 0.0f;
    var hasCompass as Boolean = false;
    var compassDeg as Float = 0.0f;
    var speed as Float = 0.0f;
    var lastFixMs as Number = -1000000;
    var accuracy as Position.Quality = Position.QUALITY_NOT_AVAILABLE;

    private var _active as Boolean = false;
    private var _holds as Number = 0;
    private var _continuous as Boolean = false;
    private var _lastSaveMs as Number = -1000000;
    private var _targetLat as Double? = null;
    private var _targetLon as Double? = null;
    private var _alertKey as String = "";
    private var _buzzedFar as Boolean = false;
    private var _buzzedNear as Boolean = false;
    private var _onUpdateCb as Method? = null;

    function initialize() {
        try {
            var saved = Storage.getValue(KEY_LAST_FIX);
            if (saved instanceof Array && (saved as Array).size() >= 2) {
                var a = saved as Array;
                if (GeoMath.isNum(a[0]) && GeoMath.isNum(a[1])) {
                    lat = (a[0] as Numeric).toDouble();
                    lon = (a[1] as Numeric).toDouble();
                }
            }
        } catch (ex) {
        }
    }

    // App start / back in the foreground: immediately pre-warm multi-GNSS.
    function start() as Void {
        _active = true;
        var info = Position.getInfo();
        if (info != null) {
            applyInfo(info);
        }
        enableContinuous();
    }

    function stop() as Void {
        _active = false;
        disable();
    }

    // Ensure multi-GNSS is active (no-op if continuous GNSS is already warm).
    function refresh() as Void {
        if (!_active) {
            return;
        }
        enableContinuous();
    }

    function hold() as Void {
        _holds++;
        if (_active) {
            enableContinuous();
        }
    }

    function release() as Void {
        if (_holds > 0) {
            _holds--;
        }
    }

    function isContinuous() as Boolean {
        return _continuous;
    }

    private function enableContinuous() as Void {
        if (_continuous) {
            return;
        }
        _continuous = true;
        var opts = { :acquisitionType => Position.LOCATION_CONTINUOUS } as Dictionary;
        if (Position has :hasConfigurationSupport) {
            if ((Position has :CONFIGURATION_GPS_GLONASS_GALILEO_BEIDOU_L1_L5) &&
                Position.hasConfigurationSupport(Position.CONFIGURATION_GPS_GLONASS_GALILEO_BEIDOU_L1_L5)) {
                opts[:configuration] = Position.CONFIGURATION_GPS_GLONASS_GALILEO_BEIDOU_L1_L5;
            } else if ((Position has :CONFIGURATION_GPS_GLONASS_GALILEO_BEIDOU_L1) &&
                Position.hasConfigurationSupport(Position.CONFIGURATION_GPS_GLONASS_GALILEO_BEIDOU_L1)) {
                opts[:configuration] = Position.CONFIGURATION_GPS_GLONASS_GALILEO_BEIDOU_L1;
            } else if ((Position has :CONFIGURATION_GPS_GALILEO) &&
                Position.hasConfigurationSupport(Position.CONFIGURATION_GPS_GALILEO)) {
                opts[:configuration] = Position.CONFIGURATION_GPS_GALILEO;
            } else if ((Position has :CONFIGURATION_GPS_GLONASS) &&
                Position.hasConfigurationSupport(Position.CONFIGURATION_GPS_GLONASS)) {
                opts[:configuration] = Position.CONFIGURATION_GPS_GLONASS;
            }
        }
        try {
            Position.enableLocationEvents(opts, method(:onPosition));
        } catch (e) {
            Position.enableLocationEvents(Position.LOCATION_CONTINUOUS, method(:onPosition));
        }
    }

    private function disable() as Void {
        _continuous = false;
        Position.enableLocationEvents(Position.LOCATION_DISABLE, method(:onPosition));
    }

    // Sample the watch's built-in magnetometer heading (smoothed to avoid jitter).
    function sampleCompass() as Void {
        try {
            var si = Sensor.getInfo();
            if (si != null && (si has :heading)) {
                var h = si.heading;
                if (h != null) {
                    var deg = (h.toFloat() * 180.0f / Math.PI).toFloat();
                    while (deg < 0.0f) { deg += 360.0f; }
                    while (deg >= 360.0f) { deg -= 360.0f; }
                    if (!hasCompass) {
                        compassDeg = deg;
                        hasCompass = true;
                    } else {
                        var delta = deg - compassDeg;
                        while (delta > 180.0f) { delta -= 360.0f; }
                        while (delta < -180.0f) { delta += 360.0f; }
                        // Adaptive smoothing: snappy on real turns (>20 deg), rock-steady when still.
                        var alpha = (delta > 20.0f || delta < -20.0f) ? 0.58f : 0.28f;
                        compassDeg += delta * alpha;
                        while (compassDeg < 0.0f) { compassDeg += 360.0f; }
                        while (compassDeg >= 360.0f) { compassDeg -= 360.0f; }
                    }
                }
            }
        } catch (e) {
        }
    }

    // Best live facing direction (degrees 0..360): GPS course while briskly walking,
    // magnetometer compass while slow/stopped at a street corner.
    function liveHeadingDeg() as Float? {
        if (speed > 0.9f) {
            return headingDeg();
        }
        if (hasCompass) {
            return compassDeg;
        }
        return (speed > 0.5f) ? headingDeg() : null;
    }

    // Rough metres for the fix quality (Position.Info has no metre accuracy).
    function accuracyMeters() as Float {
        if (accuracy == Position.QUALITY_GOOD) {
            return 6.0f;
        } else if (accuracy == Position.QUALITY_USABLE) {
            return 15.0f;
        } else if (accuracy == Position.QUALITY_POOR) {
            return 40.0f;
        }
        return 100.0f;
    }

    // A fix good and fresh enough to steer by.
    // A live fix (POOR or better: city streets often report POOR) from the last
    // 15 s. LAST_KNOWN and stale positions don't count: indoors they are where
    // the trip was planned, which produced a bogus "Next: 3m".
    function hasGoodFix(nowMs as Number) as Boolean {
        return hasFix && accuracy >= Position.QUALITY_POOR && (nowMs - lastFixMs) < 15000;
    }

    function headingDeg() as Float {
        var d = (headingRad * 180.0f / Math.PI).toFloat();
        return (d < 0.0f) ? d + 360.0f : d;
    }

    function setListener(cb as Method?) as Void {
        _onUpdateCb = cb;
    }

    function setNextWaypoint(key as String, latVal as Double?, lonVal as Double?) as Void {
        if (!key.equals(_alertKey)) {
            _alertKey = key;
            _buzzedFar = false;
            _buzzedNear = false;
        }
        _targetLat = latVal;
        _targetLon = lonVal;
    }

    function getCoordString() as String? {
        if (!hasFix) {
            return null;
        }
        return lat.format("%.5f") + "," + lon.format("%.5f");
    }

    // Only from a fresh, usable fix: indoors the watch hands back the last
    // known position (often where the trip was planned), which made
    // "Next: 3m" appear next to the trip's start point.
    function getDistanceToTarget() as Float? {
        if (!hasGoodFix(System.getTimer()) || _targetLat == null || _targetLon == null) {
            return null;
        }
        return GeoMath.haversineMeters(lat, lon, _targetLat as Double, _targetLon as Double);
    }

    function onPosition(info as Position.Info) as Void {
        Perf.fix();
        applyInfo(info);
        checkProximityAlerts();
        if (_onUpdateCb != null) {
            (_onUpdateCb as Method).invoke();
        } else {
            WatchUi.requestUpdate();
        }
    }

    private function applyInfo(info as Position.Info) as Void {
        var acc = info.accuracy;
        accuracy = (acc != null) ? acc : Position.QUALITY_NOT_AVAILABLE;
        var pos = info.position;
        if (pos != null && accuracy != Position.QUALITY_NOT_AVAILABLE) {
            var deg = pos.toDegrees();
            lat = deg[0];
            lon = deg[1];
            hasFix = true;
            if (accuracy >= Position.QUALITY_POOR) {
                var now = System.getTimer();
                lastFixMs = now;
                if (now - _lastSaveMs >= 60000) {
                    _lastSaveMs = now;
                    try {
                        Storage.setValue(KEY_LAST_FIX, [lat, lon]);
                    } catch (ex) {
                    }
                }
            }
        }
        var sp = info.speed;
        if (sp != null) {
            speed = sp;
        }
        var hd = info.heading;
        // GPS course is noise when standing still.
        if (hd != null && speed > 0.6f) {
            headingRad = hd;
        }
    }

    private function checkProximityAlerts() as Void {
        if (!hasGoodFix(System.getTimer()) || _targetLat == null || _targetLon == null) {
            return;
        }
        var d = GeoMath.haversineMeters(lat, lon, _targetLat as Double, _targetLon as Double);
        if (d <= 25.0f && !_buzzedNear) {
            _buzzedNear = true;
            _buzzedFar = true;
            buzz([
                new Attention.VibeProfile(90, 220),
                new Attention.VibeProfile(0, 120),
                new Attention.VibeProfile(90, 220)
            ]);
        } else if (d <= 100.0f && !_buzzedFar) {
            _buzzedFar = true;
            buzz([new Attention.VibeProfile(65, 180)]);
        }
    }

    private function buzz(profiles as Array<Attention.VibeProfile>) as Void {
        if (Attention has :vibrate) {
            Attention.vibrate(profiles);
        }
    }
}
