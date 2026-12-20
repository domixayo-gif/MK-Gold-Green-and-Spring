import fs from "node:fs";

const files = ["index.html", "staff.html"];
for (const file of files) {
  const html = fs.readFileSync(file, "utf8");
  const scripts = [...html.matchAll(/<script\\b([^>]*)>([\\s\\S]*?)<\\/script>/gi)];
  let checked = 0;
  for (const match of scripts) {
    if (/\\bsrc\\s*=/.test(match[1])) continue;
    const source = match[2].trim();
    if (!source) continue;
    try {
      new Function(source);
    } catch (error) {
      console.error(file + ": inline script syntax error:", error.message);
      process.exitCode = 1;
    }
    checked++;
  }
  console.log(file + ": checked " + checked + " inline script(s)");
}
