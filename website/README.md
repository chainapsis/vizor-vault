# Vizor Vault website

Use Node.js 22 or newer and npm from this directory. The site uses fonts and
the app icon from the repository's mobile app.

```sh
npm ci
npm run dev
```

Open http://127.0.0.1:3881/. Run `npm run sync` after editing Markdown or Rust
samples to refresh the generated chapters and downloadable files.

## Content

- Edit the [user guide](content/guide/home.md), [security guide](content/security/security.md)
  or [developer guide](content/developers/introduction.md).
- Use relative links between source files. Keep light and dark screenshot pairs
  in `public/screenshots/` and reference the light version from Markdown.
- Keep page order in `scripts/sync.mjs`, URLs in `routes.js` and descriptions in
  `app/metadata.js`. The build expands named code snippets from the
  [companion wallet](examples/companion-wallet) before rendering and exporting.

## Verify

```sh
npm run build
npm start
```

In a second terminal in this directory, test the site at http://127.0.0.1:3880/
and run the Rust example tests with the repository toolchain.

```sh
npm test
cargo test --locked --manifest-path examples/companion-wallet/Cargo.toml --all-targets
```

Set `DOCS_URL` to the public origin before a production build so canonical URLs,
sharing metadata, the sitemap and Markdown index use the published host.
