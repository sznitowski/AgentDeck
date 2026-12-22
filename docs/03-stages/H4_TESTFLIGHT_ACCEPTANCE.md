# H4 — Prueba de aceptación en TestFlight: panel web y vinculación

Objetivo: comprobar en un iPhone real, con una build de TestFlight, que AgentDeck se vincula al panel por HTTPS, importa un servidor y dos proyectos, no duplica nada al repetir, actualiza un perfil que ya existía sin perder su acceso SSH, y que después de actualizarlo se puede conectar a ese servidor.

La prueba **pasa** si todas las filas de las secciones B a F dan el resultado esperado. La sección G es recomendada.

## A. Antes de empezar

| Requisito | Cómo se comprueba |
|---|---|
| Build de TestFlight con esta ronda | En Codemagic corrió primero `ios-unsigned-validation` (compila Swift y pasa todas las pruebas), después `ios-testflight`. En **Settings** aparece la tarjeta **Panel web** |
| Panel desplegado con HTTPS en la VPS | [H4_PANEL_DEPLOYMENT.md](H4_PANEL_DEPLOYMENT.md), pasos 1 a 4, con el health check en `PASS` |
| Tailscale activado en la PC y en el iPhone | La tabla de la sección 5 de esa guía, filas 1 y 4 |
| Perfil existente en el iPhone | En **Servers** ya está la VPS, creada a mano, que conecta con su credencial SSH y tiene la huella aceptada. Anotá su nombre, host, puerto, usuario y método |
| Sin secretos en el panel | Al panel solo se cargan datos de configuración. La clave privada sigue únicamente en el iPhone |

Datos que vas a cargar en el panel (**Importar JSON**, desde la PC). Reemplazá lo que está entre `<>`:

```json
{
  "schemaVersion": 1,
  "servers": [
    {"key": "vps", "name": "<nombre visible>", "host": "<mismo host que en el iPhone>", "port": 22,
     "username": "<mismo usuario que en el iPhone>", "environment": "<development, staging o production: el mismo que en el iPhone>",
     "authMethod": "<privateKey o password: el mismo que en el iPhone>"}
  ],
  "projects": [
    {"server": "vps", "name": "AgentDeck", "path": "/home/<usuario>/AgentDeck",
     "repositoryUrl": "https://github.com/<cuenta>/AgentDeck.git", "branch": "main", "preferredAgent": "claude"},
    {"server": "vps", "name": "<otro proyecto>", "path": "/home/<usuario>/<repositorio>",
     "branch": "main", "preferredAgent": "codex"}
  ]
}
```

Host, puerto y usuario tienen que coincidir con el perfil del iPhone. Así la app lo reconoce y propone asociarlo en lugar de crear otro. Usá también el mismo método SSH. Si difiere, la app conserva el método y la credencial del iPhone y lo avisa en la vista previa («El panel espera … se conserva … con la credencial de este dispositivo»). No es un fallo, pero la prueba sale más limpia con el mismo método. Las rutas tienen que existir en la VPS.

## B. Vinculación

| # | Pasos | Esperado | Resultado |
|---|---|---|---|
| B1 | Panel › **Importar JSON**: pegá el JSON › **Revisar cambios** › **Aplicar 3 cambios** | Vista previa con 1 servidor y 2 proyectos para crear. Después, en **Configuración** se ven los dos proyectos dentro del servidor | |
| B2 | Panel › **Dispositivos** › **Generar código** | Código `XXXX-XXXX-XXXX-XXXX` con cuenta regresiva de 10 minutos | |
| B3 | iPhone › **Settings** › **Panel web**. Dirección: `https://<vps>.<tailnet>.ts.net`, el código y un nombre (por ejemplo «iPhone de prueba») › **Vincular y revisar** | «Vinculado con https://…» y la lista de cambios | |
| B4 | Panel › **Dispositivos** (recargar) | Aparece el iPhone con la fecha de vinculación | |
| B5 | Repetí B3 con el mismo código desde otro dispositivo, o con un código ya vencido | «El código no es válido, ya se usó o venció…» | |

## C. Primera importación

| # | Pasos | Esperado | Resultado |
|---|---|---|---|
| C1 | Mirá la lista de cambios de B3 | Servidor: «Coincide con «<nombre local>» de este dispositivo» y el interruptor **Asociar y conservar su credencial** activado. Proyectos: «Nuevo», con rama y «Agente preferido: Claude Code / Codex (se confirma al detectarlo)» | |
| C2 | **Importar 3 cambios** | «Importación lista»: 1 asociado y 2 nuevos. **No** aparece «necesita que configures su acceso SSH» | |
| C3 | **Servers** | Un solo servidor, sin duplicado y sin el aviso «Falta configurar acceso SSH» | |
| C4 | **Projects** › cada proyecto | La ruta, «Rama de trabajo: main» y «Agente preferido: … (preferencia; la instalación se confirma al detectarlo en Agents)» | |

## D. Repetir la importación

| # | Pasos | Esperado | Resultado |
|---|---|---|---|
| D1 | **Settings** › **Panel web** › **Buscar cambios** | «Ya está todo al día.» | |
| D2 | **Servers** y **Projects** | Siguen siendo 1 servidor y 2 proyectos | |

## E. Actualizar el perfil existente conservando el acceso SSH

| # | Pasos | Esperado | Resultado |
|---|---|---|---|
| E1 | Panel › **Configuración** › **Editar servidor**: cambiá el nombre visible. **Editar** un proyecto: cambiá la rama (por ejemplo `develop`) | Se guardan los dos cambios | |
| E2 | iPhone › **Buscar cambios** | Servidor: «Se actualiza: nombre». Proyecto: «Se actualiza: rama» | |
| E3 | **Importar 2 cambios** | «Importación lista»: 2 actualizados | |
| E4 | **Servers** › el servidor | Muestra el nombre nuevo, sin el aviso «Falta configurar acceso SSH», con **Connect** habilitado y el método de siempre | |

## F. Conectarse después de actualizar

| # | Pasos | Esperado | Resultado |
|---|---|---|---|
| F1 | **Servers** › el servidor › **Connect** | Conecta sin mostrar «Host identity unknown» (la huella ya aceptada no cambió) y muestra «Host verification: Trusted» | |
| F2 | **Open Terminal** › `whoami` y `pwd` | El usuario de la VPS | |
| F3 | **Projects** › el proyecto actualizado | «Rama de trabajo: develop» | |
| F4 | **Agents** con el servidor conectado | Solo figuran como instalados los agentes que la detección encuentra en la VPS. La preferencia del panel no los da por instalados | |

## G. Revocación y cambio de red (recomendado)

| # | Pasos | Esperado | Resultado |
|---|---|---|---|
| G1 | Repetí D1 con datos móviles (Wi-Fi apagado) y de nuevo en Wi-Fi | «Ya está todo al día» en las dos redes | |
| G2 | Panel › **Dispositivos** › **Revocar** el iPhone. En el iPhone, **Buscar cambios** | «Este dispositivo ya no está vinculado: el panel lo revocó…». Servidores y proyectos siguen ahí | |
| G3 | **Buscar cambios** otra vez | Sigue sin poder sincronizar: pide un código nuevo | |
| G4 | **Servers** › **Connect** | Conecta igual: la revocación no toca la credencial SSH ni la huella | |
| G5 | Código nuevo en el panel y vinculá otra vez | «Ya está todo al día»: nada duplicado | |

## Qué anotar

- Número de build, commit, versión de iOS, fecha y red (Wi-Fi o datos) de cada sección.
- El resultado de cada fila: `OK`, o el texto exacto del mensaje y una captura.
- No captures pantallas con claves privadas, contraseñas ni el código de vinculación vigente.

## Si algo falla

- **«No se pudo conectar con el panel»**: revisá que Tailscale esté activo en el iPhone y probá la dirección en Safari. En la VPS, `sudo /opt/agentdeck/tooling/healthcheck.sh`.
- **La vista previa propone crear el servidor en vez de asociarlo**: host, puerto o usuario no coinciden exactamente con el perfil del iPhone. No apliques esa vista previa: cancelá, corregí el servidor en el panel para que coincida y volvé a buscar cambios.
- **Aparece «Falta configurar acceso SSH» en el perfil asociado**: es un defecto de esta ronda (la asociación tiene que conservar la credencial). Anotá los pasos y no cargues la clave otra vez hasta reportarlo.
- **«Host identity unknown» al conectar**: el host del perfil cambió (por ejemplo, el panel tenía otro nombre o IP). No aceptes la huella sin compararla con la de la VPS (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` en la VPS).
