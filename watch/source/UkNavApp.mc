import Toybox.Application;
import Toybox.Attention;
import Toybox.Lang;
import Toybox.Timer;
import Toybox.WatchUi;

class UkNavApp extends Application.AppBase {
    const Q_POLL_MS = 3500;

    var gps as GpsTracker;
    private var _home as HomeView? = null;
    private var _qTimer as Timer.Timer? = null;
    private var _qPaused as Boolean = false;
    private var _qInFlight as Boolean = false;
    private var _qSeeded as Boolean = false;
    private var _qSeenId as String = "";
    private var _qSeenAt as Number = 0;
    private var _inJourney as Boolean = false;

    function initialize() {
        AppBase.initialize();
        gps = new GpsTracker();
    }

    function onStart(state as Dictionary?) as Void {
        Config.reload();
        gps.start();
        startQueuePoll();
    }

    // Access key / server URL changed in the Connect IQ phone app or Garmin Express.
    function onSettingsChanged() as Void {
        Config.reload();
        var home = _home;
        if (home != null) {
            home.onSettingsChanged();
        }
        startQueuePoll();
        WatchUi.requestUpdate();
    }

    function onActive(state as Dictionary?) as Void {
        gps.start();
        startQueuePoll();
    }

    function onInactive(state as Dictionary?) as Void {
        stopQueuePoll();
        gps.stop();
    }

    function onStop(state as Dictionary?) as Void {
        stopQueuePoll();
        gps.stop();
    }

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

    // Record whatever trip was already queued on startup so only newly sent routes buzz.
    function seedQueue(q as Dictionary?) as Void {
        if (_qSeeded) {
            return;
        }
        _qSeeded = true;
        if (q != null) {
            _qSeenId = (q["id"] instanceof String) ? (q["id"] as String) : "";
            _qSeenAt = GeoMath.isNum(q["at"]) ? (q["at"] as Numeric).toNumber() : 0;
        } else {
            _qSeenId = "";
            _qSeenAt = 0;
        }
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
        _qInFlight = false;
    }

    function onQueueTick() as Void {
        if (_qPaused || _qInFlight || !Config.hasApiToken() || !ApiClient.isPhoneConnected()) {
            return;
        }
        _qInFlight = true;
        ApiClient.pollQueue(method(:onQueuePoll));
    }

    function onQueuePoll(code as Number, data as Dictionary or String or Null) as Void {
        _qInFlight = false;
        if (_qPaused || code != 200 || !(data instanceof Dictionary)) {
            return;
        }
        var d = data as Dictionary;
        var id = (d["id"] instanceof String) ? (d["id"] as String) : "";
        var at = GeoMath.isNum(d["at"]) ? (d["at"] as Numeric).toNumber() : 0;

        if (!_qSeeded) {
            _qSeeded = true;
            _qSeenId = id;
            _qSeenAt = at;
            return;
        }

        if (id.length() == 0) {
            _qSeenId = "";
            _qSeenAt = 0;
            return;
        }

        if (!id.equals(_qSeenId) || (at > 0 && at != _qSeenAt)) {
            _qSeenId = id;
            _qSeenAt = at;
            onNewPhoneTrip(id);
        }
    }

    function onNewPhoneTrip(tripId as String) as Void {
        try {
            if (Attention has :vibrate) {
                Attention.vibrate([
                    new Attention.VibeProfile(90, 180),
                    new Attention.VibeProfile(0, 80),
                    new Attention.VibeProfile(100, 220)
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

        var loader = new TripLoaderView(tripId, gps);
        if (_inJourney) {
            WatchUi.switchToView(loader, new WatchUi.BehaviorDelegate(), WatchUi.SLIDE_UP);
        } else {
            WatchUi.pushView(loader, new WatchUi.BehaviorDelegate(), WatchUi.SLIDE_UP);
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
