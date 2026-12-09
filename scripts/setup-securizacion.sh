#!/usr/bin/env bash
# ==============================================================================
# Script integral de configuración y securización (adaptado a AWS Debian 13)
# Arquitectura: Nginx (:443 TLS) -> Varnish (127.0.0.1:6081) -> Apache (127.0.0.1:8080)
# IMPORTANTE:
#   - NO modifica nftables ni /etc/nftables.conf (se respeta el firewall existente).
#   - Respeta el certificado Certbot existente en /etc/letsencrypt/live/${DOMAIN}/.
#   - Implementa los requisitos de T2-T6 adaptados a esta VM única en AWS.
# ==============================================================================

set -euo pipefail

# --- VARIABLES CONFIGURABLES ---
DOMAIN="kikomola.ddns.net"
CERTBOT_EMAIL=""
# Backends para balanceo de carga Nginx (pueden ser IPs de distintas redes/subredes)
BACKEND_RED_1="127.0.0.1:6081"   # Red 1: Varnish -> Apache (:8080)
BACKEND_RED_2="127.0.0.1:8083"   # Red 2: Apache secundario (:8083)
# Bloqueo temporal de 2 minutos por exceso de accesos (10 peticiones en 10s)
ACCESS_MAX_RETRY=10
ACCESS_FINDTIME=10
ACCESS_BANTIME="2m"
BACKUP_DIR="/root/backup-sec-$(date +%F_%H%M%S)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- 0. COMPROBACIONES INICIALES ---
if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Este script debe ejecutarse con sudo o como root." >&2
    exit 1
fi

echo "=== [1/7] Creando copia de seguridad en $BACKUP_DIR (sin tocar nftables) ==="
mkdir -p "$BACKUP_DIR"
cp -a /etc/apache2 "$BACKUP_DIR/apache2" 2>/dev/null || true
cp -a /etc/varnish "$BACKUP_DIR/varnish" 2>/dev/null || true
cp -a /etc/nginx "$BACKUP_DIR/nginx" 2>/dev/null || true

echo "=== [2/7] Instalando paquetes necesarios ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq varnish nginx certbot python3-certbot-nginx apache2-utils fail2ban goaccess testssl.sh gnuplot curl

# ==============================================================================
# 1. APACHE: 127.0.0.1:8080, ENDURECIMIENTO, MÓDULOS, VHOSTS, AUTH Y LOGS
# ==============================================================================
echo "=== [3/7] Configurando Apache2 (puertos, módulos, vhosts, auth, logs) ==="

# Puertos: 127.0.0.1:8080 (Red 1), 127.0.0.1:8082 (panel interno), 127.0.0.1:8443 (HTTPS SNI KIKO CA); 127.0.0.1:8083 lo usa Nginx réplica
cat <<'EOF' > /etc/apache2/ports.conf
Listen 127.0.0.1:8080
Listen 127.0.0.1:8082
Listen 127.0.0.1:8443

<IfModule ssl_module>
# Listen 443
</IfModule>

<IfModule mod_gnutls.c>
# Listen 443
</IfModule>
EOF

# Desactivar sitios SSL previos en Apache (TLS lo termina Nginx)
for ssl_site in /etc/apache2/sites-enabled/*ssl*.conf; do
    [[ -e "$ssl_site" ]] && a2dissite -q "$(basename "$ssl_site")" || true
done

# Módulos requeridos (T2, T3, T4, T5, T6)
a2enmod -q remoteip headers setenvif rewrite userdir status auth_digest authz_groupfile ssl
a2dismod -q -f autoindex 2>/dev/null || true

# Recuperar IP real del cliente desde Nginx/Varnish
cat <<'EOF' > /etc/apache2/conf-available/remoteip.conf
RemoteIPHeader X-Forwarded-For
RemoteIPTrustedProxy 127.0.0.1
SetEnvIf X-Forwarded-Proto "https" HTTPS=on
EOF
a2enconf -q remoteip

# Endurecimiento básico de cabeceras
SEC_CONF="/etc/apache2/conf-available/security.conf"
if [[ -f "$SEC_CONF" ]]; then
    sed -i -E 's/^#?ServerTokens .*/ServerTokens Prod/' "$SEC_CONF"
    sed -i -E 's/^#?ServerSignature .*/ServerSignature Off/' "$SEC_CONF"
    sed -i -E 's/^#?TraceEnable .*/TraceEnable Off/' "$SEC_CONF"
fi

# Formato de log 'tiempos' con %D (microsegundos) y %a (IP real por remoteip) - T6
cat <<'EOF' > /etc/apache2/conf-available/log-tiempos.conf
LogFormat "%a %l %u %t \"%r\" %>s %O \"%{Referer}i\" \"%{User-Agent}i\" %D" tiempos
CustomLog ${APACHE_LOG_DIR}/access_tiempos.log tiempos
EOF
a2enconf -q log-tiempos

# Monitorización /server-status restringida a localhost y LAN (T5)
cat <<'EOF' > /etc/apache2/conf-available/server-status-lan.conf
<IfModule mod_status.c>
    <Location "/server-status">
        SetHandler server-status
        Require ip 127.0.0.1 ::1 192.168.10.0/24
    </Location>
</IfModule>
EOF
a2enconf -q server-status-lan

# Directorios de contenido y mapeos (T2 y T3)
mkdir -p /srv/documentacion /var/www/web1 /var/www/web2 /var/www/interno /var/www/neutro /var/www/stats /var/www/admin /var/www/nginx-replica
mkdir -p /var/www/web1/{privado,digest,lan,mixto,grupo,proyectos}

if [[ -f "${SCRIPT_DIR}/../web/apache/index.html" ]]; then
    cp -a "${SCRIPT_DIR}/../web/apache/index.html" /var/www/html/index.html
fi

if [[ -d "${SCRIPT_DIR}/../web/nginx-replica" ]]; then
    cp -a "${SCRIPT_DIR}/../web/nginx-replica/." /var/www/nginx-replica/
fi

if [[ -d "${SCRIPT_DIR}/../web/docs" ]]; then
    cp -a "${SCRIPT_DIR}/../web/docs/." /srv/documentacion/
else
    echo "Documentacion tecnica de prueba (/docs)" > /srv/documentacion/index.html
fi
echo "Admin OK" > /var/www/admin/index.html
echo "<h1>Sitio principal (${DOMAIN})</h1>" > /var/www/html/nuevo.html
echo "<h1>Articulo solicitado</h1><p>Ruta interna cargada correctamente.</p>" > /var/www/html/articulo.html
echo "<h1>Web1 - asir.lan (Apache)</h1>" > /var/www/web1/index.html
echo "<h1>Web2 - asir.lan (Apache)</h1>" > /var/www/web2/index.html
echo "<h1>Panel Interno (Puerto 8082)</h1>" > /var/www/interno/index.html
echo "<h1>Sitio neutro por defecto</h1>" > /var/www/neutro/index.html
echo "Zona Privada (Basic)" > /var/www/web1/privado/index.html
echo "Zona Digest" > /var/www/web1/digest/index.html
echo "Zona LAN/Local" > /var/www/web1/lan/index.html
echo "Zona Mixta (IP + Usuario)" > /var/www/web1/mixto/index.html
echo "Zona Grupo profes" > /var/www/web1/grupo/index.html
echo "Zona Proyectos (.htaccess)" > /var/www/web1/proyectos/index.html

# Credenciales T3 (usuario principal: kiko / kikomola + ana/luis para pruebas de grupos)
htpasswd -bcB /etc/apache2/.htpasswd kiko "kikomola"
htpasswd -bB /etc/apache2/.htpasswd ana "password123"
htpasswd -bB /etc/apache2/.htpasswd luis "password123"
cp /etc/apache2/.htpasswd /etc/nginx/.htpasswd
chown root:www-data /etc/apache2/.htpasswd /etc/nginx/.htpasswd
chmod 640 /etc/apache2/.htpasswd /etc/nginx/.htpasswd

# Digest (htdigest no tiene flag no-interactivo simple; usamos expect-less printf/md5)
printf 'kiko:ZonaDigest:%s\n' "$(printf 'kiko:ZonaDigest:kikomola' | md5sum | awk '{print $1}')" > /etc/apache2/.htdigest
printf 'ana:ZonaDigest:%s\n' "$(printf 'ana:ZonaDigest:password123' | md5sum | awk '{print $1}')" >> /etc/apache2/.htdigest
printf 'luis:ZonaDigest:%s\n' "$(printf 'luis:ZonaDigest:password123' | md5sum | awk '{print $1}')" >> /etc/apache2/.htdigest
chown root:www-data /etc/apache2/.htdigest
chmod 640 /etc/apache2/.htdigest

# Grupos (AuthGroupFile)
cat <<'EOF' > /etc/apache2/.htgroup
profes: kiko ana
alumnos: luis
EOF
chown root:www-data /etc/apache2/.htgroup
chmod 640 /etc/apache2/.htgroup

# .htaccess para /proyectos/ (T3.2)
cat <<'EOF' > /var/www/web1/proyectos/.htaccess
AuthType Basic
AuthName "Proyectos"
AuthUserFile /etc/apache2/.htpasswd
Require valid-user
EOF

# VirtualHost principal en 127.0.0.1:8080 (sirve a Nginx/Varnish y mapeos T2)
cat <<EOF > /etc/apache2/sites-available/000-default.conf
<VirtualHost 127.0.0.1:8080>
    ServerName ${DOMAIN}
    DocumentRoot /var/www/html

    <Directory /var/www/html>
        Options -Indexes +FollowSymLinks
        AllowOverride None
        Require all granted
    </Directory>

    Alias /docs /srv/documentacion
    <Directory /srv/documentacion>
        Options -Indexes
        Require all granted
    </Directory>

    Redirect 301 /viejo /nuevo.html

    RewriteEngine On
    RewriteRule ^/articulo/([0-9]+)\$ /articulo.html?id=\$1 [L]

    ErrorLog \${APACHE_LOG_DIR}/error.log
    CustomLog \${APACHE_LOG_DIR}/access.log combined
</VirtualHost>
EOF

# VirtualHost web1.asir.lan con controles de acceso T3
cat <<'EOF' > /etc/apache2/sites-available/web1.conf
<VirtualHost 127.0.0.1:8080>
    ServerName web1.asir.lan
    DocumentRoot /var/www/web1

    <Directory /var/www/web1>
        Options -Indexes
        AllowOverride None
        Require all granted
    </Directory>

    <Directory /var/www/web1/privado>
        AuthType Basic
        AuthName "Privado"
        AuthUserFile /etc/apache2/.htpasswd
        Require valid-user
    </Directory>

    <Directory /var/www/web1/digest>
        AuthType Digest
        AuthName "ZonaDigest"
        AuthDigestProvider file
        AuthUserFile /etc/apache2/.htdigest
        Require valid-user
    </Directory>

    <Directory /var/www/web1/lan>
        Require ip 127.0.0.1 ::1 192.168.10.0/24
    </Directory>

    <Directory /var/www/web1/mixto>
        AuthType Basic
        AuthName "Mixto"
        AuthUserFile /etc/apache2/.htpasswd
        <RequireAll>
            Require ip 127.0.0.1 ::1 192.168.10.0/24
            Require valid-user
        </RequireAll>
    </Directory>

    <Directory /var/www/web1/grupo>
        AuthType Basic
        AuthName "Profes"
        AuthUserFile /etc/apache2/.htpasswd
        AuthGroupFile /etc/apache2/.htgroup
        Require group profes
    </Directory>

    <Directory /var/www/web1/proyectos>
        AllowOverride AuthConfig
    </Directory>

    ErrorLog ${APACHE_LOG_DIR}/web1-error.log
    CustomLog ${APACHE_LOG_DIR}/web1-access.log combined
</VirtualHost>
EOF

# VirtualHost web2.asir.lan
cat <<'EOF' > /etc/apache2/sites-available/web2.conf
<VirtualHost 127.0.0.1:8080>
    ServerName web2.asir.lan
    DocumentRoot /var/www/web2

    <Directory /var/www/web2>
        Options -Indexes
        Require all granted
    </Directory>

    ErrorLog ${APACHE_LOG_DIR}/web2-error.log
    CustomLog ${APACHE_LOG_DIR}/web2-access.log combined
</VirtualHost>
EOF

# VirtualHost interno por puerto 8082
cat <<'EOF' > /etc/apache2/sites-available/interno-8082.conf
<VirtualHost 127.0.0.1:8082>
    ServerName interno.asir.lan
    DocumentRoot /var/www/interno

    <Directory /var/www/interno>
        Options -Indexes
        Require ip 127.0.0.1 ::1 192.168.10.0/24
    </Directory>

    ErrorLog ${APACHE_LOG_DIR}/interno-error.log
    CustomLog ${APACHE_LOG_DIR}/interno-access.log combined
</VirtualHost>
EOF

a2dissite -q nodo2-8083.conf 2>/dev/null || true
rm -f /etc/apache2/sites-available/nodo2-8083.conf

# ==============================================================================
# 1B. CA PROPIA "KIKO CA" Y CERTIFICADOS SAN (397 DÍAS) + SNI EN APACHE (:8443)
# ==============================================================================
echo "=== [3B/7] Configurando CA propia 'KIKO CA' y certificados locales ==="
CA_DIR="/etc/ssl/kiko-ca"
mkdir -p "$CA_DIR"/{certs,csr,private}

if [[ ! -f "${CA_DIR}/private/kiko-ca.key" ]]; then
    openssl genrsa -out "${CA_DIR}/private/kiko-ca.key" 4096 2>/dev/null
    chmod 600 "${CA_DIR}/private/kiko-ca.key"
    openssl req -x509 -new -nodes -key "${CA_DIR}/private/kiko-ca.key" -sha256 -days 3650 \
        -subj "/C=ES/ST=Madrid/O=ASIR/CN=KIKO CA" \
        -out "${CA_DIR}/kiko-ca.crt"
fi

cp "${CA_DIR}/kiko-ca.crt" /usr/local/share/ca-certificates/kiko-ca.crt
update-ca-certificates >/dev/null 2>&1 || true

for host in web1.asir.lan web2.asir.lan intranet.asir.lan www.asir.lan; do
    if [[ ! -f "${CA_DIR}/certs/${host}.crt" ]]; then
        openssl genrsa -out "${CA_DIR}/private/${host}.key" 2048 2>/dev/null
        chmod 600 "${CA_DIR}/private/${host}.key"
        openssl req -new -key "${CA_DIR}/private/${host}.key" \
            -subj "/C=ES/ST=Madrid/O=ASIR/CN=${host}" \
            -out "${CA_DIR}/csr/${host}.csr"
        cat > "${CA_DIR}/csr/${host}.ext" <<EXTEOF
authorityKeyIdentifier=keyid,issuer
basicConstraints=CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:${host},IP:127.0.0.1
EXTEOF
        openssl x509 -req -in "${CA_DIR}/csr/${host}.csr" \
            -CA "${CA_DIR}/kiko-ca.crt" -CAkey "${CA_DIR}/private/kiko-ca.key" -CAcreateserial \
            -out "${CA_DIR}/certs/${host}.crt" -days 397 -sha256 -extfile "${CA_DIR}/csr/${host}.ext" 2>/dev/null
    fi
done

cat <<'EOF' > /etc/apache2/sites-available/web1-ssl.conf
<VirtualHost 127.0.0.1:8443>
    ServerName web1.asir.lan
    DocumentRoot /var/www/web1
    SSLEngine on
    SSLCertificateFile /etc/ssl/kiko-ca/certs/web1.asir.lan.crt
    SSLCertificateKeyFile /etc/ssl/kiko-ca/private/web1.asir.lan.key
    SSLProtocol all -SSLv3 -TLSv1 -TLSv1.1
    Header always set Strict-Transport-Security "max-age=31536000; includeSubDomains"
</VirtualHost>
EOF

cat <<'EOF' > /etc/apache2/sites-available/web2-ssl.conf
<VirtualHost 127.0.0.1:8443>
    ServerName web2.asir.lan
    DocumentRoot /var/www/web2
    SSLEngine on
    SSLCertificateFile /etc/ssl/kiko-ca/certs/web2.asir.lan.crt
    SSLCertificateKeyFile /etc/ssl/kiko-ca/private/web2.asir.lan.key
    SSLProtocol all -SSLv3 -TLSv1 -TLSv1.1
    Header always set Strict-Transport-Security "max-age=31536000; includeSubDomains"
</VirtualHost>
EOF

a2ensite -q 000-default.conf web1.conf web2.conf interno-8082.conf web1-ssl.conf web2-ssl.conf

apache2ctl configtest
systemctl restart apache2

# ==============================================================================
# 2. VARNISH: ESCUCHAR EN 127.0.0.1:6081
# ==============================================================================
echo "=== [4/7] Configurando Varnish en 127.0.0.1:6081 ==="

mkdir -p /etc/systemd/system/varnish.service.d
cat <<'EOF' > /etc/systemd/system/varnish.service.d/override.conf
[Service]
ExecStart=
ExecStart=/usr/sbin/varnishd -j unix,user=vcache -F -a 127.0.0.1:6081 -T localhost:6082 -f /etc/varnish/default.vcl -S /etc/varnish/secret -s malloc,256m
EOF

cat <<'EOF' > /etc/varnish/default.vcl
vcl 4.1;

backend default {
    .host = "127.0.0.1";
    .port = "8080";
}

sub vcl_recv {
    if (req.restarts == 0 && !req.http.X-Forwarded-For) {
        set req.http.X-Forwarded-For = client.ip;
    }

    if (req.method != "GET" && req.method != "HEAD" && req.method != "POST" &&
        req.method != "PUT" && req.method != "DELETE" && req.method != "OPTIONS") {
        return (synth(405, "Method Not Allowed"));
    }

    if (req.url ~ "^/(admin|wp-admin|login|server-status|privado|digest|mixto|grupo|proyectos)" || req.http.Authorization) {
        return (pass);
    }
}

sub vcl_deliver {
    unset resp.http.X-Powered-By;
    unset resp.http.Server;
    unset resp.http.Via;
    unset resp.http.X-Varnish;
}
EOF

systemctl daemon-reload
systemctl enable --now varnish
systemctl restart varnish

# ==============================================================================
# 3. NGINX: TLS ENDURECIDO (RESPETANDO CERTBOT), MAPEOS, AUTH, LIMIT_REQ, STATS
# ==============================================================================
echo "=== [5/7] Configurando Nginx (respetando Certbot existente) ==="

rm -f /etc/nginx/sites-enabled/default

# Formato de log 'tiempos', upstream de balanceo entre redes y zona limit_req (T5 y T6)
cat <<EOF > /etc/nginx/conf.d/tiempos-y-ratelimit.conf
log_format tiempos '\$remote_addr - \$remote_user [\$time_local] "\$request" '
                   '\$status \$body_bytes_sent "\$http_referer" "\$http_user_agent" '
                   'rt=\$request_time urt="\$upstream_response_time" upstream="\$upstream_addr"';

upstream balanceo_redes {
    server ${BACKEND_RED_1} max_fails=2 fail_timeout=10s;
    server ${BACKEND_RED_2} max_fails=2 fail_timeout=10s;
}

limit_req_zone \$binary_remote_addr zone=antiescaneo:10m rate=1r/s;
EOF

# default_server en :80 y :443 devolviendo 444 para peticiones sin Host conocido (T2.6)
cat <<'EOF' > /etc/nginx/sites-available/00-default-444
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    return 444;
}

server {
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    server_name _;
    ssl_reject_handshake on;
}
EOF
ln -sf /etc/nginx/sites-available/00-default-444 /etc/nginx/sites-enabled/00-default-444

# Backend 2 en Nginx (127.0.0.1:8083) sirviendo la réplica con otros colores
cat <<'EOF' > /etc/nginx/sites-available/01-backend-nginx-8083
server {
    listen 127.0.0.1:8083;
    server_name _;
    server_tokens off;

    root /var/www/nginx-replica;
    index index.html;

    add_header X-Backend-Red "red-2-nginx-8083" always;

    location / {
        try_files $uri $uri/ =404;
    }
}
EOF
ln -sf /etc/nginx/sites-available/01-backend-nginx-8083 /etc/nginx/sites-enabled/01-backend-nginx-8083

# VirtualHost intranet.asir.lan en Nginx (:8444) con certificado firmado por KIKO CA (T4)
cat <<'EOF' > /etc/nginx/sites-available/02-intranet-kiko-ca
server {
    listen 127.0.0.1:8444 ssl;
    http2 on;
    server_name intranet.asir.lan;
    server_tokens off;

    ssl_certificate /etc/ssl/kiko-ca/certs/intranet.asir.lan.crt;
    ssl_certificate_key /etc/ssl/kiko-ca/private/intranet.asir.lan.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_tickets off;

    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "SAMEORIGIN" always;

    location / {
        return 200 "Intranet ASIR con KIKO CA\n";
    }
}
EOF
ln -sf /etc/nginx/sites-available/02-intranet-kiko-ca /etc/nginx/sites-enabled/02-intranet-kiko-ca

CERT_PATH="/etc/letsencrypt/live/${DOMAIN}/fullchain.pem"
KEY_PATH="/etc/letsencrypt/live/${DOMAIN}/privkey.pem"

if [[ -f "$CERT_PATH" && -f "$KEY_PATH" ]]; then
    echo "[OK] Certificado Certbot existente detectado para ${DOMAIN}. No se vuelve a emitir."
    SSL_OPTS=""
    [[ -f /etc/letsencrypt/options-ssl-nginx.conf ]] && SSL_OPTS+="    include /etc/letsencrypt/options-ssl-nginx.conf;\n"
    [[ -f /etc/letsencrypt/ssl-dhparams.pem ]] && SSL_OPTS+="    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;\n"

    cat <<EOF > "/etc/nginx/sites-available/${DOMAIN}"
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};
    server_tokens off;
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    server_name ${DOMAIN};

    server_tokens off;
    access_log /var/log/nginx/access_tiempos.log tiempos;

    ssl_certificate ${CERT_PATH};
    ssl_certificate_key ${KEY_PATH};
$(echo -e "$SSL_OPTS")
    # Política TLS endurecida, cabeceras de seguridad y trazabilidad del nodo balanceado
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header X-Upstream-Addr \$upstream_addr always;

    # Anti-escaneo para rutas típicas de bots (T6.5)
    location ~* ^/(\.env|wp-login\.php|xmlrpc\.php) {
        limit_req zone=antiescaneo burst=1 nodelay;
        limit_req_status 429;
        return 404;
    }

    # Alias y redirección (T2.9)
    location /docs/ {
        alias /srv/documentacion/;
        autoindex off;
    }

    location = /viejo {
        return 301 /nuevo.html;
    }

    # Demostración rewrite last vs break en Nginx (T2.9)
    location /rw-destino/ {
        return 200 "Destino alcanzado tras last\n";
    }
    location /rw-last/ {
        rewrite ^/rw-last/(.*)$ /rw-destino/\$1 last;
    }
    location /rw-break/ {
        rewrite ^/rw-break/(.*)$ /rw-destino/\$1 break;
    }

    # Ejercicio de selección de location (T2.7) bajo /loc-test/
    location /loc-test/ { return 200 "A\n"; }
    location /loc-test/docs/ { return 200 "B\n"; }
    location ^~ /loc-test/static/ { return 200 "C\n"; }
    location ~* ^/loc-test/.*\.(png|css)\$ { return 200 "D\n"; }
    location ~ ^/loc-test/docs/.*\.pdf\$ { return 200 "E\n"; }
    location = /loc-test/docs/ { return 200 "F\n"; }

    # Zona /admin/ protegida con Basic + IP (T3.3)
    location /admin/ {
        satisfy all;
        allow 127.0.0.1;
        allow ::1;
        allow 192.168.10.0/24;
        deny all;
        auth_basic "Admin";
        auth_basic_user_file /etc/nginx/.htpasswd;
        alias /var/www/admin/;
        index index.html;
    }

    # Informe GoAccess protegido con Basic (T6.3)
    location /stats/ {
        alias /var/www/stats/;
        index index.html;
        auth_basic "Estadisticas GoAccess";
        auth_basic_user_file /etc/nginx/.htpasswd;
    }

    # Proxy inverso directo a Apache /legado/ (T5.1)
    location /legado/ {
        proxy_pass http://127.0.0.1:8080/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    # Monitorización stub_status restringida a localhost/LAN (T5.5)
    location = /stub_status {
        stub_status;
        allow 127.0.0.1;
        allow ::1;
        allow 192.168.10.0/24;
        deny all;
    }

    # Tráfico principal balanceado entre redes/backends (round-robin + failover)
    location / {
        proxy_pass http://balanceo_redes;
        proxy_next_upstream error timeout http_502 http_503 http_504;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF
    ln -sf "/etc/nginx/sites-available/${DOMAIN}" "/etc/nginx/sites-enabled/${DOMAIN}"
    nginx -t
    systemctl enable --now nginx
    systemctl reload nginx
else
    echo "[AVISO] No se encontró certificado previo en ${CERT_PATH}. Configurando HTTP y solicitando Certbot..."
    cat <<EOF > "/etc/nginx/sites-available/${DOMAIN}"
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};
    server_tokens off;

    location / {
        proxy_pass http://127.0.0.1:6081;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF
    ln -sf "/etc/nginx/sites-available/${DOMAIN}" "/etc/nginx/sites-enabled/${DOMAIN}"
    nginx -t
    systemctl enable --now nginx
    systemctl reload nginx

    if [[ -n "$CERTBOT_EMAIL" ]]; then
        certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos --email "$CERTBOT_EMAIL" --redirect
    else
        certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos --register-unsafely-without-email --redirect
    fi
fi

# ==============================================================================
# 4. MONITORIZACIÓN (check_web.sh + cron) Y GOACCESS (T5 y T6)
# ==============================================================================
echo "=== [6/7] Instalando check_web.sh, cron y GoAccess ==="

if [[ -f "${SCRIPT_DIR}/check_web.sh" ]]; then
    install -m 755 "${SCRIPT_DIR}/check_web.sh" /usr/local/sbin/check_web.sh
fi

cat <<'EOF' > /etc/cron.d/check-web
*/5 * * * * root /usr/local/sbin/check_web.sh >> /var/log/check_web.log 2>&1
EOF

# Generar informe GoAccess inicial si existen logs
if [[ -f /var/log/nginx/access_tiempos.log ]]; then
    goaccess /var/log/nginx/access_tiempos.log --log-format=COMBINED -o /var/www/stats/index.html 2>/dev/null || true
fi

cat <<'EOF' > /etc/cron.d/goaccess-stats
*/15 * * * * root [ -s /var/log/nginx/access_tiempos.log ] && goaccess /var/log/nginx/access_tiempos.log --log-format=COMBINED -o /var/www/stats/index.html 2>/dev/null || true
EOF

# ==============================================================================
# 4B. FAIL2BAN: BLOQUEO TEMPORAL DE 2 MINUTOS TRAS 10 ACCESOS SEGUIDOS A LA WEB
# ==============================================================================
echo "=== [6B/7] Configurando fail2ban (10 accesos en ${ACCESS_FINDTIME}s -> ban ${ACCESS_BANTIME}) ==="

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

# ==============================================================================
# 5. VERIFICACIÓN FINAL (SIN TOCAR NFTABLES)
# ==============================================================================
echo "=== [7/7] Verificación rápida ==="
ss -tulpn | grep -E ':80|:443|:6081|:8080|:8082|:8083' || true
echo ""
curl -sI --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" | head -n 12 || true
echo ""
echo "[OK] Configuración completada. nftables no ha sido modificado."
