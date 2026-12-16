import Toybox.Attention;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Position;
import Toybox.WatchUi;

class JourneyView extends WatchUi.View {
    var trip as Dictionary;
    var gps as GpsTracker;
    var legIndex as Number = 0;
    var _startTop as Number = 9999;
    var _startBot as Number = 9999;

    private var _legs as Array<Dictionary> = [] as Array<Dictionary>;
    private var _statusMsg as String = "";
    private var _mq as Marquee = new Marquee();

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
        var app = getUkNavApp();
        app.setInJourney(true);
        app.prefetchCorridor(trip);
        _mq.start();
        syncWaypointForCurrentLeg();
        WatchUi.requestUpdate();
    }

    function onHide() as Void {
        getUkNavApp().setInJourney(false);
        _mq.stop();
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

    function isStartHit(y as Number) as Boolean {
        return y >= _startTop - 10 && y <= _startBot + 10;
    }

    function startNavigate() as Void {
        try {
            if (Attention has :vibrate) {
                Attention.vibrate([new Attention.VibeProfile(45, 25)]);
            }
        } catch (ex) {
        }
        var nv = new NavigateView(trip, gps, legIndex);
        WatchUi.pushView(nv, new NavigateDelegate(nv), WatchUi.SLIDE_LEFT);
    }

    function openActionsMenu() as Void {
        var menu = new WatchUi.Menu2({ :title => "Trip Actions" });
        var tid = trip["id"] as String?;
        var saved = (tid != null) && OfflineStore.hasTrip(tid);
        menu.addItem(new WatchUi.MenuItem(saved ? "Re-save Offline" : "Save for Offline", "Itinerary + map tiles", "save", {}));
        menu.addItem(new WatchUi.MenuItem("Start", "Turn-by-turn from this leg", "nav", {}));
        menu.addItem(new WatchUi.MenuItem("Overview", "Trip map pages", "map", {}));
        menu.addItem(new WatchUi.MenuItem("Refresh Live", "Update departures", "refresh", {}));
        if (saved) {
            menu.addItem(new WatchUi.MenuItem("Delete Offline Copy", "Free watch storage", "delete", {}));
        }
        WatchUi.pushView(menu, new JourneyActionsDelegate(self), WatchUi.SLIDE_UP);
    }

    function refreshLive() as Void {
        var tid = trip["id"] as String?;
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
        var ti = nextTurnIndex(leg);
        if (ti >= 0) {
            var first = (turns as Array)[ti] as Array;
            if (first.size() >= 2) {
                gps.setNextWaypoint(
                    "leg_" + legIndex.toString() + "_t" + ti.toString(),
                    (first[0] as Numeric).toDouble(),
                    (first[1] as Numeric).toDouble()
                );
                return;
            }
        }
        gps.setNextWaypoint("", null, null);
    }

    // The first real turn of a walking leg: turn 0 is the departure point
    // (where the walk starts), so "Next" points at turn 1 when there is one.
    private function nextTurnIndex(leg as Dictionary) as Number {
        var turns = leg["turns"];
        if (!(turns instanceof Array) || (turns as Array).size() == 0) {
            return -1;
        }
        return ((turns as Array).size() > 1) ? 1 : 0;
    }

    // Clean up redundant prefixes ("Walk to ...") and shouting ALL CAPS addresses.
    private function cleanDestLabel(raw as String) as String {
        var s = raw;
        if (s.find("Walk to ") == 0) {
            s = s.substring(8, s.length()) as String;
        } else if (s.find("Cycle to ") == 0) {
            s = s.substring(9, s.length()) as String;
        } else if (s.find("Walk towards ") == 0) {
            s = s.substring(13, s.length()) as String;
        }
        // If string has >= 4 uppercase letters and zero lowercase letters, title-case it nicely.
        var chars = s.toCharArray();
        var uppers = 0;
        var lowers = 0;
        for (var i = 0; i < chars.size(); i++) {
            var c = chars[i].toNumber();
            if (c >= 65 && c <= 90) { uppers++; }
            else if (c >= 97 && c <= 122) { lowers++; }
        }
        if (uppers >= 4 && lowers == 0) {
            var out = "" as String;
            var cap = true;
            for (var i = 0; i < chars.size(); i++) {
                var c = chars[i].toNumber();
                if (c >= 65 && c <= 90) {
                    out += (cap ? chars[i] : (c + 32).toChar()).toString();
                    cap = false;
                } else {
                    out += chars[i].toString();
                    cap = (c == 32 || c == 45 || c == 47 || c == 44);
                }
            }
            return out;
        }
        return s;
    }

    // Clean distance string with a subtle space before unit ("1.7 km", "916 m").
    private function niceDist(m as Numeric) as String {
        var meters = m.toFloat();
        if (meters >= 1000.0f) {
            return (meters / 1000.0f).format("%.1f") + " km";
        }
        return meters.toNumber().toString() + " m";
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
        var mode = (leg["m"] instanceof String) ? (leg["m"] as String) : "";
        var isActiveLeg = mode.equals("walk") || mode.equals("cycle");
        var lineName = (leg["ln"] instanceof String) ? (leg["ln"] as String) : "Route";
        var minsNum = GeoMath.isNum(leg["mins"]) ? (leg["mins"] as Numeric).toNumber() : 0;
        var eta = (trip["eta"] instanceof String) ? (trip["eta"] as String) : "";
        var toStop = (leg["to"] instanceof String) ? (leg["to"] as String) : "";
        var dir = (leg["dir"] instanceof String) ? (leg["dir"] as String) : "";
        var dep = (leg["dep"] instanceof String) ? (leg["dep"] as String) : "";
        var plat = (leg["plat"] instanceof String) ? (leg["plat"] as String) : "";
        var isOffline = (trip["offline"] == true);
        var multiLeg = _legs.size() > 1;
        var legNo = (legIndex + 1).toString() + "/" + _legs.size().toString();

        // Start button anchored cleanly in the lower third with generous bottom balance
        var sW = (w * 54) / 100;
        var sH = (h * 13) / 100;
        var startTop = (h * 73) / 100;
        _startTop = startTop;
        _startBot = _startTop + sH;

        if (isActiveLeg) {
            // 1) Sleek dark mode capsule pill with subtle Vektor emerald indicator dot
            var topLbl = mode.equals("cycle") ? "CYCLE" : "WALK";
            if (multiLeg) {
                topLbl = legNo + " · " + topLbl;
            }
            var chipFont = Graphics.FONT_XTINY;
            var chipTxtW = dc.getTextWidthInPixels(topLbl, chipFont);
            var chipH = dc.getFontHeight(chipFont) + 6;
            if (chipH < 28) { chipH = 28; }
            var dotR = 3;
            var chipW = chipTxtW + 32;
            var chipX = (w - chipW) / 2;
            var chipY = (h * 9) / 100;
            dc.setColor(0x1C2128, Graphics.COLOR_TRANSPARENT);
            dc.fillRoundedRectangle(chipX, chipY, chipW, chipH, chipH / 2);
            dc.setColor(0x2F3744, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(1);
            dc.drawRoundedRectangle(chipX, chipY, chipW, chipH, chipH / 2);
            dc.setColor(0x2FD38F, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(chipX + 14, chipY + chipH / 2, dotR);
            dc.setColor(0xD2D6DC, Graphics.COLOR_TRANSPARENT);
            dc.drawText(chipX + 22, chipY + chipH / 2, chipFont, topLbl, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);

            // 2) Crisp destination title (FONT_SMALL max so 2-line names stay spacious & never crowd)
            var destRaw = (toStop.length() > 0) ? toStop : dir;
            var destTitle = cleanDestLabel(destRaw);
            var titleTop = chipY + chipH + 14;
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            var usedH = _mq.drawFit(
                dc,
                3,
                titleTop,
                [Graphics.FONT_SMALL, Graphics.FONT_TINY, Graphics.FONT_XTINY] as Array<Graphics.FontType>,
                destTitle,
                2
            );

            // 3) Subtle hairline separator between destination and metrics
            var divY = titleTop + usedH + 12;
            var minDivY = (h * 43) / 100;
            var maxDivY = (h * 47) / 100;
            if (divY < minDivY) { divY = minDivY; }
            if (divY > maxDivY) { divY = maxDivY; }
            dc.setColor(0x2A313D, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(1);
            dc.drawLine(w / 2 - (w * 16) / 100, divY, w / 2 + (w * 16) / 100, divY);

            // 4) Metrics block: "25 min · 1.7 km" + "Arrive 12:07" with guaranteed clearance above Start
            var stat = (minsNum > 0) ? (minsNum.toString() + " min") : "";
            if (GeoMath.isNum(leg["dist"])) {
                var dStr = niceDist(leg["dist"] as Numeric);
                stat = (stat.length() > 0) ? (stat + " · " + dStr) : dStr;
            }
            var statY = divY + 10;
            dc.setColor(0xF1F3F4, Graphics.COLOR_TRANSPARENT);
            var statH = _mq.drawFit(dc, 4, statY, [Graphics.FONT_TINY, Graphics.FONT_XTINY] as Array<Graphics.FontType>, stat, 1);

            if (eta.length() > 0) {
                var etaY = statY + statH + 4;
                var etaH = dc.getFontHeight(Graphics.FONT_XTINY);
                if (etaY + etaH <= startTop - 14) {
                    dc.setColor(0x9AA0A6, Graphics.COLOR_TRANSPARENT);
                    dc.drawText(w / 2, etaY, Graphics.FONT_XTINY, "Arrive " + eta, Graphics.TEXT_JUSTIFY_CENTER);
                }
            }
        } else {
            // Calm Transit leg screen: compact real-line badge + stop + divider + departure/stops
            var topY = (h * 9) / 100;
            var topStr = multiLeg
                ? (eta.length() > 0 ? (legNo + " · Arrive " + eta) : ("Leg " + legNo))
                : (eta.length() > 0 ? ("Arrive " + eta) : "TRANSIT");
            dc.setColor(0x9AA0A6, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w / 2, topY, Graphics.FONT_XTINY, topStr, Graphics.TEXT_JUSTIFY_CENTER);

            var col = GeoMath.parseHexColor(leg["c"] as String?, 0x3C4554);
            var pillW = (w * 58) / 100;
            var pillH = (h * 10) / 100;
            var pillX = (w - pillW) / 2;
            var pillY = (h * 18) / 100;
            dc.setColor(col, Graphics.COLOR_TRANSPARENT);
            dc.fillRoundedRectangle(pillX, pillY, pillW, pillH, pillH / 2);

            var textCol = (col == 0xFFD300 || col == 0xF3A9BB) ? Graphics.COLOR_BLACK : Graphics.COLOR_WHITE;
            dc.setColor(textCol, Graphics.COLOR_TRANSPARENT);
            var badgeText = (minsNum > 0) ? (lineName + " · " + minsNum.toString() + "m") : lineName;
            var badgeFont = Graphics.FONT_TINY;
            var badgeH = dc.getFontHeight(badgeFont);
            var badgePad = pillH / 2;
            _mq.drawInBox(dc, 2, pillX + badgePad, pillY + (pillH - badgeH) / 2, pillW - 2 * badgePad, badgeFont, badgeText, Graphics.TEXT_JUSTIFY_CENTER, w / 2);

            var titleY = pillY + pillH + 10;
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            var destTitle = cleanDestLabel(toStop);
            var usedH = _mq.drawFit(dc, 3, titleY, [Graphics.FONT_SMALL, Graphics.FONT_TINY] as Array<Graphics.FontType>, destTitle, 2);

            var divY = titleY + usedH + 10;
            if (divY > (h * 50) / 100) { divY = (h * 50) / 100; }
            dc.setColor(0x2A313D, Graphics.COLOR_TRANSPARENT);
            dc.setPenWidth(1);
            dc.drawLine(w / 2 - (w * 16) / 100, divY, w / 2 + (w * 16) / 100, divY);

            var detail = "";
            if (dep.length() > 0) {
                detail = "Dep " + dep;
            }
            if (plat.length() > 0) {
                detail = (detail.length() > 0) ? (detail + " · " + plat) : plat;
            }
            var stops = leg["stops"];
            if (stops instanceof Array && (stops as Array).size() > 0) {
                var sc = (stops as Array).size().toString() + " stops";
                detail = (detail.length() > 0) ? (detail + " · " + sc) : sc;
            }
            var detY = divY + 10;
            var detH = dc.getFontHeight(Graphics.FONT_XTINY);
            if (detail.length() > 0 && detY + detH <= startTop - 14) {
                dc.setColor(0xD2D6DC, Graphics.COLOR_TRANSPARENT);
                _mq.drawFit(dc, 4, detY, [Graphics.FONT_XTINY] as Array<Graphics.FontType>, detail, 1);
            }
        }

        // Main action: generous Vektor Start pill (tap it or press Select)
        dc.setColor(0x2FD38F, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle((w - sW) / 2, _startTop, sW, sH, sH / 2);
        dc.setColor(0x0B1510, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, _startTop + sH / 2, Graphics.FONT_SMALL, "Start", Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        // Only show a quiet bottom status when genuinely offline or displaying a status message.
        if (_statusMsg.length() > 0 || isOffline) {
            var foot = (_statusMsg.length() > 0) ? _statusMsg : "Offline";
            dc.setColor(isOffline ? 0xFDD663 : 0x9AA0A6, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w / 2, (h * 88) / 100, Graphics.FONT_XTINY, foot, Graphics.TEXT_JUSTIFY_CENTER);
        }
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
        _view.startNavigate();
        return true;
    }

    // A tap on the Start button starts navigating.
    function onTap(evt as WatchUi.ClickEvent) as Boolean {
        var xy = evt.getCoordinates();
        if (_view.isStartHit(xy[1])) {
            _view.startNavigate();
            return true;
        }
        return false;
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
        } else if (id.equals("nav")) {
            _journey.startNavigate();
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
