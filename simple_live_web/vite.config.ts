import { defineConfig, type Plugin } from "vite";
import react from "@vitejs/plugin-react";
import type { IncomingMessage } from "node:http";
import { isIP } from "node:net";
import { networkInterfaces } from "node:os";

function isPrivateIPv4(address: string) {
  if (isIP(address) !== 4) return false;
  const [first, second] = address.split(".").map(Number);
  return first === 10 || (first === 172 && second >= 16 && second <= 31) ||
    (first === 192 && second === 168);
}

function allowsRequest(request: IncomingMessage) {
  const peer = request.socket.remoteAddress?.replace(/^::ffff:/, "") ?? "";
  if (peer !== "::1" && !peer.startsWith("127.") && !isPrivateIPv4(peer)) return false;
  const hosts = new Set(["127.0.0.1", "localhost"]);
  for (const entries of Object.values(networkInterfaces())) {
    for (const entry of entries ?? []) {
      if (entry.family === "IPv4" && isPrivateIPv4(entry.address)) hosts.add(entry.address);
    }
  }
  try {
    if (!request.headers.host) return false;
    const target = new URL(`http://${request.headers.host}`);
    if (!hosts.has(target.hostname) || target.username || target.password ||
        target.pathname !== "/" || target.search || target.hash ||
        Number(target.port || 80) !== request.socket.localPort) return false;
    if (request.headers.origin === undefined) return true;
    const origin = new URL(request.headers.origin);
    return origin.protocol === "http:" && !origin.username && !origin.password &&
      origin.pathname === "/" && !origin.search && !origin.hash && origin.origin === target.origin;
  } catch {
    return false;
  }
}

const localNetworkAccess: Plugin = {
  name: "local-network-access",
  configureServer(server) {
    server.middlewares.use((request, response, next) => {
      if (allowsRequest(request)) return next();
      response.writeHead(403, { "Content-Type": "text/plain; charset=utf-8" });
      response.end("仅允许本机或局域网同源访问");
    });
    // HTTP middleware does not run for WebSocket upgrades, including HMR.
    server.httpServer?.prependListener("upgrade", (request, socket) => {
      if (!allowsRequest(request)) socket.destroy();
    });
  },
};

export default defineConfig({
  plugins: [localNetworkAccess, react()],
  build: {
    rolldownOptions: {
      output: {
        // 共享分块可能拼接多个页面名，使用内容哈希控制便携包的文件路径长度。
        chunkFileNames: "assets/[hash].js",
        codeSplitting: {
          groups: [
            {
              name: "react-vendor",
              test: /node_modules[\\/](?:react|react-dom|scheduler)[\\/]/,
              priority: 30,
            },
            {
              name: "lucide-icons",
              test: /node_modules[\\/]lucide-react[\\/]/,
              entriesAware: true,
              entriesAwareMergeThreshold: 8 * 1024,
              priority: 20,
            },
          ],
        },
      },
    },
  },
  server: {
    host: "0.0.0.0",
    port: 5173,
    cors: false,
    watch: {
      usePolling: process.platform === "win32",
      interval: 300,
    },
    proxy: {
      "/api": {
        target: `http://127.0.0.1:${process.env.PORT || "23236"}`,
        changeOrigin: false,
      },
      "/ws": {
        target: `ws://127.0.0.1:${process.env.PORT || "23236"}`,
        ws: true,
        changeOrigin: false,
        rewriteWsOrigin: false,
      },
    },
  },
});
