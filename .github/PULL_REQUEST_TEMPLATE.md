## Summary

<!-- Describe what this PR changes and why. Link related issues below if applicable. -->

Fixes #

## Type of Change

- [ ] Bug fix (non-breaking change that fixes an issue)
- [ ] New feature (non-breaking change that adds functionality)
- [ ] Breaking change (fix or feature that alters existing public API or behavior)
- [ ] Documentation / examples only
- [ ] Refactor / build / CI / chore

## Affected Areas

- [ ] TypeScript API (`src/`, `src/react/`)
- [ ] Nitro specs / generated bindings (`*.nitro.ts`, `nitro.json`, `nitrogen/`)
- [ ] Android native transports (`Bluetooth Classic SPP` / `BLE GATT` / `Wi-Fi TCP` / `USB OTG`)
- [ ] Rust core / FFI (`rust/crates/escpos-core`, `rust/crates/escpos-ffi`, `cpp/`)
- [ ] Documentation / example app (`README.md`, `docs/`, `example/`)

## Verification & Testing

<!-- Describe how you verified these changes. For native transport or printer output changes, include device/printer details if tested on hardware. -->

- **Android device & API level** *(if applicable)*:
- **Printer model & transport** *(if applicable)*:

### Checklist

- [ ] `yarn typecheck` passes
- [ ] `yarn lint` passes
- [ ] `yarn test` passes (and new tests cover new behavior or regressions)
- [ ] `cargo test --workspace` passes *(if Rust code changed)*
- [ ] `cbindgen` C header (`cpp/escpos.h`) and prebuilt 4-ABI `libescpos_ffi.so` updated *(if Rust FFI changed)*
- [ ] `npx nitrogen` re-run and Android Kotlin compiles cleanly *(if Nitro specs or Kotlin code changed)*
- [ ] Documentation (`README.md`, `docs/`) updated to match public API changes *(if applicable)*
