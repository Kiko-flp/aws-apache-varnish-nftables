#!/usr/bin/env bash
# ==============================================================================
# Módulo 3 (seguridad.sh): Endurecimiento Apache/Nginx + Fail2ban (2m) +
#                          Suricata IDS (modo ligero) + Alertas Telegram
# NOTA: Respeta /etc/nftables.conf existente sin sobrescribirlo.
# ==============================================================================

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Ejecutar con sudo o como root." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ACCESS_MAX_RETRY="${ACCESS_MAX_RETRY:-10}"
ACCESS_FINDTIME="${ACCESS_FINDTIME:-10}"
ACCESS_BANTIME="${ACCESS_BANTIME:-2m}"

echo "=== [Seguridad] 1. Endurecimiento de Apache y cabeceras ==="
SEC_CONF="/etc/apache2/conf-available/security.conf"
if [[ -f "$SEC_CONF" ]]; then
    sed -i -E 's/^#?ServerTokens .*/ServerTokens Prod/' "$SEC_CONF"
    sed -i -E 's/^#?ServerSignature .*/ServerSignature Off/' "$SEC_CONF"
    sed -i -E 's/^#?TraceEnable .*/TraceEnable Off/' "$SEC_CONF"
    apache2ctl configtest && systemctl reload apache2
fi

echo "=== [Seguridad] 2. Fail2ban (${ACCESS_MAX_RETRY} accesos en ${ACCESS_FINDTIME}s -> ban ${ACCESS_BANTIME} en nftables) ==="
cat <<'EOF' > /etc/fail2ban/filter.d/nginx-excess-web.conf
[Definition]
failregex = ^<HOST> - \S+ \[[^\]]+\] "(?:GET|POST|HEAD|PUT|DELETE|OPTIONS) 
ignoreregex =
EOF

cat <<'EOF' > /etc/fail2ban/action.d/nftables-banned-set.conf
[Definition]
actionstart =
actionstop =
actioncheck = nft list set inet filter banned_ips_v4 >/dev/null 2>&1
actionban = nft add element inet filter banned_ips_v4 { <ip> }
actionunban = nft delete element inet filter banned_ips_v4 { <ip> } 2>/dev/null || true
EOF

cat <<EOF > /etc/fail2ban/jail.d/nginx-excess-web.local
[nginx-excess-web]
enabled  = true
filter   = nginx-excess-web
logpath  = /var/log/nginx/access_tiempos.log
maxretry = ${ACCESS_MAX_RETRY}
findtime = ${ACCESS_FINDTIME}
bantime  = ${ACCESS_BANTIME}
ignoreip = 127.0.0.1/8 ::1
action   = nftables-banned-set
EOF

systemctl enable --now fail2ban
systemctl restart fail2ban

echo "=== [Seguridad] 3. Suricata IDS (modo ligero) ==="
IFACE=$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -n 1)
IFACE="${IFACE:-ens5}"
SUBNET=$(ip -o -f inet addr show "$IFACE" 2>/dev/null | awk '{print $4}' | head -n 1)
SUBNET="${SUBNET:-172.31.0.0/16}"

mkdir -p /etc/suricata/rules
if [[ -f "${SCRIPT_DIR}/../config/suricata/local.rules" ]]; then
    cp "${SCRIPT_DIR}/../config/suricata/local.rules" /etc/suricata/rules/local.rules
fi

if [[ -f /etc/suricata/suricata.yaml ]]; then
    sed -i -E "s|^([[:space:]]*HOME_NET:[[:space:]]*).*|\1\"[${SUBNET}]\"|" /etc/suricata/suricata.yaml
    sed -i -E "s|^([[:space:]]*-[[:space:]]*interface:[[:space:]]*).*|\1${IFACE}|" /etc/suricata/suricata.yaml
    # Desactivar carga masiva de suricata.rules (53k reglas) para no agotar RAM en 1GB
    sed -i -E 's|^([[:space:]]*-[[:space:]]*suricata\.rules)|# \1|' /etc/suricata/suricata.yaml
    grep -q "local.rules" /etc/suricata/suricata.yaml || sed -i "/rule-files:/a \  - /etc/suricata/rules/local.rules" /etc/suricata/suricata.yaml
    suricata -T -c /etc/suricata/suricata.yaml >/dev/null
    systemctl enable --now suricata
    systemctl restart suricata
fi

# Si se proporcionan credenciales de Telegram (o ya existe /etc/suricata/telegram.env), activar servicio
if [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -f "${SCRIPT_DIR}/instalar-suricata-telegram.sh" ]]; then
    "${SCRIPT_DIR}/instalar-suricata-telegram.sh" || true
elif [[ -f /etc/suricata/telegram.env && -f "${SCRIPT_DIR}/suricata-telegram-bot.py" ]]; then
    install -m 755 "${SCRIPT_DIR}/suricata-telegram-bot.py" /usr/local/sbin/suricata-telegram-bot.py
    systemctl enable --now suricata-telegram 2>/dev/null || true
elif [[ -f /etc/suricata/telegram.env && -f "${SCRIPT_DIR}/suricata-telegram.sh" ]]; then
    install -m 755 "${SCRIPT_DIR}/suricata-telegram.sh" /usr/local/sbin/suricata-telegram.sh
    systemctl enable --now suricata-telegram 2>/dev/null || true
fi

echo "[OK] Módulo de seguridad (hardening, fail2ban, Suricata) completado. nftables intacto."
