// Packs the DSW addon "PDF report" into one file: jsPDF and html2canvas (their UMD builds, each in a closure without
// module, exports and define, so they set window.jspdf and window.html2canvas and leave window.exports to DSW) and the
// addon as tsc compiled it in DeepSeeWeb.
// Usage, in a DeepSeeWeb clone with this repository's dsw/pdfReport.ts copied to src/addons/:
//   npm ci && npm install --no-save jspdf@2.5.2 html2canvas@1.4.1 && npm run build:addons
//   node <this repository>/dsw/pack.js node_modules/jspdf/dist/jspdf.umd.min.js node_modules/html2canvas/dist/html2canvas.min.js dist-addons/src/addons/pdfReport.js <this repository>/dsw/pdfReport.js
"use strict";
const fs = require("fs");
const [jspdf, html2canvas, addon, out] = process.argv.slice(2);
if (!out) {
  console.error("usage: node pack.js <jspdf.umd.min.js> <html2canvas.min.js> <compiled pdfReport.js> <output .js>");
  process.exit(1);
}
const lib = file => "(function(){var define, module, exports;\n" + fs.readFileSync(file, "utf8") + "\n}).call(window);\n";
const body = lib(jspdf) + lib(html2canvas) + fs.readFileSync(addon, "utf8");
fs.writeFileSync(out, body);
console.log(out + ": " + Buffer.byteLength(body) + " bytes");
