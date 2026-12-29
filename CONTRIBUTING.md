# Contributing

Contributions are always welcome, no matter how large or small!

Please follow our [Code of Conduct](./CODE_OF_CONDUCT.md) in all interactions with the project.

---

## Repository Overview

This project is a Yarn workspace monorepo combining **Rust**, **Shared C++ Nitro Modules**, **Android (Kotlin)**, **iOS (Swift + XCFramework)**, and **TypeScript**:

- `rust/crates/escpos-core/` — Pure Rust ESC/POS, TSC, layout, and image raster encoder (`#![forbid(unsafe_code)]`).
- `rust/crates/escpos-ffi/` — Thin C ABI bridge built as `cdylib` (`libescpos_ffi.so`, 16KB page-aligned for Android 15+) and `staticlib` (`EscposFfi.xcframework` for iOS 15.1+).
- `cpp/` — Shared cross-platform C++ Nitro HybridObjects (`HybridEscposEncoder`, `HybridTscEncoder`) compiled by both Android CMake and iOS CocoaPods.
- `android/` — Android Kotlin (`BluetoothManager`, `BleManager`, `TcpManager`, `UsbManager`, `TextRenderer`) and prebuilt 4-ABI `.so` binaries in `android/src/main/jniLibs/`.
- `ios/` & `ViokuReactNativeEscpos.podspec` — iOS Swift (`TextRenderer` via CoreText/CoreGraphics, `TcpManager` via `Network.framework` + `dnssd`, `BleManager` via `CoreBluetooth`), `PrivacyInfo.xcprivacy`, native XCTests (`ios/Tests/`), and prebuilt `ios/Frameworks/EscposFfi.xcframework`.
- `src/` — Public TypeScript API (`Escpos`, `ReceiptBuilder`, `Tsc`, `Bluetooth`, `Ble`, `Tcp`, `Usb`, `PrinterTransport`, and `@vioku/react-native-escpos/react`).
- `example/` — React Native example app with a no-transport **Engine QA Lab**, cross-platform **Wi-Fi / TCP** & **BLE** demos (iOS & Android), plus Android **SPP** and **USB** demos.

> Note: The encoding engine (`Escpos`, `ReceiptBuilder`, `Tsc`, image dithering, `TextRenderer`), **BLE (GATT)**, and **Wi-Fi / LAN (TCP/IP)** support both **Android (API 24+)** and **iOS (15.1+)**. Bluetooth Classic (SPP) and USB Host/OTG are Android-only.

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

When you change Rust code, rebuild **both** prebuilt Android `.so` binaries and the iOS `EscposFfi.xcframework` before committing so C ABI headers and binaries stay in sync:

### Android Prebuilts (`arm64-v8a`, `armeabi-v7a`, `x86_64`, `x86`, API 24+, 16KB aligned)

```sh
cd rust
cargo ndk --platform 24 \
  -t arm64-v8a -t armeabi-v7a -t x86_64 -t x86 \
  -o ../android/src/main/jniLibs \
  build --package escpos-ffi --release
```

*(Alternatively, set `ESCPOS_BUILD_FROM_SOURCE=1` when running Gradle to invoke `cargo-ndk` automatically.)*

### iOS Prebuilt XCFramework (`arm64` device + `arm64`/`x86_64` simulator, iOS 15.1+)

On macOS with Xcode and `rustup` installed:

```sh
# One-time setup of Apple iOS targets
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios

# Build fat-LTO staticlibs, hide internal Rust symbols, package XCFramework, and verify C ABI parity
yarn build:rust:ios
```

`rust/scripts/build-ios.sh` automatically verifies bi-directional symbol parity between `rust/crates/escpos-ffi/include/escpos.h` and all three architecture slices (`ios-arm64`, simulator `arm64`, simulator `x86_64`).

---

## Working on TypeScript, Android & iOS

- Start Metro for the example app:
  ```sh
  yarn example start
  ```
- Build & run the example app on Android:
  ```sh
  yarn example android
  ```
- Install iOS CocoaPods and run the example app (includes the **Engine QA Lab** tab):
  ```sh
  cd example && bundle install && cd ios && bundle exec pod install
  cd ../.. && yarn example ios
  ```
- Run the native iOS XCTest suite (`CoreTextRasterizerTests`, `EscposFfiRuntimeTests`, `TcpManagerTests`, `BleManagerTests`) on Simulator:
  ```sh
  xcodebuild test \
    -workspace example/ios/ViokuReactNativeEscposExample.xcworkspace \
    -scheme ViokuReactNativeEscpos-Unit-Tests \
    -destination "platform=iOS Simulator,name=iPhone 17 Pro" \
    CODE_SIGNING_ALLOWED=NO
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
- Ensure Rust (`cargo fmt --check`, `cargo clippy`, `cargo test`), JS (`yarn lint`, `yarn typecheck`, `yarn test`), and iOS (`yarn build:rust:ios` + XCTest when touching native/Rust code) checks pass.
- Update documentation under `docs/` if you change or add public APIs.
- For major API or architecture changes, please open an issue or discussion first.
