# PhotoSoap App Store screenshots

This Next.js generator turns current iPhone captures into five App Store marketing slides at Apple's supported portrait sizes.

## Generate screenshots

Run the development server:

```bash
bun run dev
```

Open [http://localhost:3000](http://localhost:3000), select the target device size, and choose **Export All**. Put visually approved 1320×2868 exports in `exports/` so the repository README always shows the same release artwork. Do not publish captures containing test data or mixed locales.

Source captures live in `public/screenshots/`. Refresh them after changing a featured screen. Each slide is one flat colour, one plain sentence, and one real screen; keep decoration out. Open `/?slide=1` to render a single slide at full size for headless capture.

The generator uses `html-to-image` and performs a warm-up render before each final capture so fonts and images are loaded consistently.
