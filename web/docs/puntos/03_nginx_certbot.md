# 3. HTTPS con Nginx y Certbot (configuración manual)

Dado que Varnish (versión gratuita) no termina conexiones TLS/HTTPS directamente, se coloca **Nginx** delante como terminador SSL.

## 3.1 Instalación y VirtualHost base

1. **Instalar Nginx y Certbot:**
   ```bash
   sudo apt install -y nginx certbot python3-certbot-nginx
   ```

2. **Eliminar el sitio por defecto y crear `/etc/nginx/sites-available/kikomola.ddns.net`:**
   ```bash
   sudo rm -f /etc/nginx/sites-enabled/default
   ```
   ```nginx
   server {
       listen 80;
       listen [::]:80;
       server_name kikomola.ddns.net;

       server_tokens off;

       location / {
           proxy_pass http://127.0.0.1:6081;
           proxy_set_header Host $host;
           proxy_set_header X-Real-IP $remote_addr;
           proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
           proxy_set_header X-Forwarded-Proto $scheme;
       }
   }
   ```

3. **Habilitar el sitio y recargar Nginx:**
   ```bash
   sudo ln -sf /etc/nginx/sites-available/kikomola.ddns.net /etc/nginx/sites-enabled/kikomola.ddns.net
   sudo nginx -t
   sudo systemctl enable --now nginx
   ```

## 3.2 Emisión del certificado SSL con Certbot

> [!IMPORTANT]
> Antes de ejecutar Certbot, si `nftables` ya está bloqueando países fuera de España y Perú en el puerto `80`, los servidores de validación de Let's Encrypt no podrán conectarse. Es necesario abrir temporalmente el puerto `80` durante la emisión y renovación.

```bash
sudo certbot --nginx -d kikomola.ddns.net --non-interactive --agree-tos --register-unsafely-without-email --redirect
```

La opción `--redirect` configura automáticamente en Nginx la redirección permanente `HTTP (:80) -> HTTPS (:443)`.

## 3.3 Hooks de renovación automática con `nftables`

Para que las renovaciones automáticas de Certbot funcionen aunque `nftables` esté activo, se crean dos scripts en `/etc/letsencrypt/renewal-hooks/`:

- **Pre-hook (`/etc/letsencrypt/renewal-hooks/pre/01-open-port80.sh`):** abre temporalmente el puerto `80` al inicio de la tabla `input`.
  ```bash
  #!/usr/bin/env bash
  if nft list chain inet filter input >/dev/null 2>&1; then
      nft insert rule inet filter input tcp dport 80 accept comment \"certbot-renew\"
  fi
  ```

- **Post-hook (`/etc/letsencrypt/renewal-hooks/post/01-close-port80.sh`):** elimina la regla temporal al terminar.
  ```bash
  #!/usr/bin/env bash
  HANDLES=$(nft -a list chain inet filter input 2>/dev/null | awk '/certbot-renew/ {print $NF}')
  for h in $HANDLES; do
      nft delete rule inet filter input handle "$h" || true
  done
  ```

Dar permisos de ejecución:
```bash
sudo chmod +x /etc/letsencrypt/renewal-hooks/pre/01-open-port80.sh /etc/letsencrypt/renewal-hooks/post/01-close-port80.sh
```

## 3.4 Endurecimiento TLS, mapeos, proxy `/legado/` y GoAccess (T2, T4, T5 y T6)

Sobre el certificado ya emitido por Certbot (sin volver a solicitarlo ni modificar `nftables`), Nginx (`nginx/1.26.3`) aplica:
- **`default_server` con `return 444` (`:80`) y `ssl_reject_handshake on` (`:443`)** para rechazar peticiones sin `Host` válido.
- **Política TLS y cabeceras:** `TLSv1.2`/`TLSv1.3`, `ssl_session_tickets off`, `Strict-Transport-Security`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN` y `Referrer-Policy`.
- **Rutas y seguridad:** `/docs/`, `/viejo` (`301` → `/nuevo.html`), `/loc-test/` (selección de `location`), `/admin/` (`satisfy all` con IP + `auth_basic`), `/legado/` (`proxy_pass` directo a Apache `127.0.0.1:8080`), `/stub_status` (restringido a LAN/localhost), `/stats/` (informe **GoAccess** protegido con Basic) y `limit_req` anti-escaneo para `/.env` y `/wp-login.php`.

### Evidencia verificada en la VM
```text
HTTP/2 200
server: nginx
strict-transport-security: max-age=31536000; includeSubDomains
x-content-type-options: nosniff
x-frame-options: SAMEORIGIN
referrer-policy: strict-origin-when-cross-origin

TLS 1.1: error:0A0000BF:SSL routines:tls_setup_handshake:no protocols available
TLS 1.3: New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384 | Verify return code: 0 (ok)
Nginx /admin/ sin auth: 401 | con ana: 200
```

![Puertos y balanceo Nginx](../img/term_01_puertos_y_balanceo.png)

## 3.5 CA propia «KIKO CA» y certificados locales con SAN (T4)

Además del certificado público de **Certbot** para `kikomola.ddns.net`, se ha desplegado una Autoridad Certificadora propia llamada **«KIKO CA»** en `/etc/ssl/kiko-ca/` para los dominios internos (`web1.asir.lan`, `web2.asir.lan`, `intranet.asir.lan` y `www.asir.lan`):

- **CA raíz (`KIKO CA`):** clave RSA 4096 protegida con `chmod 600` y validez de 10 años, instalada en el almacén de confianza del sistema (`/usr/local/share/ca-certificates/kiko-ca.crt`).
- **Certificados de servidor:** generados mediante CSR, con extensión **SAN** (`DNS:<host>,IP:127.0.0.1`), `extendedKeyUsage = serverAuth` y validez de **397 días**.
- **SNI en Apache (`127.0.0.1:8443`) y Nginx (`127.0.0.1:8444`):**
  ```text
  subject=C=ES, ST=Madrid, O=ASIR, CN=web2.asir.lan
  issuer=C=ES, ST=Madrid, O=ASIR, CN=KIKO CA
  X509v3 Subject Alternative Name:
      DNS:web2.asir.lan, IP Address:127.0.0.1
  /etc/ssl/kiko-ca/certs/web2.asir.lan.crt: OK
  SNI web2.asir.lan (:8443) -> subject=C=ES, ST=Madrid, O=ASIR, CN=web2.asir.lan
  Nginx intranet.asir.lan (:8444) -> Intranet ASIR con KIKO CA
  ```
- **Justificación TLS (CCN-CERT BP/07 y Mozilla *Intermediate*):** solo se permiten `TLSv1.2` y `TLSv1.3` (descartando TLS 1.0/1.1 vulnerables), se desactivan `ssl_session_tickets` para preservar *Forward Secrecy*, y se añade `HSTS` (`max-age=31536000; includeSubDomains`) para evitar ataques *SSL-stripping*.
