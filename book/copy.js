(() => {
    const title = document.querySelector("main h1");
    if (!title || /\/(print|404)\.html$/.test(location.pathname)) return;
    const file = location.pathname.split("/").pop() || "index.html";
    const page = file === "index.html" ? "introduction.md" : file.replace(/\.html$/, ".md");
    const tools = document.createElement("div");
    tools.className = "guide-tools";
    tools.innerHTML = `
        <button type="button" class="copy-page" title="Copy this chapter as Markdown">Copy page</button>
        <details>
            <summary aria-label="More copy options">⌄</summary>
            <div class="guide-options">
                <button type="button" class="copy-all">Copy all docs</button>
                <button type="button" class="view-page">View as Markdown</button>
                <a href="llms.txt">Agent index (llms.txt)</a>
            </div>
        </details>
        <span role="status"></span>`;
    const heading = document.createElement("div");
    heading.className = "guide-heading";
    title.before(heading);
    heading.append(title, tools);
    const menu = tools.querySelector("details");
    const status = tools.querySelector('[role="status"]');
    const primary = tools.querySelector(".copy-page");
    let timeout;
    function notify(message) {
        clearTimeout(timeout);
        status.textContent = message;
        timeout = setTimeout(() => { status.textContent = ""; }, 2600);
    }
    document.addEventListener("click", event => {
        if (!menu.contains(event.target)) menu.open = false;
    });
    menu.addEventListener("keydown", event => {
        if (event.key === "Escape") {
            menu.open = false;
            menu.querySelector("summary").focus();
        }
    });
    menu.addEventListener("focusout", event => {
        if (event.relatedTarget && !menu.contains(event.relatedTarget)) menu.open = false;
    });

    function showText(text, label) {
        const dialog = document.createElement("dialog");
        dialog.className = "guide-source";
        dialog.innerHTML = '<form method="dialog"><button>Close</button><strong></strong></form><textarea readonly aria-label="Markdown"></textarea>';
        dialog.querySelector("strong").textContent = label;
        const area = dialog.querySelector("textarea");
        area.value = text;
        document.body.append(dialog);
        dialog.addEventListener("close", () => dialog.remove(), { once: true });
        dialog.showModal();
        area.focus();
        area.select();
    }

    async function read(path, preview = false) {
        menu.open = false;
        primary.focus({ preventScroll: true });
        const source = fetch(path).then(async response => {
            if (!response.ok) throw new Error("Missing chapter");
            const text = await response.text();
            if (!text.startsWith("# ")) throw new Error("Unexpected content");
            return text;
        });
        try {
            if (preview) return showText(await source, "Page Markdown");
            try {
                // Safari needs the clipboard call in the original click handler.
                if (window.ClipboardItem && navigator.clipboard?.write) {
                    const blob = source.then(text => new Blob([text], { type: "text/plain" }));
                    await navigator.clipboard.write([new ClipboardItem({ "text/plain": blob })]);
                } else {
                    await navigator.clipboard.writeText(await source);
                }
                notify(path === page ? "Page copied" : "All docs copied");
            } catch {
                showText(await source, "Copy the selected Markdown");
            }
        } catch {
            notify("Could not load Markdown");
        }
    }
    primary.onclick = () => read(page);
    tools.querySelector(".copy-all").onclick = () => read("llms-full.txt");
    tools.querySelector(".view-page").onclick = () => read(page, true);
})();
