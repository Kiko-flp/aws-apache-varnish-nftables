#!/usr/bin/env bash
# ==============================================================================
# Demonio ligero: lee /var/log/suricata/fast.log y envía alertas a Telegram
# Configuración en /etc/suricata/telegram.env (TELEGRAM_BOT_TOKEN y TELEGRAM_CHAT_ID)
# ==============================================================================

set -u

ENV_FILE="/etc/suricata/telegram.env"
FAST_LOG="/var/log/suricata/fast.log"
HOSTNAME_STR=$(hostname -f 2>/dev/null || hostname)

if [[ -f "$ENV_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$ENV_FILE"
fi

if [[ -z "${TELEGRAM_BOT_TOKEN:-}" || -z "${TELEGRAM_CHAT_ID:-}" ]]; then
    echo "[ERROR] Faltan TELEGRAM_BOT_TOKEN o TELEGRAM_CHAT_ID en $ENV_FILE" >&2
    exit 1
fi

touch "$FAST_LOG"

send_telegram() {
    local msg="$1"
    curl -fsS -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
        --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
        --data-urlencode "text=${msg}" \
        >/dev/null 2>&1 || true
}

# Esperar nuevas líneas en fast.log y enviarlas al bot
tail -Fn0 "$FAST_LOG" | while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    send_telegram "🚨 [Suricata @ ${HOSTNAME_STR}]
${line}"
done
