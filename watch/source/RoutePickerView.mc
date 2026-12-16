import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Timer;
import Toybox.WatchUi;

class RoutePickerView extends WatchUi.View {
    private var _gps as GpsTracker;
    private var _dest as String;
    private var _label as String;
    private var _mode as String;
    private var _title as String = "Searching...";
    private var _status as String = "";
    private var _isError as Boolean = false;
    private var _opts as Array<Dictionary> = [] as Array<Dictionary>;
    private var _pushed as Boolean = false;
    private var _busy as Boolean = false;
    private var _refetch as Boolean = false;
    private var _visible as Boolean = false;
    private var _mq as Marquee = new Marquee();
    // Until the first real fix, GpsTracker holds a default (Trafalgar Square):
    // never plan from it, wait for the fix instead.
    private var _gpsTimer as Timer.Timer? = null;
    private var _gpsWaitTicks as Number = 0;

    function initialize(gps as GpsTracker, dest as String, label as String, mode as String) {
        View.initialize();
        _gps = gps;
        _dest = dest;
        _label = label;
        _mode = mode;
    }

    function onShow() as Void {
        _visible = true;
        _mq.start();
        if (!_pushed && _opts.size() == 0 && !_busy) {
            fetchRoutes();
        }
    }

    function onHide() as Void {
        _visible = false;
        _mq.stop();
        stopGpsWait();
    }

    private function stopGpsWait() as Void {
        if (_gpsTimer != null) {
            (_gpsTimer as Timer.Timer).stop();
            _gpsTimer = null;
        }
    }

    function onGpsWait() as Void {
        if (_gps.hasFix) {
            stopGpsWait();
            fetchRoutes();
            return;
        }
        _gpsWaitTicks++;
        if (_gpsWaitTicks % 5 == 0) {
            _gps.refresh();
        }
    }

    function fetchRoutes() as Void {
        if (_busy) {
            // A response is still on its way; refetch with the new mode when it lands.
            _refetch = true;
            _title = "Searching...";
            _status = modeLabel();
            WatchUi.requestUpdate();
            return;
        }
        _refetch = false;
        _isError = false;
        if (!_gps.hasFix) {
            _title = "Waiting for GPS";
            _status = "Routes start where you are";
            WatchUi.requestUpdate();
            if (_gpsTimer == null) {
                _gpsWaitTicks = 0;
                _gps.refresh();
                var t = new Timer.Timer();
                t.start(method(:onGpsWait), 1000, true);
                _gpsTimer = t;
            }
            return;
        }
        _busy = true;
        _title = "Searching...";
        _status = modeLabel();
        WatchUi.requestUpdate();
        var fromStr = _gps.lat.format("%.5f") + "," + _gps.lon.format("%.5f");
        ApiClient.planRoute(fromStr, _dest, _mode, _label, method(:onPlanResponse));
    }

    // Change mode without fetching (the menu delegate switches back to us and
    // onShow() fetches); used from the options menu.
    function nextMode() as Void {
        if (_mode.equals("transit")) {
            _mode = "walk";
        } else if (_mode.equals("walk")) {
            _mode = "cycle";
        } else {
            _mode = "transit";
        }
        _opts = [] as Array<Dictionary>;
        _pushed = false;
    }

    // Select on this screen: retry after an error, otherwise switch mode.
    function onUserSelect() as Void {
        if (!_isError) {
            nextMode();
        } else {
            _opts = [] as Array<Dictionary>;
            _pushed = false;
        }
        fetchRoutes();
    }

    private function modeLabel() as String {
        if (_mode.equals("walk")) {
            return "Walking";
        } else if (_mode.equals("cycle")) {
            return "Cycling";
        }
        return "Public transport";
    }

    function onPlanResponse(code as Number, data as Dictionary or String or Null) as Void {
        _busy = false;
        if (_refetch) {
            fetchRoutes();
            return;
        }
        if (code == 200 && data instanceof Dictionary) {
            var d = data as Dictionary;
            if (d["opts"] instanceof Array && (d["opts"] as Array).size() > 0) {
                _opts = d["opts"] as Array<Dictionary>;
                var toName = (d["to"] instanceof String) ? (d["to"] as String) : _label;
                _label = toName;
                if (_visible) {
                    // switchToView replaces whatever is on top, so only do it while we are.
                    _pushed = true;
                    openOptionsMenu(toName);
                } else {
                    _title = "Routes ready";
                    _status = "Select to view";
                }
                return;
            }
            showError("No routes found", "Select: try " + nextModeLabel());
        } else if (code == 404) {
            // Server returns 404 when the place can't be found or no route exists.
            showError("Not found", "Check postcode/place");
        } else if (code == 400) {
            showError("Search failed", "Bad request");
        } else {
            showError("Search failed", ApiClient.describeError(code));
        }
    }

    private function nextModeLabel() as String {
        if (_mode.equals("transit")) {
            return "walking";
        } else if (_mode.equals("walk")) {
            return "cycling";
        }
        return "transit";
    }

    private function showError(title as String, detail as String) as Void {
        _isError = !title.equals("No routes found");
        _title = title;
        _status = detail;
        WatchUi.requestUpdate();
    }

    function openOptionsIfReady() as Boolean {
        if (_opts.size() > 0 && !_busy) {
            _pushed = true;
            openOptionsMenu(_label);
            return true;
        }
        return false;
    }

    private function openOptionsMenu(toName as String) as Void {
        var menu = new WatchUi.Menu2({ :title => toName });
        for (var i = 0; i < _opts.size(); i++) {
            var opt = _opts[i] as Dictionary;
            var tid = opt["id"] as String;
            var mins = GeoMath.isNum(opt["mins"]) ? (opt["mins"] as Numeric).toNumber().toString() + "m" : "";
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
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();
        // Destination (what was typed, or the resolved place name)
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        _mq.drawCentered(dc, 1, (h * 26) / 100, Graphics.FONT_SMALL, _label);
        // Searching... / error title
        dc.setColor(_isError ? 0xF87171 : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        _mq.drawCentered(dc, 2, (h * 44) / 100, Graphics.FONT_SMALL, _title);
        // Mode / error detail
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        _mq.drawCentered(dc, 3, (h * 58) / 100, Graphics.FONT_XTINY, _status);
        var hint = _isError ? "Select: retry" : "Select: change mode";
        _mq.drawCentered(dc, 4, (h * 72) / 100, Graphics.FONT_XTINY, hint);
    }
}

class RoutePickerViewDelegate extends WatchUi.BehaviorDelegate {
    private var _view as RoutePickerView;

    function initialize(view as RoutePickerView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onSelect() as Boolean {
        if (!_view.openOptionsIfReady()) {
            _view.onUserSelect();
        }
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
            // Only change the mode here; the picker fetches in onShow() once it is on top.
            _picker.nextMode();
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
    private var _visible as Boolean = false;

    function initialize(tripId as String, gps as GpsTracker) {
        View.initialize();
        _tripId = tripId;
        _gps = gps;
    }

    function onShow() as Void {
        _visible = true;
        getUkNavApp().setInJourney(true);
        if (!_requested) {
            _requested = true;
            ApiClient.fetchTrip(_tripId, method(:onTripResponse));
        }
    }

    function onHide() as Void {
        _visible = false;
        getUkNavApp().setInJourney(false);
    }

    function onTripResponse(code as Number, data as Dictionary or String or Null) as Void {
        var trip = null;
        if (code == 200 && data instanceof Dictionary) {
            trip = data as Dictionary;
        } else {
            // Fallback to offline copy if saved locally
            trip = OfflineStore.loadTrip(_tripId);
        }
        if (trip != null) {
            // switchToView replaces the top view: skip it if the user already left.
            if (_visible) {
                var jv = new JourneyView(trip, _gps);
                WatchUi.switchToView(jv, new JourneyDelegate(jv), WatchUi.SLIDE_LEFT);
            }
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
        dc.drawText(w / 2, h / 2 - dc.getFontHeight(Graphics.FONT_SMALL) / 2, Graphics.FONT_SMALL, _status, Graphics.TEXT_JUSTIFY_CENTER);
    }
}
