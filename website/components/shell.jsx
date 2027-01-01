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
import Header from "./header";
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

export default function Shell({ section, slug, children }) {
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
      <Header section={section} slug={slug} />
      <DocsLayout
        tree={tree}
        nav={{ enabled: false }}
        slots={{ navTitle: false }}
        searchToggle={{ enabled: false }}
        themeSwitch={{ enabled: false }}
        sidebar={{ collapsible: false }}
      >
        {children}
      </DocsLayout>
    </>
  );
}
