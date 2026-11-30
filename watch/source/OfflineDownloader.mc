import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

class OfflineDownloaderView extends WatchUi.View {
    private var _trip as Dictionary;
    private var _tiles as Array<Dictionary> = [] as Array<Dictionary>;
    private var _cur as Number = 0;
    private var _savedCount as Number = 0;
    private var _done as Boolean = false;
    private var _status as String = "Saving itinerary...";
    private var _started as Boolean = false;
    private var _tries as Number = 0;
    private var _failed as Number = 0;

    function initialize(tripData as Dictionary) {
        View.initialize();
        _trip = tripData;
        if (tripData["tiles"] instanceof Array) {
            _tiles = tripData["tiles"] as Array<Dictionary>;
        }
    }

    function onShow() as Void {
        if (!_started) {
            _started = true;
            startDownload();
        }
    }

    private function startDownload() as Void {
        if (!OfflineStore.saveTrip(_trip)) {
            _status = "Storage full";
            _done = true;
            WatchUi.requestUpdate();
            return;
        }
        downloadNextTile();
    }

    private function downloadNextTile() as Void {
        if (_cur >= _tiles.size()) {
            _done = true;
            _status = (_savedCount == _tiles.size())
                ? "Saved offline (" + _savedCount.toString() + " maps)"
                : "Saved " + _savedCount.toString() + "/" + _tiles.size().toString() + " maps" + (_failed > 0 ? " · " + _failed.toString() + " failed" : " · storage full");
            WatchUi.requestUpdate();
            return;
        }
        var tile = _tiles[_cur] as Dictionary;
        _status = "Map " + (_cur + 1).toString() + "/" + _tiles.size().toString() + "...";
        WatchUi.requestUpdate();

        if (tile["url"] instanceof String) {
            ApiClient.fetchMapTile(tile["url"] as String, method(:onTileDownloaded));
        } else {
            _cur += 1;
            downloadNextTile();
        }
    }

    function onTileDownloaded(code as Number, data as WatchUi.BitmapResource or Graphics.BitmapReference or Null) as Void {
        if (code != 200 || data == null) {
            // Retry a failed map once before moving on (one missing tile used to
            // leave that leg's page blank).
            if (_tries < 1) {
                _tries += 1;
                downloadNextTile();
                return;
            }
            _failed += 1;
        }
        _tries = 0;
        if (code == 200 && data != null) {
            var tile = _tiles[_cur] as Dictionary;
            var tripId = _trip["id"] as String;
            var tileId = tile["id"] as String;
            if (tripId != null && tileId != null) {
                if (OfflineStore.saveTileBitmap(tripId, tileId, data)) {
                    _savedCount += 1;
                }
            }
        }
        // Release local reference immediately before next tile
        data = null;
        _cur += 1;
        downloadNextTile();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        // Outer progress ring
        var total = (_tiles.size() > 0) ? _tiles.size() : 1;
        var pct = _done ? 100 : ((_cur * 100) / total);
        dc.setColor(0x1E293B, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(8);
        dc.drawCircle(w / 2, h / 2, (w / 2) - 16);

        if (pct > 0) {
            dc.setColor(_done ? 0x22C55E : 0x0098D4, Graphics.COLOR_TRANSPARENT);
            var endDeg = 90 - ((pct * 360) / 100);
            dc.drawArc(w / 2, h / 2, (w / 2) - 16, Graphics.ARC_CLOCKWISE, 90, endDeg);
        }
        dc.setPenWidth(1);

        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, (h * 42) / 100, Graphics.FONT_SMALL, _status, Graphics.TEXT_JUSTIFY_CENTER);

        if (_done) {
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w / 2, (h * 60) / 100, Graphics.FONT_XTINY, "Press Back to continue", Graphics.TEXT_JUSTIFY_CENTER);
        }
    }
}
