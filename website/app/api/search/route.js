import pages from "../../../chapters.json";
import { entries, search } from "../../../search-index";
const index = entries(pages);
export function GET(request) {
  const params = request.nextUrl.searchParams;
  return Response.json(
    params.has("query")
      ? search(
          index,
          params.get("query"),
          params.get("section"),
          params.get("current"),
        )
      : index,
  );
}
