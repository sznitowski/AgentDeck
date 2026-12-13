# AgentDeck desde el iPhone

La versión 0.1.0 (3), commit `a52ce4d`, pasó la firma y se abrió en un iPhone por TestFlight según el propietario. Sigue pendiente recibir un push APNs real con la VPS actualizada. Estas mejoras mantienen esa comprobación pendiente.

## Conexión, proyectos y asistentes

1. En el inicio de AgentDeck, abrí **Servidores** y tocá **+**. Cargá el nombre visible, la IP o dominio, el puerto SSH y el usuario Linux. Usá el método de acceso del servidor y verificá la huella.
2. En **Projects**, tocá **+**. Elegí el servidor y la ruta absoluta de un repositorio que ya existe en Linux.
3. Para hablar con un agente de código, abrí el proyecto y usá el agente instalado en ese servidor por su terminal tmux. El repositorio, los permisos y la autenticación pertenecen a esa sesión.
4. Para hacer consultas por API, desplegá la release del servidor y ejecutá `agentdeck-ai configure` en su terminal con el mismo usuario Linux que usa el iPhone. El servidor pide la clave con entrada oculta y la guarda en `~/.config/agentdeck/openai.key` con permisos 0600. Creá la clave de un proyecto de OpenAI con acceso a Responses y facturación habilitada.
5. En AgentDeck, conectá el servidor y abrí **Asistente IA**. La app transmite por SSH únicamente los mensajes enviados explícitamente y hasta los últimos tres intercambios. El servidor llama a la API oficial por HTTPS. La conversación visible permanece en memoria hasta cerrar la pantalla. La API recibe `store: false`. Aplican los controles de datos del proyecto en OpenAI.

El asistente de API responde preguntas y analiza el texto que pegues. Los agentes de código existentes siguen disponibles en el proyecto. Las dos superficies tienen permisos distintos y la API no recibe herramientas de shell ni acceso al repositorio.

## Agente de código con OpenAI API

Si querés que **Codex** lea y trabaje en el repositorio del servidor usando facturación de la API, usá el proveedor Codex que ya está en AgentDeck. Con Codex CLI instalado y la clave configurada en ese usuario, ejecutá:

```bash
codex login --with-api-key < "$HOME/.config/agentdeck/openai.key"
codex login status
```

Este inicio de sesión selecciona autenticación por API para Codex CLI de ese usuario. Después abrí **Projects → tu proyecto → Codex** en AgentDeck. El agente trabaja en el directorio del proyecto y las aprobaciones se responden en su terminal. Ver [autenticación de Codex por API](https://developers.openai.com/cookbook/examples/codex/build_code_review_with_codex_sdk).

## Claude y ChatGPT web

- Claude Code Remote Control conecta una sesión compatible del servidor con `claude.ai/code` y Claude móvil. Iniciá sesión en Claude Code con la cuenta habilitada y ejecutá `claude --remote-control` desde el repositorio o `/remote-control` dentro de una sesión existente. Ver [Claude Code Remote Control](https://code.claude.com/docs/en/remote-control).
- Codex web puede trabajar en un repositorio GitHub autorizado en su propio entorno cloud. Una conexión a sesiones de AgentDeck desde ChatGPT o Claude web requiere un conector MCP remoto autenticado con herramientas delimitadas. La presente beta conserva tmux sobre SSH para el control local. Ver [ChatGPT y MCP](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) y [Claude y MCP](https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp).
- La skill oficial de diseño está en `.claude/skills/frontend-design`. En Claude Code abierto en el repositorio, invocá `/frontend-design` para revisar las pantallas de Flutter.

## Entrega privada en TestFlight

Configurá el webhook del repositorio desde Codemagic. Para lanzar una beta desde el iPhone, creá una release **sin borrador** en GitHub desde Safari y usá un tag nuevo como `ios-beta-0.1.0-4` apuntando al commit que querés probar. El patrón `ios-beta-*` dispara el workflow firmado. En App Store Connect revisá que el grupo interno **Prueba personal** tenga distribución automática y solo tu cuenta. Si Apple vuelve a pedir la declaración de cifrado, completala en TestFlight para esa compilación.

## Despliegue de AgentDeck en la VPS

El workflow **Deploy AgentDeck VPS** arranca desde **GitHub → Actions → Run workflow**, una vez fusionado a `main`. La configuración inicial del servidor requiere un administrador:

- Ejecutá el `provision.sh` actualizado en la VPS con el usuario de desarrollo y la configuración Caddy que ya usa el servidor. Refresca el instalador y agrega el receptor firmado en `/opt/agentdeck/tooling/receive-signed-release.sh`.
- Generá una clave RSA de despliegue independiente de 2048 bits. Instalá su clave pública PEM en `/etc/agentdeck/release-signing.pub`, como root y modo 0644.
- Usá una cuenta Linux dedicada con una clave SSH de CI independiente. Asigná esa clave con `restrict,command="/usr/bin/sudo -n /opt/agentdeck/tooling/receive-signed-release.sh"` en `authorized_keys`. Permití con `visudo` únicamente ese binario con la regla de argumentos vacía (`""` en sudoers) para esa cuenta, con `NOPASSWD`. No compartas la clave personal de acceso SSH. El receptor verifica la firma antes de pasar el paquete al instalador y éste comprueba salud y revierte si falla.
- En GitHub creá el entorno `agentdeck-production`, limitado a `main`, y cargá las variables `VPS_HOST` y `VPS_DEPLOY_USER`. Cargá los secretos `VPS_KNOWN_HOSTS` con la clave de host verificada, `VPS_DEPLOY_SSH_KEY` con la clave SSH de CI y `VPS_RELEASE_SIGNING_KEY` con la clave RSA que firma paquetes.
- Desde Safari podés ejecutar el workflow y ver el resultado. Un cambio solo de Flutter puede ir a TestFlight sin desplegar el servidor. Después del primer despliegue de esta versión, configurá OpenAI en el servidor. La configuración APNs continúa administrada por su propio procedimiento.

El workflow despliega el Companion y el relay de **AgentDeck**. Cada repositorio que administrás desde AgentDeck conserva su propio flujo de producción.

## Verificación local

Flutter analyze sin incidencias y 260 pruebas Flutter aprobadas, incluida una prueba de navegación a 390 × 844. Suites de Python y respuestas de la API con proveedor simulado. YAML parseado y scripts Bash comprobados. El paquete de servidor se generó y una firma local válida se verificó; con un archivo cambiado, la misma firma se rechazó. El nuevo build de iOS, las credenciales reales y el despliegue remoto quedan por verificar.