import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;

// ---- Start screen: loads rooms, then hands over to the main menu ----

class LoadingView extends WatchUi.View {
    hidden var message as String = "Loading lights...";
    hidden var started as Boolean = false;
    hidden var busy as Boolean = false;

    function initialize() {
        View.initialize();
    }

    function onShow() as Void {
        if (!started) {
            started = true;
            load();
        }
    }

    function load() as Void {
        if (busy) {
            return;
        }
        busy = true;
        message = "Loading lights...";
        WatchUi.requestUpdate();
        getHue().loadGroups(method(:onLoaded));
    }

    function onLoaded(code as Number) as Void {
        busy = false;
        if (code == 200) {
            WatchUi.switchToView(new MainMenu(false), new MainMenuDelegate(), WatchUi.SLIDE_LEFT);
        } else {
            message = describeError(code) + "\nSTART to retry";
            WatchUi.requestUpdate();
        }
    }

    function onUpdate(dc as Dc) as Void {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        dc.drawText(dc.getWidth() / 2, dc.getHeight() / 2, Graphics.FONT_SMALL, message,
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }
}

class LoadingDelegate extends WatchUi.BehaviorDelegate {
    hidden var view as LoadingView;

    function initialize(loadingView as LoadingView) {
        BehaviorDelegate.initialize();
        view = loadingView;
    }

    function onSelect() as Boolean {
        view.load();
        return true;
    }
}

// ---- Main menu: one switch per room and zone ----

// When opened from the stored copy (stale), it loads the current state
// in the background and then refreshes its switches.
class MainMenu extends WatchUi.Menu2 {
    hidden var stale as Boolean;

    function initialize(fromCache as Boolean) {
        Menu2.initialize({ :title => "Lights" });
        stale = fromCache;
        addItems();
    }

    hidden function addItems() as Void {
        var groups = getHue().groups;
        for (var i = 0; i < groups.size(); i++) {
            var group = groups[i];
            var item = new WatchUi.ToggleMenuItem(group.name, group.subLabels(), i, group.on, null);
            group.item = item;
            addItem(item);
        }
        addItem(new WatchUi.MenuItem("Dim & scenes", null, :more, null));
    }

    function onShow() as Void {
        Menu2.onShow();
        if (stale) {
            stale = false;
            getHue().loadGroups(method(:onRefreshed));
        }
    }

    function onRefreshed(code as Number) as Void {
        if (code != 200) {
            showMessage(describeError(code));
            return;
        }
        var groups = getHue().groups;
        var same = getItem(groups.size()) != null && getItem(groups.size() + 1) == null;
        for (var i = 0; same && i < groups.size(); i++) {
            same = groups[i].name.equals((getItem(i) as WatchUi.MenuItem).getLabel());
        }
        if (same) {
            // Keep the selection: only update the existing switches.
            for (var i = 0; i < groups.size(); i++) {
                groups[i].item = getItem(i);
                groups[i].syncItem();
            }
        } else {
            while (getItem(0) != null) {
                deleteItem(0);
            }
            addItems();
        }
        WatchUi.requestUpdate();
    }
}

class MainMenuDelegate extends WatchUi.Menu2InputDelegate {
    function initialize() {
        Menu2InputDelegate.initialize();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id == :more) {
            WatchUi.pushView(new PickerMenu(), new PickerDelegate(), WatchUi.SLIDE_LEFT);
            return;
        }
        var group = getHue().groups[id as Number];
        var wanted = (item as WatchUi.ToggleMenuItem).isEnabled();
        var action = new GroupAction(group, wanted, null);
        getHue().setOn(group, wanted, action.method(:onDone));
    }
}

// ---- Pick a room for brightness and scenes ----

class PickerMenu extends WatchUi.Menu2 {
    function initialize() {
        Menu2.initialize({ :title => "Dim & scenes" });
        var groups = getHue().groups;
        for (var i = 0; i < groups.size(); i++) {
            addItem(new WatchUi.MenuItem(groups[i].name, groups[i].subLabel(), i, null));
        }
    }
}

class PickerDelegate extends WatchUi.Menu2InputDelegate {
    function initialize() {
        Menu2InputDelegate.initialize();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var group = getHue().groups[item.getId() as Number];
        var menu = new RoomMenu(group);
        WatchUi.pushView(menu, new RoomMenuDelegate(group), WatchUi.SLIDE_LEFT);
        menu.loadScenes();
    }
}

// ---- One room: brightness steps, then its scenes ----

class RoomMenu extends WatchUi.Menu2 {
    hidden var group as LightGroup;

    function initialize(lightGroup as LightGroup) {
        Menu2.initialize({ :title => lightGroup.name });
        group = lightGroup;
        if (group.dimmable) {
            var levels = [100, 75, 50, 25, 10];
            for (var i = 0; i < levels.size(); i++) {
                addItem(new WatchUi.MenuItem(levels[i] + "%", "Brightness", levels[i], null));
            }
        }
        if (group.ownerId != null) {
            addItem(new WatchUi.MenuItem("Loading scenes...", null, :loading, null));
        }
    }

    function loadScenes() as Void {
        if (group.ownerId != null) {
            getHue().loadScenes(method(:onScenes));
        }
    }

    function onScenes(code as Number) as Void {
        var index = findItemById(:loading);
        if (index >= 0) {
            deleteItem(index);
        }
        if (code != 200) {
            addItem(new WatchUi.MenuItem("No scenes", describeError(code), :none, null));
        } else {
            var list = getHue().scenesFor(group.ownerId as String);
            for (var i = 0; i < list.size(); i++) {
                addItem(new WatchUi.MenuItem(list[i]["name"] as String, "Scene", list[i]["id"], null));
            }
            if (list.size() == 0) {
                addItem(new WatchUi.MenuItem("No scenes", null, :none, null));
            }
        }
        WatchUi.requestUpdate();
    }
}

class RoomMenuDelegate extends WatchUi.Menu2InputDelegate {
    hidden var group as LightGroup;

    function initialize(lightGroup as LightGroup) {
        Menu2InputDelegate.initialize();
        group = lightGroup;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id instanceof Number) {
            var action = new GroupAction(group, true, id);
            getHue().setBrightness(group, id, action.method(:onDone));
        } else if (id instanceof String) {
            var action = new GroupAction(group, true, null);
            action.successText = item.getLabel();
            getHue().recallScene(id, action.method(:onDone));
        }
    }
}

// Applies the new state to the room once the Hue cloud confirms it,
// or puts the switch back if the call failed.
class GroupAction {
    hidden var group as LightGroup;
    hidden var on as Boolean;
    hidden var brightness as Number?;
    var successText as String? = null;

    function initialize(lightGroup as LightGroup, wantOn as Boolean, wantBrightness as Number?) {
        group = lightGroup;
        on = wantOn;
        brightness = wantBrightness;
        if (wantBrightness != null) {
            successText = wantBrightness + "%";
        }
    }

    function onDone(code, data) as Void {
        if (code == 200 || code == 207) {
            group.on = on;
            if (brightness != null) {
                group.brightness = brightness;
            }
            if (successText != null) {
                showMessage(successText);
            }
        } else {
            showMessage(describeError(code));
        }
        group.syncItem();
        WatchUi.requestUpdate();
    }
}
