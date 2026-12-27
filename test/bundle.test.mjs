// The Worker is deployed through Cloudflare's build (esbuild with keepNames),
// which rewrites function source. Code copied into the page with
// Function.prototype.toString must still run in a browser after that build.
import { build } from "esbuild";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import vm from "node:vm";

let failures = 0;
const check = (label, got, want) => {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  if (!ok) failures++;
  console.log(`${ok ? "ok  " : "FAIL"} ${label}: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`);
};

const out = await build({ entryPoints: ["worker/index.js"], bundle: true, format: "esm", platform: "neutral", keepNames: true, write: false, logLevel: "silent" });
const dir = mkdtempSync(join(tmpdir(), "bundle-"));
const file = join(dir, "worker.mjs");
writeFileSync(file, out.outputFiles[0].text);
const worker = (await import(file)).default;
const html = await (await worker.fetch(new Request("https://example.dev/show"), { SUPABASE_URL: "https://sb.example", SUPABASE_PUBLISHABLE_KEY: "k" })).text();

const start = html.indexOf("<script>") + "<script>".length;
const end = html.indexOf("let SHOWCASE_HANDLE");
check("the page copies maxBuy in", end > start && html.slice(start, end).includes("function maxBuy"), true);
const prefix = html.slice(start, end);
let result = null, error = null;
try {
  result = vm.runInNewContext(prefix + "\n;maxBuy(20, {fee_pct:0.1325, target_margin:0.2, ad_rate:0.13, fee_fixed:0.3, fee_fixed_high:0.4, tax_rate:0.07, ship_charge_raw:1.36, ship_cost_raw:1.36, supplies_cost:0.21}, false)", { location: { pathname: "/show" } });
} catch (e) { error = e.message; }
check("after the production build, maxBuy runs in the page without errors", error, null);
check("and gives a max buy", !!(result && result.maxBuy > 0), true);

if (failures) { console.log(`\n${failures} bundle check(s) failed`); process.exit(1); }
console.log("\nAll bundle checks passed");
