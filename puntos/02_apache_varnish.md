# 2. Apache y Varnish (configuración manual)

## 2.1 Mover Apache a `127.0.0.1:8080` y endurecer cabeceras

Para evitar que un atacante se salte Nginx y Varnish atacando directamente a Apache, se restringe su escucha a `localhost` (`127.0.0.1:8080`).

1. **Editar `/etc/apache2/ports.conf`** para escuchar solo en `127.0.0.1:8080` (y comentar `Listen 443` si existía):
   ```apache
   Listen 127.0.0.1:8080
   # Listen 443
   ```

2. **Actualizar el VirtualHost** en `/etc/apache2/sites-available/000-default.conf`:
   ```apache
   <VirtualHost 127.0.0.1:8080>
       ...
   </VirtualHost>
   ```
   *(Si existían sitios SSL previos en Apache como `default-ssl.conf` o reglas `RewriteRule ^ https://...` añadidas por Certbot, deben desactivarse para evitar conflictos de puerto y bucles de redirección):*
   ```bash
   sudo a2dissite default-ssl
   ```

3. **Recuperar la IP real del cliente y detectar HTTPS (`mod_remoteip`):**
   ```bash
   sudo a2enmod remoteip headers setenvif
   ```
   Crear `/etc/apache2/conf-available/remoteip.conf`:
   ```apache
   RemoteIPHeader X-Forwarded-For
   RemoteIPTrustedProxy 127.0.0.1
   SetEnvIf X-Forwarded-Proto "https" HTTPS=on
   ```
   Activar la configuración:
   ```bash
   sudo a2enconf remoteip
   ```

4. **Endurecimiento en `/etc/apache2/conf-available/security.conf`:**
   ```apache
   ServerTokens Prod
   ServerSignature Off
   TraceEnable Off
   ```

5. **Validar sintaxis y reiniciar Apache** (liberando el puerto `80` y `443`):
   ```bash
   sudo apache2ctl configtest
   sudo systemctl restart apache2
   ```

## 2.3 Módulos, sitios virtuales, mapeos de URL y control de acceso (T2 y T3)

Para cubrir los requisitos del RA3 en esta misma VM, `setup-securizacion.sh` habilita los módulos `remoteip`, `headers`, `setenvif`, `rewrite`, `userdir`, `status`, `auth_digest` y `authz_groupfile`, desactiva `autoindex` y configura:

- **Sitios virtuales en Apache (`apache2ctl -S`):**
  - `127.0.0.1:8080`: `kikomola.ddns.net` (principal), `web1.asir.lan` y `web2.asir.lan` (por nombre, con `Options -Indexes` y logs propios).
  - `127.0.0.1:8082`: `interno.asir.lan` (panel interno por puerto restringido a `127.0.0.1` y `192.168.10.0/24`).
- **Mapeos y cabeceras:** `Alias /docs /srv/documentacion`, redirección `301` de `/viejo` a `/nuevo.html`, reescritura interna `^/articulo/([0-9]+)$` a `/articulo.html?id=$1` y `/server-status` restringido a LAN.
- **Control de acceso en `web1.asir.lan`:** `/privado` (Basic con bcrypt), `/digest` (Digest), `/lan` (IP), `/mixto` (`<RequireAll>` IP + usuario), `/grupo` (`AuthGroupFile` para `profes`) y `/proyectos` protegido mediante `.htaccess` (`AllowOverride AuthConfig`).

### Evidencia verificada en la VM
```text
Server version: Apache/2.4.71 (Debian)
Server MPM:     event
127.0.0.1:8082         interno.asir.lan (/etc/apache2/sites-enabled/interno-8082.conf:1)
127.0.0.1:8080         is a NameVirtualHost
         default server kikomola.ddns.net (/etc/apache2/sites-enabled/000-default.conf:1)
         port 8080 namevhost kikomola.ddns.net (/etc/apache2/sites-enabled/000-default.conf:1)
         port 8080 namevhost web1.asir.lan (/etc/apache2/sites-enabled/web1.conf:1)
         port 8080 namevhost web2.asir.lan (/etc/apache2/sites-enabled/web2.conf:1)
Apache web1 /privado sin auth:    401
Apache web1 /privado con ana:     200
Apache web1 /digest con luis:     200
Apache web1 /grupo con ana:       200
Apache web1 /grupo con luis:      401
Apache web1 /proyectos (.htaccess):200
```

![Autenticación, TLS 1.3 y monitorización](../img/term_02_auth_tls_mon.png)

## 2.4 Detalles técnicos verificados (T2 y T3)

- **Validación previa al `reload`:** ejecutar `apache2ctl -t` y `nginx -t` antes de recargar evita aplicar configuraciones con errores de sintaxis que impedirían arrancar nuevos *workers* o dejarían el servicio caído.
- **Nginx `rewrite ... last` vs `rewrite ... break`:**
  - `last` detiene el bloque actual y **vuelve a evaluar** los bloques `location` con la nueva URI (`/rw-last/prueba` → `/rw-destino/prueba` → **`200`**).
  - `break` detiene las reescrituras y **no reevalúa** otros `location`, buscando el destino en el bloque actual (`/rw-break/prueba` → **`404`**).
- **Herencia de `add_header` en Nginx:** si se añade una directiva `add_header` dentro de un `location`, **anula todos los `add_header` heredados del bloque `server`**. Por eso las cabeceras de seguridad globales deben mantenerse en `server` (o repetirse si un `location` define las suyas propias).
- **Digest y *realm* distinto:** si `AuthName` no coincide con el *realm* usado al crear `.htdigest` (`ZonaDigest`), el hash MD5 calculado por el navegador no coincide con el almacenado y Apache rechaza el acceso con `401`.
- **`.htaccess` y rendimiento:** con `AllowOverride None` Apache ignora `.htaccess` (no pide contraseña en `/proyectos/`); con `AllowOverride AuthConfig` sí lo aplica, pero obliga a buscar y leer `.htaccess` en cada directorio de la ruta en cada petición.
- **Seguridad de Basic Auth sobre HTTP:** las credenciales viajan codificadas en Base64 (`echo "<token>" | base64 -d`), no cifradas, por lo que pueden leerse en claro si no se protege con HTTPS (como se hace en Nginx `:443`).

| Modo Nginx (`/admin/`) | Origen permitido (`127.0.0.1`) | Credenciales válidas (`kiko`/`ana`) | Resultado |
| --- | --- | --- | --- |
| `satisfy all` | Sí | No | `401 Unauthorized` |
| `satisfy all` | Sí | Sí | `200 OK` |
| `satisfy all` | No (Internet) | Sí | `403 Forbidden` |
| `satisfy any` | Sí | No | `200 OK` |

## 2.2 Instalar y configurar Varnish en `127.0.0.1:6081`

1. **Instalar Varnish:**
   ```bash
   sudo apt update && sudo apt install -y varnish
   ```

2. **Configurar el puerto de escucha** mediante un *drop-in* de `systemd`:
   ```bash
   sudo systemctl edit varnish
   ```
   Añadir:
   ```ini
   [Service]
   ExecStart=
   ExecStart=/usr/sbin/varnishd -j unix,user=vcache -F -a 127.0.0.1:6081 -T localhost:6082 -f /etc/varnish/default.vcl -S /etc/varnish/secret -s malloc,256m
   ```

3. **Configurar `/etc/varnish/default.vcl`:**
   ```vcl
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

       if (req.url ~ "^/(admin|wp-admin|login)" || req.http.Authorization) {
           return (pass);
       }
   }

   sub vcl_deliver {
       unset resp.http.X-Powered-By;
       unset resp.http.Server;
       unset resp.http.Via;
       unset resp.http.X-Varnish;
   }
   ```

4. **Recargar y arrancar Varnish:**
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now varnish
   ```
