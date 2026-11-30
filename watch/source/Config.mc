import Toybox.Application;
import Toybox.Lang;
import Toybox.System;

module Config {
    const DEFAULT_BASE_URL = "https://uknav.tailededb2.ts.net";
    const DEFAULT_API_TOKEN = "";

    function getBaseUrl() as String {
        try {
            var v = Application.Properties.getValue("apiBaseUrl");
            if (v instanceof String && (v as String).length() > 8) {
                return trimTrailingSlash(v as String);
            }
        } catch (e) {
            // Fall back to default when running sideloaded without properties
        }
        return trimTrailingSlash(DEFAULT_BASE_URL);
    }

    function getApiToken() as String {
        try {
            var v = Application.Properties.getValue("apiToken");
            if (v instanceof String && (v as String).length() > 0) {
                return v as String;
            }
        } catch (e) {
        }
        return DEFAULT_API_TOKEN;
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
}
