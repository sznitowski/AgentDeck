"use strict";

// All data is rendered with textContent / DOM nodes, never innerHTML.

const AGENTS = { claude: "Claude Code", codex: "Codex", opencode: "OpenCode", antigravity: "Antigravity" };
const ENVIRONMENTS = { development: "Desarrollo", staging: "Staging", production: "Producción" };
const AUTH = { privateKey: "clave privada", password: "contraseña" };
const EXAMPLE = {
  schemaVersion: 1,
  servers: [
    { key: "lab", name: "VPS de laboratorio", host: "lab.example.com", port: 22, username: "dev",
      environment: "development", authMethod: "privateKey" },
  ],
  projects: [
    { server: "lab", name: "API", path: "/home/dev/api", repositoryUrl: "https://github.com/example/api.git",
      branch: "main", preferredAgent: "claude" },
    { server: "lab", name: "Sitio", path: "/home/dev/sitio", repositoryUrl: "git@github.com:example/sitio.git",
      branch: "develop", preferredAgent: "codex" },
  ],
};

const $ = (id) => document.getElementById(id);
const state = { servers: [], projects: [], codeTimer: null };

function el(tag, attrs, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs || {})) {
    if (value === null || value === undefined || value === false) continue;
    if (key === "class") node.className = value;
    else if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
    else node.setAttribute(key, value === true ? "" : value);
  }
  for (const child of children.flat()) {
    if (child === null || child === undefined || child === false) continue;
    node.append(child instanceof Node ? child : document.createTextNode(String(child)));
  }
  return node;
}

async function api(method, path, body) {
  const options = { method, credentials: "same-origin", headers: { "X-AgentDeck-Panel": "1", Accept: "application/json" } };
  if (body !== undefined) {
    options.headers["Content-Type"] = "application/json";
    options.body = JSON.stringify(body);
  }
  let response;
  try {
    response = await fetch(path, options);
  } catch (_) {
    return { status: 0, data: { error: "network" } };
  }
  const data = await response.json().catch(() => ({}));
  if (response.status === 401 && path !== "/api/v1/session") showLogin();
  return { status: response.status, data };
}

function errorText(result) {
  const { data, status } = result;
  if (status === 0) return "No hay conexión con el panel.";
  if (data.errors && data.errors.length) {
    return data.errors.map((e) => (e.path ? `${fieldLabel(e.path)}: ` : "") + e.message).join(" ");
  }
  if (data.message) return data.message;
  if (status === 429) return "Demasiados intentos. Esperá un minuto.";
  if (status === 403) return "El navegador no envió la solicitud desde este panel.";
  return "No se pudo guardar. Revisá los datos e intentá de nuevo.";
}

function fieldLabel(path) {
  const labels = { name: "Nombre", host: "Host", port: "Puerto", username: "Usuario", path: "Ruta",
    repositoryUrl: "Repositorio", branch: "Rama", preferredAgent: "Agente", serverId: "Servidor" };
  return labels[path] || path;
}

function toast(message) {
  const node = $("toast");
  node.textContent = message;
  node.hidden = false;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => { node.hidden = true; }, 3500);
}

// -- session --------------------------------------------------------------

function showLogin(message) {
  $("app").hidden = true;
  $("login").hidden = false;
  $("login-error").textContent = message || "";
  $("login-password").focus();
}

async function boot() {
  const { data } = await api("GET", "/api/v1/session");
  if (data.authenticated) return showApp();
  showLogin(data.ownerConfigured === false
    ? "Todavía no hay contraseña. Definila en el servidor con agentdeck-panel set-password."
    : "");
}

$("login-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const result = await api("POST", "/api/v1/session", { password: $("login-password").value });
  $("login-password").value = "";
  if (result.status === 200) return showApp();
  $("login-error").textContent = result.status === 401 ? "Contraseña incorrecta." : errorText(result);
});

$("logout").addEventListener("click", async () => {
  await api("DELETE", "/api/v1/session");
  showLogin();
});

function showApp() {
  $("login").hidden = true;
  $("app").hidden = false;
  route();
}

window.addEventListener("hashchange", route);

function route() {
  const view = (location.hash || "#resumen").slice(1);
  const known = ["resumen", "importar", "dispositivos"].includes(view) ? view : "resumen";
  for (const section of document.querySelectorAll(".view")) section.hidden = section.id !== `view-${known}`;
  for (const link of document.querySelectorAll(".topbar nav a")) {
    if (link.dataset.view === known) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
  if (known === "resumen") loadOverview();
  if (known === "dispositivos") loadDevices();
}

// -- configuration ----------------------------------------------------------

async function loadOverview() {
  const [overview, servers, projects] = await Promise.all([
    api("GET", "/api/v1/overview"), api("GET", "/api/v1/servers"), api("GET", "/api/v1/projects"),
  ]);
  if (overview.status !== 200) return;
  state.servers = servers.data.servers || [];
  state.projects = projects.data.projects || [];
  renderAttention(overview.data);
  renderServers();
}

function renderAttention(overview) {
  const box = $("attention");
  box.replaceChildren();
  const items = overview.attention || [];
  box.classList.toggle("clear", items.length === 0);
  if (items.length === 0) {
    box.append(el("h2", null, "Todo listo para importar"),
      el("p", null, `${overview.counts.servers} servidores y ${overview.counts.projects} proyectos. Si cambiaste algo, actualizalo desde el iPhone en Ajustes › Panel web.`));
    return;
  }
  box.append(el("h2", null, items.length === 1 ? "Falta 1 cosa" : `Faltan ${items.length} cosas`),
    el("ul", null, items.map((item) => el("li", null, item.message))));
}

function renderServers() {
  const container = $("servers");
  container.replaceChildren();
  if (state.servers.length === 0) {
    container.append(el("p", { class: "lead" }, "Todavía no hay servidores. Agregá el primero o importá un JSON."));
    return;
  }
  for (const server of state.servers) {
    const projects = state.projects.filter((p) => p.serverId === server.id);
    container.append(el("article", { class: "server" },
      el("div", { class: "server-head" },
        el("h3", null, server.name),
        el("span", { class: "server-meta" }, `${server.username}@${server.host}:${server.port}`),
        el("span", { class: server.environment === "production" ? "badge production" : "badge" }, ENVIRONMENTS[server.environment]),
        el("span", { class: "server-auth" }, `Acceso por ${AUTH[server.authMethod]}`),
        el("span", { class: "spacer" }),
        el("button", { onclick: () => openServer(server) }, "Editar servidor")),
      projects.length
        ? el("ul", { class: "projects" }, projects.map(projectRow))
        : el("p", { class: "empty" }, "Sin proyectos en este servidor.")));
  }
}

function projectRow(project) {
  const missing = [];
  if (!project.repositoryUrl) missing.push("repositorio");
  if (!project.branch) missing.push("rama");
  if (!project.preferredAgent) missing.push("agente");
  return el("li", { class: "project" },
    el("span", { class: "name" }, project.name),
    el("span", { class: "detail" },
      el("span", { class: "mono" }, project.path),
      project.branch ? [" en ", el("span", { class: "mono" }, project.branch)] : null,
      project.preferredAgent ? `, prefiere ${AGENTS[project.preferredAgent]}` : null,
      missing.length ? el("span", { class: "missing" }, `. Falta ${missing.join(", ")}`) : null),
    el("button", { onclick: () => openProject(project) }, "Editar"));
}

function bindDialog(dialog, onSave, onDelete) {
  const form = dialog.querySelector("form");
  const error = form.querySelector(".form-error");
  form.onsubmit = async (event) => {
    if (event.submitter && event.submitter.value === "cancel") return;
    event.preventDefault();
    error.textContent = "";
    const result = await onSave(Object.fromEntries(new FormData(form)));
    if (result.status >= 200 && result.status < 300) {
      dialog.close();
      loadOverview();
    } else {
      error.textContent = errorText(result);
    }
  };
  const remove = form.querySelector("[data-delete]");
  remove.hidden = !onDelete;
  remove.onclick = onDelete ? async () => {
    if (!(await onDelete())) return;
    dialog.close();
    loadOverview();
  } : null;
  error.textContent = "";
  dialog.showModal();
}

function openServer(server) {
  const dialog = $("server-dialog");
  const form = $("server-form");
  form.reset();
  $("server-title").textContent = server ? "Editar servidor" : "Agregar servidor";
  if (server) for (const key of ["name", "host", "port", "username", "environment", "authMethod"]) form.elements[key].value = server[key];
  bindDialog(dialog, (data) => {
    data.port = Number(data.port);
    return server ? api("PUT", `/api/v1/servers/${server.id}`, data) : api("POST", "/api/v1/servers", data);
  }, server ? async () => {
    const count = state.projects.filter((p) => p.serverId === server.id).length;
    const extra = count ? ` y sus ${count} proyectos` : "";
    if (!confirm(`¿Eliminar ${server.name}${extra}? Los dispositivos vinculados lo verán como eliminado en la próxima actualización.`)) return false;
    const result = await api("DELETE", `/api/v1/servers/${server.id}`);
    toast(result.status === 200 ? "Servidor eliminado." : errorText(result));
    return result.status === 200;
  } : null);
}

function openProject(project) {
  if (state.servers.length === 0) return toast("Primero agregá un servidor.");
  const dialog = $("project-dialog");
  const form = $("project-form");
  form.reset();
  const select = form.elements.serverId;
  select.replaceChildren(...state.servers.map((s) => el("option", { value: s.id }, s.name)));
  $("project-title").textContent = project ? "Editar proyecto" : "Agregar proyecto";
  if (project) {
    for (const key of ["name", "serverId", "path", "repositoryUrl", "branch", "preferredAgent"]) form.elements[key].value = project[key] || "";
  }
  bindDialog(dialog, (data) => {
    for (const key of ["repositoryUrl", "branch", "preferredAgent"]) if (!data[key]) data[key] = null;
    return project ? api("PUT", `/api/v1/projects/${project.id}`, data) : api("POST", "/api/v1/projects", data);
  }, project ? async () => {
    if (!confirm(`¿Eliminar el proyecto ${project.name}? No se borra nada en el servidor Linux.`)) return false;
    const result = await api("DELETE", `/api/v1/projects/${project.id}`);
    toast(result.status === 200 ? "Proyecto eliminado." : errorText(result));
    return result.status === 200;
  } : null);
}

$("add-server").addEventListener("click", () => openServer(null));
$("add-project").addEventListener("click", () => openProject(null));

// -- import -----------------------------------------------------------------

$("import-example").addEventListener("click", () => {
  $("import-text").value = JSON.stringify(EXAMPLE, null, 2);
});

$("import-preview").addEventListener("click", () => runImport(false));

async function runImport(apply) {
  const out = $("import-result");
  out.replaceChildren();
  let document_;
  try {
    document_ = JSON.parse($("import-text").value);
  } catch (error) {
    out.append(el("div", { class: "errors" }, el("p", null, "El texto no es JSON válido: " + error.message)));
    return;
  }
  const result = await api("POST", apply ? "/api/v1/import/apply" : "/api/v1/import/preview", document_);
  const plan = result.data;
  if (!plan || !Array.isArray(plan.servers)) {
    out.append(el("div", { class: "errors" }, el("p", null, errorText(result))));
    return;
  }
  if (plan.errors && plan.errors.length) {
    out.append(el("div", { class: "errors" }, el("p", null, "Corregí estos puntos antes de importar:"),
      el("ul", null, plan.errors.map((e) => el("li", null, `${e.path || "documento"}: ${e.message}`)))));
    return;
  }
  if (apply) {
    toast("Importación aplicada.");
    out.append(el("p", null, `Listo. Revisión ${plan.revision}. Actualizá desde el iPhone para traer los cambios.`));
    return;
  }
  const labels = { create: "Se crea", update: "Se actualiza", unchanged: "Sin cambios" };
  const rows = [
    ...plan.servers.map((e) => ["Servidor", e.record.name, e]),
    ...plan.projects.map((e) => ["Proyecto", `${e.record.name} en ${e.serverName}`, e]),
  ];
  const pending = rows.filter(([, , e]) => e.action !== "unchanged").length;
  out.append(el("div", { class: "plan" },
    el("table", null,
      el("thead", null, el("tr", null, el("th", null, "Tipo"), el("th", null, "Registro"), el("th", null, "Campos"), el("th", null, "Resultado"))),
      el("tbody", null, rows.map(([kind, name, entry]) => el("tr", null,
        el("td", null, kind), el("td", null, name),
        el("td", null, entry.action === "unchanged" ? "" : entry.changes.join(", ")),
        el("td", { class: `action-${entry.action}` }, labels[entry.action]))))),
    el("div", { class: "actions plan-actions" },
      pending
        ? el("button", { class: "primary", onclick: () => runImport(true) }, `Aplicar ${pending} cambios`)
        : el("p", null, "No hay nada nuevo para aplicar."))));
}

// -- devices ------------------------------------------------------------------

$("new-code").addEventListener("click", async () => {
  const result = await api("POST", "/api/v1/pairing-codes");
  if (result.status !== 201) return toast(errorText(result));
  const box = $("code-box");
  box.hidden = false;
  box.classList.remove("expired");
  $("code").textContent = result.data.code;
  const expires = Date.parse(result.data.expiresAt);
  clearInterval(state.codeTimer);
  const tick = () => {
    const left = Math.max(0, Math.round((expires - Date.now()) / 1000));
    if (left === 0) {
      clearInterval(state.codeTimer);
      box.classList.add("expired");
      $("code-expiry").textContent = "Venció. Generá otro código.";
      return;
    }
    $("code-expiry").textContent = `Vence en ${Math.floor(left / 60)}:${String(left % 60).padStart(2, "0")}`;
  };
  tick();
  state.codeTimer = setInterval(tick, 1000);
  loadDevices();
});

async function loadDevices() {
  const result = await api("GET", "/api/v1/devices");
  const list = $("devices");
  list.replaceChildren();
  const devices = result.data.devices || [];
  if (devices.length === 0) {
    list.append(el("li", null, "Ningún dispositivo vinculado."));
    return;
  }
  for (const device of devices) {
    list.append(el("li", null,
      el("span", { class: "grow" }, device.name,
        el("small", null, `${device.platform === "ios" ? "iPhone" : "Android"} vinculado el ${new Date(device.pairedAt).toLocaleString()}`),
        el("small", null, device.lastSyncAt ? `Última actualización: ${new Date(device.lastSyncAt).toLocaleString()}` : "Todavía no trajo la configuración.")),
      el("button", { class: "danger", onclick: async () => {
        if (!confirm(`¿Revocar ${device.name}? Va a necesitar un código nuevo para volver a actualizar.`)) return;
        const revoked = await api("DELETE", `/api/v1/devices/${device.id}`);
        toast(revoked.status === 200 ? "Dispositivo revocado." : errorText(revoked));
        loadDevices();
      } }, "Revocar")));
  }
}

boot();
