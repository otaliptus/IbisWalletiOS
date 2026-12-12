// Run from anywhere with Node 18+. No network, package install or browser needed.
import { readFileSync, readdirSync, existsSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { runInNewContext } from "node:vm";

const ios = fileURLToPath(new URL("../../", import.meta.url));
const root = join(ios, "Storyboard");
const read = file => readFileSync(file, "utf8");
const check = (condition, message) => {
  if (condition) return;
  console.error(message);
  process.exitCode = 1;
};

function filesAt(directory) {
  return readdirSync(directory, { withFileTypes: true }).flatMap(item => {
    const path = join(directory, item.name);
    return item.isDirectory() ? filesAt(path) : [path];
  });
}

const html = read(join(root, "index.html"));
const scripts = [...html.matchAll(/<script src="([^"]+)"/g)].map(match => match[1]);
const chapters = scripts.filter(name => name.startsWith("chapters/"));
for (const path of filesAt(join(root, "chapters"))) {
  check(chapters.includes(relative(root, path)), "Chapter missing from index " + path);
}
for (const [, path] of html.matchAll(/(?:href|src)="(?!#)([^"]+)"/g)) {
  check(existsSync(join(root, path)), "Missing local resource " + path);
}
for (const file of filesAt(root).filter(name => name.endsWith(".css"))) {
  for (const [, url] of read(file).matchAll(/url\(["']?([^)"']+)/g)) {
    check(existsSync(join(dirname(file), url)), "Missing stylesheet resource " + url);
  }
}
const context = Object.create(null);
for (const file of ["library.js", ...chapters, "android.js"]) {
  runInNewContext(read(join(root, file)), context, { filename: file, timeout: 1000 });
}
const { book, findScreens, androidScreens, androidRoute } = runInNewContext(
  "({book, findScreens, androidScreens, androidRoute})", context
);
const names = new Set();
const images = new Set();
let actions = 0;
let links = 0;
for (const group of book.chapters) {
  check(!names.has(group.id) && group.screens.length && group.intro, "Check chapter " + group.id);
  names.add(group.id);
}
const mapped = new Set();
for (const screen of book.screens) {
  const { id, title, via, views, options } = screen;
  check(/^[a-z0-9-]+$/.test(id) && title && via && views.length && options.length, "Incomplete screen " + id);
  views.forEach(name => mapped.add(name));
  for (const frame of screen.images) {
    check(/^[a-z0-9-]+$/.test(frame) && existsSync(join(root, "images", frame + ".png")), id + " needs " + frame);
    images.add(frame);
  }
  for (const row of options) {
    const [label, outcome, next] = row;
    actions++;
    check(row.length >= 2 && row.length <= 3 && label && outcome, "Incomplete control on " + id);
    if (!next) continue;
    links++;
    check(book.index.has(next), "Broken link " + id + " → " + next);
  }
}
for (const frame of readdirSync(join(root, "images"))) {
  if (frame.endsWith(".png")) check(images.has(frame.slice(0, -4)), "Unused image " + frame);
}

// Compare document references to the Swift source. This checks coverage of
// named views and navigation destinations. Review individual conditional controls manually.
const actual = new Set();
for (const file of filesAt(join(ios, "Core")).filter(name => name.endsWith(".swift"))) {
  for (const [, name] of read(file).matchAll(/\bstruct\s+(\w+)(?:<.*?>)?\s*:\s*(?:View|UIViewRepresentable|UIViewControllerRepresentable|ViewModifier)\b/g)) {
    actual.add(name);
  }
}
for (const name of actual) check(mapped.has(name), "Unmapped SwiftUI view " + name);
for (const name of mapped) check(actual.has(name), "Unknown SwiftUI view " + name);
const routes = read(join(ios, "Core/Services/WalletModel.swift")).split("enum Destination:")[1].split("var icon:")[0];
const aliases = { restore: "import", node: "node-setup", preferences: "settings", silentPayments: "silent",
  signMessage: "sign-message", verifyMessage: "verify-message" };
const destinations = [...routes.matchAll(/\bcase\s+(\w+)\s*=/g)].map(match => match[1]);
for (const key of destinations) check(book.index.has(aliases[key] ?? key), "Unmapped Destination." + key);
for (const [query, expected] of [["pSeT", "liquid-review"], ["Auto-wipe", "wipe"], ["confirm spending", "spend-pin"],
  ["Screen.Receive", "node-bitcoin"], ["Screen.Send", "node-withdraw"], ["all_utxos", "node-outputs"],
  ["Utxos", "node-outputs"], ["BOLT12", "node-send"], ["clipboard", "clipboard"], ["claim deposit", "spark-claim"],
  ["Screen.About", "donate"], ["Paste Signed Transaction", "psbt"], ["SeedQR", "record-seed"],
  ["Screen.PsbtExport", "paste-signed"], ["2 of 3", "psbt"], ["biometric access", "duress"],
  ["AddressRows", "liquid-addresses"], ["BirthdayField", "edit"], ["Confirm removal", "delete-wallet"]]) {
  check(findScreens(query).some(row => row.screen.id === expected), "No search result for " + query + " → " + expected);
}

// Compare both the route type and the string used by Android navigation.
// Parameters like the preselected wallet don't change the screen mapping.
const kotlin = join(ios, "../app/src/main/java/github/aeonbtc/ibiswallet/navigation/Screen.kt");
const android = new Map(Array.from(read(kotlin).matchAll(/\bdata object (\w+)\s*:\s*Screen\("([^"?]+)/g),
  ([, name, path]) => [name, path]));
check(android.size > 0, "No Android screen routes found");
for (const [name, path] of android) {
  check(androidRoute(name) === path, "Check Android route " + path);
  const links = androidScreens[name] ?? [];
  check(links.length > 0 && links.length === new Set(links).size, "Check Android screens for " + name);
  const hits = findScreens("Screen." + name);
  check(hits.length === links.length && hits.every((hit, i) => links[i] === hit.screen.id),
    "Check search for Screen." + name);
  if (path.includes("_")) check(findScreens(path)[0]?.screen.id === links[0], "Cannot find " + path);
}
for (const name of Object.keys(androidScreens)) check(android.has(name), "Unknown Android Screen." + name);
for (const name of actual) check(findScreens(name).some(hit => hit.screen.views.includes(name)), "Cannot find " + name);

const json = process.argv.includes("--json");
const report = json ? console.error : console.log;
report(book.chapters.length + " chapters · " + book.screens.length + " screens and states · " + actions +
  " control entries · " + links + " links · " + images.size + " images");
report(actual.size + " SwiftUI types · " + destinations.length + " iOS destinations · " + android.size + " Android routes · " +
  book.screens.filter(screen => !screen.images.length).length + " diagrams");
if (json) {
  const data = book.chapters.map(({ title, intro, screens }) => ({
    title, intro, screens: screens.map(({ section, ...screen }) => screen)
  }));
  console.log(JSON.stringify(data));
}
