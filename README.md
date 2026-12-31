# XCX (x convert x)

Aplikasi konverter file lokal untuk Android. Antarmuka dibangun dengan **Flutter** dan logika konversi dijalankan secara lokal oleh **Rust** melalui `flutter_rust_bridge` (tanpa HTTP/server eksternal).

## Konversi yang Didukung

Daftar berikut sesuai dengan implementasi di `rust/src/api/converter.rs` dan `rust/src/convert/`:

### Gambar
- Input: **PNG**, **JPG/JPEG**, **WebP** (terdeteksi dari isi file).
- Output per file: **PNG**, **JPG**, **WebP**, **PDF**.
  - Konversi ke JPG mengubah gambar bertransparansi ke RGB.
- Gabung banyak gambar (`imagesToPdf`): menggabungkan satu atau lebih gambar menjadi satu file **PDF** ukuran A4 (satu gambar per halaman sesuai orientasi, urutan halaman bisa diatur dengan drag).

### Data & Spreadsheet
- **CSV** → **JSON**, **XLSX**
- **JSON** → **CSV**, **XLSX** (input JSON harus berupa array of objects di level teratas)
- **XLSX** → **CSV**, **JSON** (hanya sheet pertama yang dikonversi)

### Arsip
- **ZIP** → **TAR.GZ**, **TGZ**
- **TAR.GZ** / **TGZ** → **ZIP**

## Versi Flutter & Konfigurasi

- **Flutter**: `3.50.4` (channel stable)
- **Dart**: `3.14.4`
- **flutter_rust_bridge**: `2.13.0`
- **Android**: `applicationId` / `namespace` `com.rismanasdk.xcx`, `targetSdk` `36`

## Cara Menjalankan

1. Pasang dependensi Flutter:
   ```bash
   flutter pub get
   ```
2. Jalankan di perangkat atau emulator Android:
   ```bash
   flutter run
   ```
3. Pemeriksaan statis kode Dart:
   ```bash
   flutter analyze
   ```
4. Jika kontrak API Rust di `rust/src/api/converter.rs` berubah, jalankan ulang generator bridge:
   ```bash
   flutter_rust_bridge_codegen generate
   ```
   (Jangan mengedit `lib/src/rust/` maupun `rust/src/frb_generated.rs` secara manual.)

## Struktur Folder

```text
xcx/
├── android/                     # Konfigurasi proyek Android, MainActivity.kt (MethodChannel SAF), ikon & manifest
├── assets/icon/                 # Aset sumber ikon aplikasi (xcx.png, xcx-fg.png)
├── lib/
│   ├── main.dart                # Inisialisasi RustLib & tema Material 3 (terang/gelap)
│   ├── converter_screen.dart    # Layar utama konversi tunggal/batch & gabung PDF
│   ├── directory_saver.dart     # Helper pilih folder & salin file secara streaming
│   └── src/rust/                # Kode Dart hasil generate flutter_rust_bridge (jangan diedit)
├── rust/
│   ├── Cargo.toml
│   └── src/
│       ├── lib.rs
│       ├── frb_generated.rs     # Kode Rust hasil generate flutter_rust_bridge (jangan diedit)
│       ├── api/
│       │   └── converter.rs     # Kontrak API publik (supported_targets, convert, images_to_pdf)
│       └── convert/
│           ├── image.rs         # Konversi PNG, JPG/JPEG, WebP
│           ├── pdf.rs           # Konversi & gabung gambar ke PDF A4
│           ├── data.rs          # Konversi CSV ↔ JSON
│           ├── spreadsheet.rs   # Konversi XLSX ↔ CSV / JSON
│           └── archive.rs       # Konversi ZIP ↔ TAR.GZ / TGZ
├── rust_builder/                # Paket integrasi build Rust untuk Flutter
├── integration_test/            # Integration test Flutter
├── pubspec.yaml                 # Dependensi Flutter & konfigurasi flutter_launcher_icons
├── flutter_rust_bridge.yaml     # Konfigurasi flutter_rust_bridge
└── AGENTS.md                    # Aturan proyek dan pembagian tugas
```
