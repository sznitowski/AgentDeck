# H4 — Despliegue privado del panel web

Estado: **preparado y probado en el laboratorio systemd con datos ficticios** (2026-12-15). No se aplicó en la VPS: los pasos de activación de abajo quedan para revisión. Decisión: ADR-023. Diseño del panel y de la sincronización: [H4_PANEL_SYNC.md](H4_PANEL_SYNC.md). Prueba en el iPhone: [H4_TESTFLIGHT_ACCEPTANCE.md](H4_TESTFLIGHT_ACCEPTANCE.md).

## Qué se instala

| Pieza | Detalle |
|---|---|
| Usuario `agentdeck-panel` | De sistema, sin shell ni home. Distinto del relay y del usuario de desarrollo |
| `agentdeck-panel.service` | `serve --production` en `127.0.0.1:8790`. Base en `/var/lib/agentdeck/panel/panel.db` (0600, directorio 0700). Mismo sandbox que el relay. Sin contraseña de dueño no arranca y no se reintenta |
| `agentdeck-panel-backup.timer` | Backup diario de la base en `/var/backups/agentdeck/panel/` (solo root). Se guardan las 30 copias más nuevas |
| Sitio de Caddy | Nombre propio del panel con HTTPS. Solo deja pasar a loopback y a la red del dueño (por defecto, Tailscale); el resto recibe 404 |
| `/opt/agentdeck/tooling/` | `panel-set-password.sh`, `panel-backup.sh`, `panel-restore.sh` |

`install-release.sh`, `rollback.sh` y `healthcheck.sh` incluyen el panel **solo si está activado** (`PANEL_DOMAIN` en `/etc/agentdeck/deploy.env`). Un host aprovisionado sin `--panel-domain`, como la VPS actual, sigue igual que antes. El relay y el Companion no cambian.

Antes de cambiar de versión, `install-release.sh` hace un backup `panel-<UTC>-pre-<versión>.db` con la CLI de la versión **nueva**. Si esa versión no sabe leer la base actual, la instalación se rechaza sin tocar nada (código 1).

## Acceso: solo desde tu tailnet

Requisitos: un solo dueño, con la PC y el iPhone, también fuera de casa. Tienen que llegar tanto el navegador como la app, y seguir funcionando al pasar de Wi-Fi a datos móviles. La app exige HTTPS con un certificado válido y no se le agregan secretos nuevos. El login no queda expuesto a Internet.

| Opción | Navegador | App AgentDeck | Wi-Fi ↔ datos móviles | Problema |
|---|---|---|---|---|
| Lista de IPs en Caddy | sí | sí | **no** | La IP de datos móviles cambia y suele ser compartida (CGNAT) |
| Autenticación básica de Caddy delante | sí | **no** | — | La app ya usa `Authorization: Bearer` para el snapshot; haría falta cambiarla y guardar otra contraseña |
| Cloudflare Access o túnel | sí | **no** sin token de servicio | sí | Un tercero termina TLS y la app necesitaría otro secreto |
| Certificado de cliente (mTLS) | instalando el certificado | **no** sin cambios | sí | Cambios en la app y una clave privada más que custodiar |
| WireGuard propio | sí | sí | sí | Hay que operar la VPN, abrir un puerto UDP e instalar una CA propia en la PC y el iPhone para el HTTPS |
| **Tailscale (elegida)** | sí | sí, sin cambios | sí | Depende del servicio de coordinación de Tailscale; el nombre `*.ts.net` aparece en los registros públicos de certificados |

Cómo queda:

- La VPS, la PC y el iPhone están en la misma tailnet.
- El panel usa el nombre MagicDNS de la VPS, por ejemplo `vps.tail1234.ts.net`.
- Caddy obtiene un certificado real para ese nombre a través de `tailscaled` y solo deja pasar conexiones desde `100.64.0.0/10` y `fd7a:115c:a1e0::/48`, más loopback para el health check.
- Desde Internet, aunque alguien envíe ese nombre a la IP pública, Caddy responde 404 y el panel no recibe la petición.
- El login del dueño y el token del dispositivo siguen exigiéndose igual.
- El relay sigue público como hasta ahora.

Tailscale usa WireGuard, que mantiene la conexión cuando cambia la red. En iOS, mientras Tailscale está activado, configura VPN On Demand para reconectarse solo ([documentación](https://tailscale.com/kb/1291/ios-vpn-on-demand)). Si definís reglas propias, no pongas *Never* para datos móviles ni para Wi-Fi.

## Activación (una vez, con un administrador)

### 1. Tailscale

1. En la consola de Tailscale (cuenta personal) activá **MagicDNS** y **HTTPS Certificates** (sección DNS).
2. En la VPS, con el administrador:
   - instalá Tailscale con el paquete oficial y ejecutá `sudo tailscale up`;
   - en la consola, desactivá el vencimiento de clave para esa máquina;
   - permití que Caddy pida certificados, como indica la [guía de Tailscale para Caddy](https://tailscale.com/kb/1190/caddy-certificates):

   ```bash
   echo 'TS_PERMIT_CERT_UID=caddy' | sudo tee -a /etc/default/tailscaled
   sudo systemctl restart tailscaled
   tailscale status --json | grep -m1 '"DNSName"'   # nombre completo, sin el punto final: <vps>.<tailnet>.ts.net
   ```

3. En la PC instalá Tailscale e iniciá sesión con la misma cuenta. En el iPhone instalá la app Tailscale, iniciá sesión y aceptá el perfil de VPN.

### 2. Instalar una versión que incluya el panel

Después de revisar y fusionar esta ronda, desplegá como siempre: el workflow **Deploy AgentDeck VPS**, o `build-release.sh` + `install-release.sh`. Mientras el panel no esté activado, esa instalación no lo arranca ni lo exige.

### 3. Activar el panel

Extraé la misma versión en la VPS y ejecutá `provision.sh` con los valores que ya figuran en `/etc/agentdeck/deploy.env` (`DEV_USER`, `RELAY_DOMAIN`, `SERVER_ID`), más el nombre del panel:

```bash
mkdir -p /tmp/ad && tar -xzf /tmp/agentdeck-server-<versión>.tar.gz -C /tmp/ad
sudo /tmp/ad/deploy/vps/provision.sh --dev-user <DEV_USER> --relay-domain <RELAY_DOMAIN> \
  --server-id <SERVER_ID> --panel-domain <vps>.<tailnet>.ts.net
```

- Te pide la contraseña del dueño dos veces, sin mostrarla. Tiene que tener al menos 12 caracteres.
- Si algo falla antes de empezar (contraseña corta, mismo nombre que el relay, red inválida), no cambia nada.
- La contraseña se guarda solo como hash scrypt en `panel.db`. No va a Git, a la release ni a los logs.
- Las ejecuciones siguientes de `provision.sh` conservan el panel aunque no repitas `--panel-domain`.
- `--panel-allow` acepta `tailscale` (por defecto) o una lista de CIDR separada por comas.

### 4. Verificar en la VPS

```bash
sudo /opt/agentdeck/tooling/healthcheck.sh --wait 30
```

Esperado: todo `PASS`. Para el panel, el health check comprueba:

- la unidad está activa y corre como `agentdeck-panel`;
- `/api/v1/health` responde en loopback;
- el puerto 8790 solo escucha en loopback;
- la base es privada (`agentdeck-panel`, 0600);
- el timer de backup está activo;
- `/api/v1/health` responde por HTTPS a través de Caddy.

### 5. Comprobar el acceso al cambiar de red

| # | Dónde | Qué hacer | Esperado |
|---|---|---|---|
| 1 | PC con Tailscale | Abrir `https://<vps>.<tailnet>.ts.net` | Login del panel, candado válido |
| 2 | PC con Tailscale | Desconectar Tailscale y recargar | No carga (el nombre no resuelve o no responde) |
| 3 | Cualquier equipo fuera de la tailnet | `curl -s -o /dev/null -w '%{http_code}\n' --resolve <vps>.<tailnet>.ts.net:443:<IP pública> https://<vps>.<tailnet>.ts.net/api/v1/health` | `404` (o error de certificado). Nunca `200` |
| 4 | iPhone en Wi-Fi, Tailscale activado | Safari: abrir el panel. AgentDeck › Ajustes › Panel web › **Buscar cambios** | Login del panel. En la app, el plan o «Ya está todo al día» |
| 5 | iPhone con Wi-Fi apagado (datos móviles) | Repetir 4 sin tocar Tailscale | Igual que 4. Tailscale se reconectó solo |
| 6 | iPhone de vuelta en Wi-Fi | Repetir 4 | Igual que 4 |
| 7 | iPhone con Tailscale desactivado | **Buscar cambios** | «No se pudo conectar con el panel…». Los datos locales siguen. Reactivá Tailscale |

Anotá la fecha, la red y el resultado de cada fila.

## Operación

- **Cambiar la contraseña:** `sudo /opt/agentdeck/tooling/panel-set-password.sh`. Cierra todas las sesiones abiertas.
- **Backup manual:** `sudo /opt/agentdeck/tooling/panel-backup.sh --label manual`. Es una copia consistente aunque el panel esté sirviendo. Se verifica antes de darla por buena y muestra solo conteos.
- **Copia fuera de la VPS** (desde la PC, con el administrador):

  ```bash
  ssh <admin>@<vps> 'sudo cat /var/backups/agentdeck/panel/panel-<UTC>-manual.db' > panel-<UTC>.db
  ```

  Contiene el hash de la contraseña del dueño y los hashes de los tokens. No contiene credenciales SSH. Guardala en un lugar privado.
- **Restaurar:** `sudo /opt/agentdeck/tooling/panel-restore.sh /var/backups/agentdeck/panel/panel-<UTC>.db`
  - Primero verifica la copia. Después detiene el panel, mueve la base actual a `pre-restore-<UTC>.db` (en el directorio de backups) y arranca con la copia.
  - Los dispositivos revocados en la base actual **siguen revocados**, aunque la copia sea anterior a la revocación. Esto vale también si un corte dejó un `panel.db-journal` pendiente: se aplica sobre una copia privada para leer las revocaciones, y el journal se guarda junto a la base reemplazada, nunca junto a la restaurada.
  - Si la base actual está dañada y no se puede leer, la restauración sigue, pero avisa `revocations made after this backup were NOT carried over`. En ese caso, revocá otra vez en **Dispositivos** lo que se haya revocado después de la copia.
  - Se cierran las sesiones del dueño y se descartan los códigos sin usar.
  - Los dispositivos vinculados después de la copia tienen que volver a vincularse.
  - Lo creado en el panel después de la copia desaparece del panel. En el teléfono queda como «Registro eliminado» y se conserva localmente.
  - Códigos de salida: 0 restaurado y sano; 1 rechazado, sin cambios; 2 la copia no arrancó y volvió la base anterior; 3 no se logró volver a un estado sano.
- **Actualizar y revertir:** el flujo de siempre (`install-release.sh`, `rollback.sh`).
  - Si la versión nueva del panel falla, `install-release.sh` vuelve a la anterior (código 2). El relay y el Companion se verifican junto con el panel.
  - No reviertas a una versión sin panel mientras esté activado: `rollback.sh` detecta que no arranca y vuelve a la versión en la que estabas (código 2). Primero desactivalo.
- **Desactivar:** `provision.sh … --no-panel`. Detiene y deshabilita el panel y el timer, y saca el sitio de Caddy. Conserva la base y los backups. Volver a activarlo con `--panel-domain` no pide contraseña si ya había una.

## Probado en el laboratorio

`tool/vps_systemd_lab_docker.ps1` levanta un contenedor Ubuntu 24.04 con systemd real, Caddy 2.6.2 (CA interna) y direcciones de prueba en `lo`: una simula un cliente de la tailnet (`100.101.102.103`) y otra un cliente de Internet (`203.0.113.10`). Escenarios del panel:

- **O, activación.** Rechazos sin cambios (sin terminal, contraseña corta, mismo nombre que el relay, `--panel-allow` inválido). Activación sobre un despliegue en marcha. Usuario, permisos y sandbox de la unidad. Health check con el panel. 8790 solo en loopback. La tailnet entra, Internet recibe 404 y el relay sigue público. `--panel-allow` con CIDR propios. Segunda ejecución idéntica sin pedir nada.
- **P, uso por HTTPS.** CSP y HSTS. Login con cookie `__Host-`, `Secure`, `HttpOnly` y `SameSite=Strict`. Origen cruzado rechazado. Importación del ejemplo y repetición sin cambios. Vinculación y código reutilizado rechazado. Sincronización desde la tailnet y 404 desde Internet. La cookie no sincroniza y el token no sirve para la API del dueño. El journal no contiene la contraseña, el token ni el código.
- **Q, actualizar y revertir.** Actualización con backup previo y datos intactos. Release del panel que se cae: rollback automático (código 2), con relay, Companion y sesión tmux sanos. Release que no sabe leer la base: rechazada antes de cambiar (código 1). `rollback.sh` y vuelta adelante.
- **R, backup y restauración.** Backup verificado (root, 0600) y backup del timer dentro de su sandbox. Después del backup: revocación, alta de un servidor y vinculación de otro dispositivo. La restauración devuelve los datos del backup, mantiene revocado al dispositivo revocado, rechaza al que no existía, cierra la sesión del dueño y guarda la base reemplazada. Una revinculación sincroniza los datos restaurados. Un archivo inválido se rechaza sin detener el panel. Con un journal sobrante, la revocación posterior al backup se mantiene y el journal queda con la base reemplazada. Sobre una base dañada, la restauración avisa que no pudo mantener las revocaciones; el dispositivo vuelve a sincronizar hasta que el dueño lo revoca de nuevo.
- **S, contraseña y desactivación.** Cambio de contraseña (cierra sesiones y la anterior deja de valer). `--no-panel` y reactivación con los mismos datos.

El resultado de la última ejecución está en [SESSION_LOG](../07-agent/SESSION_LOG.md).

## Qué falta comprobar en la VPS real

- El certificado de Tailscale servido por el Caddy de Ubuntu 24.04 (2.6.2) con `TS_PERMIT_CERT_UID=caddy`. El laboratorio usó la CA interna de Caddy y direcciones simuladas.
- La tabla de la sección 5 con la PC y el iPhone reales.
- El backup diario durante unos días (`systemctl list-timers agentdeck-panel-backup.timer`) y una restauración real de prueba antes de cargar datos importantes.
