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

function showToast(context, opts) {
  try {
    context.ui.toast.show({ duration: 4000, ...opts });
  } catch {}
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
              const res = await postControl("/rotate", { reason: "slash /switch-proxy" });
              const detail =
                (res.result && res.result.detail) ||
                (res.ok ? "Switched to next proxy" : res.detail || "No available proxy");
              showToast(context, {
                title: res.ok ? "Proxy switched" : "Proxy not switched",
                message: detail,
                variant: res.ok ? "success" : "error",
              });
            } catch (err) {
              showToast(context, {
                title: "Proxy switch failed",
                message: `${err.message}. Is the OpenCode IP Rotation daemon running?`,
                variant: "error",
              });
            }
          },
        },
      ],
    }));
  },
});
