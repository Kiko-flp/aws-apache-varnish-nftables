#!/usr/bin/env bash
# ==============================================================================
# Script de verificación integral (T1-T6) en la VM de AWS
# Muestra salidas reales listas para comprobar y documentar.
# ==============================================================================

set -u

DOMAIN="kikomola.ddns.net"

echo "=========================================================="
echo " 1. VERSIONES, MÓDULOS Y SERVICIOS (T2)"
echo "=========================================================="
apache2ctl -V | grep -E "Server version|Server MPM"
nginx -V 2>&1 | head -n 2
apache2ctl -M | grep -E "remoteip|headers|rewrite|userdir|status|auth_digest|authz_groupfile|autoindex" || true
ss -tulpn | grep -E ':80|:443|:6081|:8080|:8082|:8083'

echo ""
echo "=========================================================="
echo " 1B. BALANCEO DE CARGA NGINX Y FAIL2BAN (10 ACCESOS / 2M)"
echo "=========================================================="
for i in 1 2 3 4; do
    UP=$(curl -skI --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" | grep -i '^x-upstream-addr:' | tr -d '\r')
    echo "Petición $i -> $UP"
done
fail2ban-client status nginx-excess-web || true

echo ""
echo "=========================================================="
echo " 2. SITIOS VIRTUALES Y DEFAULT_SERVER 444 (T2)"
echo "=========================================================="
apache2ctl -S
echo "--- Petición sin Host válido a Nginx (:80) ---"
curl -sI -H "Host: x.asir.lan" http://127.0.0.1/ || echo "Conexión cerrada (HTTP 444)"
echo "--- Selección de location (T2.7) ---"
for p in /loc-test/ /loc-test/docs/ /loc-test/docs/guia.html /loc-test/docs/guia.pdf /loc-test/docs/logo.PNG /loc-test/static/logo.png /loc-test/img/logo.png; do
    RES=$(curl -sk --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}${p}" | tr -d '\n')
    echo "  $p -> $RES"
done

echo ""
echo "=========================================================="
echo " 3. MAPEOS URL Y CABECERAS DE SEGURIDAD (T2)"
echo "=========================================================="
echo "--- /docs/ ---"
curl -sk --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/docs/"
echo "--- /viejo (301) ---"
curl -skI --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/viejo" | grep -iE "^HTTP|^Location"
echo "--- /articulo/42 (reescritura interna en Apache) ---"
curl -sI -H "Host: ${DOMAIN}" http://127.0.0.1:8080/articulo/42 | head -n 4
echo "--- rewrite last vs break en Nginx ---"
echo -n "/rw-last/prueba -> "; curl -sk --resolve "${DOMAIN}:443:127.0.0.1" -o /dev/null -w "%{http_code}\n" "https://${DOMAIN}/rw-last/prueba"
echo -n "/rw-break/prueba -> "; curl -sk --resolve "${DOMAIN}:443:127.0.0.1" -o /dev/null -w "%{http_code}\n" "https://${DOMAIN}/rw-break/prueba"
echo "--- Cabeceras HTTPS ---"
curl -skI --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" | grep -iE "^HTTP|Strict-Transport|X-Content-Type|X-Frame-Options|Referrer-Policy|Server"

echo ""
echo "=========================================================="
echo " 4. AUTENTICACIÓN Y CONTROL DE ACCESO (T3)"
echo "=========================================================="
echo "Apache web1 /privado sin auth:    $(curl -s -o /dev/null -w '%{http_code}' -H 'Host: web1.asir.lan' http://127.0.0.1:8080/privado/)"
echo "Apache web1 /privado con ana:     $(curl -s -o /dev/null -w '%{http_code}' -u ana:password123 -H 'Host: web1.asir.lan' http://127.0.0.1:8080/privado/)"
echo "Apache web1 /digest con luis:     $(curl -s -o /dev/null -w '%{http_code}' --digest -u luis:password123 -H 'Host: web1.asir.lan' http://127.0.0.1:8080/digest/)"
echo "Apache web1 /grupo con ana:       $(curl -s -o /dev/null -w '%{http_code}' -u ana:password123 -H 'Host: web1.asir.lan' http://127.0.0.1:8080/grupo/)"
echo "Apache web1 /grupo con luis:      $(curl -s -o /dev/null -w '%{http_code}' -u luis:password123 -H 'Host: web1.asir.lan' http://127.0.0.1:8080/grupo/)"
echo "Apache web1 /proyectos (.htaccess):$(curl -s -o /dev/null -w '%{http_code}' -u ana:password123 -H 'Host: web1.asir.lan' http://127.0.0.1:8080/proyectos/)"
echo "Nginx /admin/ sin auth:           $(curl -sk -o /dev/null -w '%{http_code}' --resolve ${DOMAIN}:443:127.0.0.1 https://${DOMAIN}/admin/)"
echo "Nginx /admin/ con ana:            $(curl -sk -o /dev/null -w '%{http_code}' -u ana:password123 --resolve ${DOMAIN}:443:127.0.0.1 https://${DOMAIN}/admin/)"

echo ""
echo "=========================================================="
echo " 5. TLS ENDURECIDO (T4)"
echo "=========================================================="
echo "--- Prueba TLS 1.1 (debe fallar) ---"
openssl s_client -connect 127.0.0.1:443 -servername "${DOMAIN}" -tls1_1 </dev/null 2>&1 | grep -iE "Protocol|alert|error|no protocols" | head -n 3 || true
echo "--- Prueba TLS 1.3 (debe funcionar) ---"
openssl s_client -connect 127.0.0.1:443 -servername "${DOMAIN}" -tls1_3 </dev/null 2>&1 | grep -iE "Protocol|Cipher|Verify return code" | head -n 4 || true
echo "--- CA propia 'KIKO CA' (SAN, verify y SNI en :8443 y :8444) ---"
openssl x509 -in /etc/ssl/kiko-ca/certs/web2.asir.lan.crt -noout -subject -issuer -dates -ext subjectAltName
openssl verify -CAfile /etc/ssl/kiko-ca/kiko-ca.crt /etc/ssl/kiko-ca/certs/web2.asir.lan.crt
echo -n "SNI web2.asir.lan (:8443) -> "
openssl s_client -connect 127.0.0.1:8443 -servername web2.asir.lan </dev/null 2>/dev/null | openssl x509 -noout -subject
echo -n "Nginx intranet.asir.lan (:8444) -> "
curl -s --resolve intranet.asir.lan:8444:127.0.0.1 https://intranet.asir.lan:8444/

echo ""
echo "=========================================================="
echo " 6. MONITORIZACIÓN, CHECK_WEB Y LOGS (T5 y T6)"
echo "=========================================================="
echo "--- /stub_status ---"
curl -sk --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/stub_status"
echo "--- /legado/ (proxy inverso directo a Apache) ---"
curl -skI --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/legado/" | head -n 4
echo "--- check_web.sh ---"
/usr/local/sbin/check_web.sh || true
echo "--- Limit_req anti-escaneo (/.env) ---"
for i in 1 2 3 4 5; do
    echo -n "Petición $i: "
    curl -sk -o /dev/null -w "%{http_code}\n" --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/.env"
done

echo ""
echo "=========================================================="
echo " 7. GENERACIÓN DE INFORME GOACCESS Y ANÁLISIS DE LOGS (T6)"
echo "=========================================================="
if [[ -s /var/log/nginx/access_tiempos.log ]]; then
    goaccess /var/log/nginx/access_tiempos.log --log-format=COMBINED -o /var/www/stats/index.html 2>/dev/null || true
    echo "GoAccess generado: $(ls -lh /var/www/stats/index.html)"
    echo "Top 5 IPs en access_tiempos.log:"
    awk '{print $1}' /var/log/nginx/access_tiempos.log | sort | uniq -c | sort -rn | head -n 5
    echo "Distribución de códigos HTTP:"
    awk '{print $9}' /var/log/nginx/access_tiempos.log | sort | uniq -c | sort -rn
else
    echo "Aún no hay suficientes líneas en /var/log/nginx/access_tiempos.log"
fi
