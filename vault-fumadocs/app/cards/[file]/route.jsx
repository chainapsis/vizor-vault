import pages from "../../../chapters.json";
import { ImageResponse } from "next/og";
import { readFile } from "node:fs/promises";
import { join } from "node:path";

export const dynamic = "force-static";
export const dynamicParams = false;
export function generateStaticParams() {
  return pages.map((p) => ({ file: p.slug + ".png" }));
}

// Stack fine contours to give the Vault mark depth without a raster texture.
function contours(count, draw) {
  return Array.from({ length: count }, (_, i) => draw(i / (count - 1)));
}

function vaultMark() {
  const arch = contours(46, (u) => {
    const r = 95 + 70 * u;
    const y = 227 - 15 * u;
    return `M${396 - r} ${y + 56} V${y} a${r} ${r} 0 0 1 ${2 * r} 0 v56`;
  });
  const bands = [0, 1].flatMap((layer) =>
    contours(64, (u) => {
      const y = 273 + layer * 145 + u * 112;
      const inset = layer * 45 * u ** 5;
      return `M${146 + inset} ${y + inset * 0.43} L396 ${y + 108} L${646 - inset} ${y + inset * 0.43}`;
    }),
  );
  return [...arch, ...bands];
}

function shields(phase) {
  return contours(104, (u) => {
    const r = 98 + u * 225;
    const x = 415 + 43 * Math.sin(phase + u * 5);
    const y = 310 + 22 * Math.cos(phase + u * 4);
    return `M${x} ${y - 1.13 * r} q${0.57 * r} ${0.32 * r} ${r} ${0.38 * r} v${0.68 * r} q0 ${0.82 * r} ${-r} ${1.35 * r} q${-r} ${-0.53 * r} ${-r} ${-1.35 * r} v${-0.68 * r} q${0.43 * r} ${-0.06 * r} ${r} ${-0.38 * r} Z`;
  });
}

function wireframe(phase) {
  return [0, 1, 2].flatMap((layer) =>
    contours(42, (u) => {
      const y = 92 + layer * 165 + u * 107;
      const angle = 0.36 * Math.sin(phase + layer * 0.77 + u * 0.91);
      const dx = 310 * Math.cos(angle),
        dy = 165 * Math.sin(angle);
      const sx = 310 * Math.sin(angle),
        sy = 165 * Math.cos(angle);
      return `M${423 - dx} ${y - dy} L${423 + sx} ${y - sy} L${423 + dx} ${y + dy} L${423 - sx} ${y + sy} Z`;
    }),
  );
}

function ribbon(phase) {
  return contours(86, (u) => {
    const points = Array.from({ length: 300 }, (_, j) => {
      const t = (j * Math.PI) / 150;
      const wave = 3 * t + phase + u * 3.8;
      const radius = 156 + u * 141 + 67 * Math.sin(wave);
      const x = 429 + radius * Math.cos(t) + 36 * Math.sin(wave);
      const y = 315 + radius * Math.sin(t) * 1.1;
      return Math.round(x * 10) / 10 + "," + Math.round(y * 10) / 10;
    });
    return "M" + points.join(" ") + "Z";
  });
}

function Engraving({ section, number }) {
  const phase = 0.6 + number * 0.29;
  const draw = {
    Home: vaultMark,
    Security: shields,
    Developers: wireframe,
    "User Guide": ribbon,
  }[section];
  const paths = draw(phase).map((d, i) => (
    <path
      key={i}
      d={d}
      stroke="url(#ink)"
      strokeWidth={section === "Developers" ? 1.15 : 1.55}
      fill="none"
    />
  ));
  return (
    <svg
      width="680"
      height="630"
      viewBox="0 0 680 630"
      style={{ position: "absolute", right: 0, top: 0 }}
    >
      <defs>
        <linearGradient id="ink" x1="0%" y1="5%" x2="88%" y2="92%">
          <stop offset="0%" stopColor="#7c0035" />
          <stop offset="27%" stopColor="#ff1963" />
          <stop offset="49%" stopColor="#ff9fbc" />
          <stop offset="66%" stopColor="#ff1256" />
          <stop offset="100%" stopColor="#63001e" />
        </linearGradient>
      </defs>
      <g
        transform={
          section === "Home"
            ? "translate(50 18) scale(0.86)"
            : section === "User Guide"
              ? undefined
              : "translate(32 0)"
        }
      >
        {paths}
      </g>
    </svg>
  );
}

const breaks = {
  backup: 2,
  receive: 3,
  send: 2,
  unlock: 2,
  help: 2,
  protection: 3,
};
function lines(page) {
  if (page.slug === "home")
    return ["Turn your spare phone", "into an offline", "Zcash signer."];
  const words = page.title.split(" ");
  const at = words.length > 1 ? (breaks[page.slug] ?? 1) : 0;
  return at
    ? [words.slice(0, at).join(" "), words.slice(at).join(" ")]
    : [page.title];
}

export async function GET(request, { params }) {
  const { file } = await params;
  const page = pages.find((p) => p.slug + ".png" === file);
  if (!page) return new Response(null, { status: 404 });
  const home = page.slug === "home";
  const group = pages.filter(
    (p) => p.slug !== "home" && p.section === page.section,
  );
  const number = group.indexOf(page) + 1;
  const title = lines(page);
  // Wide words need extra room even when their character counts are short.
  const displaySizes = {
    home: 56,
    bonsai: 72,
    "quantum-safe": 82,
    protection: 76,
  };
  const size =
    displaySizes[page.slug] ??
    Math.min(
      94,
      Math.floor(1140 / Math.max(...title.map((line) => line.length))),
    );
  const asset = (name) => readFile(join(process.cwd(), "public", name));
  const [font, serif, mono, logo] = await Promise.all([
    asset("Geist-SemiBold.ttf"),
    asset("YoungSerif-Medium.ttf"),
    asset("GeistMono-Regular.ttf"),
    asset("vault.png"),
  ]);
  return new ImageResponse(
    <div
      style={{
        display: "flex",
        flexDirection: "column",
        justifyContent: "space-between",
        width: 1200,
        height: 630,
        background:
          "radial-gradient(ellipse at 85% 55%, #480a20, #100c11 54%, #0b0a0d)",
        color: "#fff9f7",
        fontFamily: "Geist",
        padding: "59px 68px",
      }}
    >
      <Engraving section={home ? "Home" : page.section} number={number} />
      <div
        style={{
          display: "flex",
          alignItems: "center",
          fontSize: 41,
          letterSpacing: -1.9,
        }}
      >
        <img
          width={62}
          height={62}
          src={"data:image/png;base64," + logo.toString("base64")}
          style={{ borderRadius: 14, marginRight: 15 }}
        />
        Vizor Vault
      </div>
      <div
        style={{
          display: "flex",
          flexDirection: "column",
          fontSize: size,
          letterSpacing: -size * 0.054,
          lineHeight: 1.07,
        }}
      >
        {title.map((line, i) => {
          const accent = title.length > 1 && i === title.length - 1;
          const fontSize = accent ? (home ? 88 : size * 0.95) : size;
          return (
            <div
              key={i}
              style={{
                fontFamily: accent ? "Young" : "Geist",
                fontSize,
                letterSpacing: fontSize * (accent ? -0.035 : -0.054),
                marginTop: home && accent ? 9 : 0,
              }}
            >
              {line}
            </div>
          );
        })}
      </div>
      <div
        style={{
          display: "flex",
          alignItems: "center",
          fontFamily: "Mono",
          fontSize: 30,
          letterSpacing: 1.4,
          color: "#ff799f",
        }}
      >
        <div
          style={{
            width: 48,
            height: 3,
            background: "#ff2365",
            marginRight: 20,
          }}
        />
        {home
          ? "DOCUMENTATION"
          : page.section.toUpperCase() +
            "   /   " +
            String(number).padStart(2, "0")}
      </div>
    </div>,
    {
      width: 1200,
      height: 630,
      fonts: [
        { name: "Geist", data: font },
        { name: "Young", data: serif },
        { name: "Mono", data: mono },
      ],
    },
  );
}
