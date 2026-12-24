import { routes } from "../routes";
import { DocsLayout } from "fumadocs-ui/layouts/docs";
import {
  House,
  Smartphone,
  KeyRound,
  ArrowDownLeft,
  ArrowUpRight,
  Fingerprint,
  Vote,
  Layers,
  LifeBuoy,
  WifiOff,
  ShieldCheck,
  Eye,
  BookOpen,
  Terminal,
  Link2,
  ScanLine,
  QrCode,
  PenLine,
  Shield,
  TriangleAlert,
  FlaskConical,
  Lock,
  Braces,
} from "lucide-react";
import chapters from "../chapters.json";

const icons = [
  House,
  Smartphone,
  KeyRound,
  Link2,
  ArrowDownLeft,
  ArrowUpRight,
  Shield,
  Vote,
  Layers,
  Fingerprint,
  LifeBuoy,
  ShieldCheck,
  WifiOff,
  Eye,
  BookOpen,
  Terminal,
  Link2,
  ScanLine,
  QrCode,
  PenLine,
  Shield,
  TriangleAlert,
  FlaskConical,
  Lock,
  Braces,
];

export default function Shell({ section, children }) {
  const visible = chapters.filter((p) => p.section === section);
  const tree = {
    name: section,
    children: visible.flatMap(({ slug, title, group }, i) => {
      const Icon = icons[chapters.findIndex((c) => c.slug === slug)];
      const section =
        visible[i - 1]?.group === group
          ? []
          : [{ type: "separator", name: group }];
      return [
        ...section,
        {
          type: "page",
          name: title,
          url: routes[slug],
          icon: <Icon size={16} />,
        },
      ];
    }),
  };

  return (
    <>
      <nav className="sections" aria-label="Documentation">
        {[
          ["User Guide", "prepare"],
          ["Security", "security"],
          ["Developers", "introduction"],
        ].map(([label, path]) => (
          <a
            key={path}
            href={routes[path]}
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
