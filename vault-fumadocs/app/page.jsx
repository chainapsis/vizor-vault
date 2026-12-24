import chapters from "../chapters.json";
import { pageMetadata } from "./metadata";
import Structured from "./structured";
import Landing from "./landing";

const page = chapters.find((p) => p.slug === "home");
export const metadata = pageMetadata(page);
export default function Home() {
  return (
    <>
      <Structured page={page} />
      <Landing features={page.html.slice(page.html.indexOf("<table>"))} />
    </>
  );
}
