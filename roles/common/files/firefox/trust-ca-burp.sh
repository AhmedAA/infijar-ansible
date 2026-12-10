#!/usr/bin/env bash
# Fetches the Burp Suite proxy CA certificate and installs it where the
# Firefox enterprise policy expects it (/opt/tools/firefox/cacert.der), so
# Firefox trusts Burp's interception TLS.
#
# A temporary headless Burp is started, its CA is fetched from the proxy
# endpoint, and the instance is torn down again (TERM, then KILL -9 if
# needed, plus temp cleanup) on every exit path. The deployed conf.json is
# only rewritten when port 8080 is busy, and restored afterwards so the
# operator's Burp keeps listening on the port the image documents.
#
# Run once inside a container, BEFORE the first Firefox launch (start-desktop
# does this automatically on the first desktop start).

set -uo pipefail

BURP_DIR="/opt/tools/BurpSuiteCommunity"
CA_PATH="/opt/tools/firefox/cacert.der"
DEFAULT_PORT=8080
STARTUP_TIMEOUT=120   # seconds to wait for the proxy to answer
TERM_GRACE=10         # seconds to wait after SIGTERM before SIGKILL
JAVA_BIN="/usr/lib/jvm/java-21-openjdk-amd64/bin/java"
if [ ! -x "$JAVA_BIN" ]; then
    JAVA_BIN="$(command -v java || true)"
fi

burp_pid=""
conf_burp=""

cleanup() {
    if [ -n "$burp_pid" ]; then
        kill "$burp_pid" 2>/dev/null
        for _ in $(seq 1 "$TERM_GRACE"); do
            kill -0 "$burp_pid" 2>/dev/null || break
            sleep 1
        done
        kill -9 "$burp_pid" 2>/dev/null
        # Belt and braces: any BurpSuiteCommunity java process left behind
        # (e.g. one that ignored TERM during startup) still gets killed.
        pkill -9 -f "BurpSuiteCommunity.jar" 2>/dev/null
        pkill -9 -f "BurpSuitePro.jar" 2>/dev/null
    fi
    rm -rf /tmp/burp*.tmp 2>/dev/null
    # Restore the deployed conf.json when we rewrote its port.
    if [ -n "$conf_burp" ] && [ -f "$conf_burp" ]; then
        cp "$conf_burp" "$BURP_DIR/conf.json"
        rm -f "$conf_burp"
    fi
}
trap cleanup EXIT

die() {
    echo "[!] $*" >&2
    exit 1
}

[ -d "$BURP_DIR" ] || die "Burp Suite Community not found at $BURP_DIR."
[ -n "$JAVA_BIN" ] || die "No java runtime found to start Burp."

port_busy() {
    curl -s --max-time 2 -o /dev/null "http://127.0.0.1:$1/" && return 0
    return 1
}

# Probe the CA endpoint directly: the port being open AND Burp answering is
# exactly the condition we need, with no reliance on ss/netstat output
# formats.
ca_probe() {
    curl -sf --max-time 5 -o /dev/null "http://127.0.0.1:$1/cert"
}

burp_port=$DEFAULT_PORT
if port_busy "$burp_port"; then
    echo "[*] Port $burp_port busy; using a temporary port for the CA fetch."
    conf_burp="$BURP_DIR/conf.json.trust-ca-backup"
    cp "$BURP_DIR/conf.json" "$conf_burp"
    while port_busy "$burp_port"; do
        burp_port=$((burp_port + 1))
        [ "$burp_port" -gt $((DEFAULT_PORT + 100)) ] &&
            die "No free port in $DEFAULT_PORT..$((DEFAULT_PORT + 100))."
    done
    sed -i "s/\"listener_port\":[0-9]\+/\"listener_port\":$burp_port/g" "$BURP_DIR/conf.json"
fi

echo "[*] Starting a temporary headless Burp to export its CA..."
echo y | "$JAVA_BIN" -Djava.awt.headless=true \
    -jar "$BURP_DIR/BurpSuiteCommunity.jar" \
    --config-file="$BURP_DIR/conf.json" > /dev/null 2>&1 &
burp_pid=$!

# Wait for the proxy to answer on the CA endpoint (curl probe, not ss).
elapsed=0
until ca_probe "$burp_port"; do
    if ! kill -0 "$burp_pid" 2>/dev/null; then
        die "The temporary Burp exited before its proxy came up."
    fi
    [ "$elapsed" -ge "$STARTUP_TIMEOUT" ] &&
        die "Burp did not answer on port $burp_port within ${STARTUP_TIMEOUT}s."
    sleep 10
    elapsed=$((elapsed + 10))
done
echo "[*] Burp proxy is up after ${elapsed}s; fetching the CA..."

curl -sf --max-time 10 "http://127.0.0.1:$burp_port/cert" -o "$CA_PATH" \
    || die "Could not retrieve the CA cert from the proxy."

# cleanup (trap) kills Burp, restores the port and removes temp files.
echo "[*] CA saved to $CA_PATH. Start Firefox to pick it up."
