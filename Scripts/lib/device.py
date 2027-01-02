#!/usr/bin/env python3
"""Questions to the iPhone and the Watch, for Scripts/install.sh and Scripts/ios-install.sh.

    device.py find iOS|watchOS            its number, if one is paired with this Mac
    device.py version <number> <bundle>   "1.1.0 1798879097", as the device itself says it
    device.py recording <number> <bundle> ends with 0 if sound was written in the last two minutes,
                                          1 if not, and 2 if the device did not say

Names and times of files are looked at, and never what is in them.
"""
import datetime, json, os, subprocess, sys, tempfile

def ask(*what, seconds=75):
    path = tempfile.mktemp(suffix=".json")
    try:
        subprocess.run(["xcrun", "devicectl", *what, "--json-output", path], capture_output=True, timeout=seconds)
        with open(path) as f: return json.load(f).get("result")
    except (OSError, ValueError, subprocess.TimeoutExpired): return None
    finally:
        if os.path.exists(path): os.remove(path)

def main():
    what, rest = sys.argv[1], sys.argv[2:]
    if what == "find":
        found = [d for d in (ask("list", "devices") or {}).get("devices", [])
                 if d.get("hardwareProperties", {}).get("platform") == rest[0] and d["hardwareProperties"].get("reality", "physical") == "physical"]
        found.sort(key=lambda d: d.get("connectionProperties", {}).get("tunnelState") != "connected")
        if not found: return 1
        print(found[0]["hardwareProperties"].get("udid", ""))
    elif what == "version":
        answer = ask("device", "info", "apps", "--device", rest[0])
        if answer is None: return 2
        for app in answer.get("apps", []):
            if app.get("bundleIdentifier") == rest[1]: print(app.get("version"), app.get("bundleVersion")); return 0
        return 1
    elif what == "recording":
        answer = ask("device", "info", "files", "--device", rest[0], "--domain-type", "appDataContainer", "--domain-identifier", rest[1])
        if answer is None: return 2
        now = datetime.datetime.now(datetime.timezone.utc)
        for file in answer.get("files", []):
            about = file.get("metadata", file); name = file.get("name") or file.get("relativePath") or ""
            when = about.get("lastModDate") or about.get("modificationDate") or file.get("lastModDate")
            if name.endswith((".m4a", ".caf", ".wav")) and when and (now - datetime.datetime.fromisoformat(when.replace("Z", "+00:00"))).total_seconds() < 120: return 0
        return 1
    return 0
sys.exit(main())
