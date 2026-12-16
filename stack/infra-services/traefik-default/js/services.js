/* ==========================================================================
 * services.js - service list + Traefik discovery for the Home tab.
 *
 * The Home tab shows the services routed through this gateway in two ways:
 *
 *  1. LIVE - the page probes the Traefik REST API and builds the table from
 *     the routers/services it finds. To enable this, expose the API, e.g.
 *     add "--api.insecure=true" to the traefik command (dev only) or route
 *     /api through a dedicated router. Candidate bases tried, in order:
 *       - <this origin>/api          (API routed through this gateway)
 *       - http://<host>:8080/api     (Traefik's default API port)
 *
 *  2. STATIC - if no API answers, the built-in list below is shown instead.
 *     EDIT FALLBACK_SERVICES to add, remove or correct services; no restart
 *     of Traefik or nginx is needed, just reload the page.
 * ========================================================================== */

"use strict";

/* ---------------------------- static list -------------------------------- */

const FALLBACK_SERVICES = [
  // Each entry:
  //   app       - display name shown in the "App name" column
  //   host      - hostname Traefik routes for this app
  //   ports     - container ports behind the routes (shown as badges)
  //   endpoints - Access column buttons: { label, url }
  {
    app: "Pixtor",
    host: "pixtor-victus.local",
    ports: [3001, 3000],
    endpoints: [
      { label: "HTTP", url: "http://pixtor-victus.local" },
      { label: "HTTPS", url: "https://pixtor-victus.local" },
      { label: "API", url: "http://pixtor-victus.local/api" },
    ],
  },
  {
    app: "Media Indexer",
    host: "media-indexer-victus.local",
    ports: [2345],
    endpoints: [
      { label: "HTTP", url: "http://media-indexer-victus.local" },
      { label: "HTTPS", url: "https://media-indexer-victus.local" },
    ],
  },
  {
    app: "Plex",
    host: "plex-zbox.local",
    ports: [32400],
    endpoints: [
      { label: "HTTP", url: "http://plex-zbox.local" },
      { label: "HTTPS", url: "https://plex-zbox.local" },
    ],
  },
  {
    app: "Jellyfin",
    host: "jellyfin-zbox.local",
    ports: [8096],
    endpoints: [
      { label: "HTTP", url: "http://jellyfin-zbox.local" },
      { label: "HTTPS", url: "https://jellyfin-zbox.local" },
    ],
  },
];

/* ---------------------------- discovery ---------------------------------- */

const API_BASES = [
  location.origin + "/api",
  "http://" + location.hostname + ":8080/api",
];

function fetchJSON(url, timeoutMs) {
  const ctrl = new AbortController();
  const timer = setTimeout(function () { ctrl.abort(); }, timeoutMs || 2500);
  return fetch(url, { signal: ctrl.signal, cache: "no-store" })
    .then(function (res) {
      if (!res.ok) throw new Error("HTTP " + res.status);
      return res.json();
    })
    .finally(function () { clearTimeout(timer); });
}

/* Pull the container port out of a service entry (shapes vary by version). */
function extractPort(svc) {
  const urls = [];
  if (svc && typeof svc.serverUrl === "string") urls.push(svc.serverUrl);
  const lb = svc && svc.loadBalancer;
  if (lb && Array.isArray(lb.servers)) {
    lb.servers.forEach(function (s) {
      if (s && typeof s.url === "string") urls.push(s.url);
    });
  }
  for (const u of urls) {
    const m = u.match(/:(\d{1,5})(?:\/|$)/);
    if (m) return Number(m[1]);
  }
  return null;
}

/* Router -> service lookup; matches with or without the "@provider" suffix. */
function findService(name, services) {
  if (!services || typeof services !== "object") return null;
  if (services[name]) return services[name];
  const bare = String(name).split("@")[0];
  for (const key of Object.keys(services)) {
    if (key.split("@")[0] === bare) return services[key];
  }
  return null;
}

/* "pixtor-ui@docker" -> "pixtor"; falls back to the first host label. */
function appName(serviceName, host) {
  let n = String(serviceName || "").split("@")[0];
  n = n.replace(/-(ui|api|secure|web|websecure|internal|root)$/i, "");
  return n || String(host).split(".")[0];
}

/* Build table rows from /api/http/routers + /api/http/services responses. */
function parseRouters(rawRouters, rawServices) {
  const routers = rawRouters && (rawRouters.routers || rawRouters);
  const services = rawServices && (rawServices.services || rawServices);
  if (!routers || typeof routers !== "object") return [];

  const byHost = new Map();

  for (const routerName of Object.keys(routers)) {
    const router = routers[routerName];
    if (!router || typeof router !== "object") continue;
    const rule = String(router.rule || "");
    const hostMatch = rule.match(/Host\(`([^`]+)`\)/i);
    if (!hostMatch) continue; // catch-all / non-host rules (default page, api@internal)

    const host = hostMatch[1].toLowerCase();
    const pathMatch = rule.match(/PathPrefix\(`([^`]+)`\)/i);
    const path = pathMatch ? pathMatch[1] : "/";

    const entrypoints = Array.isArray(router.entrypoints) ? router.entrypoints : [];
    const schemes = [];
    if (entrypoints.indexOf("web") !== -1) schemes.push("http");
    if (entrypoints.indexOf("websecure") !== -1 || entrypoints.indexOf("webssl") !== -1) schemes.push("https");

    const svcName = router.service != null ? String(router.service) : routerName;
    const port = extractPort(findService(svcName, services));

    let group = byHost.get(host);
    if (!group) {
      group = { app: new Set(), ports: new Set(), endpoints: new Map() };
      byHost.set(host, group);
    }
    const app = appName(svcName, host);
    if (app) group.app.add(app);
    if (port != null) group.ports.add(port);

    schemes.forEach(function (scheme) {
      const key = scheme + path;
      if (!group.endpoints.has(key)) {
        group.endpoints.set(key, {
          label: path === "/" ? (scheme === "http" ? "HTTP" : "HTTPS") : path,
          url: scheme + "://" + host + (path === "/" ? "" : path),
        });
      }
    });
  }

  return Array.from(byHost.entries())
    .sort(function (a, b) { return a[0].localeCompare(b[0]); })
    .map(function (entry) {
      const host = entry[0];
      const g = entry[1];
      return {
        app: Array.from(g.app).join(", ") || host.split(".")[0],
        host: host,
        ports: Array.from(g.ports).sort(function (a, b) { return a - b; }),
        endpoints: Array.from(g.endpoints.values()),
      };
    });
}

/* Probe every API base; first base that returns host routers wins.
 * Returns { rows, source: "live" | "static", detail }. */
async function discoverServices() {
  const probes = API_BASES.map(async function (base) {
    const results = await Promise.all([
      fetchJSON(base + "/http/routers"),
      fetchJSON(base + "/http/services"),
    ]);
    return { base: base, rows: parseRouters(results[0], results[1]) };
  });

  const settled = await Promise.allSettled(probes);
  for (const r of settled) {
    if (r.status === "fulfilled" && r.value.rows.length > 0) {
      return { rows: r.value.rows, source: "live", detail: r.value.base };
    }
  }
  return { rows: FALLBACK_SERVICES, source: "static", detail: "" };
}

window.GatewayServices = {
  discoverServices: discoverServices,
  FALLBACK_SERVICES: FALLBACK_SERVICES,
};
