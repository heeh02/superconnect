#!/usr/bin/env python3
"""Read-only adb fixture for the Android evidence collector gate."""

import base64
import json
import os
import sys
import time
from pathlib import Path


MODE = os.environ.get("SC_FAKE_ADB_MODE", "ready")
SERIAL = "emulator-5554" if MODE == "emulator-serial" else "fixture-android-v2"
LOG = Path(os.environ["SC_FAKE_ADB_LOG"])
STATE = Path(os.environ["SC_FAKE_ADB_STATE"])
APK = Path(os.environ["SC_FAKE_APK"])
TRANSCRIPT = Path(os.environ["SC_FAKE_TRANSCRIPT"])
LOG.write_text(LOG.read_text(encoding="utf-8") + " ".join(sys.argv[1:]) + "\n",
               encoding="utf-8")


def output(value):
    sys.stdout.write(value)
    raise SystemExit(0)


def evidence_state():
    value = STATE.read_text(encoding="utf-8")
    replaced = value.startswith("replaced:")
    raw_count = value.split(":", 1)[1] if replaced else value
    return replaced, int(raw_count or "0")


def write_evidence_state(replaced, count):
    STATE.write_text(("replaced:" if replaced else "") + str(count), encoding="utf-8")


args = sys.argv[1:]
if args == ["devices", "-l"]:
    if MODE == "devices-timeout":
        time.sleep(6)
    if MODE == "empty":
        output("List of devices attached\n")
    if MODE == "unauthorized":
        output("List of devices attached\n%s\tunauthorized usb:1-1\n" % SERIAL)
    if MODE == "multiple":
        output("List of devices attached\n%s\tdevice product:fixture\nsecond\tdevice\n" % SERIAL)
    output("List of devices attached\n%s\tdevice product:fixture\n" % SERIAL)

if len(args) < 3 or args[:2] != ["-s", SERIAL]:
    raise SystemExit(2)
call = args[2:]
if len(call) == 3 and call[:2] == ["shell", "getprop"]:
    name = call[2]
    values = {
        "ro.kernel.qemu": "",
        "ro.boot.qemu": "",
        "ro.hardware": "tensor",
        "ro.boot.hardware": "tensor",
        "ro.product.device": "husky",
        "ro.product.name": "husky_beta",
        "ro.product.model": "Pixel 8 Pro",
        "ro.build.characteristics": "nosdcard",
    }
    if name not in values:
        raise SystemExit(2)
    if MODE == "emulator-qemu" and name == "ro.kernel.qemu":
        output("1\n")
    if MODE == "emulator-hardware" and name == "ro.hardware":
        output("ranchu\n")
    if MODE == "unknown-device-class" and name == "ro.product.device":
        output("\n")
    output(values[name] + "\n")
if call == ["shell", "dumpsys", "package", "com.superconnect.receiver"]:
    if MODE == "not-installed":
        output("Unable to find package\n")
    output("Package [com.superconnect.receiver] (fixture):\n  versionCode=3 minSdk=24\n  versionName=1.0.0\n")
if call == ["shell", "pm", "path", "com.superconnect.receiver"]:
    if MODE == "split":
        output("package:/data/app/fixture/base.apk\npackage:/data/app/fixture/split_config.arm64_v8a.apk\n")
    output("package:/data/app/fixture/base.apk\n")
if call == ["exec-out", "cat", "/data/app/fixture/base.apk"]:
    replaced, count = evidence_state()
    if MODE == "replace-after-pull" and replaced:
        sys.stdout.buffer.write(b"replacement apk bytes\n")
        raise SystemExit(0)
    if MODE == "replace-after-pull":
        write_evidence_state(True, count)
    sys.stdout.buffer.write(APK.read_bytes())
    raise SystemExit(0)
if call == ["shell", "pidof", "-s", "com.superconnect.receiver"]:
    if MODE == "not-running":
        raise SystemExit(1)
    output("4242\n")
if call == ["shell", "cat", "/proc/4242/stat"]:
    output("4242 (com.superconnect.receiver) S " + " ".join(["1"] * 19 + ["123456"]) + "\n")
if len(call) == 8 and call[:5] == [
    "shell", "dumpsys", "activity", "service",
    "com.superconnect.receiver/com.superconnect.receiver.StandardMediaProjectionService",
]:
    action, nonce = call[6], call[7]
    prefix = "SC_ANDROID_DEVICE_EVIDENCE_V2 "
    if MODE == "not-ready":
        output(prefix + "ERROR not-ready\n")
    if action == "begin":
        replaced, _ = evidence_state()
        write_evidence_state(replaced, 1)
        output(prefix + "ACK begin\n")
    if action == "sample":
        if MODE == "late-timeout":
            time.sleep(6)
        replaced, count = evidence_state()
        count += 1
        write_evidence_state(replaced, count)
        output(prefix + "ACK sample %d\n" % count)
    if action == "finish":
        if MODE == "bad-transcript":
            output(prefix + "TRANSCRIPT not-base64!\n")
        document = json.loads(TRANSCRIPT.read_text(encoding="utf-8"))["transcript"]
        document["run"]["nonce"] = nonce
        encoded = base64.urlsafe_b64encode(json.dumps(
            document, ensure_ascii=False, separators=(",", ":"), sort_keys=True
        ).encode("utf-8")).decode("ascii").rstrip("=")
        output(prefix + "TRANSCRIPT " + encoded + "\n")
raise SystemExit(2)
