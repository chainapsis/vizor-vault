export const origin = new URL(process.env.DOCS_URL || "http://127.0.0.1:3880")
  .origin;
export const routes = {
  home: "/",
  prepare: "/guide/getting-started",
  backup: "/guide/backup-and-recovery",
  connect: "/guide/connect-vizor-wallet",
  receive: "/guide/receive-zcash",
  send: "/guide/send-zcash",
  bonsai: "/guide/quantum-safe-funds",
  voting: "/guide/voting",
  vaults: "/guide/multiple-vaults",
  unlock: "/guide/pin-and-biometrics",
  help: "/guide/troubleshooting",
  security: "/security",
  offline: "/security/offline-architecture",
  protection: "/security/key-and-screen-protection",
  introduction: "/developers",
  "getting-started": "/developers/getting-started",
  "account-pairing": "/developers/account-pairing",
  "address-verification": "/developers/address-verification",
  "qr-transport": "/developers/qr-transport",
  "transaction-signing": "/developers/transaction-signing",
  "quantum-safe": "/developers/post-quantum",
  "error-handling": "/developers/error-handling",
  testing: "/developers/testing",
  "security-considerations": "/developers/security-considerations",
  "api-reference": "/developers/api-reference",
};
export const roots = {
  "User Guide": routes.prepare,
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
