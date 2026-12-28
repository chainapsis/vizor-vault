import { roots, routes } from "../routes";
import { DocsLayout } from "fumadocs-ui/layouts/docs";
import {
  ArrowLeftRight,
  BookOpen,
  Braces,
  Layers,
  LifeBuoy,
  Link2,
  PenLine,
  ShieldCheck,
  Smartphone,
} from "lucide-react";
import chapters from "../chapters.json";

const icons = {
  start: Smartphone,
  use: ArrowLeftRight,
  features: Layers,
  help: LifeBuoy,
  security: ShieldCheck,
  introduction: BookOpen,
  pairing: Link2,
  signing: PenLine,
  reference: Braces,
};

export default function Shell({ section, children }) {
  const tree = {
    name: section,
    children: chapters
      .filter((p) => p.section === section && p.slug !== "home")
      .map(({ slug, title, url }) => {
        const Icon = icons[slug];
        return { type: "page", name: title, url, icon: <Icon size={16} /> };
      }),
  };

  return (
    <>
      <nav className="sections" aria-label="Documentation">
        {Object.entries(roots).map(([label, url]) => (
          <a
            key={url}
            href={url}
            aria-current={section === label ? "true" : undefined}
          >
            {label}
          </a>
        ))}
      </nav>
      <DocsLayout
        tree={tree}
        nav={{
          url: routes.home,
          title: (
            <span className="brand">
              <img src="/vault.png" alt="" width="30" />
              Vizor Vault
            </span>
          ),
        }}
      >
        {children}
      </DocsLayout>
    </>
  );
}
