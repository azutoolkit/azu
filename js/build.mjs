// Builds the shipped browser scripts from the readable sources: the Spark client, the direct uploads of azu/storage, the page script of the
// desktop shell (native/shell) and the dev dashboard's workflow canvas (with Vue Flow, Vue and dagre in it; their licences are beside it).
//
//   node build.mjs           write every artifact of SCRIPTS
//   node build.mjs --check   build in memory and fail when a checked-in script differs
//
// Each output is a minified ES2022 IIFE whose first line records the SHA-256 of its source; Crystal specs
// compare that hash with the source, so a script that was not rebuilt after an edit
// fails `crystal spec` without node. esbuild is pinned in package.json/package-lock.json, which
// keeps the output reproducible. Application developers never run this: the result is checked in.
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";

const here = dirname(fileURLToPath(import.meta.url));
const SCRIPTS = {
  "azu-spark": "src/azu/spark/client/azu_spark.js",
  "azu-storage": "src/azu/storage/client/azu_storage.js",
  "azu-native": "native/shell/page/azu_native.js",
  "azu-flow": "src/azu/dev/dev_dashboard/vendor/azu_flow.js",
};

export async function render(name = "azu-spark") {
  const source = resolve(here, `${name}.js`);
  const sha = createHash("sha256").update(readFileSync(source)).digest("hex");
  const { outputFiles } = await build({
    entryPoints: [source],
    bundle: true,
    minify: true,
    format: "iife",
    target: "es2022",
    legalComments: "none",
    loader: { ".css": "text" },
    define: { "process.env.NODE_ENV": '"production"', __VUE_OPTIONS_API__: "false", __VUE_PROD_DEVTOOLS__: "false", __VUE_PROD_HYDRATION_MISMATCH_DETAILS__: "false" },
    write: false,
    outfile: `${name}.js`,
  });
  return `/*! ${name} src-sha256:${sha} (built from js/${name}.js by js/build.mjs; do not edit) */\n${outputFiles[0].text}`;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  for (const [name, path] of Object.entries(SCRIPTS)) {
    const artifact = resolve(here, "..", path);
    const built = await render(name);
    if (process.argv.includes("--check")) {
      let current = "";
      try { current = readFileSync(artifact, "utf8"); } catch { /* missing counts as different */ }
      if (current !== built) {
        console.error(`${path} is stale: run \`npm run build\` in js/ and commit the result`);
        process.exit(1);
      }
      console.log(`${path} is up to date`);
    } else {
      writeFileSync(artifact, built);
      console.log(`wrote ${artifact} (${built.length} bytes)`);
    }
  }
}
