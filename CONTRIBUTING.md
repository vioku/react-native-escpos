# Contributing

Contributions are always welcome, no matter how large or small!

Please follow our [Code of Conduct](./CODE_OF_CONDUCT.md) in all interactions with the project.

---

## Repository Overview

This project is a Yarn workspace monorepo combining **Rust**, **Android (Kotlin + C++ Nitro Modules)**, and **TypeScript**:

- `rust/crates/escpos-core/` — Pure Rust ESC/POS, TSC, layout, and image raster encoder (`#![forbid(unsafe_code)]`).
- `rust/crates/escpos-ffi/` — Thin C ABI `cdylib` bridge (`libescpos_ffi.so`, 16KB page-aligned for Android 15+).
- `android/` — Android Kotlin (`BluetoothManager`, `TextRenderer`), C++ Nitro HybridObjects (`HybridEscposEncoder`, `HybridTscEncoder`), and prebuilt 4-ABI `.so` binaries in `android/src/main/jniLibs/`.
- `src/` — Public TypeScript API (`Escpos`, `ReceiptBuilder`, `Bluetooth`, `Tsc`, `PrinterTransport`, and `@vioku/react-native-escpos/react`).
- `example/` — React Native example app for manual testing on real Android devices and Bluetooth thermal printers.

> Note: This library currently targets **Android (API 24+)** only. iOS support is planned for a future release.

---

## Development Setup

1. Install [Node.js](https://nodejs.org/) matching [`.nvmrc`](./.nvmrc) and run:
   ```sh
   yarn
   ```
   > Since this repo uses Yarn workspaces, use `yarn` rather than `npm` for development.
2. Generate Nitro Modules bindings (required on first setup and whenever any `*.nitro.ts` file changes):
   ```sh
   yarn nitrogen
   ```
3. *(Only if editing Rust code)* Install [Rust](https://rustup.rs/) (toolchain & 4 Android targets are configured in `rust/rust-toolchain.toml`), Android NDK r27+, and `cargo-ndk`:
   ```sh
   cargo install cargo-ndk --locked
   ```

---

## Working on Rust (`rust/`)

Run formatting, strict Clippy lints, and unit/golden/property tests from `rust/`:

```sh
cd rust
cargo fmt --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

When you change Rust code and want to rebuild the prebuilt Android `.so` binaries (`arm64-v8a`, `armeabi-v7a`, `x86_64`, `x86`, API 24+, 16KB aligned):

```sh
cd rust
cargo ndk --platform 24 \
  -t arm64-v8a -t armeabi-v7a -t x86_64 -t x86 \
  -o ../android/src/main/jniLibs \
  build --package escpos-ffi --release
```

*(Alternatively, set `ESCPOS_BUILD_FROM_SOURCE=1` when running Gradle to invoke `cargo-ndk` automatically.)*

---

## Working on TypeScript & Android

- Start Metro for the example app:
  ```sh
  yarn example start
  ```
- Build & run the example app on an Android device:
  ```sh
  yarn example android
  ```
- Run TypeScript, ESLint, and Jest checks:
  ```sh
  yarn typecheck
  yarn lint
  yarn test
  ```
- Auto-fix formatting issues:
  ```sh
  yarn lint --fix
  ```
- Build the publishable JS/TS package locally:
  ```sh
  yarn prepare
  ```

To edit Kotlin/C++ files in Android Studio, open `example/android` and find the library sources under `vioku_react-native-escpos`.

---

## Commit Message Convention

We follow [Conventional Commits](https://www.conventionalcommits.org/en) (enforced by `commitlint` + `lefthook`):

- `feat`: new feature
- `fix`: bug fix
- `refactor`: code refactoring without behavior change
- `docs`: documentation updates
- `test`: adding or updating tests
- `chore` / `ci`: tooling or CI changes

---

## Sending a Pull Request

- Keep pull requests small and focused on one change.
- Ensure Rust (`cargo fmt --check`, `cargo clippy`, `cargo test`) and JS (`yarn lint`, `yarn typecheck`, `yarn test`) checks pass.
- Update documentation under `docs/` if you change or add public APIs.
- For major API or architecture changes, please open an issue or discussion first.
