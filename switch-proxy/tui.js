// /switch-proxy TUI command for OpenCode IP Rotation.
// Calls the local loopback control API to rotate to the next upstream proxy.
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { Plugin } from "@opencode/plugin/tui";

function controlPort() {
  const configHome = process.env.XDG_CONFIG_HOME || path.join(os.homedir(), ".config");
  const envFile = path.join(configHome, "opencode-ip-rotation", "env");
  try {
    const text = fs.readFileSync(envFile, "utf8");
    const match = text.match(/^export\s+OIPR_PORT=(.+)$/m);
    if (match) {
      const port = Number(match[1].trim().replace(/^['"]|['"]$/g, ""));
      if (Number.isInteger(port) && port > 0 && port < 65535) return port + 1;
    }
  } catch {}
  const port = Number(process.env.OIPR_PORT || 38471);
  return (Number.isInteger(port) && port > 0 ? port : 38471) + 1;
}

function postControl(route, body) {
  const payload = JSON.stringify(body || {});
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        hostname: "127.0.0.1",
        port: controlPort(),
        path: route,
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Content-Length": Buffer.byteLength(payload),
        },
        timeout: 30000,
      },
      (res) => {
        let data = "";
        res.setEncoding("utf8");
        res.on("data", (chunk) => (data += chunk));
        res.on("end", () => {
          try {
            const parsed = JSON.parse(data || "{}");
            if (res.statusCode < 200 || res.statusCode >= 300) {
              reject(new Error(parsed.error || `control API HTTP ${res.statusCode}`));
              return;
            }
            resolve(parsed);
          } catch (err) {
            reject(new Error(`invalid control API response: ${err.message}`));
          }
        });
      },
    );
    req.on("timeout", () => req.destroy(new Error("control API timed out")));
    req.on("error", reject);
    req.end(payload);
  });
}

function getControl(route) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        hostname: "127.0.0.1",
        port: controlPort(),
        path: route,
        method: "GET",
        timeout: 20000,
      },
      (res) => {
        let data = "";
        res.setEncoding("utf8");
        res.on("data", (chunk) => (data += chunk));
        res.on("end", () => {
          try {
            const parsed = JSON.parse(data || "{}");
            if (res.statusCode < 200 || res.statusCode >= 300) {
              reject(new Error(parsed.error || `control API HTTP ${res.statusCode}`));
              return;
            }
            resolve(parsed);
          } catch (err) {
            reject(new Error(`invalid control API response: ${err.message}`));
          }
        });
      },
    );
    req.on("timeout", () => req.destroy(new Error("control API timed out")));
    req.on("error", reject);
    req.end();
  });
}

function walkTree(node, visit, depth = 0) {
  if (!node || node.isDestroyed || depth > 200) return;
  visit(node);
  let kids = [];
  try {
    kids = typeof node.getChildren === "function" ? node.getChildren() : [];
  } catch {}
  for (const kid of kids) walkTree(kid, visit, depth + 1);
}

// OpenCode renders dialogs a quarter of the way down the screen. Pin the quota
// dialog to the top edge by overriding its overlay top padding while it is open.
function pinDialogToTop(renderer) {
  const root = renderer?.root;
  if (!root) return () => {};
  const topPadding = (node) => {
    try {
      const r = typeof node.getPadding === "function" ? node.getPadding(1) : undefined;
      const v = r && typeof r === "object" ? r.value : r;
      const n = Number(v);
      return Number.isFinite(n) ? n : 0;
    } catch {
      return 0;
    }
  };
  const pin = () => {
    try {
      const titles = [];
      walkTree(root, (node) => {
        if (typeof node.plainText === "string" && node.plainText.trim() === "Proxy quota & usage") titles.push(node);
      });
      if (!titles.length) return;
      for (const title of titles) {
        let node = title.parent;
        for (let i = 0; i < 8 && node && !node.isDestroyed; i++, node = node.parent) {
          if (topPadding(node) > 1) {
            node.paddingTop = 1;
            break;
          }
        }
      }
      renderer.requestRender?.();
    } catch {}
  };
  pin();
  const timer = setInterval(pin, 40);
  return () => clearInterval(timer);
}

function formatCount(value) {
  const v = Number(value) || 0;
  if (v >= 1000000) return `${(v / 1000000).toFixed(2)}m`;
  if (v >= 1000) return `${(v / 1000).toFixed(1)}k`;
  return String(Math.round(v));
}

function formatQuota(d) {
  if (d.mode !== "proxy-pool") {
    return `Mode is ${d.mode}; quota tracking applies to proxy-pool mode.`;
  }
  const left = Math.max(0, Math.floor((Number(d.quota_resets_at) || 0) - Date.now() / 1000));
  const reset = `${Math.floor(left / 3600)}h ${String(Math.floor((left % 3600) / 60)).padStart(2, "0")}m`;
  const pool = d.pool || [];
  const clean = (value) => {
    const name = String(value || "?");
    return name.length > 24 ? `${name.slice(0, 23)}…` : name;
  };
  const col = Math.min(28, Math.max(12, ...pool.map((item) => clean(item.proxy).length + 2)));
  const bar = (left, mid, right) => `${left}${"─".repeat(col + 2)}${mid}${"─".repeat(10)}${mid}${"─".repeat(9)}${mid}${"─".repeat(6)}${right}`;
  const lines = [];
  lines.push(`Free quota · ${d.utc_day || "?"} UTC · resets in ${reset}`);
  lines.push("");
  lines.push(bar("┌", "┬", "┐"));
  lines.push(`│ ${"Proxy".padEnd(col)} │ ${"Status".padEnd(8)} │ ${"Tokens".padStart(7)} │ ${"Reqs".padStart(4)} │`);
  lines.push(bar("├", "┼", "┤"));
  if (!d.db_ok && d.db_error) {
    lines.push(`│ ${`DB unavailable: ${d.db_error}`.slice(0, col + 28).padEnd(col + 28)} │`);
  }
  const breakdown = [];
  for (const item of pool) {
    let status = item.active ? "active" : "standby";
    let marker = item.active ? "●" : "○";
    if (item.quota_exhausted) {
      status = "quota";
      marker = "⊘";
    } else if (!item.available) {
      status = "burnt";
      marker = "✕";
    }
    const tok = item.tokens_today || {};
    const name = clean(item.proxy);
    lines.push(
      `│ ${`${marker} ${name}`.padEnd(col)} │ ${status.padEnd(8)} │ ${formatCount(tok.total || 0).padStart(7)} │ ${String(item.requests_today || 0).padStart(4)} │`,
    );
    if (tok.total) {
      const cache = (Number(tok.cache_read) || 0) + (Number(tok.cache_write) || 0);
      breakdown.push(
        `  ${marker} ${name}: in ${formatCount(tok.input)} · out ${formatCount(tok.output)} · rsn ${formatCount(tok.reasoning)} · cache ${formatCount(cache)}`,
      );
    }
  }
  lines.push(bar("└", "┴", "┘"));
  if (breakdown.length) {
    lines.push("");
    lines.push("Token breakdown");
    lines.push(...breakdown);
  }
  lines.push("");
  lines.push(`Total today  ${formatCount(d.tokens_today_total || 0)} tokens`);
  const untracked = d.tokens_today_untracked || {};
  if (untracked.total) {
    lines.push(`Before tracking  ${formatCount(untracked.total)} tokens`);
  }
  lines.push("");
  lines.push("● active   ○ standby   ⊘ quota-exhausted   ✕ burnt");
  return lines.join("\n");
}

function showToast(context, opts) {
  try {
    context.ui.toast.show({ duration: 2000, ...opts });
  } catch {}
}

function tuiUsesRotator() {
  const proxyPort = controlPort() - 1;
  const proxy =
    process.env.HTTPS_PROXY ||
    process.env.https_proxy ||
    process.env.HTTP_PROXY ||
    process.env.http_proxy ||
    process.env.ALL_PROXY ||
    process.env.all_proxy ||
    "";
  return (
    proxy.includes(`127.0.0.1:${proxyPort}`) ||
    proxy.includes(`localhost:${proxyPort}`)
  );
}

export default Plugin.define({
  id: "opencode-ip-rotation.switch-proxy",
  setup(context) {
    context.keymap.layer(() => ({
      mode: "global",
      priority: 20,
      commands: [
        {
          id: "opencode-ip-rotation.switch-proxy",
          title: "Switch proxy (OpenCode IP Rotation)",
          group: "OpenCode IP Rotation",
          palette: true,
          suggested: true,
          slash: { name: "switch-proxy", arguments: false },
          enabled: () => true,
          run: async () => {
            try {
              const status = await getControl("/status");
              let res;
              if (status.mode === "proxy-pool" && Array.isArray(status.pool) && status.pool.length > 0) {
                const selected = await context.ui.dialog.select({
                  title: "Select proxy",
                  placeholder: "Choose upstream proxy",
                  current: status.active_proxy_index != null ? status.active_proxy_index + 1 : undefined,
                  options: status.pool.map((item) => {
                    const tag = item.active
                      ? "active"
                      : item.quota_exhausted
                        ? "quota exhausted"
                        : !item.available
                          ? "burnt"
                          : "standby";
                    return {
                      title: `${item.active ? "●" : "○"} ${item.proxy}`,
                      description: `${tag} · ${item.requests_today || 0} reqs`,
                      value: item.index,
                    };
                  }),
                });
                if (!selected) return;
                res = await postControl("/select", { index: selected, reason: "slash /switch-proxy" });
              } else {
                res = await postControl("/rotate", { reason: "slash /switch-proxy" });
              }
              const detail =
                (res.result && res.result.detail) ||
                (res.ok ? "Switched to next proxy" : res.detail || "No available proxy");
              const from = res.result && res.result.from;
              const to = res.result && res.result.to;
              let message = res.ok && from && to ? `${from}  →  ${to}` : detail;
              if (res.ok) {
                try {
                  const probe = await postControl("/probe", {});
                  if (probe.ok && probe.ip) {
                    const geo = [probe.loc, probe.colo && `colo ${probe.colo}`].filter(Boolean).join(" · ");
                    message += `\nEgress  ${probe.ip}${geo ? ` (${geo})` : ""}`;
                  }
                } catch {}
              }
              const routed = tuiUsesRotator();
              showToast(context, {
                title: res.ok ? "Proxy switched" : "Proxy not switched",
                message,
                variant: res.ok ? "success" : "error",
              });
              if (!routed) {
                showToast(context, {
                  title: "This OpenCode TUI is not using the proxy",
                  message:
                    "It was started without the proxy environment. Exit OpenCode and launch it with `opencode` again.",
                  variant: "error",
                });
              }
            } catch (err) {
              showToast(context, {
                title: "Proxy switch failed",
                message: `${err.message}. Is the OpenCode IP Rotation daemon running?`,
                variant: "error",
              });
            }
          },
        },
        {
          id: "opencode-ip-rotation.proxy-mode",
          title: "Toggle proxy mode: direct / proxy-pool",
          group: "OpenCode IP Rotation",
          palette: true,
          suggested: false,
          slash: { name: "proxy-mode", arguments: false },
          enabled: () => true,
          run: async () => {
            try {
              const fs = await import("node:fs");
              const os = await import("node:os");
              const path = await import("node:path");
              const cfgPath = path.join(os.homedir(), ".config", "opencode-ip-rotation", "config.json");
              const envPath = path.join(os.homedir(), ".config", "opencode-ip-rotation", "env");
              const cfg = JSON.parse(fs.readFileSync(cfgPath, "utf8"));
              const next = cfg.mode === "proxy-pool" ? "direct" : "proxy-pool";
              cfg.mode = next;
              fs.writeFileSync(cfgPath, JSON.stringify(cfg, null, 2) + "\n");
              if (fs.existsSync(envPath)) {
                const envText = fs.readFileSync(envPath, "utf8").replace(/^export OIPR_MODE=.*$/m, `export OIPR_MODE=${next}`);
                fs.writeFileSync(envPath, envText);
              }
              showToast(context, {
                title: `Mode set to ${next}`,
                message: "Restart OpenCode to apply.",
                variant: "success",
              });
            } catch (err) {
              showToast(context, {
                title: "Mode toggle failed",
                message: err.message,
                variant: "error",
              });
            }
          },
        },
        {
          id: "opencode-ip-rotation.quota",
          title: "Proxy quota & token usage (OpenCode IP Rotation)",
          group: "OpenCode IP Rotation",
          palette: true,
          suggested: true,
          slash: { name: "quota", arguments: false },
          enabled: () => true,
          run: async () => {
            try {
              const data = await getControl("/quota");
              const pending = context.ui.dialog.alert({
                title: "Proxy quota & usage",
                message: formatQuota(data),
              });
              context.ui.dialog.set({ size: "large", centered: false });
              const stopPinning = pinDialogToTop(context.renderer);
              try {
                await pending;
              } finally {
                stopPinning();
              }
            } catch (err) {
              try {
                await context.ui.dialog.alert({
                  title: "Proxy quota unavailable",
                  message: `${err.message}. Is the OpenCode IP Rotation daemon running?`,
                });
              } catch {}
            }
          },
        },
      ],
    }));
  },
});
