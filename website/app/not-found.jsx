import { roots } from "../routes";
import LandingControls from "../components/landing-controls";

export const metadata = { title: "Page not found · Vizor Vault" };

export default function Missing() {
  return (
    <main className="missing">
      <a className="brand" href="/">
        <img src="/vault.png" alt="" width="36" />
        Vizor Vault
      </a>
      <small>404</small>
      <h1>Page not found</h1>
      <p>Search the docs or start with one of these guides.</p>
      <LandingControls />
      <nav>
        {Object.entries(roots).map(([name, url]) => (
          <a key={name} href={url}>
            {name} →
          </a>
        ))}
      </nav>
    </main>
  );
}
