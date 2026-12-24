export default {
  async headers() {
    return [
      "/:file.md",
      "/llms.txt",
      "/llms-full.txt",
      "/developers.txt",
      "/api/search",
    ].map((source) => ({
      source,
      headers: [{ key: "X-Robots-Tag", value: "noindex" }],
    }));
  },
};
