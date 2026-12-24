import { notFound } from "next/navigation";
import { pageMetadata } from "../metadata";
import Structured from "../../components/structured";
import Viewer from "../../components/viewer";
import Shell from "../../components/shell";
import { DocsPage, DocsTitle, DocsBody } from "fumadocs-ui/page";
import { ArrowRight, Workflow } from "lucide-react";
import chapters from "../../chapters.json";
import { routes, trail } from "../../routes";
import Actions from "../../components/actions";
import PageEnd from "../../components/page-end";

export const dynamicParams = false;
export function generateStaticParams() {
  return chapters
    .filter((p) => p.slug !== "home")
    .map((p) => ({ path: p.url.slice(1).split("/") }));
}
async function chapter(params) {
  const url = "/" + (await params).path.join("/");
  return chapters.find((p) => p.url === url) ?? notFound();
}
export async function generateMetadata({ params }) {
  return pageMetadata(await chapter(params));
}
export default async function Page({ params }) {
  const page = await chapter(params);
  const { title, toc, slug, html, section, minutes, updated, parts } = page;
  const intro = slug === "introduction";
  const siblings = chapters.filter(
    (p) => p.section === section && p.slug !== "home",
  );
  const index = siblings.indexOf(page);
  const previous = siblings[index - 1],
    next = siblings[index + 1];
  return (
    <Shell section={section}>
      <Structured page={page} />
      <DocsPage
        toc={toc}
        breadcrumb={{ enabled: false }}
        footer={{ enabled: false }}
      >
        <div className="tools">
          <nav aria-label="Breadcrumb" className="crumbs">
            {trail(page)
              .slice(0, -1)
              .map((p) => (
                <a key={p.url} href={p.url}>
                  {p.name}
                </a>
              ))}
            <span aria-current="page">{title}</span>
          </nav>
          <Actions slug={slug} parts={parts} />
        </div>
        <DocsTitle>{intro ? "Integrate Vizor Vault" : title}</DocsTitle>
        <div className="read-info">
          <span>
            {section} · {index + 1} of {siblings.length}
          </span>
          <span>{minutes} min read</span>
        </div>
        {intro && (
          <div className="launch">
            <a href={routes["getting-started"] + "#run-a-complete-round"}>
              Run the sample <ArrowRight size={16} />
            </a>
            <a href="#how-a-payment-works">
              <Workflow size={16} /> QR flow
            </a>
          </div>
        )}
        <DocsBody>
          <div
            className={"guide " + slug}
            dangerouslySetInnerHTML={{ __html: html }}
          />
        </DocsBody>
        {html.includes("data-zoom") && <Viewer />}
        <PageEnd title={title} updated={updated} url={page.url} />
        <nav className="next-pages" aria-label="More in this section">
          {previous && (
            <a rel="prev" href={previous.url}>
              <small>← Previous</small>
              {previous.title}
            </a>
          )}
          {next && (
            <a rel="next" href={next.url}>
              <small>Next →</small>
              {next.title}
            </a>
          )}
        </nav>
      </DocsPage>
    </Shell>
  );
}
