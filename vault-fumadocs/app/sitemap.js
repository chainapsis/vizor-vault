import pages from "../chapters.json";
import { origin } from "../routes";
export default function sitemap() {
  return pages.map((page) => ({
    url: origin + page.url,
    lastModified: page.updated,
  }));
}
