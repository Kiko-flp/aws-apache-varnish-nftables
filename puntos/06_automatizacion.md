# 6. Automatización y restauración (scripts)

Todo el despliegue y su reversión están automatizados en la carpeta [`scripts/`](../scripts/).

## 6.1 Despliegue completo (`setup-securizacion.sh`)

El script [`scripts/setup-securizacion.sh`](../scripts/setup-securizacion.sh) realiza de forma desatendida y con una sola ejecución (sin modificar `nftables` y respetando el certificado Certbot existente):
1. Copia de seguridad de `/etc/apache2`, `/etc/varnish` y `/etc/nginx` en `/root/backup-sec-YYYY-MM-DD_HHMMSS`.
2. Instalación de `varnish`, `nginx`, `certbot`, `python3-certbot-nginx`, `apache2-utils`, `fail2ban`, `goaccess`, `testssl.sh`, `gnuplot` y `curl`.
3. Configuración de Apache en `127.0.0.1:8080` (Red 1), `127.0.0.1:8082` (panel interno) y `127.0.0.1:8443` (HTTPS SNI con **KIKO CA**), módulos (`remoteip`, `headers`, `rewrite`, `userdir`, `status`, `auth_digest`, `authz_groupfile`, `ssl`), vhosts (`kikomola.ddns.net`, `web1.asir.lan`, `web2.asir.lan`, `interno.asir.lan`), autenticación Basic/Digest/IP/grupo/`.htaccess`, `server-status` y formato de log `tiempos`.
4. Creación de la CA propia **«KIKO CA»** en `/etc/ssl/kiko-ca/` (RSA 4096, 10 años) y emisión de certificados SAN (397 días) para `web1.asir.lan`, `web2.asir.lan`, `intranet.asir.lan` y `www.asir.lan`.
5. Configuración de Varnish en `127.0.0.1:6081` con `default.vcl`.
6. Configuración de Nginx con TLS endurecido (respetando el certificado Certbot existente para `kikomola.ddns.net` y añadiendo `intranet.asir.lan` en `:8444` con `KIKO CA`), `upstream balanceo_redes` (round-robin entre Varnish `:6081` y réplica Nginx `:8083`), `default_server` (`444`), mapeos (`/docs/`, `/viejo`, `/loc-test/`, `/rw-last/`, `/rw-break/`), `/admin/`, `/legado/`, `/stub_status`, `/stats/` (GoAccess) y `limit_req` anti-escaneo.
6. Instalación de [`scripts/check_web.sh`](../scripts/check_web.sh) en `/usr/local/sbin/check_web.sh`, tareas `cron` (`check-web` cada 5 min y `goaccess-stats` cada 15 min), informe inicial de GoAccess y regla `fail2ban` (`nginx-excess-web`, 10 accesos en 10s → baneo `2m` en `nftables`).

Ejecución:
```bash
chmod +x scripts/*.sh
sudo ./scripts/setup-securizacion.sh
```

## 6.2 Verificación integral (`verificar-todo.sh`)

El script [`scripts/verificar-todo.sh`](../scripts/verificar-todo.sh) ejecuta todas las comprobaciones (versiones, `apache2ctl -S`, `default_server 444`, selección de `location`, mapeos URL, cabeceras HTTPS, autenticación Basic/Digest/grupo/`.htaccess`, TLS 1.1/1.3, `/stub_status`, `/legado/`, `check_web.sh`, GoAccess y análisis de logs):
```bash
sudo ./scripts/verificar-todo.sh
```

## 6.3 Restauración completa (`restaurar-copias.sh`)

El script [`scripts/restaurar-copias.sh`](../scripts/restaurar-copias.sh) revierte Apache, Varnish y Nginx desde el backup más reciente en `/root/backup-sec-*` (sin tocar `nftables`) y limpia las tareas cron auxiliares:
```bash
sudo ./scripts/restaurar-copias.sh
```
