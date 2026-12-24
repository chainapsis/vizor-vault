"use client";
import { useEffect, useRef, useState } from "react";
import { Copy, ChevronDown, ArrowUpRight } from "lucide-react";

const empty = [];
export default function Actions({ slug, parts = empty }) {
  const menu = useRef(null),
    timer = useRef();
  const [status, setStatus] = useState("");
  const file = "/" + slug + ".md";
  function announce(text) {
    clearTimeout(timer.current);
    setStatus(text);
    timer.current = setTimeout(() => setStatus(""), 2600);
  }
  async function copy(value, message = "Copied") {
    menu.current.open = false;
    try {
      if (!value) throw Error();
      if (typeof value === "string") await navigator.clipboard.writeText(value);
      else if (
        typeof ClipboardItem !== "undefined" &&
        navigator.clipboard.write
      )
        await navigator.clipboard.write([
          new ClipboardItem({
            "text/plain": value.then(
              (s) => new Blob([s], { type: "text/plain" }),
            ),
          }),
        ]);
      else await navigator.clipboard.writeText(await value);
      announce(message);
    } catch {
      announce("Copy failed. Check clipboard access.");
    }
  }
  function copyFile(path, ai) {
    const text = fetch(path).then((r) => {
      if (!r.ok) throw Error();
      return r.text();
    });
    copy(text, ai ? "Page copied. Paste it in the new chat." : "Copied");
  }
  useEffect(() => {
    function click(e) {
      const button = e.target.closest("button");
      if (!menu.current.contains(e.target)) menu.current.open = false;
      if (!button) return;
      const { anchor, section } = button.dataset;
      if (anchor)
        copy(location.origin + location.pathname + "#" + anchor, "Link copied");
      if (section)
        copy(
          parts.find((p) => p.url === "#" + section)?.text,
          "Section copied",
        );
      if (button.hasAttribute("data-copy"))
        copy(
          button.closest("figure").querySelector("code").textContent,
          "Code copied",
        );
    }
    function escape(e) {
      if (e.key === "Escape" && menu.current.open) {
        menu.current.open = false;
        menu.current.querySelector("summary").focus();
      }
    }
    document.addEventListener("click", click);
    document.addEventListener("keydown", escape);
    return () => {
      clearTimeout(timer.current);
      document.removeEventListener("click", click);
      document.removeEventListener("keydown", escape);
    };
  }, [parts]);
  return (
    <div className="actions">
      <button onClick={() => copyFile(file)}>
        <Copy size={14} />
        Copy page
      </button>
      <details ref={menu}>
        <summary aria-label="More page actions">
          <ChevronDown size={14} />
        </summary>
        <div>
          <button onClick={() => copyFile("/developers.txt")}>
            Copy developer docs
          </button>
          <button onClick={() => copyFile("/llms-full.txt")}>
            Copy all docs
          </button>
          <a href={file} target="_blank" rel="noopener noreferrer">
            View as Markdown <ArrowUpRight size={14} />
          </a>
          <small>
            Copy this page, then paste it in a new chat. Never paste wallet
            data.
          </small>
          {["ChatGPT", "Claude"].map((name, i) => (
            <a
              key={name}
              href={i ? "https://claude.ai/new" : "https://chatgpt.com/"}
              target="_blank"
              rel="noopener noreferrer"
              onClick={() => copyFile(file, true)}
            >
              Open in {name}
              <ArrowUpRight size={14} />
            </a>
          ))}
        </div>
      </details>
      <span role="status" className="copy-status">
        {status}
      </span>
    </div>
  );
}
