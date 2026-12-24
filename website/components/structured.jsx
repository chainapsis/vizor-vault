import { origin, trail } from "../routes";
import { summaries } from "../app/metadata";

export default function Structured({ page }) {
  const url = origin + page.url;
  const site = {
    "@type": "WebSite",
    "@id": origin + "/#website",
    name: "Vizor Vault",
    url: origin + "/",
    inLanguage: "en",
  };
  const article = {
    "@type": page.section === "Developers" ? "TechArticle" : "WebPage",
    name: page.title,
    description: summaries[page.slug],
    url,
    dateModified: page.updated,
    inLanguage: "en",
    isPartOf: { "@id": site["@id"] },
  };
  const graph =
    page.slug === "home"
      ? [
          site,
          {
            "@type": "SoftwareApplication",
            name: "Vizor Vault",
            description: summaries.home,
            url,
            operatingSystem: "Android, iOS",
            applicationCategory: "FinanceApplication",
          },
        ]
      : [
          article,
          {
            "@type": "BreadcrumbList",
            itemListElement: trail(page).map(({ name, url }, i) => ({
              "@type": "ListItem",
              name,
              item: origin + url,
              position: i + 1,
            })),
          },
        ];
  return (
    <script
      type="application/ld+json"
      dangerouslySetInnerHTML={{
        __html: JSON.stringify({
          "@context": "https://schema.org",
          "@graph": graph,
        }).replace(/</g, "\\u003c"),
      }}
    />
  );
}
