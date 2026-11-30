import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Position;
import Toybox.WatchUi;

class JourneyView extends WatchUi.View {
    var trip as Dictionary;
    var gps as GpsTracker;
    var legIndex as Number = 0;

    private var _legs as Array<Dictionary> = [] as Array<Dictionary>;
    private var _statusMsg as String = "";

    function initialize(tripData as Dictionary, gpsTracker as GpsTracker) {
        View.initialize();
        trip = tripData;
        gps = gpsTracker;
        if (trip["legs"] instanceof Array) {
            _legs = trip["legs"] as Array<Dictionary>;
        }
        syncWaypointForCurrentLeg();
    }

    function onShow() as Void {
        syncWaypointForCurrentLeg();
        WatchUi.requestUpdate();
    }

    function nextLeg() as Void {
        if (_legs.size() > 0 && legIndex < _legs.size() - 1) {
            legIndex += 1;
            syncWaypointForCurrentLeg();
            WatchUi.requestUpdate();
        }
    }

    function prevLeg() as Void {
        if (legIndex > 0) {
            legIndex -= 1;
            syncWaypointForCurrentLeg();
            WatchUi.requestUpdate();
        }
    }

    function openMap() as Void {
        var mv = new MapNavView(trip, gps, legIndex);
        WatchUi.pushView(mv, new MapNavDelegate(mv), WatchUi.SLIDE_LEFT);
    }

    function openActionsMenu() as Void {
        var menu = new WatchUi.Menu2({ :title => "Trip Actions" });
        var tid = trip["id"] as String;
        var saved = (tid != null) && OfflineStore.hasTrip(tid);
        menu.addItem(new WatchUi.MenuItem(saved ? "Re-save Offline" : "Save for Offline", "Itinerary + map tiles", "save", {}));
        menu.addItem(new WatchUi.MenuItem("Visual Map", "Live GPS & route", "map", {}));
        menu.addItem(new WatchUi.MenuItem("Refresh Live", "Update departures", "refresh", {}));
        if (saved) {
            menu.addItem(new WatchUi.MenuItem("Delete Offline Copy", "Free watch storage", "delete", {}));
        }
        WatchUi.pushView(menu, new JourneyActionsDelegate(self), WatchUi.SLIDE_UP);
    }

    function refreshLive() as Void {
        var tid = trip["id"] as String;
        if (tid == null) {
            return;
        }
        _statusMsg = "Refreshing...";
        WatchUi.requestUpdate();
        ApiClient.fetchTrip(tid, method(:onRefreshResponse));
    }

    function onRefreshResponse(code as Number, data as Dictionary or String or Null) as Void {
        if (code == 200 && data instanceof Dictionary) {
            trip = data as Dictionary;
            if (trip["legs"] instanceof Array) {
                _legs = trip["legs"] as Array<Dictionary>;
            }
            if (legIndex >= _legs.size()) {
                legIndex = (_legs.size() > 0) ? (_legs.size() - 1) : 0;
            }
            _statusMsg = "Updated";
            syncWaypointForCurrentLeg();
        } else {
            _statusMsg = ApiClient.describeError(code);
        }
        WatchUi.requestUpdate();
    }

    private function syncWaypointForCurrentLeg() as Void {
        if (_legs.size() == 0) {
            gps.setNextWaypoint("", null, null);
            return;
        }
        var leg = _legs[legIndex] as Dictionary;
        var turns = leg["turns"];
        if (turns instanceof Array && (turns as Array).size() > 0) {
            var first = (turns as Array)[0] as Array;
            if (first.size() >= 2) {
                gps.setNextWaypoint(
                    "leg_" + legIndex.toString() + "_t0",
                    (first[0] as Numeric).toDouble(),
                    (first[1] as Numeric).toDouble()
                );
                return;
            }
        }
        gps.setNextWaypoint("", null, null);
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        if (_legs.size() == 0) {
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w / 2, h / 2, Graphics.FONT_SMALL, "No legs in trip", Graphics.TEXT_JUSTIFY_CENTER);
            return;
        }

        var leg = _legs[legIndex] as Dictionary;
        var col = GeoMath.parseHexColor(leg["c"] as String?, 0x0098D4);
        var lineName = (leg["ln"] instanceof String) ? (leg["ln"] as String) : "Leg";
        var mins = (leg["mins"] instanceof Numeric) ? (leg["mins"] as Numeric).toNumber().toString() + "m" : "";
        var eta = (trip["eta"] instanceof String) ? (trip["eta"] as String) : "";
        var isOffline = (trip["offline"] == true) || (gps.accuracy == Position.QUALITY_NOT_AVAILABLE);

        // Top step counter & ETA
        var topLabel = "Leg " + (legIndex + 1).toString() + "/" + _legs.size().toString();
        if (eta.length() > 0) {
            topLabel = topLabel + " · ETA " + eta;
        }
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 9) / 100, Graphics.FONT_XTINY, topLabel, Graphics.TEXT_JUSTIFY_CENTER);

        // Coloured line badge pill
        var pillW = (w * 68) / 100;
        var pillH = (h * 13) / 100;
        var pillX = (w - pillW) / 2;
        var pillY = (h * 18) / 100;
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(pillX, pillY, pillW, pillH, pillH / 2);

        // Dark text on bright yellow Circle line, white otherwise
        var textCol = (col == 0xFFD300 || col == 0xF3A9BB) ? Graphics.COLOR_BLACK : Graphics.COLOR_WHITE;
        dc.setColor(textCol, Graphics.COLOR_TRANSPARENT);
        var badgeText = lineName;
        if (mins.length() > 0) {
            badgeText = badgeText + " · " + mins;
        }
        dc.drawText(w / 2, pillY + (pillH / 2) - 12, Graphics.FONT_SMALL, badgeText, Graphics.TEXT_JUSTIFY_CENTER);

        // Primary instruction / destination stop
        var toStop = (leg["to"] instanceof String) ? (leg["to"] as String) : "";
        var dir = (leg["dir"] instanceof String) ? (leg["dir"] as String) : "";
        var dep = (leg["dep"] instanceof String) ? (leg["dep"] as String) : "";
        var plat = (leg["plat"] instanceof String) ? (leg["plat"] as String) : "";
        var mode = (leg["m"] instanceof String) ? (leg["m"] as String) : "";

        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        var mainTitle = mode.equals("walk") ? (dir.length() > 0 ? dir : ("Walk to " + toStop)) : ("To: " + toStop);
        dc.drawText(w / 2, (h * 36) / 100, Graphics.FONT_SMALL, truncate(mainTitle, 24), Graphics.TEXT_JUSTIFY_CENTER);

        // Departure / platform / stops count
        var detail1 = "";
        if (dep.length() > 0) {
            detail1 = "Dep " + dep;
        }
        if (plat.length() > 0) {
            detail1 = (detail1.length() > 0) ? (detail1 + " · " + plat) : plat;
        } else if (leg["dist"] instanceof Numeric) {
            var dStr = GeoMath.formatDist(leg["dist"] as Numeric);
            detail1 = (detail1.length() > 0) ? (detail1 + " · " + dStr) : dStr;
        }
        dc.setColor(0x22C55E, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 50) / 100, Graphics.FONT_TINY, truncate(detail1, 26), Graphics.TEXT_JUSTIFY_CENTER);

        // Stops list summary OR next walking turn
        var detail2 = "";
        var stops = leg["stops"];
        var turns = leg["turns"];
        if (stops instanceof Array && (stops as Array).size() > 0) {
            var sArr = stops as Array;
            detail2 = sArr.size().toString() + " stops · get off " + (sArr[sArr.size() - 1] as String);
        } else if (turns instanceof Array && (turns as Array).size() > 0) {
            var t0 = (turns as Array)[0] as Array;
            if (t0.size() >= 4) {
                var liveDist = gps.getDistanceToTarget();
                var dm = (liveDist != null) ? GeoMath.formatDist(liveDist) : GeoMath.formatDist(t0[3] as Numeric);
                detail2 = dm + " · " + (t0[2] as String);
            }
        } else if (dir.length() > 0) {
            detail2 = dir;
        }
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 63) / 100, Graphics.FONT_XTINY, truncate(detail2, 30), Graphics.TEXT_JUSTIFY_CENTER);

        // Bottom status / hint bar
        var footer = _statusMsg.length() > 0
            ? _statusMsg
            : (isOffline ? "Offline · Select: Map" : "Select: Map · Menu: Save");
        dc.setColor(isOffline ? 0xF59E0B : 0x64748B, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 82) / 100, Graphics.FONT_XTINY, footer, Graphics.TEXT_JUSTIFY_CENTER);
    }

    private function truncate(s as String, maxLen as Number) as String {
        if (s.length() <= maxLen) {
            return s;
        }
        return s.substring(0, maxLen - 1) + ".";
    }
}

class JourneyDelegate extends WatchUi.BehaviorDelegate {
    private var _view as JourneyView;

    function initialize(view as JourneyView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onNextPage() as Boolean {
        _view.nextLeg();
        return true;
    }

    function onPreviousPage() as Boolean {
        _view.prevLeg();
        return true;
    }

    function onSelect() as Boolean {
        _view.openMap();
        return true;
    }

    function onMenu() as Boolean {
        _view.openActionsMenu();
        return true;
    }
}

class JourneyActionsDelegate extends WatchUi.Menu2InputDelegate {
    private var _journey as JourneyView;

    function initialize(journey as JourneyView) {
        Menu2InputDelegate.initialize();
        _journey = journey;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId() as String;
        WatchUi.popView(WatchUi.SLIDE_DOWN);
        if (id.equals("save")) {
            var dl = new OfflineDownloaderView(_journey.trip);
            WatchUi.pushView(dl, new WatchUi.BehaviorDelegate(), WatchUi.SLIDE_UP);
        } else if (id.equals("map")) {
            _journey.openMap();
        } else if (id.equals("refresh")) {
            _journey.refreshLive();
        } else if (id.equals("delete")) {
            var tid = _journey.trip["id"] as String;
            if (tid != null) {
                OfflineStore.deleteTrip(tid);
            }
        }
    }
}
