import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";
import tailwindcss from "@tailwindcss/postcss";

import { parseChangelog } from "./src/lib/release";

const workbenchDir = dirname(fileURLToPath(import.meta.url));
const localVersion = readFileSync(resolve(workbenchDir, "../../VERSION"), "utf8").trim() || "dev";
const localChangelog = readFileSync(resolve(workbenchDir, "../../CHANGELOG.md"), "utf8");

export function workbenchViteConfig(rootUrl: URL) {
    const root = fileURLToPath(rootUrl);
    return defineConfig({
        root,
        publicDir: resolve(workbenchDir, "public"),
        css: { postcss: { plugins: [tailwindcss()] } },
        base: process.env.VITE_BASE || "/",
        // 按实际请求转换，避免停止服务时等待已被取消的后台预转换。
        server: { preTransformRequests: false },
        plugins: [react()],
        resolve: {
            dedupe: ["react", "react-dom"],
            alias: {
                "@": resolve(root, "src"),
                "@workbench": resolve(workbenchDir, "src"),
                "radix-ui": dirname(createRequire(import.meta.url).resolve("radix-ui/package.json")),
            },
        },
        define: {
            __APP_VERSION__: JSON.stringify(localVersion),
            __APP_RELEASES__: JSON.stringify(parseChangelog(localChangelog)),
        },
    });
}
