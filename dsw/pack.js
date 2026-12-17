// Packs the DSW addon "PDF report" into one file: jsPDF (its UMD build, in a closure without module, exports and
// define, so it sets window.jspdf and leaves window.exports to DSW) and the addon as tsc compiled it in DeepSeeWeb.
// Usage, in a DeepSeeWeb clone with this repository's dsw/pdfReport.ts copied to src/addons/:
//   npm ci && npm install --no-save jspdf@2.5.2 && npm run build:addons
//   node <this repository>/dsw/pack.js node_modules/jspdf/dist/jspdf.umd.min.js dist-addons/src/addons/pdfReport.js <this repository>/dsw/pdfReport.js
"use strict";
const fs = require("fs");
const [lib, addon, out] = process.argv.slice(2);
if (!out) {
  console.error("usage: node pack.js <jspdf.umd.min.js> <compiled pdfReport.js> <output .js>");
  process.exit(1);
}
const body = "(function(){var define, module, exports;\n" + fs.readFileSync(lib, "utf8") + "\n}).call(window);\n" + fs.readFileSync(addon, "utf8");
fs.writeFileSync(out, body);
console.log(out + ": " + Buffer.byteLength(body) + " bytes");
