# 10. Despliegue de servidor OpenVPN en AWS (Easy-RSA + Let's Encrypt)

Esta sección recoge la arquitectura y despliegue completo de un **servidor OpenVPN en Debian 13 (AWS EC2)** combinando:

- **Certificados públicos X.509 (Let's Encrypt)** para autenticar el servidor.
- **PKI privada (Easy-RSA)** para emitir, firmar y revocar certificados de clientes (**mTLS**).
- **NAT / Masquerading con `iptables`** y generación de perfiles `.ovpn` universales (Desktop + Android/iOS).

---

## 1. Requisitos previos y Firewall Cloud (AWS Security Group)

- Instancia **AWS EC2** con Debian 13 ("Trixie") e interfaz pública `ens5`.
- Dominio dinámico apuntando a la IP pública de la instancia (en tu entorno AWS: `kikomola.ddns.net`).
- Par de claves SSH `.pem` (`chmod 400 clave-aws.pem`).

Reglas de entrada (*Inbound*) en el **Security Group** de AWS:

| Servicio | Protocolo | Puerto | Origen | Descripción |
| :--- | :--- | :--- | :--- | :--- |
| SSH | TCP | `22` | Mi IP (recomendado) | Administración remota inicial |
| OpenVPN | UDP | `1194` | `0.0.0.0/0` | Conexiones VPN de los clientes |
| HTTP | TCP | `80` | `0.0.0.0/0` | Validación temporal ACME de Let's Encrypt |

---

## 2. Instalación de paquetes y PKI privada (Easy-RSA)

```bash
sudo apt update && sudo apt upgrade -y
sudo apt install -y openvpn easy-rsa certbot iptables-persistent
```

Inicializar la PKI, crear la CA raíz y generar parámetros Diffie-Hellman:

```bash
sudo mkdir -p /etc/openvpn/server/easy-rsa
sudo cp -r /usr/share/easy-rsa/* /etc/openvpn/server/easy-rsa/
cd /etc/openvpn/server/easy-rsa/

sudo ./easyrsa init-pki
sudo ./easyrsa build-ca          # CN recomendado: OpenVPN-ASIR-CA
sudo ./easyrsa gen-dh

sudo cp pki/ca.crt pki/dh.pem /etc/openvpn/server/
```

> **Nota sobre seguridad de claves:** `pki/private/ca.key` es la clave más crítica de toda la PKI (`chmod 400`, propietario `root:root`). Para revocar un cliente comprometido:
> ```bash
> cd /etc/openvpn/server/easy-rsa
> sudo ./easyrsa revoke <nombre_cliente>
> sudo ./easyrsa gen-crl
> sudo cp pki/crl.pem /etc/openvpn/server/
> ```
> Y añadir `crl-verify crl.pem` en `/etc/openvpn/server/server.conf`.

---

## 3. Certificado del servidor con Let's Encrypt

Con el puerto `80/TCP` abierto temporalmente en el Security Group:

```bash
sudo certbot certonly --standalone -d kikomola.ddns.net
```

Crear enlaces simbólicos en `/etc/openvpn/server/` para que la renovación automática sea transparente:

```bash
LE_PATH="/etc/letsencrypt/live/kikomola.ddns.net"
OPENVPN_DIR="/etc/openvpn/server"
sudo ln -s "$LE_PATH/privkey.pem" "$OPENVPN_DIR/server-le.key"
sudo ln -s "$LE_PATH/fullchain.pem" "$OPENVPN_DIR/server-le.crt"
```

Renovación automática en `sudo crontab -e` (se recomienda `restart` en lugar de `reload` para que OpenVPN relea los enlaces de Let's Encrypt como `root` antes de bajar a `nobody`):

```cron
0 */12 * * * /usr/bin/certbot renew --quiet --deploy-hook "systemctl restart openvpn-server@server"
```

---

## 4. Configuración del servidor, IP Forwarding y Firewall (`nftables` / `iptables`)

Utiliza la plantilla comentada [`config/openvpn/server-aws.conf.example`](../config/openvpn/server-aws.conf.example) como base para `/etc/openvpn/server/server.conf` (subred `10.8.0.0/24`, puerto `1194/UDP`, `dev tun`, `topology subnet`, `push "redirect-gateway def1 bypass-dhcp"`, `push "dhcp-option DNS 8.8.8.8"`).

### 4.1 Habilitar IP Forwarding (Debian 13)

En Debian 13 es preferible usar `/etc/sysctl.d/` en lugar de depender de `/etc/sysctl.conf`:

```bash
echo "net.ipv4.ip_forward = 1" | sudo tee /etc/sysctl.d/99-openvpn.conf
sudo sysctl --system
```

### 4.2 Detectar la interfaz de red pública en AWS

En instancias AWS EC2 modernas (Nitro) la interfaz suele ser `ens5` (no `eth0`). Detéctala dinámicamente:

```bash
IFACE=$(ip route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -n 1)
echo "Interfaz detectada: $IFACE"
```

### 4.3 Opción A (Recomendada en Debian 13): `nftables` + NAT

Si ya utilizas `nftables` en `/etc/nftables.conf` (como en el despliegue `aws-apache-varnish-nftables`), **no instales `iptables-persistent`** para evitar conflictos de reglas; añade la entrada `1194/udp`, el `forward` para `tun0` y la tabla `nat`:

```nft
# Dentro de table inet filter -> chain input:
udp dport 1194 accept

# Dentro de table inet filter -> chain forward (si tiene policy drop):
iifname "tun0" accept
oifname "tun0" ct state related,established accept

# Tabla NAT para salida a Internet (sustituye "ens5" por tu $IFACE):
table ip nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        ip saddr 10.8.0.0/24 oifname "ens5" masquerade
    }
}
```

Validar y aplicar sin cortar la sesión:

```bash
sudo nft -c -f /etc/nftables.conf && sudo nft -f /etc/nftables.conf
```

### 4.4 Opción B: `iptables` + NAT (`MASQUERADE`)

Si no usas `/etc/nftables.conf` directamente:

```bash
sudo iptables -A INPUT -p udp --dport 1194 -j ACCEPT
sudo iptables -A FORWARD -i tun0 -j ACCEPT
sudo iptables -A FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
sudo iptables -t nat -A POSTROUTING -s 10.8.0.0/24 -o "$IFACE" -j MASQUERADE
sudo netfilter-persistent save
```

Iniciar y habilitar el servicio:

```bash
sudo systemctl enable --now openvpn-server@server
sudo systemctl status openvpn-server@server
```

---

## 5. Adaptación `.ovpn` para móviles (Android/iOS) y `tls-auth` vs `tls-crypt`

Las apps móviles (**OpenVPN Connect**, basadas en **OpenVPN 3**) se ejecutan en *sandbox* y no pueden leer archivos externos (`ca ca.crt`, `tls-auth ta.key 1`). Para generar un `.ovpn` universal compatible con Windows, Linux, macOS, Android e iOS:

1. Embeber `<ca>`, `<cert>` y `<key>` dentro del propio `.ovpn`.
2. Embeber la clave estática HMAC dentro de `<tls-auth>...</tls-auth>` acompañada de `key-direction 1` como directiva separada (en el servidor: `tls-auth ta.key 0`).
3. **Alternativa moderna (`OpenVPN 2.4+`):** `tls-crypt tc.key` cifra además los metadatos del handshake TLS (mayor resistencia a análisis de tráfico) y funciona en móviles sin necesitar `key-direction`.

El script [`scripts/gen_client_universal.sh`](../scripts/gen_client_universal.sh) automatiza la emisión del certificado con Easy-RSA y la generación del `.ovpn` universal.

---

## 6. Dispositivos virtuales `dev tun` vs `dev tap` y flujo de paquetes

| Característica | `TUN` (Capa 3 - Red) | `TAP` (Capa 2 - Enlace) |
| :--- | :--- | :--- |
| Transporta | Paquetes IP | Tramas Ethernet (con MAC y ARP) |
| Broadcast / Bridging | No | Sí |
| Overhead / Rendimiento | Menor overhead (~14 B menos), más rápido | Mayor overhead |
| Uso recomendado | VPN de acceso remoto y enrutamiento | Extender LAN / protocolos no-IP |

**Flujo completo de un paquete saliente:**
`Aplicación` → `tun0 (10.8.0.6)` → `OpenVPN cifra y encapsula en UDP:1194` → `ens5`/`eth0` → `Internet` → `Servidor AWS verifica HMAC (tls-auth) y descifra` → `NAT/MASQUERADE (10.8.0.6 → IP pública EIP)` → `Destino final`.

---

## 7. Verificación y diagnóstico rápido en servidor

```bash
ip addr show tun0                                   # Verificar interfaz virtual del servidor
cat /proc/sys/net/ipv4/ip_forward                   # Debe devolver 1
sudo nft list table ip nat                            # Comprobar regla masquerade (si usas nftables)
sudo iptables -t nat -L POSTROUTING -n -v           # Comprobar regla MASQUERADE (si usas iptables)
sudo journalctl -u openvpn-server@server -f         # Logs del servicio en tiempo real
sudo tail -f /var/log/openvpn/openvpn-status.log    # Clientes conectados
sudo tcpdump -i ens5 -n udp port 1194               # Tráfico encapsulado externo (o eth0)
```

![Verificación OpenVPN en AWS](../img/term_04_openvpn_aws.png)