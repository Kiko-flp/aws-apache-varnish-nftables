#!/usr/bin/env bash
# ==============================================================================
# Instalador portable de Suricata IDS (modo ligero) + Alertas por Telegram
# Válido para cualquier máquina Debian/Ubuntu (AWS u otro equipo local/VPS).
#
# Uso:
#   sudo TELEGRAM_BOT_TOKEN="TU_TOKEN" TELEGRAM_CHAT_ID="TU_CHAT_ID" ./instalar-suricata-telegram.sh
# (Si omites TELEGRAM_CHAT_ID, intentará detectarlo del último mensaje al bot).
# ==============================================================================

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Ejecuta este script con sudo o como root." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TELEGRAM_BOT_TOKEN="${TELEGRAM_BOT_TOKEN:-}"
TELEGRAM_CHAT_ID="${TELEGRAM_CHAT_ID:-}"

if [[ -z "$TELEGRAM_BOT_TOKEN" ]]; then
    read -rp "Introduce el Token del Bot de Telegram: " TELEGRAM_BOT_TOKEN
fi

if [[ -z "$TELEGRAM_CHAT_ID" ]]; then
    echo "[INFO] Buscando CHAT_ID en las últimas actualizaciones del bot..."
    TELEGRAM_CHAT_ID=$(curl -fsS "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/getUpdates" \
        | grep -oE '"chat":\{"id":-?[0-9]+' | head -n 1 | grep -oE -- '-?[0-9]+$' || true)
    if [[ -z "$TELEGRAM_CHAT_ID" ]]; then
        echo "[AVISO] Envía un mensaje cualquiera (/start) a tu bot en Telegram y pulsa Enter."
        read -rp "Pulsa Enter cuando lo hayas enviado (o escribe tu CHAT_ID): " INPUT_ID
        if [[ -n "$INPUT_ID" ]]; then
            TELEGRAM_CHAT_ID="$INPUT_ID"
        else
            TELEGRAM_CHAT_ID=$(curl -fsS "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/getUpdates" \
                | grep -oE '"chat":\{"id":-?[0-9]+' | head -n 1 | grep -oE -- '-?[0-9]+$' || true)
        fi
    fi
fi

if [[ -z "$TELEGRAM_CHAT_ID" ]]; then
    echo "[ERROR] No se pudo obtener TELEGRAM_CHAT_ID. Pásalo como variable." >&2
    exit 1
fi

# Detectar automáticamente la interfaz principal y su subred
IFACE=$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -n 1)
IFACE="${IFACE:-eth0}"
SUBNET=$(ip -o -f inet addr show "$IFACE" 2>/dev/null | awk '{print $4}' | head -n 1)
SUBNET="${SUBNET:-192.168.0.0/16}"

echo "=== [1/4] Instalando Suricata y curl (modo ligero) ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq suricata curl

echo "=== [2/4] Configurando reglas locales en /etc/suricata/rules/local.rules ==="
mkdir -p /etc/suricata/rules
if [[ -f "${SCRIPT_DIR}/../config/suricata/local.rules" ]]; then
    cp "${SCRIPT_DIR}/../config/suricata/local.rules" /etc/suricata/rules/local.rules
else
    cat <<'EOF' > /etc/suricata/rules/local.rules
alert icmp any any -> $HOME_NET any (msg:"LOCAL ICMP Ping detectado"; itype:8; sid:1000001; rev:1;)
alert http any any -> $HOME_NET any (msg:"LOCAL Escaneo /.env"; http.uri; content:"/.env"; sid:1000002; rev:1;)
alert http any any -> $HOME_NET any (msg:"LOCAL Escaneo wp-login.php"; http.uri; content:"/wp-login.php"; sid:1000003; rev:1;)
alert tcp any any -> $HOME_NET 22 (msg:"LOCAL Posible fuerza bruta SSH"; flow:to_server; flags:S; threshold:type both, track by_src, count 6, seconds 30; sid:1000004; rev:1;)
alert tcp any any -> $HOME_NET [80,443] (msg:"LOCAL Rafaga conexiones HTTP/HTTPS"; flow:to_server; flags:S; threshold:type both, track by_src, count 20, seconds 10; sid:1000005; rev:1;)
EOF
fi

# Configurar interfaz y HOME_NET en suricata.yaml (desactivando el fichero masivo suricata.rules si existe para no saturar RAM)
sed -i -E "s|^([[:space:]]*HOME_NET:[[:space:]]*).*|\1\"[${SUBNET}]\"|" /etc/suricata/suricata.yaml
sed -i -E "s|^([[:space:]]*-[[:space:]]*interface:[[:space:]]*).*|\1${IFACE}|" /etc/suricata/suricata.yaml
sed -i -E 's|^([[:space:]]*-[[:space:]]*suricata\.rules)|# \1|' /etc/suricata/suricata.yaml
grep -q "local.rules" /etc/suricata/suricata.yaml || sed -i "/rule-files:/a \  - /etc/suricata/rules/local.rules" /etc/suricata/suricata.yaml

suricata -T -c /etc/suricata/suricata.yaml >/dev/null
systemctl enable --now suricata
systemctl restart suricata

echo "=== [3/4] Configurando servicio de alertas y menú interactivo en Telegram ==="
if [[ -f "${SCRIPT_DIR}/suricata-telegram-bot.py" ]]; then
    install -m 755 "${SCRIPT_DIR}/suricata-telegram-bot.py" /usr/local/sbin/suricata-telegram-bot.py
    EXEC_CMD="/usr/bin/python3 /usr/local/sbin/suricata-telegram-bot.py"
else
    install -m 755 "${SCRIPT_DIR}/suricata-telegram.sh" /usr/local/sbin/suricata-telegram.sh
    EXEC_CMD="/usr/local/sbin/suricata-telegram.sh"
fi

cat <<EOF > /etc/suricata/telegram.env
TELEGRAM_BOT_TOKEN="${TELEGRAM_BOT_TOKEN}"
TELEGRAM_CHAT_ID="${TELEGRAM_CHAT_ID}"
EOF
chmod 600 /etc/suricata/telegram.env

cat <<EOF > /etc/systemd/system/suricata-telegram.service
[Unit]
Description=Bot interactivo y alertas de Suricata IDS en Telegram
After=network-online.target suricata.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=${EXEC_CMD}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now suricata-telegram
systemctl restart suricata-telegram

echo "=== [4/4] Enviando mensaje de prueba al bot de Telegram ==="
curl -fsS -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
    --data-urlencode "text=Suricata IDS + Telegram activo en $(hostname) (interfaz: ${IFACE}, red: ${SUBNET}). Usa /menu para abrir el panel." >/dev/null || true

echo "[OK] Suricata + Telegram instalados y funcionando en ${IFACE} (${SUBNET})."
