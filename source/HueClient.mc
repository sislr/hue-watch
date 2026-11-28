import Toybox.Application;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.PersistedContent;
import Toybox.StringUtil;
import Toybox.Time;

const HUE_BASE = "https://api.meethue.com";

// Show only the room with this name (not case-sensitive).
// Set to null to show all rooms, all zones and "All lights".
const ONLY_ROOM = "Simon";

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
    hidden var scenes as Array<Dictionary>? = null;

    hidden var refreshing as Boolean = false;
    hidden var refreshWaiters as Array<Method> = [];
    hidden var groupsDone as Method? = null;
    hidden var scenesDone as Method? = null;
    hidden var rooms = null;
    hidden var zones = null;
    hidden var roomChildren = null;   // device ids in ONLY_ROOM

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

    function loadGroups(done as Method) as Void {
        groupsDone = done;
        get("/resource/room", method(:onRooms));
    }

    function onRooms(code, data) as Void {
        rooms = listOf(code, data);
        if (rooms == null) {
            finishGroups(code == 200 ? -1 : code);
            return;
        }
        get("/resource/zone", method(:onZones));
    }

    function onZones(code, data) as Void {
        zones = listOf(code, data);
        if (zones == null) {
            finishGroups(code == 200 ? -1 : code);
            return;
        }
        get("/resource/grouped_light", method(:onGroupedLights));
    }

    function onGroupedLights(code, data) as Void {
        var list = listOf(code, data);
        if (list == null) {
            finishGroups(code == 200 ? -1 : code);
            return;
        }
        var states = {};
        var homeId = null;
        for (var i = 0; i < list.size(); i++) {
            var light = list[i];
            states[light["id"]] = light;
            var owner = light["owner"];
            if (owner != null && "bridge_home".equals(owner["rtype"])) {
                homeId = light["id"];
            }
        }
        groups = [];
        if (homeId != null && ONLY_ROOM == null) {
            groups.add(makeGroup("All lights", null, states[homeId]));
        }
        addOwners(rooms, states);
        if (ONLY_ROOM == null) {
            addOwners(zones, states);
        }
        rooms = null;
        zones = null;
        if (groups.size() == 0) {
            finishGroups(404);
        } else if (roomChildren != null) {
            get("/resource/light", method(:onLights));
        } else {
            finishGroups(200);
        }
    }

    // Adds the single lights of ONLY_ROOM. If they can't be loaded,
    // the room switch still works on its own.
    function onLights(code, data) as Void {
        var list = listOf(code, data);
        var children = roomChildren as Dictionary;
        roomChildren = null;
        if (list != null) {
            for (var i = 0; i < list.size(); i++) {
                var light = list[i];
                var owner = light["owner"];
                if (children[light["id"]] == null && (owner == null || children[owner["rid"]] == null)) {
                    continue;
                }
                var name = light["metadata"] != null ? light["metadata"]["name"] : "Light";
                var group = makeGroup(name, null, light);
                group.kind = "light";
                groups.add(group);
            }
        }
        finishGroups(200);
    }

    hidden function addOwners(list, states as Dictionary) as Void {
        for (var i = 0; i < list.size(); i++) {
            var owner = list[i];
            var services = owner["services"];
            if (services == null) {
                continue;
            }
            for (var j = 0; j < services.size(); j++) {
                var service = services[j];
                if ("grouped_light".equals(service["rtype"]) && states[service["rid"]] != null) {
                    var name = owner["metadata"] != null ? owner["metadata"]["name"] : "Unnamed";
                    if (ONLY_ROOM != null && !(ONLY_ROOM as String).toLower().equals((name as String).toLower())) {
                        break;
                    }
                    if (ONLY_ROOM != null && owner["children"] instanceof Array) {
                        roomChildren = {};
                        var children = owner["children"] as Array;
                        for (var k = 0; k < children.size(); k++) {
                            roomChildren[children[k]["rid"]] = true;
                        }
                    }
                    groups.add(makeGroup(name, owner["id"], states[service["rid"]]));
                    break;
                }
            }
        }
    }

    hidden function makeGroup(name as String, ownerId as String?, light) as LightGroup {
        var group = new LightGroup(name, ownerId, light["id"] as String);
        var on = light["on"];
        if (on != null) {
            group.on = on["on"] == true;
        }
        var dimming = light["dimming"];
        if (dimming != null && dimming["brightness"] != null) {
            group.dimmable = true;
            group.brightness = (dimming["brightness"] as Number or Float).toNumber();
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
