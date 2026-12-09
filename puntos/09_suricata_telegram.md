# 9. Suricata IDS y alertas en tiempo real por Telegram

## 9.1 Arquitectura en modo ligero

Para monitorizar tráfico malicioso sin saturar la memoria RAM en instancias pequeñas (1 GB RAM) y sin interferir con `nftables`, **Suricata** se despliega en modo **IDS pasivo** (`af-packet`) sobre la interfaz principal (`ens5` en AWS) con un conjunto de reglas locales optimizadas (`/etc/suricata/rules/local.rules`):

- `sid:1000001`: detección de `ping` ICMP hacia la máquina.
- `sid:1000002` / `1000003`: escaneos web hacia `/.env` y `/wp-login.php`.
- `sid:1000004`: posible fuerza bruta SSH (`>= 6` intentos en `30s`).
- `sid:1000005`: ráfagas de conexiones HTTP/HTTPS (`>= 20` en `10s`).

*(Nota: si se dispone de 2 GB+ de RAM se pueden habilitar además las reglas completas de `suricata-update`, pero en instancias `t2.micro`/`t3.micro` de 1 GB RAM las 53.711 reglas de ET Open agotan la memoria).*

## 9.2 Reenvío de alertas a Telegram (`suricata-telegram.service`)

El script [`scripts/suricata-telegram.sh`](../scripts/suricata-telegram.sh) (instalado en `/usr/local/sbin/suricata-telegram.sh`) lee `/var/log/suricata/fast.log` en tiempo real y reenvía cada alerta al bot de Telegram usando las credenciales guardadas en `/etc/suricata/telegram.env` (`chmod 600`, fuera del repositorio Git para no exponer el token).

## 9.3 Pautas para instalarlo en otro equipo (Debian/Ubuntu)

1. **Copia los scripts y reglas** (o clona el repositorio) en el otro equipo:
   - `scripts/instalar-suricata-telegram.sh`
   - `scripts/suricata-telegram.sh`
   - `config/suricata/local.rules`
2. **Envía `/start` o cualquier mensaje** a tu bot en Telegram (para que Telegram registre tu `CHAT_ID`).
3. **Ejecuta el instalador en una sola orden** (detecta automáticamente la interfaz de red, la subred y tu `CHAT_ID`):
   ```bash
   chmod +x scripts/instalar-suricata-telegram.sh scripts/suricata-telegram.sh
   sudo TELEGRAM_BOT_TOKEN="<TU_TOKEN_DEL_BOT>" ./scripts/instalar-suricata-telegram.sh
   ```
4. **Prueba de funcionamiento:**
   - Haz un `ping` desde otra máquina hacia la IP del equipo o comprueba `sudo systemctl status suricata suricata-telegram`.
   - Recibirás la alerta al instante en Telegram.
