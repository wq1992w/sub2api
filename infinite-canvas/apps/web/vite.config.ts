import { fileURLToPath } from "node:url";
import { mergeConfig } from "vite";
import { workbenchViteConfig } from "../../packages/workbench/vite";
import { builtinCallScripts } from "../../packages/model-runtime/src/call-scripts/builtin";

const builtinScriptsModule = "\0virtual:canvas-builtin-scripts";

export default mergeConfig(workbenchViteConfig(new URL("./", import.meta.url)), {
    base: "/infinite-canvas/",
    build: {
        outDir: fileURLToPath(new URL("../../../backend/internal/web/dist/infinite-canvas", import.meta.url)),
        emptyOutDir: true,
    },
    plugins: [{
        name: "sub2api-canvas",
        transform(source: string, id: string) {
            if (!/\.[jt]sx?$/.test(id) || id.includes("/node_modules/")) return;
            return source.replace(/(["'`(])\/(icons\/|agents\/|logo\.svg)/g, "$1/infinite-canvas/$2");
        },
        resolveId(id: string) {
            if (id === "virtual:canvas-builtin-scripts") return builtinScriptsModule;
        },
        load(id: string) {
            if (id !== builtinScriptsModule) return;
            // Only repository-defined model scripts are executable on the Sub2API origin.
            const entries = [...new Set(builtinCallScripts.map(({ source }) => source))].map(source =>
                `[${JSON.stringify(source)}, (() => {\n${source}\nreturn main;\n})()]`,
            );
            return `export const builtinModelFunctions = new Map([${entries.join(",\n")}]);`;
        },
    }],
});
