# Francisco López Pizano

## Securización de Apache en AWS (Nginx + Varnish + Certbot + nftables + Fail2ban)

### Prerrequisitos

Antes de ejecutar los scripts de despliegue, la máquina debe cumplir:
- **Sistema operativo:** Debian 13 (Trixie) o Ubuntu 22.04/24.04 con acceso `root` / `sudo`.
- **Instancia AWS EC2 y Security Group:**
  - `22/TCP` (SSH) restringido a **My IP**.
  - `80/TCP` (HTTP) y `443/TCP` (HTTPS) abiertos a `0.0.0.0/0`.
- **DNS dinámico:** dominio `kikomola.ddns.net` apuntando a la IP pública actual de la instancia EC2.
- **Paquetes requeridos** (instalados automáticamente por `setup-securizacion.sh`): `apache2`, `nginx`, `varnish`, `nftables`, `certbot`, `python3-certbot-nginx`, `apache2-utils`, `fail2ban`, `goaccess`, `testssl.sh`, `gnuplot`, `curl`.
- **Puertos internos:** `80/443` (Nginx), `6081` (Varnish), `8080`, `8082` (Apache) y `8083` (Nginx réplica).

### Estructura del repositorio

```text
aws/
├── README.md                  # Índice general y prerrequisitos
├── config/                    # Ficheros reales de configuración del servidor
│   ├── apache2/               # ports.conf, conf-available/, sites-available/
│   ├── nginx/                 # conf.d/ (balanceo y tiempos), sites-available/
│   ├── varnish/               # default.vcl, systemd-override.conf
│   ├── fail2ban/              # filter.d/, action.d/, jail.d/ (ban 2m / 10 accesos)
│   └── cron.d/                # check-web, goaccess-stats
├── puntos/                    # Documentación por apartados (01 a 07)
├── img/                       # Gráficas de rendimiento (grafica_ab.png)
├── scripts/                   # setup-securizacion.sh, verificar-todo.sh, check_web.sh, restaurar-copias.sh
└── web/                       # Contenido web desplegado en el servidor
    ├── apache/                # index.html (Backend 1: Apache + Varnish)
    ├── nginx-replica/         # index.html (Backend 2: Nginx :8083)
    └── docs/                  # Portal web /docs/ (HTML + copias .md para el visor)
```

### Índice de contenido

1. [Introducción y arquitectura](puntos/01_introduccion.md)
2. [Apache y Varnish (configuración manual)](puntos/02_apache_varnish.md)
3. [HTTPS con Nginx y Certbot (configuración manual)](puntos/03_nginx_certbot.md)
4. [Firewall con nftables: GeoIP y anti-DDoS temporal](puntos/04_nftables_geoip.md)
5. [Pruebas de carga, DDoS y gráficas con Gnuplot](puntos/05_pruebas_ddos.md)
6. [Automatización y restauración (scripts)](puntos/06_automatizacion.md)
7. [Guía de pruebas y comprobación del funcionamiento](puntos/07_funcionamiento.md)
8. [Anatomía de HTTP (T1)](puntos/08_anatomia_http.md)
9. [Suricata IDS y alertas por Telegram](puntos/09_suricata_telegram.md)

### Gráfica de rendimiento

![Gráfica de rendimiento con Gnuplot](img/grafica_ab.png)

### Capturas de funcionamiento y verificación

#### Balanceo de carga en navegador (`https://kikomola.ddns.net/`)
![Backend 1 Apache + Varnish](img/web_01_backend_apache.jpg)
![Backend 2 Réplica Nginx](img/web_02_backend_nginx.jpg)

#### Pruebas en terminal SSH
![Puertos y balanceo Nginx](img/term_01_puertos_y_balanceo.png)
![Autenticación, TLS 1.3 y monitorización](img/term_02_auth_tls_mon.png)
![Fail2ban y check_web.sh](img/term_03_fail2ban_checkweb.png)

### Esquema de infraestructura y servicios

**Leyenda:** 🟣 Importante · 🔵 Aislamiento local/interno · 🟠 Aislamiento público/DMZ

```text
Securización Apache en AWS (EC2)
└── 🟣 Perímetro TLS y Seguridad (Nginx + nftables + Fail2ban + Suricata)
    ├── 🟠 Nginx (:80/:443) + Certbot (TLS 1.3)        -> Proxy inverso y balanceo round-robin
    ├── nftables (GeoIP + anti-DDoS) + Fail2ban        -> Bloqueo por país y exceso de peticiones
    ├── Suricata IDS + Telegram                        -> Detección ligera y alertas en tiempo real
    │
    ├── 🔵 Backend 1: Varnish (:6081) -> Apache (:8080/:8082/:8443)
    │   └── KIKO CA + Basic/Digest/IP/.htaccess        -> Caché HTTP y autenticación por zonas
    └── 🔵 Backend 2: Nginx réplica (:8083)            -> Segundo nodo del balanceo de carga
```

### Uso rápido

```bash
# 1. Clonar el repositorio
git clone https://github.com/Kiko-flp/aws-apache-varnish-nftables.git
cd aws-apache-varnish-nftables

# 2. Desplegar y verificar el entorno
sudo ./scripts/setup-securizacion.sh
sudo ./scripts/verificar-todo.sh
```

### Licencia

Este proyecto se distribuye bajo la licencia **GNU General Public License v3.0 (GPL-3.0)**. Consulta el archivo [LICENSE](LICENSE) para más detalles.
