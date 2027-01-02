#!/bin/sh
# The shell and HTTP control paths share the addioCable marker and Siri test protocol.
set -eu
cd "$(dirname "$0")/.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/base" "$TMP/run" "$TMP/bridge"
export IONIQAPP_BASE="$TMP/base" IONIQAPP_RUNDIR="$TMP/run"
export IONIQAPP_OM_IAP2_DIR="$TMP/bridge" IONIQAPP_IAP2_RUN="$TMP/bridge"
flag="$TMP/bridge/better_siri"
unset IONIQAPP_MOCK
status() {
    sh backend/ioniqapp-ctl.sh status | python3 -c \
        'import json,sys; assert json.load(sys.stdin)["better_siri"] == (sys.argv[1] == "true")' "$1"
}
status false
IQ_EXTRA=on sh backend/ioniqapp-ctl.sh better_siri | grep -q '"better_siri":true'
test -f "$flag"
status true
IQ_EXTRA=invalid sh backend/ioniqapp-ctl.sh better_siri | grep -q '"error":"invalid_mode"'
status true
IQ_EXTRA=off sh backend/ioniqapp-ctl.sh better_siri | grep -q '"better_siri":false'
test ! -e "$flag"
: > "$flag"  # set by addioCable's USB control
status true
IQ_EXTRA=off sh backend/ioniqapp-ctl.sh better_siri >/dev/null
test ! -e "$flag"
IONIQAPP_MOCK=1 IQ_EXTRA=on sh backend/ioniqapp-ctl.sh better_siri | grep -q '"better_siri":true'
test -f "$TMP/base/better_siri"
test ! -e "$flag"

${CC:-cc} -O2 -Wall -Wextra backend/ioniqappd.c -o "$TMP/daemon"
python3 - "$TMP" <<'PY'
import errno
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time

root = Path(sys.argv[1])
# Use a short path on platforms whose sockaddr_un includes a 104-byte path.
local_path = root / "c.sock"
with socket.socket() as reserve:
    reserve.bind(("127.0.0.1", 0))
    port = reserve.getsockname()[1]
env = dict(os.environ, IONIQAPP_PORT=str(port), IONIQAPP_ADDIO_CTRL=str(local_path),
           IONIQAPP_CTL=str(Path("backend/ioniqapp-ctl.sh").resolve()))
route = "/api/carplay/better-siri"


def request(method, path, body=""):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        conn.request(method, path, body, {"Content-Type": "application/x-www-form-urlencoded"})
        res = conn.getresponse()
        return res.status, json.loads(res.read())
    finally:
        conn.close()


daemon = subprocess.Popen([root / "daemon"], env=env, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL)
try:
    for _ in range(50):
        try:
            if request("GET", "/health")[0] == 200:
                break
        except ConnectionRefusedError:
            time.sleep(.05)
    else:
        raise AssertionError("did not start")

    assert request("GET", route + "/test")[0] == 405
    # Disabled requests must not even connect to a listening bridge socket.
    with socket.socket(socket.AF_UNIX) as server:
        server.bind(str(local_path))
        server.listen()
        assert request("POST", route + "/test")[1]["error"] == "better_siri_disabled"
        server.setblocking(False)
        try:
            server.accept()
        except BlockingIOError:
            pass
        else:
            raise AssertionError("disabled request reached the bridge")
    local_path.unlink()
    assert request("POST", route, "extra=on")[1]["better_siri"] is True
    assert (root / "bridge/better_siri").is_file()
    assert request("POST", route + "/test")[1]["error"] == "better_siri_unavailable"

    with socket.socket(socket.AF_UNIX) as server:
        server.bind(str(local_path))
        server.listen()
        server.settimeout(4)
        for reply, expected in ((b"OK\n", {"ok": True}),
                                (b"ERR\n", {"ok": False, "error": "better_siri_unavailable"}),
                                (b"NO already_attempted\n",
                                 {"ok": False, "error": "better_siri_reconnect"})):
            received = []

            def respond():
                peer, _ = server.accept()
                with peer:
                    data = bytearray()
                    while not data.endswith(b"\n"):
                        chunk = peer.recv(32)
                        if not chunk:
                            break
                        data.extend(chunk)
                    received.append(bytes(data))
                    peer.sendall(reply[:1])
                    peer.sendall(reply[1:])

            worker = threading.Thread(target=respond)
            worker.start()
            assert request("POST", route + "/test")[1] == expected
            worker.join(timeout=5)
            assert received == [b"SIRI_TAP\n"]

    if sys.platform.startswith("linux"):
        # Fill the UNIX listener backlog, then make room while the HTTP
        # request is waiting. The bridge must receive exactly one command.
        local_path.unlink()
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(str(local_path))
            server.listen(0)
            server.settimeout(4)
            filler = socket.socket(socket.AF_UNIX)
            filler.connect(str(local_path))
            with socket.socket(socket.AF_UNIX) as probe:
                probe.setblocking(False)
                assert probe.connect_ex(str(local_path)) == errno.EAGAIN

            def drain_then_reply():
                time.sleep(.2)
                server.accept()[0].close()
                with server.accept()[0] as peer:
                    assert peer.recv(64) == b"SIRI_TAP\n"
                    peer.sendall(b"OK\n")

            worker = threading.Thread(target=drain_then_reply)
            worker.start()
            assert request("POST", route + "/test")[1] == {"ok": True}
            worker.join(timeout=5)
            filler.close()
    assert request("POST", route, "extra=off")[1]["better_siri"] is False
    assert not (root / "bridge/better_siri").exists()
finally:
    daemon.terminate()
    daemon.wait(timeout=5)
PY
echo "Better Siri: marker, status and control API passed"
