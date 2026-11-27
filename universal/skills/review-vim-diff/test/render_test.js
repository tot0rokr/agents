// Render export.html's page from a fixes.json and per-unit diffs, then check
// the HTML. usage: node render_test.js <export.html> <dir with fixes.json>
const fs = require("fs");
const path = require("path");

const [page, dir] = process.argv.slice(2);
const html = fs.readFileSync(page, "utf8");
const script = html.match(/<script>\n([\s\S]*?)<\/script>/)[1];
new Function(script)();
const RD = globalThis.ReviewDiff;

const data = JSON.parse(fs.readFileSync(path.join(dir, "fixes.json"), "utf8"));
const diffs = {};
for (const u of data.units) {
  const f = path.join(dir, u.label + ".diff");
  diffs[u.label] = fs.existsSync(f) ? fs.readFileSync(f, "utf8") : "";
}
const out = RD.renderPage(data, diffs);

let fails = 0;
function check(what, ok) {
  console.log((ok ? "PASS " : "FAIL ") + what);
  if (!ok) fails++;
}
check("labels from fixes.json are used", out.includes("<b>문제</b>"));
check("a modified line pair is highlighted inside the line", out.includes('class="hl">LINE2<') || out.includes('class="hl">LINE<'));
check("line ranges come from the hunk", /original L1–3 → fixed L1–3/.test(out));
check("a new file is labelled", /new file L1/.test(out));
check("dash lines become a list", out.includes("<ul><li>one</li><li>two</li></ul>"));
check("an item without a tab is marked added", out.includes('<span class="tabno added">added</span>'));
check("a renamed file renders", /new\.txt/.test(out) && /class="add"/.test(out));
check("a hunk filter that picks nothing shows the no-diff note", (() => {
  const one = { units: [{ label: "u1", items: [{ file: "a.c", hunks: [99] }] }] };
  return RD.renderPage(one, diffs).includes("No diff for this file.");
})());
process.exit(fails ? 1 : 0);
