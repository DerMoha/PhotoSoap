"use client";

import { useRef, useEffect, useState, useCallback } from "react";
import { toPng } from "html-to-image";

// ─── Canvas dimensions ────────────────────────────────────────────────────────
const W = 1320;
const H = 2868;

// ─── Mockup measurements (pre-measured from mockup.png) ──────────────────────
const MK_W = 1022;
const MK_H = 2082;
const SC_L = (52 / MK_W) * 100;
const SC_T = (46 / MK_H) * 100;
const SC_W = (918 / MK_W) * 100;
const SC_H = (1990 / MK_H) * 100;
const SC_RX = (126 / 918) * 100;
const SC_RY = (126 / 1990) * 100;

// ─── Export sizes ─────────────────────────────────────────────────────────────
const SIZES = [
  { label: '6.9"', w: 1320, h: 2868 },
  { label: '6.5"', w: 1284, h: 2778 },
  { label: '6.3"', w: 1206, h: 2622 },
  { label: '6.1"', w: 1125, h: 2436 },
] as const;

// ─── Phone mockup component ───────────────────────────────────────────────────
function Phone({
  src,
  alt,
  style,
}: {
  src: string;
  alt: string;
  style?: React.CSSProperties;
}) {
  return (
    <div style={{ aspectRatio: `${MK_W}/${MK_H}`, position: "relative", ...style }}>
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img
        src="/mockup.png"
        alt=""
        style={{ display: "block", width: "100%", height: "100%" }}
        draggable={false}
      />
      <div
        style={{
          position: "absolute",
          zIndex: 10,
          overflow: "hidden",
          left: `${SC_L}%`,
          top: `${SC_T}%`,
          width: `${SC_W}%`,
          height: `${SC_H}%`,
          borderRadius: `${SC_RX}% / ${SC_RY}%`,
        }}
      >
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img
          src={src}
          alt={alt}
          style={{
            display: "block",
            width: "100%",
            height: "100%",
            objectFit: "cover",
            objectPosition: "top",
          }}
          draggable={false}
        />
      </div>
    </div>
  );
}

// ─── Slide layout ─────────────────────────────────────────────────────────────
// One flat colour, one plain sentence, one real screen. Keep decoration out.
function Slide({
  lines,
  src,
  alt,
  background,
  color,
  canvasW = W,
}: {
  lines: string[];
  src: string;
  alt: string;
  background: string;
  color: string;
  canvasW?: number;
}) {
  return (
    <div
      style={{
        width: canvasW,
        height: (canvasW / W) * H,
        background,
        position: "relative",
        overflow: "hidden",
      }}
    >
      <div
        style={{
          position: "absolute",
          top: canvasW * 0.105,
          left: 0,
          right: 0,
          textAlign: "center",
          color,
          fontFamily: "'SF Pro Rounded', ui-rounded, system-ui, sans-serif",
          fontSize: canvasW * 0.098,
          fontWeight: 700,
          letterSpacing: "-0.02em",
          lineHeight: 1.08,
        }}
      >
        {lines.map((line) => (
          <div key={line}>{line}</div>
        ))}
      </div>

      <Phone
        src={src}
        alt={alt}
        style={{ position: "absolute", width: canvasW * 0.82, top: canvasW * 0.42, left: canvasW * 0.09 }}
      />
    </div>
  );
}

function Slide1({ canvasW }: { canvasW?: number }) {
  return (
    <Slide
      lines={["Your camera roll", "needs a wash."]}
      src="/screenshots/review.png"
      alt="PhotoSoap review screen"
      background="#4C82FB"
      color="#FFFFFF"
      canvasW={canvasW}
    />
  );
}

function Slide2({ canvasW }: { canvasW?: number }) {
  return (
    <Slide
      lines={["Left to delete.", "Right to keep."]}
      src="/screenshots/delete.png"
      alt="Swiping a photo left to delete it"
      background="#F6E7D3"
      color="#2B2118"
      canvasW={canvasW}
    />
  );
}

function Slide3({ canvasW }: { canvasW?: number }) {
  return (
    <Slide
      lines={["Ten a day", "is plenty."]}
      src="/screenshots/streak.png"
      alt="Daily goal in the review screen"
      background="#1F3B2C"
      color="#F3F1E4"
      canvasW={canvasW}
    />
  );
}

function Slide4({ canvasW }: { canvasW?: number }) {
  return (
    <Slide
      lines={["See how much", "you got rid of."]}
      src="/screenshots/stats.png"
      alt="Statistics screen"
      background="#CFE0FF"
      color="#14264D"
      canvasW={canvasW}
    />
  );
}

// ─── Slide registry ───────────────────────────────────────────────────────────
const SLIDES = [
  { id: "slide1", label: "Hero", Component: Slide1 },
  { id: "slide2", label: "Swipe", Component: Slide2 },
  { id: "slide3", label: "Goals", Component: Slide3 },
  { id: "slide4", label: "Stats", Component: Slide4 },
] as const;

// ─── Preview card ─────────────────────────────────────────────────────────────
function PreviewCard({
  label,
  index,
  Component,
  onMount,
}: {
  label: string;
  index: number;
  Component: React.ComponentType<{ canvasW?: number }>;
  onMount: (el: HTMLDivElement | null) => void;
}) {
  const containerRef = useRef<HTMLDivElement>(null);
  const [scale, setScale] = useState(0.2);

  useEffect(() => {
    const el = containerRef.current;
    if (!el) return;
    const ro = new ResizeObserver(() => {
      setScale(el.clientWidth / W);
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  return (
    <div>
      <div
        style={{
          fontSize: 12,
          fontWeight: 500,
          color: "#8E8E93",
          marginBottom: 8,
          fontFamily: "system-ui",
          letterSpacing: "0.04em",
        }}
      >
        {String(index + 1).padStart(2, "0")} — {label}
      </div>

      {/* Scaled preview */}
      <div
        ref={containerRef}
        style={{
          width: "100%",
          aspectRatio: `${W}/${H}`,
          overflow: "hidden",
          borderRadius: 16,
          boxShadow: "0 4px 24px rgba(0,0,0,0.12)",
          position: "relative",
          background: "#eee",
        }}
      >
        <div
          style={{
            width: W,
            height: H,
            transform: `scale(${scale})`,
            transformOrigin: "top left",
            position: "absolute",
            top: 0,
            left: 0,
          }}
        >
          <Component canvasW={W} />
        </div>
      </div>

      {/* Offscreen export target */}
      <div
        ref={onMount}
        style={{
          position: "absolute",
          left: "-9999px",
          top: 0,
          width: W,
          height: H,
          fontFamily: "-apple-system, 'SF Pro Display', sans-serif",
        }}
      >
        <Component canvasW={W} />
      </div>
    </div>
  );
}

// ─── Main page ────────────────────────────────────────────────────────────────
export default function ScreenshotsPage() {
  const [sizeIdx, setSizeIdx] = useState(0);
  const [exporting, setExporting] = useState(false);
  const exportEls = useRef<(HTMLDivElement | null)[]>([]);

  const selectedSize = SIZES[sizeIdx];

  // ?slide=1 renders a single slide at full size for headless capture.
  const [soloIdx, setSoloIdx] = useState<number | null>(null);
  useEffect(() => {
    const slide = Number(new URLSearchParams(window.location.search).get("slide"));
    if (slide >= 1 && slide <= SLIDES.length) setSoloIdx(slide - 1);
  }, []);

  const exportAll = useCallback(async () => {
    setExporting(true);
    for (let i = 0; i < SLIDES.length; i++) {
      const el = exportEls.current[i];
      if (!el) continue;

      // Move on-screen so html-to-image can render it
      el.style.left = "0px";
      el.style.opacity = "1";
      el.style.zIndex = "-1";

      await new Promise((r) => setTimeout(r, 120));

      // skipFonts avoids cross-origin stylesheet access and the font.trim() crash —
      // we use system fonts so font embedding is not needed anyway.
      const opts = {
        width: W,
        height: H,
        pixelRatio: 1,
        cacheBust: true,
        skipFonts: true,
      };
      // Double-call: first warms up images, second produces clean output
      await toPng(el, opts);
      const dataUrl = await toPng(el, opts);

      // Move back off-screen
      el.style.left = "-9999px";
      el.style.opacity = "";
      el.style.zIndex = "";

      // Resize to target dimensions
      const img = new Image();
      img.src = dataUrl;
      await new Promise((r) => (img.onload = r));

      const canvas = document.createElement("canvas");
      canvas.width = selectedSize.w;
      canvas.height = selectedSize.h;
      const ctx = canvas.getContext("2d")!;
      ctx.drawImage(img, 0, 0, selectedSize.w, selectedSize.h);

      const finalUrl = canvas.toDataURL("image/png");
      const a = document.createElement("a");
      a.href = finalUrl;
      a.download = `${String(i + 1).padStart(2, "0")}-${SLIDES[i].label.toLowerCase()}-${selectedSize.w}x${selectedSize.h}.png`;
      a.click();

      await new Promise((r) => setTimeout(r, 300));
    }
    setExporting(false);
  }, [selectedSize]);

  if (soloIdx !== null) {
    const Solo = SLIDES[soloIdx].Component;
    return <Solo canvasW={W} />;
  }

  return (
    <div
      style={{
        minHeight: "100vh",
        background: "#F2F2F7",
        padding: "32px 24px",
        fontFamily: "system-ui",
      }}
    >
      {/* Toolbar */}
      <div
        style={{
          display: "flex",
          alignItems: "center",
          gap: 12,
          marginBottom: 36,
          flexWrap: "wrap" as const,
        }}
      >
        <div>
          <h1
            style={{
              fontSize: 22,
              fontWeight: 700,
              color: "#1C1C1E",
              margin: 0,
              letterSpacing: "-0.02em",
            }}
          >
            PhotoSoap
          </h1>
          <p style={{ fontSize: 13, color: "#8E8E93", margin: "2px 0 0", fontWeight: 400 }}>
            App Store Screenshots
          </p>
        </div>
        <div
          style={{ marginLeft: "auto", display: "flex", gap: 10, alignItems: "center" }}
        >
          <select
            value={sizeIdx}
            onChange={(e) => setSizeIdx(Number(e.target.value))}
            style={{
              padding: "8px 12px",
              borderRadius: 10,
              border: "1px solid #C7C7CC",
              fontSize: 14,
              background: "white",
              color: "#1C1C1E",
              fontFamily: "system-ui",
            }}
          >
            {SIZES.map((s, i) => (
              <option key={i} value={i}>
                {s.label} — {s.w}×{s.h}
              </option>
            ))}
          </select>
          <button
            onClick={exportAll}
            disabled={exporting}
            style={{
              padding: "8px 20px",
              borderRadius: 10,
              background: exporting ? "#C7C7CC" : "#007AFF",
              color: "white",
              fontWeight: 600,
              fontSize: 14,
              border: "none",
              cursor: exporting ? "not-allowed" : "pointer",
              fontFamily: "system-ui",
              transition: "background 0.15s",
            }}
          >
            {exporting ? "Exporting…" : "Export All"}
          </button>
        </div>
      </div>

      {/* Grid */}
      <div
        style={{
          display: "grid",
          gridTemplateColumns: "repeat(auto-fill, minmax(260px, 1fr))",
          gap: 36,
        }}
      >
        {SLIDES.map((slide, i) => (
          <PreviewCard
            key={slide.id}
            label={slide.label}
            index={i}
            Component={slide.Component}
            onMount={(el) => {
              exportEls.current[i] = el;
            }}
          />
        ))}
      </div>
    </div>
  );
}
