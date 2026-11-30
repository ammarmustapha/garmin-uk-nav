import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

class HomeView extends WatchUi.View {
    private var _gps as GpsTracker;
    private var _status as String = "Loading UK Nav...";
    private var _favs as Array<Dictionary> = [] as Array<Dictionary>;
    private var _queued as Dictionary? = null;
    private var _loaded as Boolean = false;
    private var _menuOpened as Boolean = false;

    function initialize(gps as GpsTracker) {
        View.initialize();
        _gps = gps;
    }

    function onShow() as Void {
        if (!_loaded) {
            refresh();
        }
    }

    function refresh() as Void {
        _status = "Syncing...";
        _loaded = false;
        WatchUi.requestUpdate();
        var lat = _gps.hasFix ? _gps.lat : null;
        var lon = _gps.hasFix ? _gps.lon : null;
        ApiClient.fetchHome(lat, lon, method(:onHomeResponse));
    }

    function onHomeResponse(code as Number, data as Dictionary or String or Null) as Void {
        _loaded = true;
        if (code == 200 && data instanceof Dictionary) {
            var d = data as Dictionary;
            if (d["favs"] instanceof Array) {
                _favs = d["favs"] as Array<Dictionary>;
            } else {
                _favs = [] as Array<Dictionary>;
            }
            if (d["queued"] instanceof Dictionary) {
                _queued = d["queued"] as Dictionary;
            } else {
                _queued = null;
            }
            _status = "Ready";
        } else {
            _status = ApiClient.describeError(code);
        }
        WatchUi.requestUpdate();
        if (!_menuOpened) {
            _menuOpened = true;
            openMainMenu();
        }
    }

    function openMainMenu() as Void {
        var menu = new WatchUi.Menu2({ :title => "UK Transit Nav" });

        if (_queued != null) {
            var q = _queued as Dictionary;
            var qTo = (q["to"] != null) ? (q["to"] as String) : "Queued Trip";
            var qSub = "";
            if (q["mins"] != null) {
                qSub = (q["mins"] as Number).toString() + "m";
            }
            if (q["sum"] instanceof String && (q["sum"] as String).length() > 0) {
                qSub = (qSub.length() > 0) ? (qSub + " · " + (q["sum"] as String)) : (q["sum"] as String);
            }
            menu.addItem(new WatchUi.MenuItem("Phone: " + qTo, qSub, "queued:" + (q["id"] as String), {}));
        }

        var offTrips = OfflineStore.listTrips();
        if (offTrips.size() > 0) {
            menu.addItem(new WatchUi.MenuItem("Offline Trips", offTrips.size().toString() + " downloaded", "offline", {}));
        }

        for (var i = 0; i < _favs.size(); i++) {
            var f = _favs[i] as Dictionary;
            var name = (f["n"] instanceof String) ? (f["n"] as String) : "Place";
            var sub = (f["q"] instanceof String) ? (f["q"] as String) : "";
            var dest = sub;
            if (f["lat"] != null && f["lon"] != null) {
                dest = (f["lat"] as Numeric).toDouble().format("%.5f") + "," + (f["lon"] as Numeric).toDouble().format("%.5f");
            }
            menu.addItem(new WatchUi.MenuItem(name, sub, "fav:" + name + "|" + dest, {}));
        }

        menu.addItem(new WatchUi.MenuItem("Nearby Departures", "Live UK/London stops", "nearby", {}));

        if (WatchUi has :TextPicker) {
            menu.addItem(new WatchUi.MenuItem("Search Place", "Postcode or station", "search", {}));
        }

        menu.addItem(new WatchUi.MenuItem("Refresh", _status, "refresh", {}));

        WatchUi.pushView(menu, new HomeMenuDelegate(self, _gps), WatchUi.SLIDE_UP);
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        dc.setColor(0x0098D4, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 30) / 100, Graphics.FONT_MEDIUM, "UK Transit Nav", Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 50) / 100, Graphics.FONT_SMALL, _status, Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        var hint = _gps.hasFix ? "GPS ready · Tap Menu" : "Waiting GPS · Tap Menu";
        dc.drawText(w / 2, (h * 70) / 100, Graphics.FONT_XTINY, hint, Graphics.TEXT_JUSTIFY_CENTER);
    }
}

class HomeDelegate extends WatchUi.BehaviorDelegate {
    private var _view as HomeView;
    private var _gps as GpsTracker;

    function initialize(view as HomeView, gps as GpsTracker) {
        BehaviorDelegate.initialize();
        _view = view;
        _gps = gps;
    }

    function onSelect() as Boolean {
        _view.openMainMenu();
        return true;
    }

    function onMenu() as Boolean {
        _view.openMainMenu();
        return true;
    }
}

class HomeMenuDelegate extends WatchUi.Menu2InputDelegate {
    private var _home as HomeView;
    private var _gps as GpsTracker;

    function initialize(home as HomeView, gps as GpsTracker) {
        Menu2InputDelegate.initialize();
        _home = home;
        _gps = gps;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId() as String;
        if (id.equals("refresh")) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            _home.refresh();
            return;
        }
        if (id.equals("offline")) {
            openOfflineMenu();
            return;
        }
        if (id.equals("nearby")) {
            var nv = new NearbyView(_gps);
            WatchUi.pushView(nv, new NearbyDelegate(nv), WatchUi.SLIDE_LEFT);
            return;
        }
        if (id.equals("search")) {
            if (WatchUi has :TextPicker) {
                WatchUi.pushView(
                    new WatchUi.TextPicker(""),
                    new SearchTextDelegate(_gps),
                    WatchUi.SLIDE_UP
                );
            }
            return;
        }
        if (id.find("queued:") == 0) {
            var tripId = id.substring(7, id.length());
            var loader = new TripLoaderView(tripId, _gps);
            WatchUi.pushView(loader, new WatchUi.BehaviorDelegate(), WatchUi.SLIDE_LEFT);
            return;
        }
        if (id.find("fav:") == 0) {
            var rest = id.substring(4, id.length());
            var sep = rest.find("|");
            var dest = (sep != null) ? rest.substring(sep + 1, rest.length()) : rest;
            var label = (sep != null) ? rest.substring(0, sep) : rest;
            var rv = new RoutePickerView(_gps, dest, label, "transit");
            WatchUi.pushView(rv, new RoutePickerViewDelegate(rv), WatchUi.SLIDE_LEFT);
            return;
        }
    }

    private function openOfflineMenu() as Void {
        var trips = OfflineStore.listTrips();
        var menu = new WatchUi.Menu2({ :title => "Offline Trips" });
        for (var i = 0; i < trips.size(); i++) {
            var t = trips[i] as Dictionary;
            var tid = t["id"] as String;
            var title = (t["to"] instanceof String) ? (t["to"] as String) : "Saved Trip";
            var sub = "";
            if (t["mins"] != null) {
                sub = (t["mins"] as Number).toString() + "m";
            }
            if (t["eta"] instanceof String && (t["eta"] as String).length() > 0) {
                sub = sub + " · ETA " + (t["eta"] as String);
            }
            menu.addItem(new WatchUi.MenuItem(title, sub, tid, {}));
        }
        WatchUi.pushView(menu, new OfflineTripsMenuDelegate(_gps), WatchUi.SLIDE_LEFT);
    }
}

class SearchTextDelegate extends WatchUi.TextPickerDelegate {
    private var _gps as GpsTracker;

    function initialize(gps as GpsTracker) {
        TextPickerDelegate.initialize();
        _gps = gps;
    }

    function onTextEntered(text as String, changed as Boolean) as Boolean {
        if (text.length() > 0) {
            var rv = new RoutePickerView(_gps, text, text, "transit");
            WatchUi.pushView(rv, new RoutePickerViewDelegate(rv), WatchUi.SLIDE_LEFT);
        }
        return true;
    }

    function onCancel() as Boolean {
        return true;
    }
}

class OfflineTripsMenuDelegate extends WatchUi.Menu2InputDelegate {
    private var _gps as GpsTracker;

    function initialize(gps as GpsTracker) {
        Menu2InputDelegate.initialize();
        _gps = gps;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var tid = item.getId() as String;
        var trip = OfflineStore.loadTrip(tid);
        if (trip != null) {
            var jv = new JourneyView(trip, _gps);
            WatchUi.pushView(jv, new JourneyDelegate(jv), WatchUi.SLIDE_LEFT);
        }
    }
}
