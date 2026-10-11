const { writeFileSync } = require("fs");
const { join } = require("path");
const presets = require("butterchurn-presets").getPresets();
const names = ["_Geiss - Artifact 01", "_Geiss - Desert Rose 2", "_Geiss - untitled", "cope + martin - mother-of-pearl", "fiShbRaiN + Flexi - witchcraft 2.0", "flexi + amandio c - organic [random mashup]"];
// Compile trusted bundled equations at build time, not with unsafe-eval in the renderer.
function compile(value) {
  for (const key of Object.keys(value)) {
    if (key.endsWith("_eqs_str")) { value[key.replace("_str", "")] = new Function("a", `${value[key] || ""}\nreturn a;`); delete value[key]; }
    else if (value[key] && typeof value[key] === "object") compile(value[key]);
  }
  return value;
}
function source(value) {
  if (typeof value === "function") return value.toString();
  if (Array.isArray(value)) return `[${value.map(source).join(",")}]`;
  if (value && typeof value === "object") return `{${Object.entries(value).map(([key, child]) => `${JSON.stringify(key)}:${source(child)}`).join(",")}}`;
  return JSON.stringify(value);
}
writeFileSync(join(__dirname, "src", "presets.js"), `window.bjornPresets=${source(Object.fromEntries(names.map((name) => { if (!presets[name]) throw new Error(name); return [name, compile(presets[name])]; })))};\n`);
