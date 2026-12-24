"use client";
import { useEffect, useRef, useState } from "react";
import { X, ArrowLeft, ArrowRight } from "lucide-react";
export default function Viewer() {
  const viewer = useRef(null);
  const [images, setImages] = useState([]),
    [index, setIndex] = useState(0);
  const next = (delta) => {
    setIndex((i) => (i + delta + images.length) % images.length);
    viewer.current.scrollTop = 0;
  };
  useEffect(() => {
    function enlarge(e) {
      const target = e.target.closest("[data-zoom]");
      if (!target) return;
      const buttons = Array.from(document.querySelectorAll("[data-zoom]"));
      const visible = buttons.map((b) =>
        [...b.querySelectorAll("img")].find((img) => img.clientWidth),
      );
      if (visible.some((img) => !img)) return;
      setImages(visible.map(({ src, alt }) => ({ src, alt })));
      setIndex(buttons.indexOf(target));
      viewer.current.showModal();
    }
    document.addEventListener("click", enlarge);
    return () => document.removeEventListener("click", enlarge);
  }, []);
  return (
    <dialog
      ref={viewer}
      className="viewer"
      aria-label="App screenshot"
      onClick={(e) => {
        if (e.target === viewer.current) viewer.current.close();
      }}
      onKeyDown={(e) => {
        if (e.key === "ArrowLeft") next(-1);
        if (e.key === "ArrowRight") next(1);
      }}
    >
      <div className="viewer-nav">
        {images.length > 1 && (
          <>
            <button aria-label="Previous screenshot" onClick={() => next(-1)}>
              <ArrowLeft size={16} />
            </button>
            <span aria-live="polite">
              {index + 1} / {images.length}
            </span>
            <button aria-label="Next screenshot" onClick={() => next(1)}>
              <ArrowRight size={16} />
            </button>
          </>
        )}
        <button onClick={() => viewer.current.close()}>
          <X size={16} /> Close
        </button>
      </div>
      {images[index] && <img {...images[index]} />}
    </dialog>
  );
}
