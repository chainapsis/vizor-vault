"use client";
import { useState } from "react";
import { ThumbsUp, ThumbsDown, Copy } from "lucide-react";

export default function PageEnd({ title, updated, url }) {
  const [choice, setChoice] = useState(""),
    [copied, setCopied] = useState("");
  async function copy() {
    const text = [
      choice + " — " + title,
      location.origin + url,
      "Source updated " + updated,
      "",
      "What should stay or change?",
      "",
      "Use only public examples. Never include wallet information.",
    ].join("\n");
    try {
      await navigator.clipboard.writeText(text);
      setCopied("Template copied");
    } catch {
      setCopied("Copy failed");
    }
  }
  return (
    <footer className="page-end">
      <div>
        <time dateTime={updated}>
          Updated{" "}
          {new Date(updated).toLocaleDateString("en-US", {
            timeZone: "UTC",
            month: "short",
            day: "numeric",
            year: "numeric",
          })}
        </time>
        <button
          onClick={() => {
            setChoice("Suggested edit");
            setCopied("");
          }}
        >
          Suggest an edit
        </button>
      </div>
      <div>
        <strong>Was this page helpful?</strong>
        {[
          ["Helpful", ThumbsUp],
          ["Needs work", ThumbsDown],
        ].map(([label, Icon]) => (
          <button
            key={label}
            aria-label={label}
            aria-pressed={choice === label}
            onClick={() => {
              setChoice(label);
              setCopied("");
            }}
          >
            <Icon size={16} />
          </button>
        ))}
      </div>
      {choice && (
        <aside>
          <p>
            Copy a feedback template to share with the team. Nothing is sent
            automatically.
          </p>
          <button onClick={copy} aria-live="polite">
            <Copy size={14} />
            {copied || "Copy template"}
          </button>
        </aside>
      )}
    </footer>
  );
}
