import Toybox.Application;
import Toybox.Lang;
import Toybox.System;
import Toybox.WatchUi;

// Runtime configuration.
//
// Order of precedence for the backend URL and access key:
//   1. App settings (Connect IQ phone app / Garmin Express): properties
//      "baseUrl" and "apiToken" (see resources/settings.xml).
//   2. Build-time defaults below. build.sh can bake a token in for cable
//      (sideload) builds; store builds made by release.sh always keep it empty.
//
// Values are cached and re-read by Config.reload(), which the app calls on
// start and from AppBase.onSettingsChanged().
module Config {
    const DEFAULT_BASE_URL = "https://garmin-uk-nav.vercel.app";
    const DEFAULT_API_TOKEN = "";

    var _baseUrl as String? = null;
    var _token as String? = null;

    function reload() as Void {
        _baseUrl = null;
        _token = null;
        getBaseUrl();
        getApiToken();
    }

    function getBaseUrl() as String {
        var cached = _baseUrl;
        if (cached != null) {
            return cached;
        }
        var url = DEFAULT_BASE_URL;
        var v = readStringProperty("baseUrl");
        // Ignore anything that isn't an https URL (Connect IQ blocks plain http anyway).
        if (v.length() > 10 && v.find("https://") == 0) {
            url = v;
        }
        var result = trimTrailingSlash(url);
        _baseUrl = result;
        return result;
    }

    function getApiToken() as String {
        var cached = _token;
        if (cached != null) {
            return cached;
        }
        var v = readStringProperty("apiToken");
        var result = (v.length() > 0) ? v : DEFAULT_API_TOKEN;
        _token = result;
        return result;
    }

    function hasApiToken() as Boolean {
        return getApiToken().length() > 0;
    }

    function readStringProperty(key as String) as String {
        try {
            var v = Application.Properties.getValue(key);
            if (v instanceof String) {
                return trim(v as String);
            }
        } catch (e) {
            // Property missing (e.g. older settings store); use defaults.
        }
        return "";
    }

    // The app's own version, e.g. "0.3.1". Monkey C has no API for it, so it is
    // the AppVersion string resource, which release.sh keeps equal to the
    // manifest version (check-version.sh fails the build if they differ).
    function appVersion() as String {
        return WatchUi.loadResource(Rez.Strings.AppVersion) as String;
    }

    function getScreenWidth() as Number {
        return System.getDeviceSettings().screenWidth;
    }

    function getScreenHeight() as Number {
        return System.getDeviceSettings().screenHeight;
    }

    // Request 64-color palette on AMOLED (>=360px), 32-color on smaller MIP screens
    function getPreferredColors() as Number {
        var w = getScreenWidth();
        return (w >= 360) ? 64 : 32;
    }

    function trimTrailingSlash(url as String) as String {
        var n = url.length();
        if (n > 1 && url.substring(n - 1, n).equals("/")) {
            return url.substring(0, n - 1);
        }
        return url;
    }

    // Strip leading/trailing spaces, tabs and newlines (pasted keys often carry them).
    function trim(s as String) as String {
        var chars = s.toCharArray();
        var start = 0;
        var end = chars.size();
        while (start < end && isSpace(chars[start])) {
            start++;
        }
        while (end > start && isSpace(chars[end - 1])) {
            end--;
        }
        if (start == 0 && end == chars.size()) {
            return s;
        }
        return s.substring(start, end) as String;
    }

    function isSpace(c as Char) as Boolean {
        return c == ' ' || c == '\t' || c == '\n' || c == '\r';
    }
}
