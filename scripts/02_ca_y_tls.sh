#!/usr/bin/env bash
# ==============================================================================
# Módulo 2: CA propia "KIKO CA" (SAN 397d) + Nginx TLS, Balanceo y Réplica
# ==============================================================================

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Ejecutar con sudo o como root." >&2
    exit 1
fi

DOMAIN="${DOMAIN:-kikomola.ddns.net}"
CERTBOT_EMAIL="${CERTBOT_EMAIL:-}"
BACKEND_RED_1="${BACKEND_RED_1:-127.0.0.1:6081}"
BACKEND_RED_2="${BACKEND_RED_2:-127.0.0.1:8083}"

echo "=== [Módulo 2] Configurando CA propia 'KIKO CA' y Nginx ==="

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

a2ensite -q web1-ssl.conf web2-ssl.conf
apache2ctl configtest
systemctl reload apache2

# --- Nginx: upstream, default_server 444, réplica :8083, intranet :8444 y sitio principal ---
rm -f /etc/nginx/sites-enabled/default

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
    echo "[OK] Certificado Certbot existente detectado para ${DOMAIN}. Se respeta sin reemitir."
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
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header X-Upstream-Addr \$upstream_addr always;

    location ~* ^/(\.env|wp-login\.php|xmlrpc\.php) {
        limit_req zone=antiescaneo burst=1 nodelay;
        limit_req_status 429;
        return 404;
    }

    location /docs/ {
        alias /srv/documentacion/;
        autoindex off;
    }

    location = /viejo {
        return 301 /nuevo.html;
    }

    location /rw-destino/ {
        return 200 "Destino alcanzado tras last\n";
    }
    location /rw-last/ {
        rewrite ^/rw-last/(.*)$ /rw-destino/\$1 last;
    }
    location /rw-break/ {
        rewrite ^/rw-break/(.*)$ /rw-destino/\$1 break;
    }

    location /loc-test/ { return 200 "A\n"; }
    location /loc-test/docs/ { return 200 "B\n"; }
    location ^~ /loc-test/static/ { return 200 "C\n"; }
    location ~* ^/loc-test/.*\.(png|css)\$ { return 200 "D\n"; }
    location ~ ^/loc-test/docs/.*\.pdf\$ { return 200 "E\n"; }
    location = /loc-test/docs/ { return 200 "F\n"; }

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

    location /stats/ {
        alias /var/www/stats/;
        index index.html;
        auth_basic "Estadisticas GoAccess";
        auth_basic_user_file /etc/nginx/.htpasswd;
    }

    location /legado/ {
        proxy_pass http://127.0.0.1:8080/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    location = /stub_status {
        stub_status;
        allow 127.0.0.1;
        allow ::1;
        allow 192.168.10.0/24;
        deny all;
    }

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
    echo "[AVISO] No se encontró certificado previo en ${CERT_PATH}. Solicitando Certbot..."
    cat <<EOF > "/etc/nginx/sites-available/${DOMAIN}"
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};
    server_tokens off;

    location / {
        proxy_pass http://balanceo_redes;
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

echo "[OK] Módulo 2 (KIKO CA + Nginx) completado."
