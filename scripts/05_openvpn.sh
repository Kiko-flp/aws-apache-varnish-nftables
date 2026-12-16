#!/usr/bin/env bash
# ==============================================================================
# Módulo 5: Servidor OpenVPN en AWS (Easy-RSA + Let's Encrypt + nftables NAT)
# ==============================================================================

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Ejecutar con sudo o como root." >&2
    exit 1
fi

DOMAIN="${DOMAIN:-kikomola.ddns.net}"
CLIENT_NAME="${CLIENT_NAME:-kiko}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=== [Módulo 5] Instalando OpenVPN y Easy-RSA ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq openvpn easy-rsa

# Detectar interfaz pública (en AWS EC2 Nitro suele ser ens5)
IFACE=$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -n 1)
IFACE="${IFACE:-ens5}"

# --- 1. PKI privada con Easy-RSA ---
EASY_RSA_DIR="/etc/openvpn/server/easy-rsa"
if [[ ! -d "${EASY_RSA_DIR}/pki" ]]; then
    echo "=== Inicializando PKI Easy-RSA (OpenVPN-ASIR-CA) ==="
    mkdir -p "$EASY_RSA_DIR"
    cp -r /usr/share/easy-rsa/* "$EASY_RSA_DIR/"
    cd "$EASY_RSA_DIR"
    EASYRSA_BATCH=1 ./easyrsa init-pki
    EASYRSA_BATCH=1 EASYRSA_REQ_CN="OpenVPN-ASIR-CA" ./easyrsa build-ca nopass
    ./easyrsa gen-dh
    cp pki/ca.crt pki/dh.pem /etc/openvpn/server/
fi

if [[ ! -f /etc/openvpn/server/ta.key ]]; then
    openvpn --genkey secret /etc/openvpn/server/ta.key
    chmod 600 /etc/openvpn/server/ta.key
fi

# --- 2. Enlazar certificado Let's Encrypt del servidor ---
LE_PATH="/etc/letsencrypt/live/${DOMAIN}"
if [[ -f "${LE_PATH}/fullchain.pem" && -f "${LE_PATH}/privkey.pem" ]]; then
    ln -sf "${LE_PATH}/privkey.pem" /etc/openvpn/server/server-le.key
    ln -sf "${LE_PATH}/fullchain.pem" /etc/openvpn/server/server-le.crt
else
    echo "[ERROR] No se encontró el certificado Let's Encrypt en ${LE_PATH}." >&2
    exit 1
fi

# --- 3. Configuración de /etc/openvpn/server/server.conf ---
mkdir -p /var/log/openvpn
if [[ -f "${SCRIPT_DIR}/../config/openvpn/server-aws.conf.example" ]]; then
    cp "${SCRIPT_DIR}/../config/openvpn/server-aws.conf.example" /etc/openvpn/server/server.conf
else
    cat <<'EOF' > /etc/openvpn/server/server.conf
port 1194
proto udp
dev tun
topology subnet
server 10.8.0.0 255.255.255.0
ifconfig-pool-persist ipp.txt
ca ca.crt
cert server-le.crt
key server-le.key
dh dh.pem
tls-auth ta.key 0
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 8.8.8.8"
data-ciphers AES-256-GCM:AES-128-GCM:AES-256-CBC
auth SHA256
keepalive 10 120
user nobody
group nogroup
persist-key
persist-tun
status /var/log/openvpn/openvpn-status.log
verb 3
explicit-exit-notify 1
EOF
fi

# --- 4. IP Forwarding ---
echo "net.ipv4.ip_forward = 1" > /etc/sysctl.d/99-openvpn.conf
sysctl --system >/dev/null

# --- 5. Añadir reglas OpenVPN a nftables sin sobrescribir /etc/nftables.conf ---
cat <<EOF > /etc/nftables-openvpn.nft
add rule inet filter input udp dport 1194 accept
add rule inet filter forward iifname "tun0" accept
add rule inet filter forward oifname "tun0" ct state related,established accept

table ip nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        ip saddr 10.8.0.0/24 oifname "${IFACE}" masquerade
    }
}
EOF

if [[ -f /etc/nftables.conf ]]; then
    grep -q 'nftables-openvpn.nft' /etc/nftables.conf || echo 'include "/etc/nftables-openvpn.nft"' >> /etc/nftables.conf
    nft -c -f /etc/nftables.conf
    nft -f /etc/nftables.conf
fi

# --- 6. Arrancar OpenVPN y generar perfil cliente universal ---
systemctl enable --now openvpn-server@server
systemctl restart openvpn-server@server

if [[ ! -f "/etc/openvpn/server/${CLIENT_NAME}.ovpn" && -f "${SCRIPT_DIR}/gen_client_universal.sh" ]]; then
    chmod +x "${SCRIPT_DIR}/gen_client_universal.sh"
    "${SCRIPT_DIR}/gen_client_universal.sh" "${CLIENT_NAME}" "${DOMAIN}"
fi

echo "[OK] OpenVPN activo en 1194/UDP (interfaz NAT: ${IFACE})."
