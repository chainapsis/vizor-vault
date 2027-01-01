export const origin = new URL(process.env.DOCS_URL || "http://127.0.0.1:3880")
  .origin;
export const routes = {
  home: "/",
  start: "/guide/getting-started",
  use: "/guide/receive-and-send",
  features: "/guide/more-features",
  help: "/guide/troubleshooting",
  security: "/security",
  introduction: "/developers",
  pairing: "/developers/pairing",
  signing: "/developers/signing",
  reference: "/developers/reference",
};
export const roots = {
  "User Guide": routes.start,
  Security: routes.security,
  Developers: routes.introduction,
};
export function trail(page) {
  const links = [{ name: "Vizor Vault", url: "/" }];
  if (page.slug === "home") return links;
  if (page.url !== roots[page.section])
    links.push({ name: page.section, url: roots[page.section] });
  links.push({ name: page.title, url: page.url });
  return links;
}
