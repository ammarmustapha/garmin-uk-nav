import Toybox.Application;
import Toybox.Application.Storage;
import Toybox.Attention;
import Toybox.Lang;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

class UkNavApp extends Application.AppBase {
    const Q_POLL_MS = 1200;
    const Q_TIMEOUT_MS = 6000;
    const Q_FRESH_AGE_S = 900;
    const KEY_SEEN_ID = "vektor_seen_id";
    const KEY_SEEN_AT = "vektor_seen_at";

    var gps as GpsTracker;
    private var _home as HomeView? = null;
    private var _qTimer as Timer.Timer? = null;
    private var _qPaused as Boolean = false;
    private var _qInFlight as Boolean = false;
    private var _qReqMs as Number = 0;
    private var _qSeenId as String = "";
    private var _qSeenAt as Number = 0;
    private var _hasSavedSeen as Boolean = false;
    private var _inJourney as Boolean = false;

    // Pre-fetched first corridor page for the currently open Start page (JourneyView)
    private var _preCorTripId as String = "";
    private var _preCorData as Dictionary? = null;
    private var _preCorInFlight as Boolean = false;

    function initialize() {
        AppBase.initialize();
        gps = new GpsTracker();
        loadSeenQueue();
    }

    private function loadSeenQueue() as Void {
        try {
            var sid = Storage.getValue(KEY_SEEN_ID);
            var sat = Storage.getValue(KEY_SEEN_AT);
            if (sid instanceof String && (sid as String).length() > 0) {
                _qSeenId = sid as String;
                _qSeenAt = (sat instanceof Number) ? (sat as Number) : 0;
                _hasSavedSeen = true;
            }
        } catch (ex) {
        }
    }

    private function saveSeenQueue(id as String, at as Number) as Void {
        _qSeenId = id;
        _qSeenAt = at;
        _hasSavedSeen = true;
        try {
            Storage.setValue(KEY_SEEN_ID, id);
            Storage.setValue(KEY_SEEN_AT, at);
        } catch (ex) {
        }
    }

    function onStart(state as Dictionary?) as Void {
        Config.reload();
        gps.start();
        startQueuePoll();
        // Immediate check on launch so routes sent right before opening Vektor
        // buzz and jump straight to the Start page within ~1 second.
        fireQueuePoll();
    }

    // Access key / server URL changed in the Connect IQ phone app or Garmin Express.
    function onSettingsChanged() as Void {
        Config.reload();
        var home = _home;
        if (home != null) {
            home.onSettingsChanged();
        }
        startQueuePoll();
        fireQueuePoll();
        WatchUi.requestUpdate();
    }

    function onActive(state as Dictionary?) as Void {
        gps.start();
        startQueuePoll();
        fireQueuePoll();
    }

    function onInactive(state as Dictionary?) as Void {
        stopQueuePoll();
        gps.stop();
    }

    function onStop(state as Dictionary?) as Void {
        stopQueuePoll();
        gps.stop();
    }

    // Pause the dedicated poll timer while NavigateView is active (keeps timer count <= 2).
    // NavigateView calls maybePollQueue() from its own tick loop every 4s instead (0 extra timers!).
    function pauseQueuePoll() as Void {
        _qPaused = true;
        stopQueuePoll();
    }

    function resumeQueuePoll() as Void {
        _qPaused = false;
        startQueuePoll();
    }

    function setInJourney(active as Boolean) as Void {
        _inJourney = active;
    }

    // Called by NavigateView's existing timer (~every 4s) so sending a brand-new route
    // from the phone still buzzes and switches straight to the new Start page without
    // consuming an extra Connect IQ timer slot.
    function maybePollQueue() as Void {
        fireQueuePoll();
    }

    // Backwards-compatible hook used by tests / manual queue seeding.
    function seedQueue(q as Dictionary?) as Void {
        if (q != null) {
            var id = (q["id"] instanceof String) ? (q["id"] as String) : "";
            var at = GeoMath.isNum(q["at"]) ? (q["at"] as Numeric).toNumber() : 0;
            if (id.length() > 0) {
                saveSeenQueue(id, at);
            }
        }
    }

    // Background street prefetch on the Start page so NavigateView renders roads on Frame 1.
    function prefetchCorridor(trip as Dictionary) as Void {
        var tid = (trip["id"] instanceof String) ? (trip["id"] as String) : "";
        if (tid.length() == 0 || tid.equals(_preCorTripId) || _preCorInFlight) {
            return;
        }
        if (!Config.hasApiToken() || !ApiClient.isPhoneConnected()) {
            return;
        }
        _preCorTripId = tid;
        _preCorData = null;
        _preCorInFlight = true;
        ApiClient.fetchCorridor(tid, 0, null, "", method(:onPreCorridor));
    }

    function onPreCorridor(code as Number, data as Dictionary or String or Null) as Void {
        _preCorInFlight = false;
        if (code == 200 && data instanceof Dictionary) {
            _preCorData = data as Dictionary;
        } else {
            _preCorTripId = "";
        }
    }

    function takePrefetchedCorridor(tripId as String?) as Dictionary? {
        if (tripId != null && tripId.equals(_preCorTripId) && _preCorData != null) {
            var d = _preCorData;
            _preCorData = null;
            return d;
        }
        return null;
    }

    private function startQueuePoll() as Void {
        if (_qPaused || _qTimer != null || !Config.hasApiToken()) {
            return;
        }
        try {
            var t = new Timer.Timer();
            t.start(method(:onQueueTick), Q_POLL_MS, true);
            _qTimer = t;
        } catch (ex) {
            _qTimer = null;
        }
    }

    private function stopQueuePoll() as Void {
        var t = _qTimer;
        if (t != null) {
            t.stop();
            _qTimer = null;
        }
    }

    function onQueueTick() as Void {
        if (_qPaused) {
            return;
        }
        fireQueuePoll();
    }

    private function fireQueuePoll() as Void {
        if (!Config.hasApiToken() || !ApiClient.isPhoneConnected()) {
            return;
        }
        var now = System.getTimer();
        // Watchdog: if BLE silently drops a callback, unlock polling after 6s.
        if (_qInFlight && (now - _qReqMs) < Q_TIMEOUT_MS) {
            return;
        }
        _qInFlight = true;
        _qReqMs = now;
        ApiClient.pollQueue(_qSeenId, _qSeenAt, method(:onQueuePoll));
    }

    function onQueuePoll(code as Number, data as Dictionary or String or Null) as Void {
        _qInFlight = false;
        if (code != 200 || !(data instanceof Dictionary)) {
            return;
        }
        var d = data as Dictionary;

        // Fast-path v2 response: {"n":0} when idle, {"n":1,"id":...,"at":...,"age":...,"trip":{...}} when new.
        if (d.hasKey("n")) {
            var n = GeoMath.isNum(d["n"]) ? (d["n"] as Numeric).toNumber() : 0;
            if (n == 0) {
                return;
            }
            var id = (d["id"] instanceof String) ? (d["id"] as String) : "";
            var at = GeoMath.isNum(d["at"]) ? (d["at"] as Numeric).toNumber() : 0;
            var age = GeoMath.isNum(d["age"]) ? (d["age"] as Numeric).toNumber() : 0;
            if (id.length() == 0) {
                return;
            }
            if (id.equals(_qSeenId) && (at == 0 || at == _qSeenAt)) {
                return;
            }
            var shouldAlert = _hasSavedSeen || age <= Q_FRESH_AGE_S;
            saveSeenQueue(id, at);
            if (!shouldAlert) {
                return;
            }
            var inlineTrip = (d["trip"] instanceof Dictionary) ? (d["trip"] as Dictionary) : null;
            onNewPhoneTrip(id, inlineTrip);
            return;
        }

        // Legacy fallback response: {"id":..., "at":...}
        var lid = (d["id"] instanceof String) ? (d["id"] as String) : "";
        var lat = GeoMath.isNum(d["at"]) ? (d["at"] as Numeric).toNumber() : 0;
        if (lid.length() == 0) {
            return;
        }
        if (!lid.equals(_qSeenId) || (lat > 0 && lat != _qSeenAt)) {
            saveSeenQueue(lid, lat);
            onNewPhoneTrip(lid, null);
        }
    }

    function onNewPhoneTrip(tripId as String, inlineTrip as Dictionary?) as Void {
        try {
            if (Attention has :vibrate) {
                Attention.vibrate([
                    new Attention.VibeProfile(100, 220),
                    new Attention.VibeProfile(0, 80),
                    new Attention.VibeProfile(100, 260)
                ]);
            }
        } catch (ex) {
        }
        try {
            if (Attention has :playTone) {
                Attention.playTone(Attention.TONE_ALERT_HI);
            }
        } catch (ex) {
        }
        try {
            if (Attention has :backlight) {
                Attention.backlight(true);
            }
        } catch (ex) {
        }

        if (inlineTrip != null) {
            // Instant open straight into the Start page (0 extra BLE round-trips!)
            var jv = new JourneyView(inlineTrip, gps);
            var jd = new JourneyDelegate(jv);
            if (_inJourney) {
                WatchUi.switchToView(jv, jd, WatchUi.SLIDE_UP);
            } else {
                WatchUi.pushView(jv, jd, WatchUi.SLIDE_UP);
            }
        } else {
            var loader = new TripLoaderView(tripId, gps);
            if (_inJourney) {
                WatchUi.switchToView(loader, new WatchUi.BehaviorDelegate(), WatchUi.SLIDE_UP);
            } else {
                WatchUi.pushView(loader, new WatchUi.BehaviorDelegate(), WatchUi.SLIDE_UP);
            }
        }

        var home = _home;
        if (home != null) {
            home.refreshSilent();
        }
    }

    function getInitialView() as [Views] or [Views, InputDelegates] {
        var view = new HomeView(gps);
        _home = view;
        var delegate = new HomeDelegate(view, gps);
        return [view, delegate];
    }
}

function getUkNavApp() as UkNavApp {
    return Application.getApp() as UkNavApp;
}
