// Show what export.html will render for a publish directory, one line per
// item, so an empty or wrong diff is caught before publishing.
// usage: node render_smoke.js <export.html> <publish dir>
// Exits 1 when fixes.json is unreadable or an item would show no diff.
const fs = require("fs");
const path = require("path");

const [page, dir] = process.argv.slice(2);
const script = fs.readFileSync(page, "utf8").match(/<script>\n([\s\S]*?)<\/script>/)[1];
new Function(script)();
const RD = globalThis.ReviewDiff;

const data = JSON.parse(fs.readFileSync(path.join(dir, "fixes.json"), "utf8"));
const L = Object.assign({ none: "none", new_file: "new file", original: "original", fixed: "fixed" }, data.labels || {});
let empty = 0;
for (const u of data.units || []) {
  const f = path.join(dir, u.label + ".diff");
  const files = fs.existsSync(f) ? RD.parse(fs.readFileSync(f, "utf8")) : {};
  for (const it of u.items || []) {
    const all = files[it.file] ? files[it.file].hunks : [];
    const hunks = all.filter((h, i) => !it.hunks || it.hunks.includes(i + 1));
    const where = hunks.map((h) => RD.label(h, L)).join(" · ");
    if (!hunks.length) empty++;
    console.log(`${u.label}  ${it.tab ? "tab " + it.tab : "added"}  ${it.file}  ${where || "NO DIFF"}`);
  }
}
process.exit(empty ? 1 : 0);
