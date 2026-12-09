#!/usr/bin/env bash
# Fetches the Burp Suite proxy CA certificate and installs it where the
# Firefox enterprise policy expects it (/opt/tools/firefox/cacert.der), so
# Firefox trusts Burp's interception TLS. Ported from Exegol's
# trust-ca-burp.sh to plain bash, without the Exegol wrapper logging.
#
# Run once inside a container after starting it, BEFORE the first Firefox
# launch: firefox applies the Certificates.Install policy at startup.

set -uo pipefail

BURP_DIR="/opt/tools/BurpSuiteCommunity"
CA_PATH="/opt/tools/firefox/cacert.der"
JAVA_BIN="/usr/lib/jvm/java-21-openjdk-amd64/bin/java"
if [ ! -x "$JAVA_BIN" ]; then
    JAVA_BIN=$(command -v java || true)
fi

if [ ! -d "$BURP_DIR" ]; then
    echo "Burp Suite Community not found at $BURP_DIR; nothing to trust." >&2
    exit 1
fi
if [ -z "$JAVA_BIN" ]; then
    echo "No java runtime found to start Burp." >&2
    exit 1
fi

# Find a free port for the temporary Burp instance (default 8080, then ++).
burp_port=8080
listening_ports="$(ss -lnt 2>/dev/null | grep -Eo '(127\.0\.0\.1|0\.0\.0\.0):[0-9]{1,5}' | cut -d ':' -f 2 || true)"
while grep -qw "$burp_port" <<< "$listening_ports"; do
    burp_port=$((burp_port + 1))
done

# Point the burp config at the free port, then start a headless burp just
# long enough to export its CA.
conf="$BURP_DIR/conf.json"
if [ -f "$conf" ]; then
    sed -i "s/\"listener_port\":[0-9]\+/\"listener_port\":$burp_port/g" "$conf"
fi
echo y | "$JAVA_BIN" -Djava.awt.headless=true \
    -jar "$BURP_DIR/BurpSuiteCommunity.jar" \
    --config-file="$conf" > /dev/null 2>&1 &
burp_pid=$!

# Wait for the proxy to come up (max ~60s), then fetch the CA.
timeout_counter=0
while ! ss -lnt 2>/dev/null | grep -q "127\.0\.0\.1:$burp_port"; do
    if [ "$timeout_counter" -lt 120 ]; then
        sleep 0.5
        timeout_counter=$((timeout_counter + 1))
    else
        kill "$burp_pid" 2>/dev/null
        echo "Burp did not start in time; trust the CA manually." >&2
        exit 1
    fi
done

if ! wget -q "http://127.0.0.1:$burp_port/cert" -O "$CA_PATH"; then
    kill "$burp_pid" 2>/dev/null
    echo "Could not retrieve the CA cert; trust it manually." >&2
    exit 1
fi

kill "$burp_pid" 2>/dev/null
echo "Burp CA saved to $CA_PATH. Start Firefox to pick it up."
