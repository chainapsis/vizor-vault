import { origin } from "../routes.js";
export const summaries = {
  home: "Turn a spare phone into an offline Zcash signer. Set up Vizor Vault, connect Vizor Wallet and review payments by QR code.",
  start:
    "Prepare a spare phone, create or restore a vault and connect Vizor Wallet by QR code.",
  use: "Check a receiving address offline, then review, sign and send a Zcash payment.",
  features:
    "Use post-quantum funds, voting, several vaults, passphrase accounts and locking, and see what this build supports.",
  help: "Fix a stuck scan or a refused request, and find out what to do after losing a phone or backup.",
  security:
    "See what the QR codes carry, what Vizor Vault checks and which risks still depend on you.",
  introduction:
    "Run the Rust sample and add the Vizor Vault SDK crates to your wallet.",
  pairing:
    "Import a Vault account from its QR code, verify it and check the first address on the phone.",
  signing:
    "Prepare a signing request, show it as QR codes, verify the response and finish the transaction.",
  reference:
    "Handle scan and signing errors, look up size limits and test without a phone.",
};

export function pageMetadata({ slug, title: chapter, url }) {
  const title =
    slug === "home"
      ? "Vizor Vault · Offline Zcash signer"
      : chapter + " · Vizor Vault";
  const description = summaries[slug];
  const image = {
    url: origin + "/cards/" + slug + ".png",
    width: 1200,
    height: 630,
    alt: title,
  };
  return {
    title,
    description,
    alternates: {
      canonical: origin + url,
      types: { "text/markdown": origin + "/" + slug + ".md" },
    },
    openGraph: {
      url: origin + url,
      title,
      description,
      siteName: "Vizor Vault",
      type: slug === "home" ? "website" : "article",
      images: [image],
    },
    twitter: {
      card: "summary_large_image",
      title,
      description,
      images: [image],
    },
  };
}
