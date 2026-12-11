#!/usr/bin/env bash
# ==============================================================================
# Módulo 1: Apache2 (127.0.0.1:8080/8082, vhosts, auth, logs) + Varnish (:6081)
# ==============================================================================

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Ejecutar con sudo o como root." >&2
    exit 1
fi

DOMAIN="${DOMAIN:-kikomola.ddns.net}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=== [Módulo 1] Configurando Apache2 y Varnish ==="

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

for ssl_site in /etc/apache2/sites-enabled/*ssl*.conf; do
    [[ -e "$ssl_site" ]] && a2dissite -q "$(basename "$ssl_site")" || true
done

a2enmod -q remoteip headers setenvif rewrite userdir status auth_digest authz_groupfile ssl
a2dismod -q -f autoindex 2>/dev/null || true

cat <<'EOF' > /etc/apache2/conf-available/remoteip.conf
RemoteIPHeader X-Forwarded-For
RemoteIPTrustedProxy 127.0.0.1
SetEnvIf X-Forwarded-Proto "https" HTTPS=on
EOF
a2enconf -q remoteip

cat <<'EOF' > /etc/apache2/conf-available/log-tiempos.conf
LogFormat "%a %l %u %t \"%r\" %>s %O \"%{Referer}i\" \"%{User-Agent}i\" %D" tiempos
CustomLog ${APACHE_LOG_DIR}/access_tiempos.log tiempos
EOF
a2enconf -q log-tiempos

cat <<'EOF' > /etc/apache2/conf-available/server-status-lan.conf
<IfModule mod_status.c>
    <Location "/server-status">
        SetHandler server-status
        Require ip 127.0.0.1 ::1 192.168.10.0/24
    </Location>
</IfModule>
EOF
a2enconf -q server-status-lan

mkdir -p /srv/documentacion /var/www/web1 /var/www/web2 /var/www/interno /var/www/neutro /var/www/stats /var/www/admin /var/www/nginx-replica
mkdir -p /var/www/web1/{privado,digest,lan,mixto,grupo,proyectos}

[[ -f "${SCRIPT_DIR}/../web/apache/index.html" ]] && cp -a "${SCRIPT_DIR}/../web/apache/index.html" /var/www/html/index.html
[[ -d "${SCRIPT_DIR}/../web/nginx-replica" ]] && cp -a "${SCRIPT_DIR}/../web/nginx-replica/." /var/www/nginx-replica/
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

htpasswd -bcB /etc/apache2/.htpasswd kiko "kikomola"
htpasswd -bB /etc/apache2/.htpasswd ana "password123"
htpasswd -bB /etc/apache2/.htpasswd luis "password123"
cp /etc/apache2/.htpasswd /etc/nginx/.htpasswd
chown root:www-data /etc/apache2/.htpasswd /etc/nginx/.htpasswd
chmod 640 /etc/apache2/.htpasswd /etc/nginx/.htpasswd

printf 'kiko:ZonaDigest:%s\n' "$(printf 'kiko:ZonaDigest:kikomola' | md5sum | awk '{print $1}')" > /etc/apache2/.htdigest
printf 'ana:ZonaDigest:%s\n' "$(printf 'ana:ZonaDigest:password123' | md5sum | awk '{print $1}')" >> /etc/apache2/.htdigest
printf 'luis:ZonaDigest:%s\n' "$(printf 'luis:ZonaDigest:password123' | md5sum | awk '{print $1}')" >> /etc/apache2/.htdigest
chown root:www-data /etc/apache2/.htdigest
chmod 640 /etc/apache2/.htdigest

cat <<'EOF' > /etc/apache2/.htgroup
profes: kiko ana
alumnos: luis
EOF
chown root:www-data /etc/apache2/.htgroup
chmod 640 /etc/apache2/.htgroup

cat <<'EOF' > /var/www/web1/proyectos/.htaccess
AuthType Basic
AuthName "Proyectos"
AuthUserFile /etc/apache2/.htpasswd
Require valid-user
EOF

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

a2ensite -q 000-default.conf web1.conf web2.conf interno-8082.conf
apache2ctl configtest
systemctl restart apache2

# --- Varnish en 127.0.0.1:6081 ---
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
echo "[OK] Módulo 1 (Apache2 + Varnish) completado."
