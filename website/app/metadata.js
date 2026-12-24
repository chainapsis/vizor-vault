import { origin } from "../routes.js";
export const summaries = {
  home: "Turn a spare phone into an offline Zcash signer. Set up Vizor Vault, connect Vizor Wallet and review payments by QR code.",
  prepare:
    "Prepare an offline phone for Vizor Vault and a connected phone for Vizor Wallet. Check your settings before creating or restoring a vault.",
  backup:
    "Create or restore a vault, write down your 24 words and check your backup on the offline phone.",
  connect:
    "Connect Vizor Wallet to Vizor Vault by QR code and choose what account information to share.",
  receive:
    "Check a Zcash receiving address on the offline phone before sharing it with a sender.",
  send: "Prepare a Zcash payment, review the recipient and fee on Vault, then return the signed response to Wallet.",
  bonsai:
    "Learn how experimental Quantum-Safe funds work, which transfers are supported and what becomes public.",
  voting:
    "Review the voting round and delegated voting power before approving a request on Vizor Vault.",
  vaults:
    "Manage separate vaults and open a passphrase account with an extra word.",
  unlock:
    "Choose a PIN or password, enable biometrics and adjust when Vizor Vault locks.",
  help: "Troubleshoot QR scans, refused requests and version mismatches, and find answers to common setup questions.",
  security:
    "Understand what Vizor Vault verifies offline and which risks still depend on the phone, the backup and your review.",
  offline:
    "See what crosses the QR connection and which data stays on each phone.",
  protection:
    "Learn how Vizor Vault protects local keys, authorizes sensitive actions and covers private screens.",
  introduction:
    "Integrate your wallet with Vizor Vault. Pair an account, exchange QR frames and verify signatures with the Rust SDK.",
  "getting-started":
    "Run a recorded Testnet payment locally and add the Vizor Vault SDK crates to your Rust wallet.",
  "account-pairing":
    "Import a Vault account from its QR code and check the viewing material before using it.",
  "address-verification":
    "Display an address QR in your wallet and interpret verification results on Vizor Vault.",
  "qr-transport":
    "Display and receive multipart QR messages with the Vizor Vault transport API.",
  "transaction-signing":
    "Prepare and validate a signing request, verify the response and finish a Zcash transaction.",
  "quantum-safe":
    "Verify Quantum-Safe public keys and implement supported post-quantum payment flows.",
  "error-handling":
    "Handle scan errors, signing refusals, invalid responses and interrupted requests.",
  testing:
    "Test an integration with recorded fixtures and the Vault simulator, then check device-specific behavior.",
  "security-considerations":
    "Review wallet responsibilities, design limits and the security checklist for a Vault integration.",
  "api-reference":
    "Look up the Rust APIs for Vault account import, QR transport, address checks and transaction signing.",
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
