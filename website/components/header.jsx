import { roots, routes } from "../routes";
import { Menu } from "lucide-react";
import LandingControls from "./landing-controls";
import chapters from "../chapters.json";

// The same bar on every page. Phones get the pages in one menu instead.
export default function Header({ section, slug }) {
  return (
    <header className="top">
      <div className="mast">
        <a className="brand" href={routes.home}>
          <img src="/vault.png" width="34" height="34" alt="" />
          Vizor Vault
        </a>
        <nav aria-label="Documentation">
          {Object.entries(roots).map(([name, url]) => (
            <a
              key={url}
              href={url}
              aria-current={name === section ? "true" : undefined}
            >
              {name}
            </a>
          ))}
        </nav>
        <LandingControls />
        <button className="open-menu" popoverTarget="menu" aria-label="Menu">
          <Menu size={20} />
        </button>
        <nav id="menu" popover="auto" aria-label="All pages">
          {Object.keys(roots).map((name) => (
            <div key={name}>
              <strong>{name}</strong>
              {chapters
                .filter((p) => p.section === name && p.slug !== "home")
                .map((p) => (
                  <a
                    key={p.url}
                    href={p.url}
                    aria-current={p.slug === slug ? "page" : undefined}
                  >
                    {p.title}
                  </a>
                ))}
            </div>
          ))}
        </nav>
      </div>
    </header>
  );
}
