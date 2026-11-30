#!/usr/bin/env bash
# ==============================================================================
# Monitorización de URLs con curl -w (código HTTP y time_total)
# Sale con código != 0 si alguna URL falla o devuelve código >= 400
# ==============================================================================

set -u

URLS=(
    "https://kikomola.ddns.net/"
    "https://kikomola.ddns.net/legado/"
    "http://127.0.0.1:6081/"
    "http://127.0.0.1:8080/"
)

FAILED=0
TIMESTAMP=$(date '+%F %T')

for url in "${URLS[@]}"; do
    OUT=$(curl -skS --resolve "kikomola.ddns.net:443:127.0.0.1" -o /dev/null --max-time 5 -w "%{http_code} %{time_total}" "$url" 2>&1)
    RC=$?
    if [[ $RC -ne 0 ]]; then
        echo "[$TIMESTAMP] ERROR $url -> curl_rc=$RC ($OUT)"
        FAILED=1
        continue
    fi

    CODE=$(echo "$OUT" | awk '{print $1}')
    TIME=$(echo "$OUT" | awk '{print $2}')

    if [[ "$CODE" -ge 400 || "$CODE" -eq 0 ]]; then
        echo "[$TIMESTAMP] FAIL  $url -> HTTP=$CODE time=${TIME}s"
        FAILED=1
    else
        echo "[$TIMESTAMP] OK    $url -> HTTP=$CODE time=${TIME}s"
    fi
done

exit "$FAILED"
