#!/usr/bin/env python3
"""One-time Hue cloud login for the Hue Lights watch widget.

Signs you in to the Hue Remote API, pairs a new app key with your bridge,
checks that rooms can be read, and writes source/Secrets.mc for the build.

Needs only the Python standard library. Run it from the project root:

    python3 setup/hue_setup.py
"""

import base64
import getpass
import hashlib
import json
import os
import secrets
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser

API = "https://api.meethue.com"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SECRETS_FILE = os.path.join(ROOT, "source", "Secrets.mc")


def ask(prompt, env, secret=False):
    value = os.environ.get(env)
    if value:
        return value
    reader = getpass.getpass if secret else input
    value = reader(prompt).strip()
    if not value:
        sys.exit(f"{env} is required.")
    return value


def http(method, url, body=None, headers=None):
    req = urllib.request.Request(url, data=body, method=method, headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status, resp.headers, resp.read().decode()
    except urllib.error.HTTPError as err:
        return err.code, err.headers, err.read().decode()


def digest_header(client_id, client_secret, challenge, method, path):
    fields = {}
    for part in challenge.replace("Digest ", "", 1).split(","):
        if "=" in part:
            key, value = part.strip().split("=", 1)
            fields[key] = value.strip('"')
    md5 = lambda s: hashlib.md5(s.encode()).hexdigest()
    ha1 = md5(f"{client_id}:{fields['realm']}:{client_secret}")
    ha2 = md5(f"{method}:{path}")
    response = md5(f"{ha1}:{fields['nonce']}:{ha2}")
    return (f'Digest username="{client_id}", realm="{fields["realm"]}", '
            f'nonce="{fields["nonce"]}", uri="{path}", response="{response}"')


def get_tokens(client_id, client_secret, code):
    path = "/v2/oauth2/token"
    body = urllib.parse.urlencode({"grant_type": "authorization_code", "code": code}).encode()
    basic = base64.b64encode(f"{client_id}:{client_secret}".encode()).decode()
    headers = {"Content-Type": "application/x-www-form-urlencoded", "Authorization": f"Basic {basic}"}
    status, resp_headers, text = http("POST", API + path, body, headers)
    challenge = resp_headers.get("WWW-Authenticate", "") if resp_headers else ""
    if status == 401 and challenge.startswith("Digest"):
        headers["Authorization"] = digest_header(client_id, client_secret, challenge, "POST", path)
        status, _, text = http("POST", API + path, body, headers)
    if status != 200:
        sys.exit(f"Token exchange failed ({status}): {text}")
    return json.loads(text)


def bridge_call(method, paths, token, payload):
    """Try the current /route/api path first, then the older /bridge path."""
    headers = {"Authorization": f"Bearer {token}", "Content-Type": "application/json"}
    last = None
    for path in paths:
        status, _, text = http(method, API + path, json.dumps(payload).encode(), headers)
        if status == 200:
            return json.loads(text)
        last = (status, text)
    sys.exit(f"Bridge call {method} {paths[0]} failed ({last[0]}): {last[1]}")


def create_app_key(token):
    bridge_call("PUT", ["/route/api/0/config", "/bridge/0/config"], token, {"linkbutton": True})
    result = bridge_call("POST", ["/route/api", "/bridge"], token, {"devicetype": "hue_watch#garmin"})
    try:
        return result[0]["success"]["username"]
    except (KeyError, IndexError, TypeError):
        sys.exit(f"Bridge did not return an app key: {result}")


def list_rooms(token, app_key):
    headers = {"Authorization": f"Bearer {token}", "hue-application-key": app_key}
    status, _, text = http("GET", API + "/route/clip/v2/resource/room", None, headers)
    if status != 200:
        sys.exit(f"Reading rooms failed ({status}): {text}")
    return [room.get("metadata", {}).get("name", "?") for room in json.loads(text).get("data", [])]


def choose_room(rooms):
    """Returns the room to show on the watch, or "" for all rooms and zones."""
    room = os.environ.get("HUE_ROOM")
    if room is None:
        room = input("Show only one room on the watch? Enter its name, or leave empty for all: ").strip()
    if room and room.lower() not in (r.lower() for r in rooms):
        sys.exit(f"No room named {room!r}. Rooms: {', '.join(rooms) or 'none'}")
    return room


def mc_string(value):
    return json.dumps(value, ensure_ascii=False)  # JSON quoting is valid Monkey C


def main():
    print("Hue Lights setup. Get these from your app at https://developers.meethue.com (Remote Hue API).\n")
    client_id = ask("Client ID: ", "HUE_CLIENT_ID")
    client_secret = ask("Client secret: ", "HUE_CLIENT_SECRET", secret=True)

    state = secrets.token_urlsafe(16)
    url = f"{API}/v2/oauth2/authorize?" + urllib.parse.urlencode(
        {"client_id": client_id, "response_type": "code", "state": state})
    print("\n1. Sign in with your Hue account and allow access:\n   " + url)
    webbrowser.open(url)
    print("\n2. You land on your callback URL. The page may not load; that's fine.")
    redirected = input("   Paste the full address from the browser bar: ").strip()
    query = urllib.parse.parse_qs(urllib.parse.urlparse(redirected).query)
    if query.get("state", [None])[0] != state:
        sys.exit("The state in that address doesn't match. Start again.")
    code = query.get("code", [None])[0]
    if not code:
        sys.exit("No ?code= in that address.")

    tokens = get_tokens(client_id, client_secret, code)
    print("\nSigned in. Pairing a new app key with your bridge...")
    app_key = create_app_key(tokens["access_token"])
    rooms = list_rooms(tokens["access_token"], app_key)
    print(f"Found {len(rooms)} rooms: {', '.join(rooms) or 'none'}")
    room = choose_room(rooms)

    expires_at = int(time.time()) + int(tokens.get("expires_in", 3600))
    with open(SECRETS_FILE, "w", encoding="utf-8") as f:
        f.write("// Written by setup/hue_setup.py. Contains credentials: never commit.\n")
        f.write("module Secrets {\n")
        f.write(f"    const CLIENT_ID = {mc_string(client_id)};\n")
        f.write(f"    const CLIENT_SECRET = {mc_string(client_secret)};\n")
        f.write(f"    const APP_KEY = {mc_string(app_key)};\n")
        f.write(f"    const ACCESS_TOKEN = {mc_string(tokens['access_token'])};\n")
        f.write(f"    const REFRESH_TOKEN = {mc_string(tokens['refresh_token'])};\n")
        f.write(f"    const ACCESS_EXPIRES_AT = {expires_at};\n")
        f.write(f"    const ROOM = {mc_string(room)};  // \"\" shows all rooms and zones\n")
        f.write("}\n")
    os.chmod(SECRETS_FILE, 0o600)
    print(f"\nWrote {SECRETS_FILE}. Now run: make build")


if __name__ == "__main__":
    main()
