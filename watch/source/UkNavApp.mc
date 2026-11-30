import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

class UkNavApp extends Application.AppBase {
    var gps as GpsTracker;
    private var _home as HomeView? = null;

    function initialize() {
        AppBase.initialize();
        gps = new GpsTracker();
    }

    function onStart(state as Dictionary?) as Void {
        Config.reload();
        gps.start();
    }

    // Access key / server URL changed in the Connect IQ phone app or Garmin Express.
    function onSettingsChanged() as Void {
        Config.reload();
        var home = _home;
        if (home != null) {
            home.onSettingsChanged();
        }
        WatchUi.requestUpdate();
    }

    function onActive(state as Dictionary?) as Void {
        gps.start();
    }

    function onInactive(state as Dictionary?) as Void {
        gps.stop();
    }

    function onStop(state as Dictionary?) as Void {
        gps.stop();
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
