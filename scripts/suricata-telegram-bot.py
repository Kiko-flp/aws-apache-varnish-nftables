#!/usr/bin/env python3
"""
Bot interactivo de Telegram para Suricata IDS y monitorización del servidor.
Solo usa la librería estándar de Python 3 (sin dependencias externas).
Lee TELEGRAM_BOT_TOKEN y TELEGRAM_CHAT_ID desde /etc/suricata/telegram.env.
"""

import json
import os
import subprocess
import threading
import time
import urllib.parse
import urllib.request

ENV_FILE = "/etc/suricata/telegram.env"
FAST_LOG = "/var/log/suricata/fast.log"


def load_env(path: str) -> dict:
    env = {}
    if os.path.exists(path):
        with open(path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip('"').strip("'")
    return env


CFG = load_env(ENV_FILE)
TOKEN = os.environ.get("TELEGRAM_BOT_TOKEN") or CFG.get("TELEGRAM_BOT_TOKEN", "")
ALLOWED_CHAT_ID = str(os.environ.get("TELEGRAM_CHAT_ID") or CFG.get("TELEGRAM_CHAT_ID", ""))
API_BASE = f"https://api.telegram.org/bot{TOKEN}"
HOSTNAME = os.uname().nodename

MENU_KEYBOARD = {
    "keyboard": [
        [{"text": "🟢 Servicios"}, {"text": "🔌 Puertos"}],
        [{"text": "🚨 Alertas Suricata"}, {"text": "🚫 IPs Baneadas"}],
        [{"text": "🌐 Estado Web"}, {"text": "💻 Recursos"}],
        [{"text": "🔓 Desbanear IPs"}, {"text": "📋 Menú"}],
    ],
    "resize_keyboard": True,
}


def tg_call(method: str, params: dict) -> dict:
    data = urllib.parse.urlencode(params).encode("utf-8")
    req = urllib.request.Request(f"{API_BASE}/{method}", data=data, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=35) as resp:
            return json.loads(resp.read().decode("utf-8", errors="replace"))
    except Exception:
        return {}


def send_msg(chat_id: str, text: str, with_menu: bool = False) -> None:
    if len(text) > 3900:
        text = text[-3900:]
    params = {"chat_id": chat_id, "text": text}
    if with_menu:
        params["reply_markup"] = json.dumps(MENU_KEYBOARD)
    tg_call("sendMessage", params)


def run_cmd(cmd: str) -> str:
    try:
        out = subprocess.check_output(cmd, shell=True, stderr=subprocess.STDOUT, timeout=15)
        return out.decode("utf-8", errors="replace").strip() or "(sin salida)"
    except subprocess.CalledProcessError as e:
        return e.output.decode("utf-8", errors="replace").strip() or f"Error código {e.returncode}"
    except Exception as e:
        return f"Error: {e}"


def handle_command(chat_id: str, text: str) -> None:
    t = text.strip()
    if t in ("/start", "/menu", "📋 Menú"):
        send_msg(
            chat_id,
            f"🤖 Panel de control de {HOSTNAME}\nSelecciona una opción del menú:",
            with_menu=True,
        )
    elif t in ("/servicios", "🟢 Servicios"):
        services = ["nginx", "apache2", "varnish", "nftables", "fail2ban", "suricata", "suricata-telegram"]
        lines = []
        for s in services:
            st = run_cmd(f"systemctl is-active {s} || true")
            icon = "🟢" if st == "active" else "🔴"
            lines.append(f"{icon} {s}: {st}")
        send_msg(chat_id, f"Servicios en {HOSTNAME}:\n\n" + "\n".join(lines), with_menu=True)
    elif t in ("/puertos", "🔌 Puertos"):
        out = run_cmd("ss -tulpn | grep -E ':22|:80|:443|:6081|:8080|:8082|:8083|:8443|:8444' || true")
        send_msg(chat_id, f"🔌 Puertos escuchando:\n\n{out}", with_menu=True)
    elif t in ("/alertas", "🚨 Alertas Suricata"):
        out = run_cmd(f"tail -n 8 {FAST_LOG} 2>/dev/null || echo 'Sin alertas aún'")
        send_msg(chat_id, f"🚨 Últimas alertas Suricata:\n\n{out}", with_menu=True)
    elif t in ("/baneos", "🚫 IPs Baneadas"):
        nft_out = run_cmd("nft list set inet filter banned_ips_v4 2>/dev/null || echo 'Set no encontrado'")
        f2b_out = run_cmd("fail2ban-client status nginx-excess-web 2>/dev/null || true")
        send_msg(chat_id, f"🚫 nftables (banned_ips_v4):\n{nft_out}\n\nFail2ban:\n{f2b_out}", with_menu=True)
    elif t in ("/web", "🌐 Estado Web"):
        out = run_cmd("/usr/local/sbin/check_web.sh || true")
        send_msg(chat_id, f"🌐 Estado Web:\n\n{out}", with_menu=True)
    elif t in ("/recursos", "💻 Recursos"):
        out = run_cmd("uptime && echo '---' && free -h && echo '---' && df -h /")
        send_msg(chat_id, f"💻 Recursos de {HOSTNAME}:\n\n{out}", with_menu=True)
    elif t in ("/desbanear", "🔓 Desbanear IPs"):
        run_cmd("nft flush set inet filter banned_ips_v4 2>/dev/null || true")
        send_msg(chat_id, "🔓 Set banned_ips_v4 vaciado correctamente.", with_menu=True)
    else:
        send_msg(chat_id, "Usa los botones del menú o /menu para ver las opciones.", with_menu=True)


def tail_suricata_loop() -> None:
    if not os.path.exists(FAST_LOG):
        open(FAST_LOG, "a", encoding="utf-8").close()
    with open(FAST_LOG, "r", encoding="utf-8", errors="replace") as f:
        f.seek(0, os.SEEK_END)
        while True:
            line = f.readline()
            if line:
                line = line.strip()
                if line and ALLOWED_CHAT_ID:
                    send_msg(ALLOWED_CHAT_ID, f"🚨 [Suricata @ {HOSTNAME}]\n{line}")
            else:
                time.sleep(1.0)


def register_commands() -> None:
    cmds = [
        {"command": "start", "description": "Iniciar bot y mostrar menú"},
        {"command": "menu", "description": "Mostrar menú de botones"},
        {"command": "servicios", "description": "Ver estado de servicios"},
        {"command": "puertos", "description": "Ver puertos escuchando"},
        {"command": "alertas", "description": "Últimas alertas de Suricata"},
        {"command": "baneos", "description": "Ver IPs baneadas (2m)"},
        {"command": "web", "description": "Comprobar URLs (check_web)"},
        {"command": "recursos", "description": "Ver CPU, RAM y disco"},
        {"command": "desbanear", "description": "Vaciar IPs baneadas"},
    ]
    tg_call("setMyCommands", {"commands": json.dumps(cmds)})


def main() -> None:
    if not TOKEN or not ALLOWED_CHAT_ID:
        raise SystemExit("Faltan TELEGRAM_BOT_TOKEN o TELEGRAM_CHAT_ID en /etc/suricata/telegram.env")

    register_commands()
    t = threading.Thread(target=tail_suricata_loop, daemon=True)
    t.start()

    offset = 0
    while True:
        res = tg_call("getUpdates", {"offset": offset, "timeout": 25})
        for upd in res.get("result", []):
            offset = upd["update_id"] + 1
            msg = upd.get("message") or {}
            chat_id = str(msg.get("chat", {}).get("id", ""))
            text = msg.get("text", "")
            if chat_id == ALLOWED_CHAT_ID and text:
                handle_command(chat_id, text)


if __name__ == "__main__":
    main()
