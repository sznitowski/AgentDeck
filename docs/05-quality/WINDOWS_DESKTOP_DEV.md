# Probar AgentDeck en Windows

La misma app de Flutter corre en la PC y se conecta por SSH a la VPS. Sirve para usar AgentDeck en el trabajo diario y para probar cambios en minutos, sin pasar por Codemagic ni TestFlight. El iPhone sigue siendo el destino del producto: TestFlight cierra etapas y cubre lo que solo existe en iOS. Decisión: ADR-024.

## Requisitos (una sola vez)

- Flutter 3.47.5 en `C:\Users\vszni\sdk\flutter` (fuera del PATH).
- **Modo para desarrolladores** de Windows activado: Configuración → Sistema → Para programadores. Flutter crea enlaces simbólicos para los plugins.
- Visual Studio Build Tools con las herramientas de C++ para escritorio y el componente **C++ ATL** (v142, x86 y x64). `flutter_secure_storage_windows` lo necesita (`atlstr.h`).

## Compilar y abrir

Desde la raíz del repositorio, en PowerShell:

```powershell
& C:\Users\vszni\sdk\flutter\bin\flutter.bat build windows --debug
& .\build\windows\x64\runner\Debug\agentdeck.exe
```

La primera compilación tarda unos minutos; las siguientes, segundos. Para cambiar código con recarga en caliente: `flutter run -d windows` (`r` recarga, `R` reinicia, `q` sale).

## Mouse y teclado

- Arrastrar con el mouse desplaza las listas, como el dedo en el iPhone. Para actualizar una pantalla, arrastrá hacia abajo desde el principio de la lista.
- En la terminal, el editor de archivos y el chat del asistente, arrastrar selecciona texto y la rueda desplaza.
- La terminal recibe el texto igual que los campos de texto de Windows: las tildes con la tecla de acento (´ y después la vocal), `~` con AltGr y la tecla `+` en el teclado latinoamericano, `@` con AltGr y la Q, y los códigos Alt como Alt+126. Los métodos de entrada como el chino o el japonés usan el mismo camino, pero no están probados.
- Para ir a una carpeta de tu usuario no hace falta `~`: la terminal de Servers › Open Terminal arranca en tu carpeta personal, así que `cd repos/AgentDeck` alcanza.
- La barra de teclas de la terminal (Esc, Tab, Ctrl+C, Borrar, Enter, flechas, Pegar y un menú con Ctrl y copiar) arranca oculta, porque el teclado ya tiene esas teclas. El botón del teclado, arriba a la derecha, la muestra.
- Atajos de la terminal, los mismos de Windows Terminal:

| Acción | Atajo |
|---|---|
| Copiar lo seleccionado | Ctrl+Shift+C |
| Pegar | Ctrl+V o Ctrl+Shift+V |
| Seleccionar todo | Ctrl+Shift+A |

Ctrl+C, Ctrl+A y las demás combinaciones con Ctrl van al servidor: Ctrl+C corta el comando que está corriendo y Ctrl+A va al principio de la línea.

## Agentes en el servidor

AgentDeck busca los agentes con un comando SSH no interactivo (`claude --version`, `codex --version`) y los lanza dentro de tmux. Si los instalaste sin sudo en `~/.local/bin`, revisá el PATH como explica [Agent providers](../06-research/AGENT_PROVIDERS.md#7-server-path). Para comprobarlo desde la PC: `ssh <usuario>@<servidor> 'claude --version; codex --version'` tiene que mostrar las dos versiones.

Cada agente pide iniciar sesión una sola vez. Hacelo desde la terminal de AgentDeck (Servers › Open Terminal). Claude Code ocupa toda la terminal: el recuadro para escribir (`❯`) queda abajo de todo, aunque arriba haya espacio vacío.

- Claude Code: ejecutá `claude`, abrí en el navegador de la PC el enlace que aparece (seleccionalo con el mouse y copialo con Ctrl+Shift+C) y pegá el código con Ctrl+V.
- Codex: ejecutá `codex login --device-auth`, abrí el enlace e ingresá el código que muestra.
- Asistente de AgentDeck (opcional; usa la API de OpenAI, que se paga aparte): `agentdeck-ai configure`.

## Diferencias con el iPhone

| Tema | Windows | iPhone |
|---|---|---|
| Servidores, SSH, terminal, tmux, archivos, agentes, proyectos | Mismo código | Mismo código |
| Credenciales SSH | Cifradas con DPAPI de Windows para tu usuario, en `%APPDATA%\com.forjaloop\agentdeck\flutter_secure_storage.dat` | Keychain |
| Notificaciones push | No disponibles | APNs |
| Teclado y segundo plano | De escritorio | Se prueban en el iPhone |
| Vinculación con el panel | El panel registra el equipo como iOS; poné un nombre como «PC» | iOS |

Las credenciales que guardes en la PC quedan protegidas por tu cuenta de Windows, como cualquier otra clave de la PC.
