# Midas site

The launch page for Midas: the interactive hero, the "How to use" demo, and the download section.
It is static; there is no server code.

## Files

- `public/` — what is served: `index.html`, `styles.css`, `assets/`, and `app.js`.
- `web/` — the source of `app.js`: `hero.js` (the three.js stage: wordmark, hand, wave), `glsl.js`
  (its shaders; the gold ramp and the wave are ported from the app's `Gold.swift` and `Wave.swift`),
  `demo.js` (the staged window in "How to use"), `main.js` (entry point).
- `wrangler.toml` — optional Cloudflare setup.

`public/app.js` is built from `web/`. After changing anything in `web/`, rebuild it and commit it:

```bash
npm install
npm run bundle
```

## Run it

```bash
npm run dev                         # bundles, then serves with wrangler
python3 -m http.server -d public    # or any static server, using the committed app.js
```

## Deploy

GitHub Pages deploys `public/` automatically through the repository's
`.github/workflows/pages.yml` workflow whenever `website/public/` changes on `main`. In the
repository's **Settings → Pages**, set the build and deployment source to **GitHub Actions**.

The site is static, so no build step is needed for Pages; `public/app.js` is committed. If you
change files in `web/`, run `npm install` and `npm run bundle` first, then commit the rebuilt
`public/app.js`.

For Cloudflare Pages/Workers, run `npm run deploy`.
