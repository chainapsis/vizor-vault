import { routes } from "../routes";
import {
  ArrowRight,
  ArrowUpRight,
  BookOpen,
  CodeXml,
  ShieldCheck,
  QrCode,
  ScanLine,
  ScanEye,
  Send,
  ArrowLeftRight,
} from "lucide-react";
import LandingControls from "./landing-controls";
import Actions from "./actions";
import Viewer from "./viewer";
import "./landing.css";

const paths = [
  [
    BookOpen,
    "User Guide",
    routes.prepare,
    "Set up your spare phone, back up your vault and make a first payment.",
  ],
  [
    ShieldCheck,
    "Security",
    routes.security,
    "Understand what stays offline, what the QR shares and what you need to verify.",
  ],
  [
    CodeXml,
    "Developers",
    routes.introduction,
    "Run the Rust sample and integrate Vault signing into your own wallet.",
  ],
];
const steps = [
  [
    ScanLine,
    "Pair once",
    routes.connect,
    "Scan the account QR with Vizor Wallet. Your everyday phone can now track your balance and activity.",
  ],
  [
    ScanEye,
    "Review offline",
    routes.send + "#review-on-the-offline-screen",
    "Prepare a payment in Wallet. Scan the request with Vault and check the full address, amount and fee.",
  ],
  [
    Send,
    "Sign and send",
    routes.send + "#return-the-signature",
    "Approve on Vault. Scan the signed response with Wallet to verify and broadcast the payment.",
  ],
];

export default function Landing({ features }) {
  return (
    <div className="landing">
      <header>
        <div className="landing-wrap mast">
          <a className="brand" href={routes.home}>
            <img src="/vault.png" width="34" height="34" alt="" />
            Vizor Vault
          </a>
          <nav aria-label="Documentation">
            {paths.map(([, name, url]) => (
              <a key={url} href={url}>
                {name}
              </a>
            ))}
          </nav>
          <LandingControls />
        </div>
      </header>
      <main>
        <section className="landing-hero" id="two-phones-one-wallet">
          <div className="landing-wrap split">
            <div className="pitch">
              <span className="release">Pre-release</span>
              <h1>
                Turn your spare phone into an <em>offline Zcash signer.</em>
              </h1>
              <p>
                Keep your spending keys in Vizor Vault. Use Vizor Wallet on your
                everyday phone to check your balance and send ZEC. The two
                phones communicate only through QR codes.
              </p>
              <div className="hero-links">
                <a href={routes.prepare}>
                  Get Started <ArrowRight size={18} />
                </a>
                <a href={routes.introduction}>
                  <CodeXml size={18} /> For Developers
                </a>
              </div>
              <small>Use test accounts and test funds only.</small>
            </div>
            <figure
              className="device-pair"
              aria-label="Vizor Wallet and Vizor Vault previews"
            >
              <div className="phones">
                <div className="orbit" aria-hidden="true"></div>
                <button
                  className="handset first"
                  data-zoom
                  aria-label="Enlarge Vizor Wallet balance screen"
                  aria-haspopup="dialog"
                >
                  <img
                    src="/screenshots/gallery-wallet-home-dark.png"
                    fetchPriority="high"
                    alt="Vizor Wallet balance and recent activity"
                    width="786"
                    height="1704"
                  />
                </button>
                <button
                  className="handset second"
                  data-zoom
                  aria-label="Enlarge Vizor Vault payment review"
                  aria-haspopup="dialog"
                >
                  <img
                    src="/screenshots/gallery-vault-review-light.png"
                    fetchPriority="high"
                    alt="Vizor Vault payment review and Slide to sign control"
                    width="390"
                    height="844"
                  />
                </button>
                <a
                  className="qr-link"
                  href="#how-qr-signing-works"
                  aria-label="How QR signing works"
                >
                  <QrCode />
                  <ArrowLeftRight />
                </a>
              </div>
              <figcaption className="device-labels">
                <span>
                  Vizor Wallet <small>Online</small>
                </span>
                <span>
                  Vizor Vault <small>Offline</small>
                </span>
              </figcaption>
            </figure>
          </div>
        </section>
        <div className="landing-wrap">
          <section id="how-qr-signing-works" className="flow">
            <h2>How QR signing works</h2>
            <ol>
              {steps.map(([Icon, name, url, copy], i) => (
                <li key={url}>
                  <a href={url}>
                    <span className="step-number">
                      <Icon size={22} />0{i + 1}
                    </span>
                    <h3>
                      {name}
                      <ArrowUpRight size={17} />
                    </h3>
                    <p>{copy}</p>
                  </a>
                </li>
              ))}
            </ol>
          </section>
          <section className="explore">
            <h2>Explore the docs</h2>
            <div>
              {paths.map(([Icon, name, url, copy]) => (
                <a href={url} key={url}>
                  <Icon size={24} />
                  <h3>
                    {name}
                    <ArrowRight size={18} />
                  </h3>
                  <p>{copy}</p>
                </a>
              ))}
            </div>
          </section>
          <section className="capabilities" id="what-you-can-do">
            <h2>What you can do</h2>
            <div
              className="guide"
              dangerouslySetInnerHTML={{ __html: features }}
            />
          </section>
          <footer>
            <a href="/llms.txt">llms.txt</a>
            <a href="/llms-full.txt">Full documentation</a>
            <Actions slug="home" />
          </footer>
        </div>
      </main>
      <Viewer />
    </div>
  );
}
