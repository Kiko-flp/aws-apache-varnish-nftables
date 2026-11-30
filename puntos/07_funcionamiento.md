# 7. Guía de pruebas y comprobación del funcionamiento

Esta guía recoge cómo verificar cada apartado desplegado en la VM de AWS (`ec2-54-173-244-202.compute-1.amazonaws.com` / `kikomola.ddns.net`), tanto de forma automática como manual.

---

## 7.1 Ejecución automática completa (dentro de la VM)

Conéctate por SSH y ejecuta el script de verificación integral:

```bash
ssh -i "Kikomolakey.pem" admin@ec2-54-173-244-202.compute-1.amazonaws.com
sudo ~/scripts_deploy/verificar-todo.sh
```

Este script comprueba versiones, módulos, `apache2ctl -S`, `default_server 444`, selección de `location`, mapeos URL, cabeceras HTTPS, autenticación Basic/Digest/grupo/`.htaccess`, TLS 1.1/1.3, `/stub_status`, `/legado/`, `check_web.sh`, generación de GoAccess y estadísticas de logs.

---

## 7.2 Pruebas desde tu equipo local (externas)

### 1. DNS, redirección HTTP→HTTPS y cabeceras de seguridad
```bash
# Verificar que el dominio resuelve a la IP pública de AWS (54.173.244.202)
dig kikomola.ddns.net +short

# Comprobar redirección 301 de HTTP a HTTPS
curl -I http://kikomola.ddns.net

# Comprobar HTTP/2 200, HSTS y cabeceras de seguridad (sin exponer Apache ni Varnish)
curl -I https://kikomola.ddns.net
```
*Resultado esperado:* `301 Moved Permanently` en HTTP y `HTTP/2 200` en HTTPS con `server: nginx`, `strict-transport-security`, `x-content-type-options: nosniff`, `x-frame-options: SAMEORIGIN` y `referrer-policy`.

### 2. Rechazo sin `Host` válido (`default_server 444`)
```bash
curl -I -H "Host: x.asir.lan" http://54.173.244.202/
```
*Resultado esperado:* Nginx cierra la conexión sin respuesta (`Empty reply from server`, código interno `444`).

### 3. Mapeos de URL, proxy `/legado/` y selección de `location`
```bash
# Alias /docs/
curl -s https://kikomola.ddns.net/docs/

# Redirección 301 /viejo -> /nuevo.html
curl -I https://kikomola.ddns.net/viejo

# Proxy inverso directo a Apache (/legado/)
curl -I https://kikomola.ddns.net/legado/

# Ejercicio de selección de location (/loc-test/)
for p in /loc-test/ /loc-test/docs/ /loc-test/docs/guia.html /loc-test/docs/guia.pdf /loc-test/docs/logo.PNG /loc-test/static/logo.png /loc-test/img/logo.png; do
    echo "$p -> $(curl -s https://kikomola.ddns.net${p})"
done
```
*Resultado esperado:* `A`, `F`, `B`, `E`, `D`, `C`, `D` respectivamente.

### 4. Endurecimiento TLS (1.1 rechazado, 1.3 activo)
```bash
# Debe fallar (TLS 1.1 desactivado)
openssl s_client -connect kikomola.ddns.net:443 -servername kikomola.ddns.net -tls1_1 </dev/null

# Debe conectar con TLS 1.3 y Verify return code: 0 (ok)
openssl s_client -connect kikomola.ddns.net:443 -servername kikomola.ddns.net -tls1_3 </dev/null
```

### 5. Informe GoAccess en el navegador
Abre en tu navegador:
- `https://kikomola.ddns.net/stats/`
- **Usuario:** `ana` | **Contraseña:** `password123`

*(Nota: la ruta `/admin/` de Nginx está restringida por IP a `127.0.0.1` y `192.168.10.0/24`, por lo que desde Internet devolverá `403 Forbidden` y se prueba desde dentro de la VM).*

---

## 7.3 Pruebas internas (dentro de la VM por SSH)

### 1. Autenticación y control de acceso en Apache (`web1.asir.lan`) y Nginx (`/admin/`)
```bash
# Apache Basic (/privado)
curl -i -H "Host: web1.asir.lan" http://127.0.0.1:8080/privado/
curl -i -u ana:password123 -H "Host: web1.asir.lan" http://127.0.0.1:8080/privado/

# Apache Digest (/digest)
curl -i --digest -u luis:password123 -H "Host: web1.asir.lan" http://127.0.0.1:8080/digest/

# Apache Grupo (/grupo: ana permitido, luis denegado)
curl -i -u ana:password123 -H "Host: web1.asir.lan" http://127.0.0.1:8080/grupo/
curl -i -u luis:password123 -H "Host: web1.asir.lan" http://127.0.0.1:8080/grupo/

# Apache .htaccess (/proyectos)
curl -i -u ana:password123 -H "Host: web1.asir.lan" http://127.0.0.1:8080/proyectos/

# Nginx /admin/ (IP local + Basic)
curl -ik --resolve kikomola.ddns.net:443:127.0.0.1 https://kikomola.ddns.net/admin/
curl -ik -u ana:password123 --resolve kikomola.ddns.net:443:127.0.0.1 https://kikomola.ddns.net/admin/
```

### 2. Monitorización (`stub_status`, `server-status` y `check_web.sh`)
```bash
curl -sk --resolve kikomola.ddns.net:443:127.0.0.1 https://kikomola.ddns.net/stub_status
curl -s http://127.0.0.1:8080/server-status?auto
sudo /usr/local/sbin/check_web.sh
cat /var/log/check_web.log
```

### 3. Análisis de logs y auditoría TLS (`testssl.sh`)
```bash
# Top 10 IPs y códigos HTTP en Nginx
awk '{print $1}' /var/log/nginx/access_tiempos.log | sort | uniq -c | sort -rn | head -n 10
awk '{print $9}' /var/log/nginx/access_tiempos.log | sort | uniq -c | sort -rn

# Auditoría TLS completa en local
testssl.sh --quiet https://127.0.0.1
```

---

## 7.4 Prueba de carga / anti-DDoS (`ab` y `nftables`)

Desde tu equipo local (situado en España o Perú):
```bash
ab -n 5000 -c 100 https://kikomola.ddns.net/
```
En la VM, comprueba cómo `nftables` bloquea temporalmente la IP durante `2m`:
```bash
sudo nft list set inet filter banned_ips_v4
# Si necesitas desbloquearte al instante tras la prueba:
sudo nft flush set inet filter banned_ips_v4
```
