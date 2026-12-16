#!/usr/bin/env bash
set -euo pipefail

# Script para generar archivos .ovpn universales (Desktop + Android/iOS) usando Easy-RSA
# Uso: sudo ./scripts/gen_client_universal.sh <nombre_cliente> [dominio_servidor]

mostrar_ayuda() {
  cat <<'EOF'
Uso: gen_client_universal.sh <nombre_cliente> [dominio_servidor]

Emite un certificado de cliente con Easy-RSA y genera un archivo .ovpn
con <ca>, <cert>, <key> y <tls-auth> + key-direction 1 embebidos.

Opciones:
  -h, --help    Muestra esta ayuda y sale
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  mostrar_ayuda
  exit 0
fi

if [[ "${EUID}" -ne 0 ]]; then
  echo "ERROR: Este script debe ejecutarse como root (usa sudo)." >&2
  exit 1
fi

CLIENT_NAME="${1:-}"
OPENVPN_SERVER_DOMAIN="${2:-kikomola.ddns.net}"
EASY_RSA_DIR="/etc/openvpn/server/easy-rsa"
TA_KEY_PATH="/etc/openvpn/server/ta.key"
OUT_DIR="/etc/openvpn/server"

if [[ -z "${CLIENT_NAME}" ]]; then
  mostrar_ayuda >&2
  exit 1
fi

if [[ ! -d "${EASY_RSA_DIR}" ]]; then
  echo "ERROR: No existe ${EASY_RSA_DIR}. Inicializa Easy-RSA primero." >&2
  exit 1
fi

echo "[*] Generando solicitud y firmando certificado para: ${CLIENT_NAME}..."
cd "${EASY_RSA_DIR}"
./easyrsa --batch gen-req "${CLIENT_NAME}" nopass
./easyrsa --batch sign-req client "${CLIENT_NAME}"

if [[ ! -f "${TA_KEY_PATH}" ]]; then
  echo "[*] Generando clave TLS-Auth en ${TA_KEY_PATH}..."
  openvpn --genkey secret "${TA_KEY_PATH}"
  chmod 600 "${TA_KEY_PATH}"
fi

CA_CRT="$(cat "${EASY_RSA_DIR}/pki/ca.crt")"
CLIENT_CRT="$(cat "${EASY_RSA_DIR}/pki/issued/${CLIENT_NAME}.crt")"
CLIENT_KEY="$(cat "${EASY_RSA_DIR}/pki/private/${CLIENT_NAME}.key")"
TA_KEY="$(cat "${TA_KEY_PATH}")"
OUT_FILE="${OUT_DIR}/${CLIENT_NAME}.ovpn"

cat <<EOF > "${OUT_FILE}"
# OpenVPN Client Configuration (Desktop + Android/iOS)
# Cliente: ${CLIENT_NAME}
# Generado: $(date -Iseconds)
client
dev tun
proto udp
remote ${OPENVPN_SERVER_DOMAIN} 1194
resolv-retry infinite
nobind
persist-key
persist-tun

data-ciphers AES-256-GCM:AES-128-GCM:AES-256-CBC
auth SHA256
remote-cert-tls server
verb 3

<ca>
${CA_CRT}
</ca>

<cert>
${CLIENT_CRT}
</cert>

<key>
${CLIENT_KEY}
</key>

<tls-auth>
${TA_KEY}
</tls-auth>
key-direction 1
EOF

chmod 600 "${OUT_FILE}"
echo "[+] Perfil universal generado en: ${OUT_FILE}"
