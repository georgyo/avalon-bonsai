// Writes the third-party licence notices for one vendored shim bundle.
//
// Run from a shim directory by its build.sh, after the bundle is built:
//
//   node ../../third-party-notices.mjs .build/meta.json .build/step1.js .build/step2.js \
//     ../vendor/<name>-shim.LICENSES.txt
//
// Why this exists: the vendored bundles are other people's code (Apache-2.0, MIT, ISC),
// and those licences require their copyright notices and licence texts to travel with
// every copy. Minifying drops most of them, and js_of_ocaml drops the rest when it embeds
// the bundle into main.bc.js. So the notices are written to a text file next to the
// bundle, which is committed and shipped next to the deployed main.bc.js (see
// third-party-notices.sh).
//
// What goes in is derived from the build itself, not from a hand-kept list:
//   - every npm package that esbuild's metafile says contributed bytes to the bundle;
//   - @babel/helpers and esbuild, whose helper functions the build inlines (they are not
//     inputs, so the metafile cannot list them).
// For each package: name, version and declared licence from its package.json, the licence
// files it ships, and the licence comments found in the files that were bundled. A package
// that ships no licence file (the @firebase/* ones) gets the committed text for its SPDX
// identifier from extjs/licenses/; the build fails if there is none.
//
// CI rebuilds this file and fails if it differs from the committed one, so the output is
// deterministic: sorted, no timestamps, no absolute paths, LF line endings.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const [metaPath, bundledPath, transpiledPath, outPath] = process.argv.slice(2);
if (!outPath) {
  console.error(
    "usage: third-party-notices.mjs <esbuild metafile> <esbuild output> <babel output> <out.txt>",
  );
  process.exit(2);
}

const spdxTextsDir = path.join(path.dirname(fileURLToPath(import.meta.url)), "licenses");
const rule = "-".repeat(80);
const doubleRule = "=".repeat(80);

function fail(message) {
  console.error(`error: ${message}`);
  process.exit(1);
}

// Plain code-unit order: the same on every machine, unlike localeCompare.
const byText = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

// LF endings, no trailing whitespace, no leading or trailing blank lines.
function normalizeText(text) {
  return text
    .split(/\r?\n/)
    .map((line) => line.trimEnd())
    .join("\n")
    .replace(/^\n+/, "")
    .replace(/\n+$/, "");
}

// The comments a bundler must keep: /*! ... */ and anything tagged @license or @preserve.
function legalComments(source) {
  return (source.match(/\/\*[\s\S]*?\*\//g) ?? []).filter((comment) =>
    /^\/\*!|@license|@preserve/.test(comment),
  );
}

// Comment text without its decoration (the delimiters and the leading " * " column).
function commentText(comment) {
  const lines = comment
    .replace(/^\/\*+!?/, "")
    .replace(/\*+\/$/, "")
    .split(/\r?\n/)
    .map((line) => line.replace(/^\s*\*? ?/, "").trimEnd())
    .filter((line) => !/^@(license|preserve)$/.test(line));
  return normalizeText(lines.join("\n").replace(/\n{3,}/g, "\n\n"));
}

// Many files carry the same notice under different copyright lines (the Firebase SDK has
// one Apache header per source file, differing only in the year). Group the comments by
// everything except their copyright lines, so each distinct notice is printed once, under
// all the copyright lines that came with it.
function groupNotices(comments) {
  const groups = new Map();
  for (const comment of comments) {
    const lines = commentText(comment).split("\n");
    const isCopyright = (line) => /^Copyright\b/i.test(line.trim());
    const body = normalizeText(
      lines
        .filter((line) => !isCopyright(line))
        .join("\n")
        .replace(/\n{3,}/g, "\n\n"),
    );
    const copyrights = groups.get(body) ?? new Set();
    for (const line of lines.filter(isCopyright)) copyrights.add(line.trim());
    groups.set(body, copyrights);
  }
  return [...groups]
    .sort(([a], [b]) => byText(a, b))
    .map(([body, copyrights]) =>
      [[...copyrights].sort(byText).join("\n"), body].filter((part) => part !== "").join("\n\n"),
    )
    .filter((notice) => notice !== "");
}

function repositoryOf(manifest) {
  const repository = manifest.repository;
  const url = typeof repository === "string" ? repository : repository?.url;
  if (!url) return manifest.homepage ?? null;
  const clean = url.replace(/^git\+/, "").replace(/\.git$/, "");
  return repository.directory ? `${clean} (${repository.directory})` : clean;
}

// --- Which packages are in the bundle ---------------------------------------------------

const meta = JSON.parse(fs.readFileSync(metaPath, "utf8"));
const outputs = Object.values(meta.outputs);
if (outputs.length !== 1) fail(`${metaPath}: expected one output, found ${outputs.length}`);

// package directory -> the files of it that ended up in the bundle
const bundledFiles = new Map();
for (const [input, { bytesInOutput }] of Object.entries(outputs[0].inputs)) {
  if (bytesInOutput === 0) continue; // tree-shaken away entirely
  // The innermost node_modules/<name> (or node_modules/@scope/<name>) directory. Inputs
  // outside node_modules are this repository's own entry.mjs.
  const match = input.match(/^(.*node_modules\/(?:@[^/]+\/[^/]+|[^/]+))\//);
  if (!match) continue;
  bundledFiles.set(match[1], [...(bundledFiles.get(match[1]) ?? []), input]);
}
if (bundledFiles.size === 0) fail(`${metaPath}: no node_modules inputs in the bundle`);

// Comments babel added on top of what esbuild produced come from the helpers it inlined
// (the regenerator helper carries its own copyright line).
const squash = (text) => text.replace(/\s+/g, " ");
const bundledNotices = new Set(
  legalComments(fs.readFileSync(bundledPath, "utf8")).map((c) => squash(commentText(c))),
);
const helperComments = legalComments(fs.readFileSync(transpiledPath, "utf8")).filter(
  (comment) => !bundledNotices.has(squash(commentText(comment))),
);

const inlinedBy = "The build inlines helper functions from this package into the bundle.";
const packages = [
  ...[...bundledFiles].map(([dir, files]) => ({
    dir,
    comments: files.flatMap((file) => legalComments(fs.readFileSync(file, "utf8"))),
  })),
  { dir: "node_modules/@babel/helpers", comments: helperComments, note: inlinedBy },
  { dir: "node_modules/esbuild", comments: [], note: inlinedBy },
];

// --- One entry per package --------------------------------------------------------------

const spdxTexts = new Map(); // SPDX identifier -> text, for packages with no licence file
const entries = [];
for (const { dir, comments, note } of packages) {
  const manifestPath = path.join(dir, "package.json");
  if (!fs.existsSync(manifestPath)) fail(`${manifestPath} not found; run npm ci first`);
  const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  const { name, version, license } = manifest;
  if (typeof license !== "string" || license === "") {
    fail(`${name}@${version} declares no licence in its package.json; add its notice by hand`);
  }

  const lines = [`${name} ${version}`, `License: ${license}`];
  const repository = repositoryOf(manifest);
  if (repository) lines.push(`Source: ${repository}`);
  if (note) lines.push(note);

  const notices = groupNotices(comments);
  if (notices.length > 0) {
    lines.push("", "Notices carried in the bundled code:");
    for (const notice of notices) lines.push("", notice);
  }

  const noticeFiles = fs
    .readdirSync(dir)
    .filter((file) => /^(licen[cs]e|copying|notice|copyrightnotice)([.-].*)?$/i.test(file))
    .sort(byText);
  for (const file of noticeFiles) {
    lines.push("", `${file}:`, "", normalizeText(fs.readFileSync(path.join(dir, file), "utf8")));
  }

  if (!noticeFiles.some((file) => /^(licen[cs]e|copying)/i.test(file))) {
    const spdxPath = path.join(spdxTextsDir, `${license}.txt`);
    if (!fs.existsSync(spdxPath)) {
      fail(
        `${name}@${version} (${license}) ships no licence file and there is no ` +
          `extjs/licenses/${license}.txt to use instead; add that file`,
      );
    }
    spdxTexts.set(license, normalizeText(fs.readFileSync(spdxPath, "utf8")));
    lines.push(
      "",
      `The package ships no licence file. The ${license} text is at the end of this file.`,
    );
  }
  entries.push({ key: `${name}\n${version}`, text: lines.join("\n") });
}
entries.sort((a, b) => byText(a.key, b.key));

// --- Write ------------------------------------------------------------------------------

const bundleName = path.basename(outPath).replace(/\.LICENSES\.txt$/, ".js");
const title = `Third-party software in ${bundleName}`;
const sections = [
  [
    title,
    "=".repeat(title.length),
    "",
    `${bundleName} contains code from the npm packages listed below. Each is distributed`,
    "under its own licence; their copyright notices and licence texts follow.",
    "",
    "Generated by extjs/third-party-notices.mjs as part of `npm run build`. Do not edit:",
    "CI rebuilds this file and fails if it differs.",
  ].join("\n"),
  ...entries.map((entry) => `${rule}\n${entry.text}`),
  ...[...spdxTexts]
    .sort(([a], [b]) => byText(a, b))
    .map(([license, text]) => `${doubleRule}\n${license}\n${doubleRule}\n\n${text}`),
];
fs.writeFileSync(outPath, `${sections.join("\n\n")}\n`);
console.log(`wrote ${path.basename(outPath)} (${entries.length} packages)`);
