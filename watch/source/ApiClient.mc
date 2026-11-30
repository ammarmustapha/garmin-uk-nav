import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

module ApiClient {
    function buildHeaders() as Dictionary {
        var headers = {
            "Accept" => "application/json"
        };
        var token = Config.getApiToken();
        if (token.length() > 0) {
            headers["X-Api-Key"] = token;
        }
        return headers;
    }

    function fetchHome(
        lat as Double?,
        lon as Double?,
        cb as Method(code as Number, data as Dictionary or String or Null) as Void
    ) as Void {
        var url = Config.getBaseUrl() + "/api/home";
        var params = {} as Dictionary;
        if (lat != null && lon != null) {
            params["lat"] = lat.format("%.5f");
            params["lon"] = lon.format("%.5f");
        }
        Communications.makeWebRequest(
            url,
            params,
            {
                :method => Communications.HTTP_REQUEST_METHOD_GET,
                :headers => buildHeaders(),
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            cb
        );
    }

    function fetchNearby(
        lat as Double,
        lon as Double,
        cb as Method(code as Number, data as Dictionary or String or Null) as Void
    ) as Void {
        var url = Config.getBaseUrl() + "/api/nearby";
        var params = {
            "lat" => lat.format("%.5f"),
            "lon" => lon.format("%.5f")
        };
        Communications.makeWebRequest(
            url,
            params,
            {
                :method => Communications.HTTP_REQUEST_METHOD_GET,
                :headers => buildHeaders(),
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            cb
        );
    }

    function planRoute(
        fromStr as String,
        toStr as String,
        mode as String,
        cb as Method(code as Number, data as Dictionary or String or Null) as Void
    ) as Void {
        var url = Config.getBaseUrl() + "/api/plan";
        var params = {
            "from" => fromStr,
            "to" => toStr,
            "mode" => mode
        };
        Communications.makeWebRequest(
            url,
            params,
            {
                :method => Communications.HTTP_REQUEST_METHOD_GET,
                :headers => buildHeaders(),
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            cb
        );
    }

    function fetchTrip(
        tripId as String,
        cb as Method(code as Number, data as Dictionary or String or Null) as Void
    ) as Void {
        var url = Config.getBaseUrl() + "/api/trip/" + tripId;
        var params = {
            "w" => Config.getScreenWidth().toString(),
            "h" => Config.getScreenHeight().toString(),
            "colors" => Config.getPreferredColors().toString()
        };
        Communications.makeWebRequest(
            url,
            params,
            {
                :method => Communications.HTTP_REQUEST_METHOD_GET,
                :headers => buildHeaders(),
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            cb
        );
    }

    function fetchMapTile(
        relativeUrl as String,
        cb as Method(code as Number, data as WatchUi.BitmapResource or Graphics.BitmapReference or Null) as Void
    ) as Void {
        var url = relativeUrl;
        if (url.find("http") != 0) {
            url = Config.getBaseUrl() + relativeUrl;
        }
        var opts = {
            :maxWidth => Config.getScreenWidth(),
            :maxHeight => Config.getScreenHeight(),
            :dithering => Communications.IMAGE_DITHERING_NONE
        };
        Communications.makeImageRequest(url, null, opts, cb);
    }

    function describeError(code as Number) as String {
        if (code == -104) {
            return "Phone disconnected";
        } else if (code == -300 || code == -2) {
            return "No signal / timeout";
        } else if (code == 401 || code == 403) {
            return "Access key rejected";
        } else if (code == 404) {
            return "Not found";
        } else if (code == -402 || code == -403) {
            return "Response too large";
        }
        return "Network err " + code.toString();
    }
}
