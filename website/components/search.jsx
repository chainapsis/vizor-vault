"use client";
import { useEffect, useRef, useState, useMemo } from "react";
import { usePathname } from "next/navigation";
import { Search as Lens, X } from "lucide-react";
import { search } from "../search-index";
import { roots } from "../routes";

export default function Search({ open, onOpenChange }) {
  const dialog = useRef(null),
    input = useRef(null);
  const [query, setQuery] = useState(""),
    [filter, setFilter] = useState(""),
    [index, setIndex] = useState(null),
    [failed, setFailed] = useState(false),
    [active, setActive] = useState(0);
  const pathname = usePathname();
  const current = Object.keys(roots).find(
    (name) => pathname.split("/")[1] === roots[name].split("/")[1],
  );
  const results = useMemo(
    () => search(index ?? [], query, filter, current),
    [index, query, filter, current],
  );
  useEffect(() => {
    if (!open) {
      dialog.current?.close();
      return;
    }
    dialog.current.showModal();
    input.current.focus();
    setFailed(false);
    setActive(0);
    setQuery("");
    setFilter("");
    if (index) return;
    const abort = new AbortController();
    fetch("/api/search", { signal: abort.signal })
      .then((r) => {
        if (!r.ok) throw Error();
        return r.json();
      })
      .then(setIndex)
      .catch(() => {
        if (!abort.signal.aborted) setFailed(true);
      });
    return () => abort.abort();
  }, [open]);
  function select(i) {
    setActive(i);
    document.getElementById("match-" + i)?.scrollIntoView({ block: "nearest" });
  }
  return (
    <dialog
      ref={dialog}
      className="finder"
      aria-label="Search documentation"
      onCancel={() => onOpenChange(false)}
      onClick={(e) => {
        if (e.target === dialog.current) onOpenChange(false);
      }}
    >
      <div>
        <div className="query">
          <Lens size={19} />
          <input
            ref={input}
            type="search"
            autoComplete="off"
            spellCheck={false}
            aria-label="Search docs"
            placeholder="Search docs…"
            maxLength={150}
            value={query}
            role="combobox"
            aria-expanded={!!results.length}
            aria-controls="matches"
            aria-activedescendant={
              results[active] ? "match-" + active : undefined
            }
            onChange={(e) => {
              setQuery(e.target.value);
              setActive(0);
            }}
            onKeyDown={(e) => {
              if (!results.length || e.nativeEvent.isComposing) return;
              if (e.key === "ArrowDown" || e.key === "ArrowUp") {
                e.preventDefault();
                select(
                  (active + (e.key === "ArrowDown" ? 1 : -1) + results.length) %
                    results.length,
                );
              }
              // Closing returns focus to the search button. This Enter must not press it.
              if (e.key === "Enter") {
                e.preventDefault();
                document.getElementById("match-" + active)?.click();
              }
            }}
          />
          <button aria-label="Close search" onClick={() => onOpenChange(false)}>
            <X size={18} />
          </button>
        </div>
        <div className="filters">
          {["", ...Object.keys(roots)].map((f) => (
            <button
              key={f}
              aria-pressed={filter === f}
              onClick={() => {
                setFilter(f);
                setActive(0);
                input.current.focus();
              }}
            >
              {f || "All"}
            </button>
          ))}
        </div>
        <div id="matches" role="listbox" aria-label="Results">
          {results.map((r, i) => (
            <a
              key={r.url}
              id={"match-" + i}
              role="option"
              aria-selected={active === i}
              href={r.url}
              onClick={() => onOpenChange(false)}
            >
              <small>
                {r.section}
                {r.heading ? " / " + r.title : ""}
              </small>
              <strong>{r.heading || r.title}</strong>
              <span>{r.preview}</span>
            </a>
          ))}
        </div>
        {!results.length && (
          <div className="empty-search" role="status">
            {failed
              ? "Search is unavailable. Reopen to try again."
              : !index
                ? "Loading docs…"
                : query
                  ? "No matches. Try fewer words or another section."
                  : "Search by topic or task. Keep wallet data private."}
          </div>
        )}
      </div>
    </dialog>
  );
}
