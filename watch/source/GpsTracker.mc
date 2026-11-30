import Toybox.Attention;
import Toybox.Lang;
import Toybox.Position;
import Toybox.WatchUi;

class GpsTracker {
    var hasFix as Boolean = false;
    var lat as Double = 51.5074d;
    var lon as Double = -0.1278d;
    var headingRad as Float = 0.0f;
    var accuracy as Position.Quality = Position.QUALITY_NOT_AVAILABLE;

    private var _active as Boolean = false;
    private var _targetLat as Double? = null;
    private var _targetLon as Double? = null;
    private var _alertKey as String = "";
    private var _buzzedFar as Boolean = false;
    private var _buzzedNear as Boolean = false;
    private var _onUpdateCb as Method? = null;

    function start() as Void {
        if (_active) {
            return;
        }
        _active = true;
        var info = Position.getInfo();
        if (info != null) {
            applyInfo(info);
        }
        Position.enableLocationEvents(Position.LOCATION_CONTINUOUS, method(:onPosition));
    }

    function stop() as Void {
        if (!_active) {
            return;
        }
        _active = false;
        Position.enableLocationEvents(Position.LOCATION_DISABLE, method(:onPosition));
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

    function getDistanceToTarget() as Float? {
        if (!hasFix || _targetLat == null || _targetLon == null) {
            return null;
        }
        return GeoMath.haversineMeters(lat, lon, _targetLat as Double, _targetLon as Double);
    }

    function onPosition(info as Position.Info) as Void {
        applyInfo(info);
        checkProximityAlerts();
        if (_onUpdateCb != null) {
            (_onUpdateCb as Method).invoke();
        }
        WatchUi.requestUpdate();
    }

    private function applyInfo(info as Position.Info) as Void {
        accuracy = info.accuracy;
        if (info.position != null && accuracy != Position.QUALITY_NOT_AVAILABLE) {
            var deg = info.position.toDegrees();
            lat = deg[0];
            lon = deg[1];
            hasFix = true;
        }
        if (info.heading != null) {
            headingRad = info.heading;
        }
    }

    private function checkProximityAlerts() as Void {
        if (!hasFix || accuracy < Position.QUALITY_POOR || _targetLat == null || _targetLon == null) {
            return;
        }
        var d = GeoMath.haversineMeters(lat, lon, _targetLat as Double, _targetLon as Double);
        if (d <= 25.0f && !_buzzedNear) {
            _buzzedNear = true;
            _buzzedFar = true;
            vibrate([
                new Attention.VibeProfile(90, 220),
                new Attention.VibeProfile(0, 120),
                new Attention.VibeProfile(90, 220)
            ]);
        } else if (d <= 100.0f && !_buzzedFar) {
            _buzzedFar = true;
            vibrate([new Attention.VibeProfile(65, 180)]);
        }
    }

    private function vibrate(profiles as Array<Attention.VibeProfile>) as Void {
        if (Attention has :vibrate) {
            Attention.vibrate(profiles);
        }
    }
}
