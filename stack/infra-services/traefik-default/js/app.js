/* ==========================================================================
 * app.js - UI wiring for the Traefik gateway default site.
 *
 * Sections:
 *   1. request facts        - fills the "This request" card
 *   2. services table       - Home tab: discovery + rendering
 *   3. copy buttons         - clipboard for the code blocks
 *   4. label generator      - Expose tab: docker-compose label builder
 *   5. tab hash sync        - keeps the active tab in the URL hash
 * ========================================================================== */

"use strict";

(function () {
  const $ = function (id) { return document.getElementById(id); };

  /* ------------------------- 1. request facts --------------------------- */
  const loc = window.location;
  const fUrl = $("f-url"), fHost = $("f-host"), fProto = $("f-proto");
  if (fUrl) fUrl.textContent = loc.href;
  if (fHost) fHost.textContent = loc.host;
  if (fProto) {
    fProto.textContent = loc.protocol === "https:"
      ? "HTTPS (websecure, port " + (loc.port || "443") + ")"
      : "HTTP (web, port " + (loc.port || "80") + ")";
  }

  /* ------------------------- 2. services table -------------------------- */
  const tbody = $("svc-rows");
  const statusBadge = $("discovery-status");
  const noteEl = $("svc-note");

  function portBadge(port) {
    const b = document.createElement("span");
    b.className = "badge port me-1";
    b.textContent = ":" + port;
    return b;
  }

  function endpointButton(ep) {
    const a = document.createElement("a");
    const secure = ep.url.indexOf("https://") === 0;
    a.className = "btn btn-sm me-1 mb-1 " + (secure ? "btn-primary" : "btn-outline-secondary");
    a.href = ep.url;
    a.target = "_blank";
    a.rel = "noopener";
    a.textContent = ep.label;
    return a;
  }

  function renderRows(rows) {
    tbody.textContent = "";
    if (!rows.length) {
      const tr = document.createElement("tr");
      const td = document.createElement("td");
      td.colSpan = 4;
      td.className = "text-body-secondary";
      td.textContent = "No services found.";
      tr.appendChild(td);
      tbody.appendChild(tr);
      return;
    }
    rows.forEach(function (row) {
      const tr = document.createElement("tr");

      const tdApp = document.createElement("td");
      tdApp.className = "fw-semibold";
      tdApp.textContent = row.app;
      tr.appendChild(tdApp);

      const tdHost = document.createElement("td");
      const code = document.createElement("code");
      code.textContent = row.host;
      tdHost.appendChild(code);
      tr.appendChild(tdHost);

      const tdPorts = document.createElement("td");
      if (row.ports.length) {
        row.ports.forEach(function (p) { tdPorts.appendChild(portBadge(p)); });
      } else {
        tdPorts.textContent = "\u2014";
      }
      tr.appendChild(tdPorts);

      const tdAccess = document.createElement("td");
      row.endpoints.forEach(function (ep) { tdAccess.appendChild(endpointButton(ep)); });
      tr.appendChild(tdAccess);

      tbody.appendChild(tr);
    });
  }

  function renderStats(rows) {
    let http = 0, https = 0;
    rows.forEach(function (r) {
      r.endpoints.forEach(function (ep) {
        if (ep.url.indexOf("https://") === 0) https++; else http++;
      });
    });
    $("stat-services").textContent = String(rows.length);
    $("stat-http").textContent = String(http);
    $("stat-https").textContent = String(https);
  }

  async function refreshServices() {
    if (statusBadge) {
      statusBadge.className = "badge text-bg-secondary";
      statusBadge.textContent = "discovering\u2026";
    }
    try {
      const result = await window.GatewayServices.discoverServices();
      renderRows(result.rows);
      renderStats(result.rows);
      if (result.source === "live") {
        statusBadge.className = "badge text-bg-success";
        statusBadge.textContent = "live \u00b7 Traefik API";
        noteEl.textContent = "Discovered from the Traefik API at " + result.detail +
          ". Routes appear here as soon as Traefik picks them up.";
      } else {
        statusBadge.className = "badge text-bg-warning";
        statusBadge.textContent = "static list";
        noteEl.textContent = "Traefik API unreachable \u2014 showing the built-in list. " +
          "Edit js/services.js to change it, or expose the Traefik API for live discovery.";
      }
    } catch (err) {
      if (statusBadge) {
        statusBadge.className = "badge text-bg-danger";
        statusBadge.textContent = "error";
      }
      noteEl.textContent = "Discovery failed: " + err.message;
    }
  }

  const refreshBtn = $("refresh-btn");
  if (refreshBtn) refreshBtn.addEventListener("click", refreshServices);
  refreshServices();

  /* ------------------------- 3. copy buttons ---------------------------- */
  function fallbackCopy(text) {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    try { document.execCommand("copy"); } catch (e) { /* ignore */ }
    document.body.removeChild(ta);
  }

  document.querySelectorAll("button.copy").forEach(function (btn) {
    btn.addEventListener("click", function () {
      const text = document.getElementById(btn.dataset.target).innerText;
      const done = function () {
        btn.textContent = "Copied";
        setTimeout(function () { btn.textContent = "Copy"; }, 1500);
      };
      // navigator.clipboard only exists on HTTPS or localhost
      if (navigator.clipboard && window.isSecureContext) {
        navigator.clipboard.writeText(text).then(done, function () { fallbackCopy(text); done(); });
      } else {
        fallbackCopy(text);
        done();
      }
    });
  });

  /* ------------------------- 4. label generator ------------------------- */
  (function () {
    const BT = "`";
    const nameEl = $("g-name"), subEl = $("g-sub"), domEl = $("g-dom"), netEl = $("g-net");
    const httpEl = $("g-http"), httpsEl = $("g-https");
    const mapsEl = $("g-maps"), msgEl = $("g-msg"), outEl = $("gen-out");
    const PLACEHOLDER = "# Fill in the form to generate labels";

    function slug(s) {
      return String(s).toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
    }

    function normPath(p) {
      p = p.trim();
      if (!p || p === "/") return "/";
      if (p.charAt(0) !== "/") p = "/" + p;
      return p.replace(/\/+$/, "") || "/";
    }

    function addRow(path, port) {
      const row = document.createElement("div");
      row.className = "map";
      row.innerHTML =
        '<input type="text" class="form-control form-control-sm m-path" aria-label="Path prefix" placeholder="/" spellcheck="false">' +
        '<input type="number" class="form-control form-control-sm m-port" aria-label="Container port" placeholder="8080" min="1" max="65535">' +
        '<button type="button" class="btn btn-sm btn-outline-secondary m-del" aria-label="Remove mapping">Remove</button>';
      row.querySelector(".m-path").value = path || "";
      row.querySelector(".m-port").value = port || "";
      mapsEl.appendChild(row);
    }

    function show(text, isErr) {
      msgEl.textContent = text;
      msgEl.className = "msg" + (isErr ? " err" : "");
      outEl.textContent = PLACEHOLDER;
    }

    function update() {
      const name = slug(nameEl.value);
      subEl.placeholder = name || "myapp";
      if (!name) return show("Enter a service name.", false);

      const sub = subEl.value.trim().toLowerCase() || name;
      const dom = domEl.value.trim().toLowerCase().replace(/^\.+|\.+$/g, "");
      const host = dom ? sub + "-" + dom : sub;
      if (!/^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/.test(host)) {
        return show('Host "' + host + '" has invalid characters. Use letters, digits, dots and hyphens.', true);
      }

      const net = netEl.value.trim();
      if (!net) return show("Enter the Docker network name.", true);
      if (!httpEl.checked && !httpsEl.checked) return show("Select HTTP, HTTPS, or both.", true);

      const rows = mapsEl.querySelectorAll(".map");
      const maps = [], seen = {};
      for (let i = 0; i < rows.length; i++) {
        const rawPath = rows[i].querySelector(".m-path").value;
        const rawPort = rows[i].querySelector(".m-port").value.trim();
        const path = normPath(rawPath);
        if (!/^\/[A-Za-z0-9._~\/-]*$/.test(path)) {
          return show("Mapping " + (i + 1) + ": path can only contain letters, digits and . _ ~ / -", true);
        }
        if (rawPort === "") return show("Enter a container port for mapping " + (i + 1) + ".", false);
        const port = Number(rawPort);
        if (!/^\d+$/.test(rawPort) || port < 1 || port > 65535) {
          return show("Mapping " + (i + 1) + ": port must be a number from 1 to 65535.", true);
        }
        if (seen[path]) return show('Path "' + path + '" is used by more than one mapping.', true);
        seen[path] = true;
        maps.push({ path: path, port: port });
      }

      // Unique service/router names
      const used = {};
      maps.forEach(function (m) {
        let id = name;
        if (maps.length > 1) id = name + "-" + (m.path === "/" ? "root" : slug(m.path));
        const base = id, n = 2;
        while (used[id]) { id = base + "-" + n++; }
        used[id] = true;
        m.id = id;
        m.priority = m.path === "/" ? 10 : 10 + m.path.length;
        m.rule = "Host(" + BT + host + BT + ")" +
          (m.path === "/" ? "" : " && PathPrefix(" + BT + m.path + BT + ")");
      });

      const L = [];
      const p = function (s) { L.push('      - "' + s + '"'); };
      const c = function (s) { L.push("      # " + s); };

      L.push("    networks:");
      L.push("      - " + net);
      L.push("    labels:");
      p("traefik.enable=true");
      p("traefik.docker.network=" + net);

      maps.forEach(function (m) {
        c(m.path + " -> port " + m.port);
        if (httpEl.checked) {
          const r = "traefik.http.routers." + m.id;
          p(r + ".rule=" + m.rule);
          p(r + ".entrypoints=web");
          p(r + ".priority=" + m.priority);
          p(r + ".service=" + m.id);
        }
        if (httpsEl.checked) {
          const s = "traefik.http.routers." + m.id + "-secure";
          p(s + ".rule=" + m.rule);
          p(s + ".entrypoints=websecure");
          p(s + ".tls=true");
          p(s + ".priority=" + m.priority);
          p(s + ".service=" + m.id);
        }
        p("traefik.http.services." + m.id + ".loadbalancer.server.port=" + m.port);
      });

      msgEl.textContent = "Host: " + host + "  \u00b7  " + maps.length + " mapping" + (maps.length > 1 ? "s" : "");
      msgEl.className = "msg";
      outEl.textContent = L.join("\n");
    }

    $("g-add").addEventListener("click", function () {
      addRow("", "");
      const inputs = mapsEl.querySelectorAll(".m-path");
      inputs[inputs.length - 1].focus();
      update();
    });

    mapsEl.addEventListener("click", function (e) {
      if (!e.target.classList.contains("m-del")) return;
      const rows = mapsEl.querySelectorAll(".map");
      const row = e.target.closest(".map");
      if (rows.length === 1) {
        row.querySelector(".m-path").value = "";
        row.querySelector(".m-port").value = "";
      } else {
        row.remove();
      }
      update();
    });

    $("gen").addEventListener("input", update);
    $("gen").addEventListener("change", update);
    $("gen").addEventListener("submit", function (e) { e.preventDefault(); });

    addRow("/", "");
    update();
  })();

  /* ------------------------- 5. tab hash sync --------------------------- */
  const tabButtons = Array.from(document.querySelectorAll('[data-bs-toggle="tab"]'));
  tabButtons.forEach(function (btn) {
    btn.addEventListener("shown.bs.tab", function () {
      const target = btn.getAttribute("data-bs-target");
      if (target) {
        try { history.replaceState(null, "", target); } catch (e) { /* ignore */ }
      }
    });
  });
  if (loc.hash.length > 1 && window.bootstrap) {
    const match = tabButtons.find(function (b) {
      return b.getAttribute("data-bs-target") === loc.hash;
    });
    if (match) window.bootstrap.Tab.getOrCreateInstance(match).show();
  }
})();
