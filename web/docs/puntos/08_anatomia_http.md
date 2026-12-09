# 8. Anatomía de HTTP (T1)

## 8.1 Pruebas con `curl` sobre Apache (`127.0.0.1:8080`)

1. **Petición GET y cabeceras (`curl -I http://127.0.0.1:8080/`):**
   ```text
   HTTP/1.1 200 OK
   Date: Wed, 09 Dec 2026 07:44:15 GMT
   Server: Apache
   ```
   *Interpretación:* El servidor responde `200 OK` ocultando versión y sistema operativo gracias a `ServerTokens Prod`.

2. **Recurso inexistente (`curl -sI http://127.0.0.1:8080/noexiste`):**
   ```text
   HTTP/1.1 404 Not Found
   ```
   *Interpretación:* Apache indica que la ruta solicitada no existe en el `DocumentRoot`.

3. **Cabecera `Host` desconocida (`curl -sI -H "Host: otro.asir.lan" http://127.0.0.1:8080/`):**
   ```text
   HTTP/1.1 200 OK
   Server: Apache
   ```
   *Interpretación:* Al no coincidir `otro.asir.lan` con ningún `ServerName`, Apache sirve el primer VirtualHost definido por defecto (`000-default.conf`).

4. **Petición condicional (`curl -sI http://127.0.0.1:8080/ -H "If-Modified-Since: Wed, 09 Dec 2026 07:00:00 GMT"`):**
   *Interpretación:* Si el recurso es anterior a la fecha indicada, responde `304 Not Modified` sin cuerpo, ahorrando ancho de banda; si se modificó después, devuelve `200 OK` con el recurso actualizado.

5. **Métodos permitidos (`curl -X OPTIONS -i -s http://127.0.0.1:8080/`):**
   ```text
   HTTP/1.1 200 OK
   Allow: OPTIONS,HEAD,GET,POST
   ```
   *Interpretación:* Lista los métodos HTTP habilitados; `TRACE` queda deshabilitado por `TraceEnable Off`.

## 8.2 Captura de tráfico (`tcpdump -w` / Wireshark)

Al capturar una carga completa con `sudo tcpdump -i lo -w http_lo.pcap port 8080` y analizarla en Wireshark se observan cuatro fases:
1. **Handshake TCP:** intercambio inicial `SYN` → `SYN-ACK` → `ACK` para abrir la conexión.
2. **Petición HTTP:** paquete con método `GET / HTTP/1.1`, cabecera `Host` y `Connection: keep-alive`.
3. **Respuesta HTTP:** estado `200 OK`, cabeceras y cuerpo HTML.
4. **Keep-Alive:** las siguientes peticiones sobre el mismo flujo reutilizan el socket TCP abierto sin repetir el *handshake*.

## 8.3 Respuestas razonadas

- **Cabecera `Host` y hosting virtual:** la cabecera `Host` indica al servidor qué dominio solicita el cliente, permitiendo alojar múltiples sitios web compartiendo la misma dirección IP y puerto.
- **`304 Not Modified` y `If-Modified-Since`:** evita reenviar el cuerpo completo de ficheros que no han cambiado en el servidor, ahorrando tráfico de red y tiempo de transferencia.
- **Diferencias de códigos HTTP:**
  - `401 Unauthorized` vs `403 Forbidden`: `401` solicita autenticación válida (`WWW-Authenticate`); `403` deniega el acceso por permisos o IP aunque exista o no autenticación.
  - `502 Bad Gateway` vs `504 Gateway Timeout`: `502` indica respuesta inválida o caída del backend; `504` indica que el backend tardó demasiado en responder.
  - `301 Moved Permanently` vs `302 Found`: `301` es redirección permanente (cacheable por navegadores/buscadores); `302` es temporal.
- **SNI en HTTPS y HTTP/3:** **SNI** (*Server Name Indication*) envía el nombre del dominio en claro durante el *ClientHello* de TLS para que el servidor elija el certificado correcto antes de descifrar HTTP. **HTTP/3** usa **QUIC sobre UDP**, resolviendo el bloqueo de cabecera de línea (*Head-of-Line blocking*) a nivel TCP que sufría HTTP/2 cuando se perdía un paquete.

| Característica | Apache2 (`MPM event`) | Nginx |
| --- | --- | --- |
| **Modelo de procesos** | Híbrido procesos/hilos por conexión o worker | Asíncrono orientado a eventos (pocos workers) |
| **`.htaccess`** | Soportado (`AllowOverride`) | No soportado (toda la config en bloque `server`) |
| **Contenido dinámico** | Módulos integrados (`mod_php`) o FPM | Siempre delegado a FastCGI/FPM o proxy |
| **Uso típico** | Hosting compartido, reglas por directorio | Proxy inverso, balanceo, TLS y estáticos |
