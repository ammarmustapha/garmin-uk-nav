import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

class RoutePickerView extends WatchUi.View {
    private var _gps as GpsTracker;
    private var _dest as String;
    private var _label as String;
    private var _mode as String;
    private var _status as String = "Planning route...";
    private var _opts as Array<Dictionary> = [] as Array<Dictionary>;
    private var _pushed as Boolean = false;

    function initialize(gps as GpsTracker, dest as String, label as String, mode as String) {
        View.initialize();
        _gps = gps;
        _dest = dest;
        _label = label;
        _mode = mode;
    }

    function onShow() as Void {
        if (!_pushed && _opts.size() == 0) {
            fetchRoutes();
        }
    }

    function fetchRoutes() as Void {
        _status = "Planning " + _mode + "...";
        WatchUi.requestUpdate();
        var fromStr = _gps.lat.format("%.5f") + "," + _gps.lon.format("%.5f");
        ApiClient.planRoute(fromStr, _dest, _mode, method(:onPlanResponse));
    }

    function cycleMode() as Void {
        if (_mode.equals("transit")) {
            _mode = "walk";
        } else if (_mode.equals("walk")) {
            _mode = "cycle";
        } else {
            _mode = "transit";
        }
        _opts = [] as Array<Dictionary>;
        _pushed = false;
        fetchRoutes();
    }

    function onPlanResponse(code as Number, data as Dictionary or String or Null) as Void {
        if (code == 200 && data instanceof Dictionary) {
            var d = data as Dictionary;
            if (d["opts"] instanceof Array && (d["opts"] as Array).size() > 0) {
                _opts = d["opts"] as Array<Dictionary>;
                var toName = (d["to"] instanceof String) ? (d["to"] as String) : _label;
                _pushed = true;
                openOptionsMenu(toName);
                return;
            }
            _status = "No routes found";
        } else {
            _status = ApiClient.describeError(code);
        }
        WatchUi.requestUpdate();
    }

    private function openOptionsMenu(toName as String) as Void {
        var menu = new WatchUi.Menu2({ :title => toName });
        for (var i = 0; i < _opts.size(); i++) {
            var opt = _opts[i] as Dictionary;
            var tid = opt["id"] as String;
            var mins = (opt["mins"] instanceof Numeric) ? (opt["mins"] as Numeric).toNumber().toString() + "m" : "";
            var eta = (opt["eta"] instanceof String) ? (" · " + (opt["eta"] as String)) : "";
            var title = mins + eta;
            var summary = buildLegsSummary(opt["legs"]);
            if (opt["disr"] == true) {
                summary = "! " + summary;
            }
            menu.addItem(new WatchUi.MenuItem(title, summary, tid, {}));
        }
        menu.addItem(new WatchUi.MenuItem("Switch Mode", "Current: " + _mode, "mode", {}));
        WatchUi.switchToView(menu, new RouteOptionsMenuDelegate(self, _gps), WatchUi.SLIDE_LEFT);
    }

    private function buildLegsSummary(legsObj as Object?) as String {
        if (!(legsObj instanceof Array)) {
            return "";
        }
        var arr = legsObj as Array;
        var out = "";
        for (var i = 0; i < arr.size(); i++) {
            var l = arr[i] as Dictionary;
            var ln = (l["ln"] instanceof String) ? (l["ln"] as String) : "";
            if (ln.length() > 0) {
                if (out.length() > 0) {
                    out = out + " > ";
                }
                out = out + ln;
            }
        }
        return out;
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();
        dc.setColor(0x0098D4, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 34) / 100, Graphics.FONT_SMALL, _label, Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 52) / 100, Graphics.FONT_TINY, _status, Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 70) / 100, Graphics.FONT_XTINY, "Select: change mode", Graphics.TEXT_JUSTIFY_CENTER);
    }
}

class RoutePickerViewDelegate extends WatchUi.BehaviorDelegate {
    private var _view as RoutePickerView;

    function initialize(view as RoutePickerView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onSelect() as Boolean {
        _view.cycleMode();
        return true;
    }
}

class RouteOptionsMenuDelegate extends WatchUi.Menu2InputDelegate {
    private var _picker as RoutePickerView;
    private var _gps as GpsTracker;

    function initialize(picker as RoutePickerView, gps as GpsTracker) {
        Menu2InputDelegate.initialize();
        _picker = picker;
        _gps = gps;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId() as String;
        if (id.equals("mode")) {
            _picker.cycleMode();
            WatchUi.switchToView(_picker, new RoutePickerViewDelegate(_picker), WatchUi.SLIDE_RIGHT);
            return;
        }
        var loader = new TripLoaderView(id, _gps);
        WatchUi.pushView(loader, new WatchUi.BehaviorDelegate(), WatchUi.SLIDE_LEFT);
    }
}

class TripLoaderView extends WatchUi.View {
    private var _tripId as String;
    private var _gps as GpsTracker;
    private var _status as String = "Loading itinerary...";
    private var _requested as Boolean = false;

    function initialize(tripId as String, gps as GpsTracker) {
        View.initialize();
        _tripId = tripId;
        _gps = gps;
    }

    function onShow() as Void {
        if (!_requested) {
            _requested = true;
            ApiClient.fetchTrip(_tripId, method(:onTripResponse));
        }
    }

    function onTripResponse(code as Number, data as Dictionary or String or Null) as Void {
        if (code == 200 && data instanceof Dictionary) {
            var jv = new JourneyView(data as Dictionary, _gps);
            WatchUi.switchToView(jv, new JourneyDelegate(jv), WatchUi.SLIDE_LEFT);
            return;
        }
        // Fallback to offline copy if saved locally
        var cached = OfflineStore.loadTrip(_tripId);
        if (cached != null) {
            var jvOff = new JourneyView(cached, _gps);
            WatchUi.switchToView(jvOff, new JourneyDelegate(jvOff), WatchUi.SLIDE_LEFT);
            return;
        }
        _status = ApiClient.describeError(code);
        WatchUi.requestUpdate();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, h / 2 - 12, Graphics.FONT_SMALL, _status, Graphics.TEXT_JUSTIFY_CENTER);
    }
}
