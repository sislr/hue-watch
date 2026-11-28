import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.WatchUi;

class HueLightsApp extends Application.AppBase {
    var hue as HueClient? = null;

    function initialize() {
        AppBase.initialize();
    }

    function onStart(state as Dictionary?) as Void {
        hue = new HueClient();
    }

    function getInitialView() {
        if ((hue as HueClient).loadCached()) {
            return [new MainMenu(true), new MainMenuDelegate()];
        }
        var view = new LoadingView();
        return [view, new LoadingDelegate(view)];
    }

    // The room was changed in the Connect IQ app on the phone.
    function onSettingsChanged() as Void {
        if (hue != null) {
            (hue as HueClient).onSettingsChanged();
        }
        WatchUi.requestUpdate();
    }
}

function getHue() as HueClient {
    return (Application.getApp() as HueLightsApp).hue as HueClient;
}

function describeError(code as Number) as String {
    if (code == Communications.BLE_CONNECTION_UNAVAILABLE || code == Communications.BLE_HOST_TIMEOUT) {
        return "Phone not connected";
    }
    if (code == 401 || code == 403) {
        return "Login expired.\nRerun setup";
    }
    if (code == 404) {
        return "Room not found";
    }
    if (code == 429) {
        return "Too many requests";
    }
    if (code == Communications.NETWORK_RESPONSE_TOO_LARGE) {
        return "Response too large";
    }
    if (code == Communications.NETWORK_REQUEST_TIMED_OUT) {
        return "Timed out";
    }
    return "Error " + code;
}

function showMessage(text as String) as Void {
    if (WatchUi has :showToast) {
        WatchUi.showToast(text, null);
    }
}
