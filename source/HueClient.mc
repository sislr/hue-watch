import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.StringUtil;
import Toybox.Time;

const HUE_BASE = "https://api.meethue.com";

// A room, zone or the whole home, backed by one Hue grouped_light,
// or a single light (kind "light").
class LightGroup {
    var name as String;
    var ownerId as String?;   // room/zone id, used to find its scenes
    var lightId as String;    // grouped_light or light id
    var kind as String = "grouped_light";
    var on as Boolean = false;
    var dimmable as Boolean = false;
    var brightness as Number = 0;
    var item = null;          // ToggleMenuItem in the main menu

    function initialize(groupName as String, owner as String?, groupedLightId as String) {
        name = groupName;
        ownerId = owner;
        lightId = groupedLightId;
    }

    function subLabel() as String {
        if (!on) {
            return "Off";
        }
        return dimmable ? "On " + brightness + "%" : "On";
    }

    function subLabels() as Dictionary {
        return { :enabled => dimmable ? "On " + brightness + "%" : "On", :disabled => "Off" };
    }

    function syncItem() as Void {
        if (item != null) {
            item.setEnabled(on);
            item.setSubLabel(subLabels());
        }
    }
}

class HueClient {
    var accessToken as String;
    var refreshToken as String;
    var expiresAt as Number;
    var groups as Array<LightGroup> = [];
    // Show only the room with this name (not case-sensitive), or null for
    // all rooms, all zones and "All lights". See readRoom().
    var onlyRoom as String? = null;
    hidden var scenes as Array<Dictionary>? = null;

    hidden var refreshing as Boolean = false;
    hidden var refreshWaiters as Array<Method> = [];
    hidden var groupsDone as Method? = null;
    hidden var scenesDone as Method? = null;
    hidden var rooms = null;
    hidden var zones = null;
    hidden var states = null;
    hidden var lights = null;
    hidden var roomChildren = null;   // device ids in onlyRoom
    hidden var pending as Number = 0;
    hidden var loadError as Number = 0;

    function initialize() {
        // A new build with fresh tokens from setup replaces whatever the watch stored.
        if (!Secrets.REFRESH_TOKEN.equals(Application.Storage.getValue("seed"))) {
            Application.Storage.setValue("seed", Secrets.REFRESH_TOKEN);
            Application.Storage.setValue("access", Secrets.ACCESS_TOKEN);
            Application.Storage.setValue("refresh", Secrets.REFRESH_TOKEN);
            Application.Storage.setValue("expires", Secrets.ACCESS_EXPIRES_AT);
        }
        accessToken = Application.Storage.getValue("access") as String;
        refreshToken = Application.Storage.getValue("refresh") as String;
        expiresAt = Application.Storage.getValue("expires") as Number;
        onlyRoom = readRoom();
    }

    // The "Room" setting from the Connect IQ app wins; if it is empty, the
    // room chosen in setup (Secrets.ROOM) is used. Empty means all rooms.
    static function readRoom() as String? {
        var room = null;
        try {
            room = Application.Properties.getValue("room");
        } catch (e) {
            room = null;
        }
        if (!(room instanceof String) || (room as String).length() == 0) {
            room = Secrets.ROOM;
        }
        return (room as String).length() > 0 ? room as String : null;
    }

    // Called when the settings change. Drops the stored menu of the old room;
    // an open menu keeps working and the next start loads the new room.
    function onSettingsChanged() as Void {
        var room = readRoom();
        if (roomKey(room).equals(roomKey(onlyRoom))) {
            return;
        }
        onlyRoom = room;
        Application.Storage.deleteValue("groups");
    }

    // ---- Tokens ----

    function needsRefresh() as Boolean {
        return Time.now().value() > expiresAt - 600;
    }

    function refresh(done as Method) as Void {
        refreshWaiters.add(done);
        if (refreshing) {
            return;
        }
        refreshing = true;
        var auth = "Basic " + StringUtil.encodeBase64(Secrets.CLIENT_ID + ":" + Secrets.CLIENT_SECRET);
        Communications.makeWebRequest(
            HUE_BASE + "/v2/oauth2/token",
            { "grant_type" => "refresh_token", "refresh_token" => refreshToken },
            {
                :method => Communications.HTTP_REQUEST_METHOD_POST,
                :headers => {
                    "Authorization" => auth,
                    "Content-Type" => Communications.REQUEST_CONTENT_TYPE_URL_ENCODED
                },
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            method(:onRefresh)
        );
    }

    function onRefresh(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null) as Void {
        refreshing = false;
        var ok = code == 200 && data instanceof Dictionary && data["access_token"] != null;
        if (ok) {
            accessToken = data["access_token"] as String;
            if (data["refresh_token"] != null) {
                refreshToken = data["refresh_token"] as String;
            }
            var lifetime = data["expires_in"];
            expiresAt = Time.now().value() + (lifetime != null ? (lifetime as Number or String).toNumber() : 3600);
            Application.Storage.setValue("access", accessToken);
            Application.Storage.setValue("refresh", refreshToken);
            Application.Storage.setValue("expires", expiresAt);
        }
        var waiters = refreshWaiters;
        refreshWaiters = [];
        for (var i = 0; i < waiters.size(); i++) {
            waiters[i].invoke(ok);
        }
    }

    // ---- Requests ----

    function get(path as String, callback as Method) as Void {
        new HueRequest(self, Communications.HTTP_REQUEST_METHOD_GET, path, null, callback).start();
    }

    function put(path as String, body as Dictionary, callback as Method) as Void {
        new HueRequest(self, Communications.HTTP_REQUEST_METHOD_PUT, path, body, callback).start();
    }

    // ---- Rooms, zones and their grouped lights ----

    // Fills groups from the last successful load, so the menu can open
    // before the network answers. Returns false if nothing is stored yet.
    function loadCached() as Boolean {
        var cached = Application.Storage.getValue("groups");
        if (!(cached instanceof Array) || cached.size() == 0 || !roomKey(onlyRoom).equals(Application.Storage.getValue("groupsRoom"))) {
            return false;
        }
        groups = [];
        for (var i = 0; i < cached.size(); i++) {
            var c = cached[i] as Array;
            var group = new LightGroup(c[0] as String, c[1] as String?, c[2] as String);
            group.kind = c[3] as String;
            group.on = c[4] as Boolean;
            group.dimmable = c[5] as Boolean;
            group.brightness = c[6] as Number;
            groups.add(group);
        }
        return true;
    }

    hidden function saveCache() as Void {
        var cached = [];
        for (var i = 0; i < groups.size(); i++) {
            var g = groups[i];
            cached.add([g.name, g.ownerId, g.lightId, g.kind, g.on, g.dimmable, g.brightness]);
        }
        Application.Storage.setValue("groups", cached);
        Application.Storage.setValue("groupsRoom", roomKey(onlyRoom));
    }

    // The room as stored with the cache: "" for all rooms.
    hidden static function roomKey(room as String?) as String {
        return room == null ? "" : (room as String).toLower();
    }

    // Loads rooms, zones and light states in parallel. When done, groups
    // holds a fresh list (or is left as it was if loading failed).
    function loadGroups(done as Method) as Void {
        groupsDone = done;
        loadError = 0;
        rooms = null;
        zones = [];
        states = null;
        lights = null;
        roomChildren = null;
        pending = 3;
        get("/resource/room", method(:onRooms));
        get("/resource/grouped_light", method(:onGroupedLights));
        if (onlyRoom == null) {
            get("/resource/zone", method(:onZones));
        } else {
            get("/resource/light", method(:onLights));
        }
    }

    function onRooms(code, data) as Void {
        rooms = compactOwners(code, data, true);
        partDone(rooms == null ? code : 0);
    }

    function onZones(code, data) as Void {
        zones = compactOwners(code, data, false);
        partDone(zones == null ? code : 0);
    }

    function onGroupedLights(code, data) as Void {
        var list = listOf(code, data);
        if (list != null) {
            states = {};
            for (var i = 0; i < list.size(); i++) {
                var light = list[i];
                states[light["id"]] = compactState(light);
                var owner = light["owner"];
                if (owner != null && "bridge_home".equals(owner["rtype"])) {
                    states["home"] = light["id"];
                }
            }
        }
        partDone(states == null ? code : 0);
    }

    // Single lights are optional: if they fail, the room still works.
    function onLights(code, data) as Void {
        var list = listOf(code, data);
        if (list != null) {
            lights = [];
            for (var i = 0; i < list.size(); i++) {
                var light = list[i];
                var owner = light["owner"];
                var state = compactState(light);
                state["id"] = light["id"];
                state["owner"] = owner != null ? owner["rid"] : null;
                state["name"] = light["metadata"] != null ? light["metadata"]["name"] : "Light";
                lights.add(state);
            }
        }
        partDone(0);
    }

    // Keeps only id, name and grouped_light id of each room or zone, and
    // with onlyRoom set, only that room plus its device ids.
    hidden function compactOwners(code, data, isRoom as Boolean) {
        var list = listOf(code, data);
        if (list == null) {
            return null;
        }
        var result = [];
        for (var i = 0; i < list.size(); i++) {
            var owner = list[i];
            var name = owner["metadata"] != null ? owner["metadata"]["name"] : "Unnamed";
            if (onlyRoom != null && (!isRoom || !(onlyRoom as String).toLower().equals((name as String).toLower()))) {
                continue;
            }
            var services = owner["services"];
            if (services == null) {
                continue;
            }
            for (var j = 0; j < services.size(); j++) {
                if ("grouped_light".equals(services[j]["rtype"])) {
                    result.add({ "id" => owner["id"], "name" => name, "light" => services[j]["rid"] });
                    break;
                }
            }
            if (onlyRoom != null && owner["children"] instanceof Array) {
                roomChildren = {};
                var children = owner["children"] as Array;
                for (var k = 0; k < children.size(); k++) {
                    roomChildren[children[k]["rid"]] = true;
                }
            }
        }
        return result;
    }

    hidden function compactState(light) as Dictionary {
        var state = { "on" => false };
        var on = light["on"];
        if (on != null) {
            state["on"] = on["on"] == true;
        }
        var dimming = light["dimming"];
        if (dimming != null && dimming["brightness"] != null) {
            state["bri"] = (dimming["brightness"] as Number or Float).toNumber();
        }
        return state;
    }

    hidden function partDone(code) as Void {
        if (code != 0 && loadError == 0) {
            loadError = code == 200 ? -1 : code;
        }
        pending -= 1;
        if (pending > 0) {
            return;
        }
        if (loadError != 0) {
            finishGroups(loadError);
            return;
        }
        var result = [];
        var homeId = states["home"];
        if (homeId != null && onlyRoom == null) {
            result.add(makeGroup("All lights", null, homeId, states[homeId]));
        }
        var owners = [rooms, zones];
        for (var o = 0; o < owners.size(); o++) {
            var list = owners[o];
            for (var i = 0; i < list.size(); i++) {
                var state = states[list[i]["light"]];
                if (state != null) {
                    result.add(makeGroup(list[i]["name"], list[i]["id"], list[i]["light"], state));
                }
            }
        }
        if (result.size() > 0 && roomChildren != null && lights != null) {
            for (var i = 0; i < lights.size(); i++) {
                var light = lights[i];
                if (roomChildren[light["id"]] != null || (light["owner"] != null && roomChildren[light["owner"]] != null)) {
                    var group = makeGroup(light["name"], null, light["id"], light);
                    group.kind = "light";
                    result.add(group);
                }
            }
        }
        rooms = null;
        zones = null;
        states = null;
        lights = null;
        roomChildren = null;
        if (result.size() == 0) {
            finishGroups(404);
            return;
        }
        groups = result;
        saveCache();
        finishGroups(200);
    }

    hidden function makeGroup(name as String, ownerId as String?, lightId as String, state as Dictionary) as LightGroup {
        var group = new LightGroup(name, ownerId, lightId);
        group.on = state["on"] == true;
        if (state["bri"] != null) {
            group.dimmable = true;
            group.brightness = state["bri"] as Number;
        }
        return group;
    }

    hidden function finishGroups(code as Number) as Void {
        var done = groupsDone;
        groupsDone = null;
        if (done != null) {
            done.invoke(code);
        }
    }

    // ---- Scenes ----

    function loadScenes(done as Method) as Void {
        if (scenes != null) {
            done.invoke(200);
            return;
        }
        scenesDone = done;
        get("/resource/scene", method(:onScenes));
    }

    function onScenes(code, data) as Void {
        var list = listOf(code, data);
        if (list != null) {
            scenes = [];
            for (var i = 0; i < list.size(); i++) {
                var scene = list[i];
                var group = scene["group"];
                var name = scene["metadata"] != null ? scene["metadata"]["name"] : "Scene";
                scenes.add({ "id" => scene["id"], "name" => name, "owner" => group != null ? group["rid"] : null });
            }
        }
        var done = scenesDone;
        scenesDone = null;
        if (done != null) {
            done.invoke(list != null ? 200 : (code == 200 ? -1 : code));
        }
    }

    function scenesFor(ownerId as String) as Array<Dictionary> {
        var result = [];
        if (scenes != null) {
            for (var i = 0; i < scenes.size(); i++) {
                if (ownerId.equals(scenes[i]["owner"])) {
                    result.add(scenes[i]);
                }
            }
        }
        return result;
    }

    // ---- Commands ----

    function setOn(group as LightGroup, on as Boolean, callback as Method) as Void {
        put("/resource/" + group.kind + "/" + group.lightId, { "on" => { "on" => on } }, callback);
    }

    function setBrightness(group as LightGroup, percent as Number, callback as Method) as Void {
        put("/resource/" + group.kind + "/" + group.lightId,
            { "on" => { "on" => true }, "dimming" => { "brightness" => percent.toFloat() } },
            callback);
    }

    function recallScene(sceneId as String, callback as Method) as Void {
        put("/resource/scene/" + sceneId, { "recall" => { "action" => "active" } }, callback);
    }

    hidden function listOf(code, data) {
        if (code != 200 || !(data instanceof Dictionary)) {
            return null;
        }
        var list = data["data"];
        return list instanceof Array ? list : null;
    }
}

// One CLIP v2 call through the Hue cloud. Refreshes the access token first
// when it is about to expire, and once more if the API answers 401.
class HueRequest {
    hidden var hue as HueClient;
    hidden var httpMethod;
    hidden var path as String;
    hidden var body;
    hidden var callback as Method;
    hidden var refreshed as Boolean = false;

    function initialize(client as HueClient, verb, resourcePath as String, payload, done as Method) {
        hue = client;
        httpMethod = verb;
        path = resourcePath;
        body = payload;
        callback = done;
    }

    function start() as Void {
        if (hue.needsRefresh()) {
            refreshed = true;
            hue.refresh(method(:onRefreshed));
        } else {
            send();
        }
    }

    function send() as Void {
        var headers = {
            "Authorization" => "Bearer " + hue.accessToken,
            "hue-application-key" => Secrets.APP_KEY
        };
        if (body != null) {
            headers["Content-Type"] = Communications.REQUEST_CONTENT_TYPE_JSON;
        }
        Communications.makeWebRequest(
            HUE_BASE + "/route/clip/v2" + path,
            body,
            {
                :method => httpMethod,
                :headers => headers,
                :responseType => Communications.HTTP_RESPONSE_CONTENT_TYPE_JSON
            },
            method(:onResponse)
        );
    }

    function onResponse(code as Number, data as Dictionary or String or ByteArray or PersistedContent.Iterator or Null) as Void {
        if (code == 401 && !refreshed) {
            refreshed = true;
            hue.refresh(method(:onRefreshed));
            return;
        }
        callback.invoke(code, data);
    }

    function onRefreshed(ok) as Void {
        if (ok) {
            send();
        } else {
            callback.invoke(401, null);
        }
    }
}
