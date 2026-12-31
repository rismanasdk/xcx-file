# XCX (x convert x)
Aplikasi konverter file untuk Android. UI: Flutter. Logika: Rust.

## Aturan
- Flutter dan Rust terhubung lewat flutter_rust_bridge, bukan HTTP.
- Kontrak API ada di rust/src/api/converter.rs.
- Jangan mengubah kontrak tanpa izin saya.
- lib/src/rust/ dan rust/src/frb_generated.rs dibuat otomatis, jangan diedit.
- Setelah API Rust berubah, jalankan: flutter_rust_bridge_codegen generate

## Pembagian tugas
- Copilot: hanya folder rust/.
- Antigravity: hanya folder lib/, pubspec.yaml, dan android/.