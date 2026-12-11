#!/usr/bin/env bash
# ==============================================================================
# Script maestro: ejecuta en una sola orden el backup, instalación de paquetes
# y todos los módulos (Apache+Varnish, KIKO CA+Nginx, seguridad.sh, monitorización).
# ==============================================================================

set -euo pipefail

export DOMAIN="${DOMAIN:-kikomola.ddns.net}"
export CERTBOT_EMAIL="${CERTBOT_EMAIL:-}"
export BACKEND_RED_1="${BACKEND_RED_1:-127.0.0.1:6081}"
export BACKEND_RED_2="${BACKEND_RED_2:-127.0.0.1:8083}"
export ACCESS_MAX_RETRY="${ACCESS_MAX_RETRY:-10}"
export ACCESS_FINDTIME="${ACCESS_FINDTIME:-10}"
export ACCESS_BANTIME="${ACCESS_BANTIME:-2m}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DIR="/root/backup-sec-$(date +%F_%H%M%S)"

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Este script debe ejecutarse con sudo o como root." >&2
    exit 1
fi

echo "=== [1/6] Creando copia de seguridad en $BACKUP_DIR (sin tocar nftables) ==="
mkdir -p "$BACKUP_DIR"
cp -a /etc/apache2 "$BACKUP_DIR/apache2" 2>/dev/null || true
cp -a /etc/varnish "$BACKUP_DIR/varnish" 2>/dev/null || true
cp -a /etc/nginx "$BACKUP_DIR/nginx" 2>/dev/null || true

echo "=== [2/6] Instalando paquetes necesarios ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq varnish nginx certbot python3-certbot-nginx apache2-utils fail2ban suricata goaccess testssl.sh gnuplot curl

echo "=== [3/6] Ejecutando Módulo 1: Apache2 + Varnish ==="
bash "${SCRIPT_DIR}/01_apache_varnish.sh"

echo "=== [4/6] Ejecutando Módulo 2: KIKO CA + Nginx ==="
bash "${SCRIPT_DIR}/02_ca_y_tls.sh"

echo "=== [5/6] Ejecutando Módulo 3: Seguridad (hardening, fail2ban, Suricata) ==="
bash "${SCRIPT_DIR}/03_seguridad.sh"

echo "=== [6/6] Ejecutando Módulo 4: Monitorización y GoAccess ==="
bash "${SCRIPT_DIR}/04_monitorizacion.sh"

echo ""
echo "=== Verificación final ==="
ss -tulpn | grep -E ':80|:443|:6081|:8080|:8082|:8083|:8443|:8444' || true
echo ""
curl -sI --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" | head -n 12 || true
echo ""
echo "[OK] Despliegue completo finalizado. nftables no ha sido modificado."
