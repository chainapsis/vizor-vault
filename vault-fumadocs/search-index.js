// Match everyday language to the section that answers the question.
const phrases = {
  "help#what-if-i-lose-a-phone":
    "lost phone|lost device|lose phone|stolen phone|missing phone|lost wallet",
  "help#the-scan-is-stuck":
    "scan failed|scan not working|camera|qr stuck|qr code not working|cannot scan|failed scan",
  "help#why-was-the-request-refused":
    "request refused|wrong network|account mismatch",
  "backup#create-and-back-up":
    "seed phrase|recovery phrase|recovery words|mnemonic|secret passphrase|24 words|backup",
  "backup#restore-a-vault":
    "restore|recover wallet|restore wallet|recover vault",
  "connect#pair-the-phones":
    "pairing|connect|pair wallet|link wallet|account qr",
  "prepare#before-going-offline":
    "getting started|setup|set up|offline signer|cold wallet",
  "unlock#change-your-unlock-method":
    "pin|password|biometrics|fingerprint|face id",
  "receive#verify-the-receiving-qr":
    "verify address|address verification|deposit",
  "send#review-on-the-offline-screen": "send|send zec|sign payment",
  "vaults#passphrase-account": "extra word|hidden vault|passphrase account",
  "offline#what-crosses-the-gap": "air gap|air gapped|airgap",
  "bonsai#enable-receiving": "post quantum|quantum safe",
  "qr-transport#frames-and-shards": "qr frames|shards",
  "account-pairing#scan-the-account": "pairing|account qr",
  "error-handling#scanning-errors": "scan failed|failed scan",
};
const normalize = (value) =>
  value
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
export function entries(pages) {
  return pages.flatMap(({ title, slug, url, section, parts }) =>
    parts
      .filter((part) => part.text)
      .map((part) => ({
        section,
        title,
        heading: part.url ? part.title : "",
        url: url + part.url,
        aliases: phrases[slug + part.url]?.split("|") ?? [],
        body: part.text
          .replace(/^#{2,3} .*$/gm, "")
          .replace(/!\[[^\]]*\]\([^)]+\)/g, "")
          .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
          .replace(/```[^\n]*/g, "")
          .replace(/[*`|]/g, "")
          .replace(/\s+/g, " ")
          .trim(),
      })),
  );
}
export function search(index, query, filter = "", current = "") {
  const q = normalize(query.slice(0, 150));
  if (!q) return [];
  const words = [...new Set(q.split(" "))];
  const results = [];
  for (const item of index) {
    if (filter && item.section !== filter) continue;
    const title = normalize(item.title),
      heading = normalize(item.heading),
      body = normalize(item.body);
    const alias = item.aliases.includes(q);
    if (
      !alias &&
      !words.every((w) =>
        [title, heading, body, ...item.aliases].some((s) => s.includes(w)),
      )
    )
      continue;
    const score =
      (alias ? 110 : 0) +
      (title === q ? 70 : title.includes(q) ? 34 : 0) +
      (heading === q ? 80 : heading.includes(q) ? 44 : 0) +
      (body.includes(q) ? 10 : 0) +
      (alias && item.section === "User Guide" ? 55 : 0) +
      (item.section === current ? (alias ? 88 : 17) : 0) +
      (!item.heading ? 2 : 0) +
      words.reduce(
        (n, w) =>
          n + (heading.includes(w) ? 8 : 0) + (title.includes(w) ? 5 : 0),
        0,
      );
    const start = Math.max(0, item.body.toLowerCase().indexOf(q) - 38);
    const preview =
      (start ? "…" : "") +
      item.body.slice(start, start + 145) +
      (start + 145 < item.body.length ? "…" : "");
    results.push({
      score,
      section: item.section,
      title: item.title,
      heading: item.heading,
      url: item.url,
      preview,
    });
  }
  return results.sort((a, b) => b.score - a.score).slice(0, 12);
}
