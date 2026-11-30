import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

class UkNavApp extends Application.AppBase {
    var gps as GpsTracker;

    function initialize() {
        AppBase.initialize();
        gps = new GpsTracker();
    }

    function onStart(state as Dictionary?) as Void {
        gps.start();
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
        var delegate = new HomeDelegate(view, gps);
        return [view, delegate];
    }
}

function getUkNavApp() as UkNavApp {
    return Application.getApp() as UkNavApp;
}
