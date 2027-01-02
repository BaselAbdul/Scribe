#!/usr/bin/env python3
"""verify-alone.py: what can go wrong with a recording, tested with nobody there.

The other verify scripts need a quiet room, a microphone and somebody to speak. This one needs
none of them. Most of it runs side by side, each recorder with its own sound from a file. What
depends on a real device goes through a virtual one that hands back what is played to it. Nothing
is heard in the room, and the real microphone is never opened: the recorder is started with a
stand-in, and refuses to go on without it.

It drives the same engine as the app, in a signed bundle, with its settings and its library in a
folder of its own. Nothing of the user's is read or written.

The sound says at each moment which moment it is. So a recording does not only have to be there.
Every quarter of a second in it is checked.

Usage: Scripts/verify-alone.py [--app <bundle>] [--keep] [name ...]
       Scripts/verify-alone.py --live <name> [clip ...]     how good the text during a meeting is
The device part needs a loopback device, for example the one Microsoft Teams installs, and is left
out while an app is in a call.
"""
import json, os, plistlib, shutil, signal, subprocess, sys, tempfile, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOOPBACKS = ["BlackHole2ch_UID", "BlackHole16ch_UID", "MSLoopbackDriverDevice_UID"]
NEAR, FAR = 600, 4000        # the two sides are told apart by how high they are
TEST_MIC = f"com.scribe.test.microphone.{os.getpid()}"

def run(*a, **k): return subprocess.run(a, capture_output=True, text=True, **k)

class Recorder:
    """One recorder, with a folder of its own."""
    def __init__(self, name, sound, **settings):
        self.name, self.sound, self.results = name, sound, []
        self.folder = os.path.join(WORK, name)
        self.library = os.path.join(self.folder, "Library")
        os.makedirs(self.library); os.makedirs(os.path.join(self.folder, "Support"))
        base = dict(liveTranscriptionEnabled=False, improveAfterMeeting="off", calendarNaming=False, screenTextEnabled=False, meetingDetection="off")
        with open(os.path.join(self.folder, "settings.plist"), "wb") as f: plistlib.dump({**base, **settings}, f)
    def launch(self):
        open(os.path.join(self.library, ".enable-remote-control"), "w").close()
        status = os.path.join(self.library, ".status.json")
        if os.path.exists(status): os.remove(status)
        run("open", "-n", "-g", APP, "--args", "--alone", self.folder, *self.sound)
        self.wait(lambda: os.path.exists(status), 60, "it starts")
        self.pid = int(run("pgrep", "-f", f"alone {self.folder} ").stdout.split()[0])
    def get(self, key):
        for _ in range(20):
            try:
                with open(os.path.join(self.library, ".status.json")) as f: return json.load(f).get(key)
            except (OSError, ValueError): time.sleep(0.05)
    def tell(self, command):
        with open(os.path.join(self.library, ".command"), "a") as f: f.write(command + "\n")
    def wait(self, test, seconds, what):
        end = time.time() + seconds
        while time.time() < end:
            if test(): return True
            time.sleep(0.1)
        self.check(False, f"{what} (waited {seconds} s)")
        return False
    def start(self):
        self.tell("start"); self.wait(lambda: self.get("state") == "recording", 20, "the recording starts")
    def stop(self):
        self.tell("stop"); self.wait(lambda: self.get("state") == "idle", 20, "the recording stops")
    def alive(self): return run("ps", "-p", str(self.pid)).returncode == 0
    def quit(self):
        if not getattr(self, "pid", None) or not self.alive(): return
        os.kill(self.pid, signal.SIGTERM)
        for _ in range(100):
            if not self.alive(): return
            time.sleep(0.1)
        os.kill(self.pid, signal.SIGKILL); self.check(False, "it ends when it is asked to")
    def check(self, good, what): self.results.append((bool(good), what)); return bool(good)
    def sessions(self):
        found = []
        for name in sorted(os.listdir(self.library)):
            path = os.path.join(self.library, name, "session.json")
            if os.path.exists(path):
                with open(path) as f: found.append((os.path.join(self.library, name), json.load(f)))
        return found
    def track(self, source, folder=None):
        folder = folder or self.sessions()[0][0]
        path = os.path.join(folder, source + ".m4a")
        if not os.path.exists(path): return Heard([], 0)
        out = run(RIG, "read", path, str(NEAR if source == "microphone" else FAR))
        d = json.loads(out.stdout or '{"heard":[],"seconds":0}')
        return Heard(d["heard"], d["seconds"])

class Heard:
    """What of the sound is in a track. `jumps` are the places where some of it is missing."""
    def __init__(self, heard, seconds):
        self.seconds, self.points, self.jumps, self.hole = seconds, [], [], 0.0
        turn, last, quiet = 0, None, 0.0
        for t, k, _ in heard:
            if k < 0: quiet += 0.05; self.hole = max(self.hole, quiet); continue
            quiet = 0.0
            if last is not None and k < last - 120: turn += 1
            last = k
            self.points.append((t, (turn * 240 + k) * 0.25))
        # A block begins somewhere within a quarter of a second, so the ahead-ness is compared
        # at the places where one block gives way to the next.
        edges = [(t, m) for (_, a), (t, m) in zip(self.points, self.points[1:]) if m != a]
        for (t0, m0), (t1, m1) in zip(edges, edges[1:]):
            missing = (m1 - m0) - (t1 - t0)
            if abs(missing) > 0.26: self.jumps.append((round(t0, 1), round(missing, 2)))
        self.ahead = [m - t for t, m in edges]
    def whole(self, seconds): return not self.jumps and self.hole < 0.3 and self.seconds >= seconds
    def missing(self): return sum(j for _, j in self.jumps)
    def __str__(self): return f"{self.seconds:.1f} s, jumps {self.jumps}, hole {self.hole:.2f}"

# MARK: - What is done to a recording

def plain(r):
    r.launch(); r.start(); time.sleep(10); r.tell("pause"); time.sleep(3); r.tell("resume"); time.sleep(8); r.stop()
    near, far = r.track("microphone"), r.track("systemAudio")
    r.check(near.seconds > 17 and far.seconds > 17, f"both sides are there: {near.seconds:.1f} s and {far.seconds:.1f} s")
    r.check(len(near.jumps) == 1 and 2 < near.missing() < 4.5, f"of you, only the pause is missing ({near})")
    r.check(len(far.jumps) == 1 and 2 < far.missing() < 4.5, f"of the call, only the pause is missing ({far})")
    if near.ahead and far.ahead:
        apart = [abs(near.ahead[0] - far.ahead[0]), abs(near.ahead[-1] - far.ahead[-1])]
        r.check(max(apart) < 0.35, f"the two sides belong together: {apart[0]:.2f} s apart at the start, {apart[1]:.2f} s at the end")

def mute(r):
    r.launch(); r.start(); time.sleep(6); r.tell("mute=on"); time.sleep(5)
    r.check(r.get("state") == "recording" and r.get("micCaptureLive"), "muted, it goes on recording")
    r.tell("mute=off"); time.sleep(6); r.stop()
    near, far, (_, session) = r.track("microphone"), r.track("systemAudio"), r.sessions()[0]
    r.check(far.whole(15), f"nothing of the call is missing ({far})")
    r.check(len(near.jumps) == 1 and 4 < near.missing() < 6.5, f"of you, only the mute is missing ({near})")
    gaps = session.get("microphoneGaps") or []
    r.check(len(gaps) == 1 and abs((gaps[0]["endMediaTime"] - gaps[0]["startMediaTime"]) - near.missing()) < 0.6, "the recording knows where it is missing, and how much")

def device(r):
    r.launch(); r.start(); time.sleep(6); r.stop()
    near, far = r.track("microphone"), r.track("systemAudio")
    # The loopback is opened by name, as a microphone that was chosen in Settings is. macOS stops
    # the engine a moment after that, and until 1.1.0 nobody noticed.
    r.check(near.seconds > 5 and abs(near.missing()) < 0.6 and near.hole < 0.3, f"you are heard ({near})")
    r.check(far.whole(5), f"and so is the call ({far})")

def unplugged(r):
    r.launch(); r.start(); time.sleep(7)
    r.check(r.get("micCallbacks") > 20, "the microphone that was chosen is heard")
    run(RIG, "remove", TEST_MIC); time.sleep(10)
    r.check(r.get("state") == "recording", "without its microphone, it goes on recording")
    r.stop()
    near, far = r.track("microphone"), r.track("systemAudio")
    r.check(far.whole(15), f"nothing of the call is missing ({far})")
    after = [j for j in near.jumps if j[0] > 8.5]
    r.check(near.seconds > 13 and len([p for p in near.points if p[0] > 8.5]) > 100 and not after, f"another microphone took over ({near.seconds:.1f} s, {after or 'nothing missing afterwards'})")

def failed(r):
    r.launch(); r.start(); time.sleep(5); r.tell("micevent=failed"); time.sleep(9)
    r.check(r.get("state") == "recording" and r.get("micCaptureLive"), "the microphone comes back by itself")
    r.stop()
    near, far = r.track("microphone"), r.track("systemAudio")
    r.check(far.whole(12), f"nothing of the call is missing ({far})")
    r.check(near.seconds > 9, f"you are heard again ({near})")

def crash(r):
    r.launch(); r.tell("segment=8"); time.sleep(0.6); r.start(); time.sleep(21); os.kill(r.pid, signal.SIGKILL); time.sleep(1.5)
    r.launch(); r.wait(lambda: (r.get("recoverableSessions") or 0) >= 1, 10, "the broken recording is found")
    r.tell("recover"); r.wait(lambda: r.get("recoverableSessions") == 0 and not r.get("isRecovering"), 30, "it is put together")
    near, far = r.track("microphone"), r.track("systemAudio")
    r.check(near.seconds > 15 and far.seconds > 15, f"at most the last piece is lost: {near.seconds:.1f} s and {far.seconds:.1f} s of 21")
    r.check(near.missing() < 0.6 and far.missing() < 0.6, f"nothing is missing before that ({near}; {far})")
    r.check(r.get("leakedAggregateDevices") == 0, "no device is left behind")

def ended(r):
    r.launch(); r.start(); time.sleep(10); t = time.time(); run(RIG, "quit", str(r.pid))
    while r.alive() and time.time() - t < 30: time.sleep(0.1)
    r.check(not r.alive(), f"quitting in the middle of a recording takes {time.time() - t:.1f} s")
    near, far = r.track("microphone"), r.track("systemAudio")
    r.check(near.whole(9) and far.whole(9), f"and nothing is lost ({near}; {far})")

def asleep(r):
    r.launch(); r.start(); time.sleep(6); r.tell("simulatesleep"); time.sleep(1); a = r.get("mediaElapsed")
    r.check(r.get("state") == "paused", "asleep, it waits"); time.sleep(3)
    r.check(abs(r.get("mediaElapsed") - a) < 0.5, "and its clock stands still")
    r.tell("simulatewake"); time.sleep(8); r.check(r.get("state") == "recording", "awake, it goes on by itself"); r.stop()
    near, far = r.track("microphone"), r.track("systemAudio")
    r.check(near.seconds > 11 and far.seconds > 11, f"both sides go on ({near}; {far})")

def timer(r):
    r.launch(); r.tell("timer=8"); time.sleep(0.6); r.start()
    r.wait(lambda: r.get("state") == "idle", 16, "it stops by itself")
    _, session = r.sessions()[0]
    r.check(6 <= session["duration"] <= 12, f"after the time that was set ({session['duration']:.1f} s)")
    r.check("imer" in (session.get("stopReasonDescription") or ""), "and says why")

def rebuilt(r):
    r.launch(); r.start(); time.sleep(6); r.tell("rebuildtap"); time.sleep(8); r.stop()
    near, far = r.track("microphone"), r.track("systemAudio")
    r.check(near.whole(12), f"other loudspeakers: nothing of you is missing ({near})")
    r.check(far.seconds > 11 and abs(far.missing()) < 2, f"and the call goes on ({far})")

def listening(r):
    """Always Listening: nothing while it is quiet, and each conversation by itself."""
    r.launch(); r.tell("splitsilence=8"); r.tell("alwayslistening=on")
    r.wait(lambda: r.get("alwaysListeningMode") == "listening", 10, "it listens")
    time.sleep(3); r.check(r.get("state") == "idle" and not r.sessions(), "quiet: nothing is saved")
    r.wait(lambda: r.get("state") == "recording", 15, "somebody speaks: it records")
    r.wait(lambda: r.get("state") == "idle", 25, "quiet again: it ends and is saved")
    r.wait(lambda: r.get("state") == "recording", 15, "somebody speaks again: it records again")
    r.wait(lambda: r.get("state") == "idle", 25, "and ends again")
    r.tell("alwayslistening=off"); time.sleep(1)
    found = [s for _, s in r.sessions()]
    r.check(len(found) == 2 and all(s.get("origin") == "alwaysListening" and 5 < s["duration"] < 25 for s in found), f"two conversations: {[round(s['duration']) for s in found]} s")

def by_itself(r):
    """An app in a call opens the microphone, and Scribe records after counting down."""
    r.launch(); time.sleep(1)
    caller = subprocess.Popen([os.path.join(WORK, "Caller.app/Contents/MacOS/Caller"), "listen", r.sound[1], "22"], stdout=subprocess.PIPE, text=True); began = time.time()
    try:
        r.wait(lambda: r.get("state") == "recording", 15, "it records by itself")
        r.check(4 < time.time() - began < 12, f"after counting down ({time.time() - began:.0f} s)")
        time.sleep(4)
    finally: caller.kill()
    r.stop(); r.check(len(r.sessions()) == 1 and r.track("systemAudio").whole(3), "and the call is in it")

LAB = os.environ.get("SCRIBE_LAB") or os.path.expanduser("~/Library/Application Support/Scribe/Evaluation/lab")

def live(name, clips):
    """The text made during a meeting, on the invented meetings whose every word is known. It
    takes as long as they do, so three are heard at a time."""
    with open(os.path.join(LAB, "gold.json")) as f: gold = [g for g in json.load(f) if g["turns"] and (not clips or g["clip"] in clips)]
    heard, threads, turn = {}, [], threading.Semaphore(3)
    def one(g):
        with turn:
            tracks = os.path.join(LAB, "library", g["sessionID"] if "sessionID" in g else f"00000000-0000-4000-8000-0000000000{g['clip']}")
            r = Recorder("live-" + g["clip"], ["--stand-in-microphone", "none", "--microphone-from", os.path.join(tracks, "microphone.m4a"), "--call-from", os.path.join(tracks, "systemAudio.m4a")], liveTranscriptionEnabled=True)
            try:
                r.launch(); r.start(); time.sleep(g["duration"] + 1); r.stop()
                r.wait(lambda: not r.get("isFinalisingTranscript"), 60, "the text is finished")
                heard[g["clip"]] = [dict(start=t["startMediaTime"], end=t["endMediaTime"], speaker="anybody", text=t["text"]) for t in r.sessions()[0][1]["transcript"]]
            finally: r.quit()
            for good, what in r.results: print(g["clip"], "pass" if good else "FAIL", what)
    for g in gold: threads.append(threading.Thread(target=one, args=(g,))); threads[-1].start()
    for t in threads: t.join()
    with open(os.path.join(LAB, f"heard-{name}.json"), "w") as f: json.dump(heard, f, ensure_ascii=False)
    print(run(os.path.join(ROOT, ".build/release/ScribeTxProbe"), "--gold-score", LAB, name).stdout)

# Side by side, each with its own exact sound.
TOGETHER = {"plain": plain, "mute": mute, "failed": failed, "crash": crash, "ended": ended, "asleep": asleep, "timer": timer, "rebuilt": rebuilt, "listening": listening}
# One after the other, through a real device: a loopback gives its sound to one at a time.
DEVICE = {"device": (device, {}), "unplugged": (unplugged, {"preferredMicDeviceUID": TEST_MIC}),
          "by-itself": (by_itself, {"meetingDetection": "automatic", "meetingApps": json.dumps([{"bundleIdentifier": "com.scribe.test.caller", "name": "Test Call"}]).encode()})}

# MARK: - The whole

def player(uid, path):
    p = subprocess.Popen([RIG, "play", uid, path], stdout=subprocess.PIPE, text=True)
    if not p.stdout.readline().startswith("ready"): sys.exit(f"{uid} does not play")
    return p

def in_a_call():
    return [l for l in run(RIG, "users").stdout.splitlines() if l.startswith("process") and l.split()[-2] == "1" and any(a in l for a in ("teams", "zoom", "webex", "slack", "FaceTime", "avconferenced"))]

def one(name, body, sound, settings, recorders):
    r = Recorder(name, sound, **settings); recorders.append(r)
    try: body(r)
    except Exception as e: r.check(False, f"{type(e).__name__}: {e}")
    finally: r.quit()

def through_a_device(recorders, tests):
    there = run("swift", os.path.join(ROOT, "Scripts/set-audio-device.swift"), "list").stdout
    mic = next((d for d in LOOPBACKS if d + "\t" in there), None)
    if not mic: return print("no loopback device on this Mac: the tests through a device are left out")
    if in_a_call(): return print("an app is in a call: the tests through a device are left out")
    for name, (body, settings) in tests.items():
        run(RIG, "mic", mic, TEST_MIC); time.sleep(0.3)
        p = player(mic, NEAR_SOUND)
        try: one(name, body, ["--stand-in-microphone", mic, "--call-from", FAR_SOUND], settings, recorders)
        finally: p.kill(); run(RIG, "remove", TEST_MIC)

def main():
    global APP, RIG, WORK, NEAR_SOUND, FAR_SOUND
    args = sys.argv[1:]; keep = "--keep" in args; args = [a for a in args if a != "--keep"]
    WORK = tempfile.mkdtemp(prefix="scribe-alone."); RIG = os.path.join(WORK, "sound-rig"); APP = os.path.join(WORK, "ScribeAlone.app")
    if "--app" in args: i = args.index("--app"); APP = os.path.abspath(args[i + 1]); del args[i:i + 2]
    elif subprocess.run([os.path.join(ROOT, "Scripts/bundle.sh")], env={**os.environ, "PRODUCT": "ScribeVerify", "APP": APP, "LAUNCH": "0"}, capture_output=True).returncode: sys.exit("the recorder could not be built")
    if run("swiftc", "-O", os.path.join(ROOT, "Scripts/lib/sound-rig.swift"), "-o", RIG).returncode: sys.exit("the sound tool could not be built")
    if "--live" in args: i = args.index("--live"); live(args[i + 1], args[i + 2:]); return keep or shutil.rmtree(WORK)
    before = run("defaults", "export", "com.scribe.app", "-").stdout
    NEAR_SOUND, FAR_SOUND = os.path.join(WORK, "near.wav"), os.path.join(WORK, "far.wav")
    run(RIG, "code", NEAR_SOUND, "59", str(NEAR), "1"); run(RIG, "code", FAR_SOUND, "59", str(FAR), "2")
    # Nobody, somebody for eight seconds, nobody, and somebody again.
    speech, TALK = os.path.join(WORK, "speech.aiff"), os.path.join(WORK, "talk.wav")
    run("say", "-o", speech, "Good morning. Let us begin with the plan for this week, and then look at the open questions. Who would like to start? I think we should talk about the budget first.")
    run(RIG, "talk", speech, TALK)
    os.makedirs(os.path.join(WORK, "Caller.app/Contents/MacOS")); shutil.copy(RIG, os.path.join(WORK, "Caller.app/Contents/MacOS/Caller"))
    with open(os.path.join(WORK, "Caller.app/Contents/Info.plist"), "wb") as f: plistlib.dump({"CFBundleIdentifier": "com.scribe.test.caller", "CFBundleExecutable": "Caller", "CFBundlePackageType": "APPL", "LSUIElement": True}, f)
    recorders, threads = [], []
    for name, body in TOGETHER.items():
        if args and name not in args: continue
        threads.append(threading.Thread(target=one, args=(name, body, ["--stand-in-microphone", "none", "--microphone-from", TALK if name == "listening" else NEAR_SOUND, "--call-from", FAR_SOUND], {"systemAudioEnabled": False} if name == "listening" else {}, recorders)))
    threads.append(threading.Thread(target=through_a_device, args=(recorders, {n: t for n, t in DEVICE.items() if not args or n in args})))
    for t in threads: t.start(); time.sleep(0.3)
    for t in threads: t.join()
    bad = 0
    for r in recorders:
        print(f"\n{r.name}")
        for good, what in r.results: bad += not good; print(f"  {'pass' if good else 'FAIL'}  {what}")
    same = run("defaults", "export", "com.scribe.app", "-").stdout == before
    print(f"\n{'pass' if same else 'FAIL'}  the user's own settings are as they were"); bad += not same
    if keep or bad: print("kept:", WORK)
    else: shutil.rmtree(WORK)
    print(f"{sum(len(r.results) for r in recorders) + 1 - bad} passed, {bad} failed"); sys.exit(bad > 0)
main()
