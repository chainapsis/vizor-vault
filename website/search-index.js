// Match everyday language to the section that answers the question.
const phrases = {
  "help#i-lost-a-phone-or-the-backup":
    "lost phone|lost device|lose phone|stolen phone|missing phone|lost wallet",
  "help#the-scan-is-stuck":
    "scan failed|scan not working|camera|qr stuck|qr code not working|cannot scan|failed scan",
  "help#vault-refused-the-request":
    "request refused|wrong network|account mismatch",
  "start#prepare-the-spare-phone":
    "getting started|setup|set up|offline signer|cold wallet",
  "start#create-or-restore-a-vault":
    "seed phrase|recovery phrase|recovery words|mnemonic|secret passphrase|24 words|backup|restore|recover wallet|restore wallet|recover vault",
  "start#connect-vizor-wallet":
    "pairing|connect|pair wallet|link wallet|account qr",
  "use#check-your-address": "verify address|address verification|deposit",
  "use#send-a-payment": "send|send zec|sign payment",
  "features#post-quantum-funds": "post quantum|quantum safe",
  "features#passphrase-accounts": "extra word|hidden vault|passphrase account",
  "features#locking": "pin|password|biometrics|fingerprint|face id",
  "security#what-the-qr-codes-carry": "air gap|air gapped|airgap",
  "pairing#scan-the-account": "pairing|account qr",
  "signing#3-show-the-request": "qr frames|shards",
  "reference#handle-errors": "scan failed|failed scan",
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
