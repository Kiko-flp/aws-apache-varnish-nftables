#!/usr/bin/env bash
# ==============================================================================
# Módulo 4: Monitorización (check_web.sh + cron) e informe GoAccess
# ==============================================================================

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Ejecutar con sudo o como root." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=== [Módulo 4] Configurando check_web.sh, cron y GoAccess ==="

if [[ -f "${SCRIPT_DIR}/check_web.sh" ]]; then
    install -m 755 "${SCRIPT_DIR}/check_web.sh" /usr/local/sbin/check_web.sh
fi

cat <<'EOF' > /etc/cron.d/check-web
*/5 * * * * root /usr/local/sbin/check_web.sh >> /var/log/check_web.log 2>&1
EOF

if [[ -f /var/log/nginx/access_tiempos.log ]]; then
    goaccess /var/log/nginx/access_tiempos.log --log-format=COMBINED -o /var/www/stats/index.html 2>/dev/null || true
fi

cat <<'EOF' > /etc/cron.d/goaccess-stats
*/15 * * * * root [ -s /var/log/nginx/access_tiempos.log ] && goaccess /var/log/nginx/access_tiempos.log --log-format=COMBINED -o /var/www/stats/index.html 2>/dev/null || true
EOF

echo "[OK] Módulo 4 (monitorización y GoAccess) completado."
