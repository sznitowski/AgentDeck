# H4 — Panel web privado y vinculación de dispositivos

Estado: **implementado y verificado localmente con datos ficticios** (2026-12-15). Despliegue privado preparado y probado en el laboratorio systemd: [H4_PANEL_DEPLOYMENT.md](H4_PANEL_DEPLOYMENT.md). Prueba de aceptación en el iPhone: [H4_TESTFLIGHT_ACCEPTANCE.md](H4_TESTFLIGHT_ACCEPTANCE.md). No hubo commit, push ni despliegue, y la VPS no se tocó. Decisiones: ADR-022 (panel y sincronización) y ADR-023 (despliegue, backups y acceso).

## Qué resuelve

El panel web es el editor principal de servidores y proyectos. Desde ahí el propietario carga cada servidor (nombre, host, puerto, usuario, entorno, método SSH esperado) y cada proyecto (servidor, ruta absoluta de Linux, URL del repositorio, rama de trabajo, agente preferido). Puede hacerlo a mano o importando un JSON con vista previa. Después vincula el iPhone con un código de un solo uso. AgentDeck muestra qué va a traer, el usuario confirma, y los registros aparecen en Servers y Projects.

El panel comparte **solo configuración**. Las claves privadas, contraseñas y passphrases nunca pasan por el panel: siguen en el Keychain del iPhone.

## Por qué este stack

- **Python 3 (biblioteca estándar) + SQLite**, con el mismo modelo de despliegue que `server/push_relay`: proceso en loopback, Caddy delante con TLS, unidad systemd. No suma dependencias de pip ni un runtime nuevo en la VPS.
- Reutiliza piezas ya revisadas del relay: generación y normalización de códigos de vinculación, hash de secretos, limitador de intentos y la comprobación de loopback.
- **SPA en HTML, CSS y JavaScript sin framework ni build**, servida por el mismo proceso. Consume la misma API `/api/v1` que usará un cliente Android. La CSP `default-src 'self'` impide scripts y estilos inline.
- En la app se reutilizan `ServerProfile`, `ProjectProfile`, sus repositorios, `SecureCredentialStore`, `JsonFileStore` y `RelayUrlPolicy` (solo origen, HTTPS salvo loopback). No se agregaron paquetes ni código nativo: el cliente HTTP es `dart:io`.

## Piezas

| Lugar | Contenido |
|---|---|
| `server/agentdeck_panel/` | `store.py` (SQLite, sesiones, registros, importación, códigos, dispositivos), `validation.py`, `server.py` (HTTP y API), `cli.py`, `static/` (panel) |
| `server/agentdeck-panel` | Ejecutable: `set-password`, `serve`, `version` |
| `server/panel-example-import.json` | Datos de ejemplo: un servidor y dos proyectos con agente preferido |
| `lib/features/panel_sync/` | Modelos del snapshot, planificador puro, servicio de sincronización, cliente HTTP, repositorios de vínculos y conexión, pantalla **Ajustes › Panel web** |
| `lib/features/servers/servers_page.dart` | Aviso «Falta configurar acceso SSH» y botón para abrir el formulario |
| `lib/features/projects/projects_page.dart` | Rama de trabajo y agente preferido en el detalle del proyecto |

## API v1

Todas las respuestas JSON llevan `"apiVersion": 1`. Las peticiones del propietario que cambian datos exigen la cookie de sesión, la cabecera `X-AgentDeck-Panel: 1` y, si el navegador envía `Origin`, que coincida con `Host`.

| Método y ruta | Quién | Uso |
|---|---|---|
| `GET /api/v1/health` | público | Estado y versión |
| `GET/POST/DELETE /api/v1/session` | propietario | Ver sesión, iniciar sesión con contraseña, cerrar sesión |
| `GET /api/v1/overview` | propietario | Conteos y pendientes (servidor sin proyectos, proyecto incompleto, ningún dispositivo) |
| `GET/POST /api/v1/servers`, `PUT/DELETE /api/v1/servers/{id}` | propietario | Servidores |
| `GET/POST /api/v1/projects`, `PUT/DELETE /api/v1/projects/{id}` | propietario | Proyectos |
| `POST /api/v1/import/preview`, `POST /api/v1/import/apply` | propietario | Importación JSON; la vista previa no escribe; 422 con la lista de errores |
| `POST /api/v1/pairing-codes` | propietario | Código `ABCD-EFGH-IJKL-MNOP`, 10 minutos, un solo uso |
| `GET /api/v1/devices`, `DELETE /api/v1/devices/{id}` | propietario | Dispositivos vinculados y revocación |
| `POST /api/v1/devices/pair` | público con código | `{code, deviceName, platform: ios\|android}` → `{deviceId, deviceToken, panelVersion}` |
| `GET /api/v1/sync/snapshot` | dispositivo (`Authorization: Bearer`) | `{schemaVersion: 1, revision, generatedAt, servers, projects, deleted: {servers, projects}}` |

Errores: 401 `unauthorized`, `invalid_credentials` o `invalid_code`; 403 `forbidden`; 404; 405; 409 `duplicate_server` / `duplicate_project`; 411 (sin `Content-Length`); 413 (32 KB, o 512 KB para importar); 422 `invalid`; 429 `too_many_attempts`; 503 `owner_not_configured`.

Un cliente Android necesita solo `devices/pair` y `sync/snapshot`, con el mismo formato.

## Identificadores, conflictos y borrados

- Cada registro tiene un id estable e inmutable generado por el panel: `srv_`, `prj_` o `dev_` seguido de 16 caracteres hexadecimales. Editar el host o la ruta no cambia el id.
- En el panel no puede haber dos servidores con el mismo host, puerto y usuario, ni dos proyectos con la misma ruta en el mismo servidor (409).
- **Importación JSON:** cada registro se busca primero por `id` y, si no lo trae, por host + puerto + usuario (servidores) o por servidor + ruta (proyectos). Los proyectos apuntan a su servidor con `serverId` o con la `key` de un servidor del mismo documento. Se rechazan los campos desconocidos y cualquier campo con aspecto de credencial. La aplicación es transaccional: con un error no se escribe nada. Repetir la misma importación da todo «sin cambios» y no sube la revisión.
- **Sincronización en la app:** el teléfono guarda un vínculo (origen del panel, tipo, id del panel, id local) en `agentdeck_panel_links.json`. Para los campos compartidos gana el panel. El teléfono no toca sus datos propios: credencial, passphrase, huellas conocidas, sesiones tmux, instancias de agentes, estado y capacidades del proyecto.
- Si ya existe un registro local equivalente sin vínculo, la vista previa propone **asociarlo**. Viene activado y se puede desactivar para importarlo por separado. Al asociar, la credencial local se conserva.
- Si el servidor local ya tiene credencial y el panel espera otro método SSH, se conserva el método local y la vista previa lo avisa.
- **Borrado en el panel:** es lógico. Borrar un servidor borra también sus proyectos, y el snapshot informa sus ids en `deleted`. La app quita el vínculo y **conserva** el registro local con su credencial. El usuario decide si lo borra en el teléfono.
- **Dispositivo revocado:** la siguiente consulta recibe 401, la app borra el token y conserva todos los datos.
- **Desvincular en la app:** borra el token y la conexión; los vínculos quedan para que una nueva vinculación con el mismo panel no duplique registros.
- **Sin conexión:** los perfiles locales siguen funcionando igual. El panel solo se consulta cuando el usuario toca **Buscar cambios**.
- Un servidor importado sin credencial muestra «Falta configurar acceso SSH», no permite conectar y ofrece **Configurar acceso SSH**. El agente preferido es una preferencia: la app solo dice que un agente está instalado cuando Agents lo detecta en el servidor.

## Seguridad

- **Propietario único.** La contraseña se guarda con scrypt (n=2^14, r=8, p=1, sal aleatoria) y requiere al menos 12 caracteres. Cambiarla cierra todas las sesiones.
- **Sesión.** La cookie es aleatoria, `HttpOnly` y `SameSite=Strict`, y dura 12 horas. En el servidor se guarda solo su SHA-256. Con `--production` se usa `__Host-`, `Secure` y HSTS.
- **Intentos.** Los fallos de login y de vinculación se limitan a 10 por minuto (429).
- **Código de vinculación.** Tiene 80 bits, vence a los 10 minutos y sirve una sola vez; el canje es atómico. Solo se guarda su hash.
- **Dispositivo.** El token `add_…` es revocable, se guarda como hash, solo puede leer el snapshot y no sirve como sesión del propietario. En el iPhone queda en el Keychain como `panel_device_token@<origen>`, nunca en JSON ni en preferencias.
- **Transporte.** El servicio solo escucha en loopback y se niega a arrancar en otra interfaz. En producción exige contraseña configurada y HTTPS mediante Caddy. La app rechaza URLs remotas sin HTTPS y no sigue redirecciones.
- **Logs.** Registran método y ruta con los ids enmascarados (`:id`). Nunca registran cuerpos, query strings, cabeceras, cookies, códigos ni tokens.
- **Cabeceras.** CSP `default-src 'self'`, `frame-ancestors 'none'`, `nosniff`, `no-referrer`.
- **Red (despliegue).** Caddy solo deja pasar loopback y la tailnet del dueño (Tailscale); desde Internet el panel responde 404 antes de llegar al proceso. El login y el token se siguen exigiendo dentro de la tailnet.
- **Backups.** Copias verificadas, solo root, 0600. Una restauración nunca reactiva un dispositivo revocado y cierra las sesiones del dueño. Ver [H4_PANEL_DEPLOYMENT.md](H4_PANEL_DEPLOYMENT.md#operación).

## Probarlo localmente

Requisitos: Python 3.10 o posterior y el SDK de Flutter. Desde la raíz del repositorio:

```bash
cd server
python agentdeck-panel set-password --db ./panel-lab.db     # pide la contraseña dos veces, mínimo 12 caracteres
python agentdeck-panel serve --db ./panel-lab.db --port 8790
```

1. Abrí `http://127.0.0.1:8790`, también desde el modo móvil de las herramientas del navegador, e iniciá sesión.
2. **Importar JSON › Cargar ejemplo** (o pegá `server/panel-example-import.json`) › **Revisar cambios** › **Aplicar 3 cambios**. Repetí: la vista previa dice que no hay cambios.
3. En **Configuración**, editá una rama o un agente y mirá los pendientes.
4. **Dispositivos › Generar código.** El código dura 10 minutos.
5. Cortá con Ctrl+C. `panel-lab.db` queda ignorado por Git (`*.db`); borralo para empezar de cero.

En la app, **Ajustes › Panel web** acepta `http://` solo para loopback, que en un iPhone real es el propio teléfono. Sin una URL HTTPS, la vinculación de punta a punta se prueba así:

```bash
cd server && python -m unittest tests.test_panel                     # API y seguridad del panel
AGENTDECK_PANEL_E2E=1 flutter test test/panel_e2e_test.dart           # levanta el panel real y sincroniza la app
flutter test test/panel_sync_test.dart test/panel_sync_widget_test.dart
```

`AGENTDECK_PYTHON` elige el intérprete de la prueba e2e si `python` no está en el PATH.

## Qué se probó

Con un servidor, dos proyectos y agentes preferidos Claude Code y Codex:

- `server/tests/test_panel.py` (22 pruebas):
  - acceso sin sesión;
  - contraseña incorrecta y límite de intentos;
  - atributos de la cookie, vencimiento y cierre de sesión;
  - cabecera y origen (CSRF);
  - separación entre el token de dispositivo y la cookie;
  - cabeceras de seguridad;
  - negativa a arrancar fuera de loopback o en producción sin contraseña;
  - CRUD, conflictos y borrado en cascada;
  - importación: vista previa, aplicación, repetición, actualización en el mismo lugar, documento inválido sin escritura y 413;
  - código usado, código vencido, dispositivo revocado, peticiones mal formadas y 429;
  - logs sin secretos.
- `test/panel_sync_test.dart` (15 pruebas):
  - validación estricta del snapshot;
  - primera importación, con el token solo en el almacenamiento seguro;
  - repetición sin duplicados;
  - asociación que conserva la credencial y una actualización posterior;
  - asociación rechazada;
  - borrado en el panel;
  - credencial agregada en el teléfono que sobrevive a la siguiente importación;
  - código inválido y reutilizado;
  - URL insegura;
  - revocación;
  - cliente HTTP: bearer, sin redirecciones y mapeo de errores.
- `test/panel_sync_widget_test.dart` (6 pruebas):
  - flujo completo en la interfaz hasta «Ya está todo al día»;
  - código incorrecto;
  - asociar o no;
  - dispositivo revocado;
  - servidor importado sin credencial (Connect deshabilitado, formulario, credencial guardada y conservada al reimportar);
  - pantalla de 390 × 844.
- `test/panel_e2e_test.dart` (opcional) levanta el panel Python real, inicia sesión, importa, vincula, rechaza el código reutilizado, sincroniza, actualiza una rama desde el panel conservando la credencial local, revoca y comprueba el 401.
- Revisión visual del panel con Edge sin interfaz a 390 px y en escritorio. Encontró que el login tapaba el panel (una regla `display` pisaba `hidden`) y que la pestaña Dispositivos se cortaba en móvil; ambos se corrigieron.

Los resultados de la última ejecución completa están en `docs/07-agent/SESSION_LOG.md`.

## Pendiente para TestFlight

La compilación Swift y el comportamiento en un iPhone no se pueden verificar desde Windows. La ronda no cambió código nativo, permisos ni dependencias. Falta:

- correr `ios-unsigned-validation`;
- en una build de TestFlight, recorrer [H4_TESTFLIGHT_ACCEPTANCE.md](H4_TESTFLIGHT_ACCEPTANCE.md): vincular contra el panel HTTPS, importar un servidor y dos proyectos, repetir, actualizar el perfil existente conservando su acceso SSH y conectarse después de actualizarlo.

## Despliegue

Preparado en esta etapa y probado en el laboratorio systemd (escenarios O a S): el panel viaja en la misma release que el relay, es opcional (`provision.sh --panel-domain`), corre como `agentdeck-panel` con la base en `/var/lib/agentdeck/panel/panel.db` (0600), tiene backup diario y antes de cada actualización, y se restaura con `panel-restore.sh`. El acceso queda limitado a la tailnet del dueño. Pasos de activación, operación y lo que falta comprobar en la VPS real: [H4_PANEL_DEPLOYMENT.md](H4_PANEL_DEPLOYMENT.md).

## Propuesta para la próxima etapa: tareas de agentes desde el panel

**Objetivo.** Elegir en el panel repositorio, rama y agente, escribir la tarea, iniciarla y cerrar el navegador. El agente trabaja aislado y deja un diff y el resultado de las pruebas para revisar. Nada se fusiona ni se despliega solo. El estado se consulta desde el iPhone sin tener una terminal abierta.

**Diseño propuesto:**

1. **Tarea en el panel.** Nueva tabla `tasks` con id `tsk_…`, proyecto, rama base, agente, instrucción, estado (`queued`, `running`, `waiting_user`, `ready_for_review`, `failed`, `cancelled`), timestamps y resumen. API `POST/GET /api/v1/tasks` y `POST /api/v1/tasks/{id}/cancel`.
2. **Ejecutor en el servidor del proyecto.** Una extensión del Companion, con el usuario de desarrollo y sin sudo. Consulta las tareas por HTTPS de salida con un secreto propio por servidor, así el panel no necesita SSH hacia el servidor.
3. **Aislamiento.** Por cada tarea:
   - crea `git worktree add` en `~/.agentdeck/tasks/<id>` sobre una rama nueva `agentdeck/task-<id>`;
   - no toca el checkout de trabajo;
   - limita tiempo y tamaño de salida.
   Un contenedor sin red de producción sería un segundo nivel de aislamiento, a decidir.
4. **Ejecución persistente.**
   - Lanza el CLI del agente en una sesión tmux `ad_task_<id>`, con los mismos nombres validados que ya usa AgentDeck. Desde Projects el usuario puede abrirla y responder si el agente pregunta algo (`waiting_user`).
   - Las aprobaciones siguen siendo manuales, como en M5.
   - En modo no interactivo, el permiso de cada agente se limita al worktree.
5. **Resultado.** Al terminar:
   - el ejecutor corre las pruebas del proyecto, con un comando declarado en el panel;
   - guarda el diff (`git diff base...agentdeck/task-<id>`), el resultado de las pruebas y un resumen acotados en tamaño;
   - deja la tarea en `ready_for_review`.
   El diff no viaja en notificaciones. Fusionar y desplegar quedan fuera: los hace el usuario con el flujo propio del repositorio.
6. **Consulta desde el iPhone.** El dispositivo vinculado lee `GET /api/v1/tasks` con un permiso de lectura nuevo y explícito en el token. La pantalla de proyecto muestra la tarea y abre su sesión tmux por SSH si hace falta.
7. **Notificaciones reales.** Hace falta:
   - cerrar la aceptación de H2 (alerta APNs real en el iPhone);
   - que el Companion publique eventos de tarea (`task_waiting_user`, `task_ready`) por el canal que ya llega al relay;
   - asociar el dispositivo del panel con su instalación del relay.
   Mientras tanto, el estado se ve al abrir la app.
8. **Límites.**
   - No se ejecutan tareas en servidores marcados como producción.
   - Una tarea por proyecto a la vez.
   - Cancelación que cierra la sesión tmux y conserva el worktree para revisar.
   - El ejecutor nunca hace push ni toca ramas protegidas.
