import { routes, origin } from "../routes.js";
import { summaries } from "../app/metadata.js";
import {
  statSync,
  readFileSync,
  writeFileSync,
  mkdirSync,
  copyFileSync,
} from "node:fs";
import { dirname, resolve } from "node:path";
import MarkdownIt from "markdown-it";
import anchor from "markdown-it-anchor";
import { createHighlighter } from "shiki";

mkdirSync("public", { recursive: true });
for (const asset of [
  "fonts/Geist-Regular.ttf",
  "fonts/YoungSerif-Medium.ttf",
  "fonts/Geist-SemiBold.ttf",
  "fonts/GeistMono-Regular.ttf",
])
  copyFileSync("../app/assets/" + asset, "public/" + asset.split("/")[1]);
const read = (file) => readFileSync(file, "utf8");

const highlighter = await createHighlighter({
  langs: ["rust", "toml", "bash"],
  themes: ["github-light", "github-dark"],
});
const md = new MarkdownIt().use(anchor, {
  slugify: (s) =>
    s
      .toLowerCase()
      .replace(/[^\w -]/g, "")
      .replace(/ +/g, "-"),
  callback(token, { slug, title }) {
    toc.push({ title, url: "#" + slug, depth: Number(token.tag[1]) });
  },
});
md.renderer.rules.image = (tokens, i) => {
  const token = tokens[i];
  const file = token.attrGet("src");
  if (!/^screenshots\/gallery-[a-z0-9-]+-light\.png$/.test(file))
    throw Error(file);
  const alt = md.utils.escapeHtml(token.content);
  const caption = md.utils.escapeHtml(token.attrGet("title") || token.content);
  const images = ["light", "dark"].map((mode) => {
    const name = file.replace("-light.png", "-" + mode + ".png");
    const path = "public/" + name;
    const png = readFileSync(path);
    return `<img class="capture capture-${mode}" loading="lazy" src="/${name}" alt="${alt}" width="${png.readUInt32BE(16)}" height="${png.readUInt32BE(20)}"/>`;
  });
  return `<span class="shot"><button type="button" aria-label="Enlarge: ${alt}" aria-haspopup="dialog" data-zoom>${images.join("")}</button><span class="caption">${caption}</span></span>`;
};

// Keep a screenshot alongside the immediately preceding steps.
md.core.ruler.after("inline", "illustrated-steps", ({ tokens, Token }) => {
  for (let i = 0; i < tokens.length; i++) {
    if (
      tokens[i].type !== "inline" ||
      tokens[i].children?.[0]?.type !== "image"
    )
      continue;
    tokens[i - 1].attrSet("class", "screens");
    if (tokens[i - 2]?.type !== "ordered_list_close") continue;
    const start = tokens
      .slice(0, i - 2)
      .findLastIndex((t) => t.type === "ordered_list_open" && t.level === 0);
    if (start < 0) continue;
    const open = new Token("steps_open", "div", 1);
    open.attrSet("class", "illustrated");
    const screenshot = tokens.splice(i - 1, 3);
    tokens.splice(start, 0, open, ...screenshot);
    tokens.splice(i + 3, 0, new Token("steps_close", "div", -1));
    i += 3;
  }
});
md.renderer.rules.heading_close = (tokens, i, options, env, self) => {
  const id = md.utils.escapeHtml(tokens[i - 2].attrGet("id"));
  const name = md.utils.escapeHtml(tokens[i - 1].content);
  return (
    `<span class="section-tools"><button type="button" data-anchor="${id}" aria-label="Copy link to ${name}" title="Copy link">#</button><button type="button" data-section="${id}" aria-label="Copy section ${name}" title="Copy section">Copy</button></span>` +
    self.renderToken(tokens, i, options)
  );
};
md.renderer.rules.fence = (tokens, i) => {
  const { info, content } = tokens[i];
  const lang = info.split(",")[0];
  if (current === "introduction" && content.includes("account QR"))
    return diagram;
  const code = highlighter.codeToHtml(content.trimEnd(), {
    lang,
    themes: { light: "github-light", dark: "github-dark" },
  });
  return `<figure class="sample"><figcaption>${lang === "text" && current === "transaction-signing" ? "Pseudocode" : lang}<button type="button" data-copy>Copy</button></figcaption>${code}</figure>`;
};
const diagram = `<div class="sequence">
<b>Your wallet<small>Online</small></b><b>Vizor Vault<small>Offline</small></b>
<span>Scan &amp; check</span><strong>Account QR<i>←</i></strong><span>Show account</span>
<span>Build &amp; validate</span><strong>Request QR<i>→</i></strong><span>Review &amp; approve</span>
<span>Verify signatures</span><strong>Response QR<i>←</i></strong><span>Sign offline</span>
<footer>Wallet · Add signatures, prove, finalize &amp; broadcast</footer></div>`;
let toc, current;
const pages = [];

const sections = [
  ["User Guide", "Overview", ["home"]],
  ["User Guide", "Set up", ["prepare", "backup", "connect"]],
  ["User Guide", "Use your vault", ["receive", "send", "bonsai", "voting"]],
  ["User Guide", "Manage and troubleshoot", ["vaults", "unlock", "help"]],
  ["Security", "Security", ["security", "offline", "protection"]],
  ["Developers", "Overview", ["introduction"]],
  [
    "Developers",
    "Build the integration",
    [
      "getting-started",
      "account-pairing",
      "address-verification",
      "qr-transport",
      "transaction-signing",
      "quantum-safe",
    ],
  ],
  [
    "Developers",
    "Ship it",
    ["error-handling", "testing", "security-considerations"],
  ],
  ["Developers", "Reference", ["api-reference"]],
];

function extractSample(file, name) {
  const lines = read(file).split(/\r?\n/);
  const bounds = lines.flatMap((line, index) => {
    const marker = line.trim().match(/^(?:\/\/|#) ANCHOR(_END)?: (\w+)$/);
    return marker?.[2] === name ? [{ index, end: Boolean(marker[1]) }] : [];
  });
  if (bounds.length !== 2 || bounds[0].end || !bounds[1].end)
    throw Error("Missing or ambiguous sample " + file + ":" + name);
  const code = lines.slice(bounds[0].index + 1, bounds[1].index).join("\n");
  if (!code.trim()) throw Error("Empty sample " + name);
  return code;
}

function addPage(slug, group, section) {
  current = slug;
  toc = [];
  const folder = section === "User Guide" ? "guide" : section.toLowerCase();
  const original = "content/" + folder + "/" + slug + ".md";
  const sources = [original];
  // Public Markdown lives at the site root, alongside the screenshots directory.
  const raw = read(original)
    .replaceAll("](../../public/screenshots/", "](screenshots/")
    .replace(/\]\(\.\.\/(guide|security|developers)\//g, "](")
    .replace(
      /^\{\{#include (\.\.\/\.\.\/examples\/[\w/-]+\.(?:rs|toml)):(\w+)\}\}$/gm,
      (_, path, name) => {
        const file = resolve(dirname(original), path);
        sources.push(file);
        return extractSample(file, name);
      },
    );
  if (raw.includes("{{#include")) throw Error("Invalid include in " + original);
  const title = raw.split("\n")[0].slice(2);
  writeFileSync("public/" + slug + ".md", raw);
  const url = routes[slug];
  if (!url || !summaries[slug])
    throw Error("Missing route or summary for " + slug);
  const updated = new Date(Math.max(...sources.map((f) => statSync(f).mtimeMs)))
    .toISOString()
    .slice(0, 10);
  const minutes = Math.max(1, Math.ceil(raw.split(/\s+/).length / 220));
  const body = raw.replace(/^# .*\n/, "");
  const tokens = md.parse(body, {});
  const headings = tokens.filter((t) => t.type === "heading_open");
  const lines = body.split("\n");
  const parts = headings.map((t, i) => {
    const end = headings.slice(i + 1).find((n) => n.tag <= t.tag);
    return {
      ...toc[i],
      text: lines.slice(t.map[0], end?.map[0]).join("\n").trim(),
    };
  });
  if (headings.length && headings[0].map[0] > 0)
    parts.unshift({
      title,
      url: "",
      depth: 1,
      text: lines.slice(0, headings[0].map[0]).join("\n").trim(),
    });
  for (const token of tokens)
    for (const child of token.children ?? []) {
      if (child.type !== "link_open") continue;
      child.attrSet(
        "href",
        child.attrGet("href").replace(/^([\w-]+)\.md(?=#|$)/, (_, key) => {
          if (!routes[key]) throw Error("Broken link " + key);
          return routes[key];
        }),
      );
    }
  let html = md.renderer.render(tokens, md.options, {});
  if (slug === "home") {
    html = html
      .replace(/<ol>[\s\S]*?<\/ol>/, diagram)
      .replace(
        '<p><a href="' + routes.prepare + '">',
        '<p class="launch"><a href="/prepare">',
      );
  }
  pages.push({
    title,
    slug,
    group,
    section,
    toc,
    html,
    raw,
    url,
    updated,
    minutes,
    parts,
  });
}

for (const [section, label, slugs] of sections)
  for (const slug of slugs) addPage(slug, label, section);
const developers = pages.filter((p) => p.section === "Developers");
const developerGuide =
  [
    "# Vizor Vault Integration Guide",
    ...developers.map((p) => p.raw.trim()),
  ].join("\n\n") + "\n";
const chapter = (slug) => developers.find((p) => p.slug === slug).raw;
const index = Object.entries(Object.groupBy(pages, (p) => p.section))
  .map(
    ([section, entries]) =>
      "## " +
      section +
      "\n\n" +
      entries
        .map(
          (p) =>
            "- [" +
            p.title +
            "](" +
            origin +
            "/" +
            p.slug +
            ".md): " +
            summaries[p.slug],
        )
        .join("\n"),
  )
  .join("\n\n");
writeFileSync("chapters.json", JSON.stringify(pages));
writeFileSync("public/developers.txt", developerGuide);
writeFileSync(
  "public/llms-full.txt",
  [
    "# Vizor Vault documentation",
    ...pages.filter((p) => !developers.includes(p)).map((p) => p.raw),
    developerGuide,
  ].join("\n\n"),
);
writeFileSync(
  "public/llms.txt",
  "# Vizor Vault documentation\n\n> Pre-release. Use test data only.\n\n[Full documentation](" +
    origin +
    "/llms-full.txt) · [Developer guide](" +
    origin +
    "/developers.txt)\n\n" +
    index +
    "\n\n## Quickstart\n\n" +
    chapter("getting-started").replace(/^# .*\n/, ""),
);
copyFileSync(
  "../app/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-60x60@2x.png",
  "public/vault.png",
);
const sample = chapter("qr-transport").match(/```rust[^\n]*\n[\s\S]*?```/)[0];
writeFileSync("public/llms.txt", "\n## QR frame cycle\n\n" + sample + "\n", {
  flag: "a",
});
