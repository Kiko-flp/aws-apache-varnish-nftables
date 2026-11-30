#!/usr/bin/env bash
# ==============================================================================
# Script de restauración: revierte Apache, Varnish y Nginx a su estado previo
# NOTA: NO modifica nftables ni /etc/nftables.conf.
# ==============================================================================

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Este script debe ejecutarse con sudo o como root." >&2
    exit 1
fi

if [[ $# -ge 1 ]]; then
    BACKUP_DIR="$1"
else
    BACKUP_DIR=$(ls -dt /root/backup-sec-* 2>/dev/null | head -n 1 || true)
fi

if [[ -z "$BACKUP_DIR" || ! -d "$BACKUP_DIR" ]]; then
    echo "[ERROR] No se encontró ningún directorio de backup en /root/backup-sec-*" >&2
    exit 1
fi

echo "=== Usando copia de seguridad: $BACKUP_DIR ==="

echo "=== [1/3] Deteniendo y restaurando Nginx y Varnish ==="
systemctl stop nginx 2>/dev/null || true
if [[ -d "$BACKUP_DIR/nginx" ]]; then
    rm -rf /etc/nginx
    cp -a "$BACKUP_DIR/nginx" /etc/nginx
fi

systemctl stop varnish 2>/dev/null || true
rm -f /etc/systemd/system/varnish.service.d/override.conf
rmdir /etc/systemd/system/varnish.service.d 2>/dev/null || true
systemctl daemon-reload
if [[ -d "$BACKUP_DIR/varnish" ]]; then
    rm -rf /etc/varnish
    cp -a "$BACKUP_DIR/varnish" /etc/varnish
fi

echo "=== [2/3] Restaurando Apache ==="
if [[ -d "$BACKUP_DIR/apache2" ]]; then
    rm -rf /etc/apache2
    cp -a "$BACKUP_DIR/apache2" /etc/apache2
else
    echo "[ERROR] No hay copia de /etc/apache2 en $BACKUP_DIR" >&2
    exit 1
fi

apache2ctl configtest
systemctl restart apache2
systemctl restart varnish 2>/dev/null || true
systemctl restart nginx 2>/dev/null || true

echo "=== [3/3] Limpiando tareas cron auxiliares (sin tocar nftables) ==="
rm -f /etc/cron.d/check-web /etc/cron.d/goaccess-stats /usr/local/sbin/check_web.sh

echo "[OK] Restauración completada (nftables intacto)."
