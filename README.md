# ntfy_app

Aplikasi Flutter sederhana sebagai **listener (subscriber)** untuk menerima dan menguji notifikasi secara *realtime* dari server **ntfy** (publik `https://ntfy.sh` maupun *self-hosted*).

## Fitur

- Konfigurasi **Server URL** (default `https://ntfy.sh`), **Topic**, dan **Bearer Token** (opsional).
- Streaming pesan realtime melalui endpoint `GET <server>/<topic>/json` dengan tombol **Subscribe / Disconnect** dan indikator status koneksi.
- **FCM Background Wakeup (Android):** Mendukung penerimaan notifikasi via `firebase_messaging` meskipun aplikasi sedang di-minimize atau di-kill total (membutuhkan `android/app/google-services.json` yang terhubung ke project Firebase yang sama dengan server `ntfy`).
- Daftar pesan masuk (judul, isi pesan, dan waktu) serta tombol **Clear**.
- Notifikasi sistem otomatis menggunakan `flutter_local_notifications` saat aplikasi aktif (Android, Windows, Linux, dan macOS).

## Cara Menjalankan

```bash
flutter pub get
flutter run
```

> **Catatan Android Emulator:** Jika server ntfy berjalan di komputer lokal, gunakan `http://10.0.2.2:<port>` sebagai **Server URL**.

## Cara Menguji

1. Isi **Server URL**, **Topic**, dan **Bearer Token** (jika server mewajibkan autentikasi).
2. Klik **Subscribe** hingga status berubah menjadi `Connected`.
3. Kirim pesan uji dari terminal atau backend ke topic yang sama, misalnya:
   ```bash
   curl -H "Title: Tes" -d "Halo dari ntfy" https://ntfy.sh/test-ntfy
   ```
4. Pesan akan langsung muncul di daftar aplikasi dan memunculkan notifikasi sistem.

## Pengujian & Analisis

```bash
flutter analyze
flutter test
```
