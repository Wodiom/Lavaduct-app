# Contributing to Lavaduct

## Reporting a bug

[Open an issue](https://github.com/Wodiom/Lavaduct-app/issues/new/choose) and pick the form that fits:

- **Conversion Failure** when an extension won't convert. Include the store link or file and the log from Copy Log.
- **Converted but broken** when it converts but misbehaves in Firefox.
- **Bug report** for anything else in the app.

On a Mac you can also send a report from inside Lavaduct (Settings → Support → Report a Bug). It stays private. For license or purchase questions, email support@wodiom.com.

Problems in the conversion itself usually belong to the engine, the [lavaduct CLI](https://github.com/Wodiom/Lavaduct/issues). If you're not sure, file it here.

## Building

The Windows and Linux app needs Node 22 or later and a Rust toolchain. The Mac app in `macos/` needs Xcode and XcodeGen. The full steps, including the bundled Node and persist runtime, are in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). The short version for Windows and Linux:

```sh
node scripts/fetch-node.mjs
node scripts/bundle-persist.mjs <lavaduct-persist checkout>
npm install
npm run tauri dev
npm test
```

## Pull requests

Pull requests that fix bugs are welcome. Keep each one to a single fix, say what was broken and how you checked it, and run `npm test` (and `cargo test` in `src-tauri/` for Rust changes). For larger changes or new features, open an issue first so we can talk about it.

## License

Lavaduct is licensed under the PolyForm Shield License 1.0.0. By sending a pull request you agree that your contribution is licensed under the same terms. See [LICENSE](LICENSE).
