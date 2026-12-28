"use client";
import { useSearchContext } from "fumadocs-ui/contexts/search";
import { useTheme } from "next-themes";
import { Moon, Sun, Search } from "lucide-react";

export default function LandingControls() {
  const { setOpenSearch, hotKey } = useSearchContext();
  const { resolvedTheme, setTheme } = useTheme();
  return (
    <div className="landing-controls">
      <button
        className="find-docs"
        aria-label="Search docs"
        onClick={() => setOpenSearch(true)}
      >
        <Search size={17} />
        <span>Search docs</span>
        <kbd>
          {hotKey[0].display} {hotKey[1].display}
        </kbd>
      </button>
      <button
        className="switch-mode"
        aria-label="Toggle theme"
        onClick={() => setTheme(resolvedTheme === "dark" ? "light" : "dark")}
      >
        <Sun className="hidden dark:block" size={19} />
        <Moon className="dark:hidden" size={19} />
      </button>
    </div>
  );
}
