# Publishing Guide — Zen Browser / Firefox Extension (AMO)

Panduan mempublikasikan **Tiba Tiba Notch — YouTube Music Bridge** (`ytmusic-bridge@tibatibangoding.dev`) ke [addons.mozilla.org (AMO)](https://addons.mozilla.org/developers/addon/submit/distribution) agar bisa di-install secara **permanen** di **Zen Browser**, **Firefox**, LibreWolf, dan Floorp.

---

## 1. Build & Validasi Paket

Jalankan script dari root repo:

```bash
chmod +x Scripts/package_firefox_extension.sh
./Scripts/package_firefox_extension.sh
```

Script ini akan:
1. Memvalidasi `manifest.json` (`manifest_version: 2`, `gecko.id`, `strict_min_version: "140.0"`, `data_collection_permissions.required: ["none"]`, serta semua file icon/popup/script).
2. Memeriksa sintaks JavaScript (`node --check`).
3. Menjalankan `addons-linter` resmi Mozilla (harus **0 errors, 0 warnings**).
4. Menghasilkan file siap upload (dengan `manifest.json` di root arsip):
   - `build/extensions/tibatibanotch-ytmusic-bridge-firefox-1.0.0.zip`
   - `build/extensions/tibatibanotch-ytmusic-bridge-firefox-1.0.0.xpi`

> **Catatan icon:** jika logo berubah, regenerasi icon dengan `swift Scripts/generate_extension_icons.swift` sebelum mempaketkan ulang.

---

## 2. Pilih Jalur Distribusi di AMO

Buka [AMO Developer Hub](https://addons.mozilla.org/developers/addon/submit/distribution) dan pilih salah satu:

### Opsi A — Listed (Publik di Firefox Add-ons Store)
- Cocok jika extension ingin bisa dicari dan di-install 1 klik oleh siapa saja di Zen Browser / Firefox.
- Pilih **"On this site"** → upload `build/extensions/tibatibanotch-ytmusic-bridge-firefox-1.0.0.zip`.
- Isi kategori **Music** / **Other**, screenshot popup & notch Media Player, dan tempel **Notes to Reviewer** di bawah.
- Mozilla meninjau submission baru secara otomatis + review manual (biasanya beberapa jam s/d beberapa hari).

### Opsi B — Unlisted / Self-distributed (`.xpi` Signed Otomatis)
- Cocok kalau ingin distribusi cepat lewat **GitHub Releases** atau website resmi tanpa tampil di pencarian publik AMO.
- Pilih **"On your own"** → upload `build/extensions/tibatibanotch-ytmusic-bridge-firefox-1.0.0.zip`.
- Setelah lolos pemeriksaan otomatis (biasanya beberapa menit), download file **`.xpi` ter-sign** dari dashboard AMO.
- User cukup **drag-and-drop `.xpi`** ke Zen Browser / Firefox (atau klik link download HTTPS) → ter-install **permanen** dan tidak hilang saat browser restart.

*(Opsional via CLI untuk self-distribution:)*
```bash
export WEB_EXT_API_KEY="<AMO JWT issuer>"
export WEB_EXT_API_SECRET="<AMO JWT secret>"
npx --yes web-ext sign \
  --source-dir CompanionExtension/ytmusic-bridge-firefox \
  --artifacts-dir build/extensions \
  --channel unlisted
```

---

## 3. Notes to Reviewer (Siap Copy-Paste)

> This companion extension bridges YouTube Music (`https://music.youtube.com/*`) playback metadata (title, artist, album, artwork URL, duration, position, playing state) and transport controls (`play_pause`, `play`, `pause`, `next`, `previous`, `seek`) strictly to the local **Tiba Tiba Notch** macOS desktop app running on `http://127.0.0.1:7842` (configurable in the extension popup, with an optional user-defined Bearer token stored only in `browser.storage.local`).
>
> - **Zero remote data collection or telemetry:** All HTTP traffic goes strictly to loopback `127.0.0.1`. No external servers, analytics, or remote code are used.
> - **Why Manifest V2:** Firefox/Zen auto-grant `http://127.0.0.1/*` on install in MV2, avoiding manual host-permission toggles for non-technical users.
> - **No minification / no dynamic code:** All JS files (`background.js`, `content.js`, `popup.js`) are plain readable source files with zero `innerHTML`/`eval`.
> - **How to test:** Open the popup UI to verify the `Local 127.0.0.1` connection form and `Save & Test` button (`GET http://127.0.0.1:7842/health`), or run any local HTTP stub answering `GET /health`, `POST /api/v1/media/ytmusic`, and `GET /api/v1/media/ytmusic/commands`.
> - **Source:** `Tiba Tiba Notch` by Tiba Tiba Ngoding.

---

## 4. Checklist Setelah Ter-publish

- Simpan URL AMO atau URL release `.xpi` ter-sign.
- (Opsional) Update tombol **Reveal Zen / Firefox Extension** di `MediaSettingsTab.swift` agar mengarah ke link install resmi (dengan fallback reveal folder lokal tetap ada untuk developer).
- Setiap rilis versi baru, naikkan `"version"` di `manifest.json` dan footer versi di `popup.html`, lalu jalankan ulang `./Scripts/package_firefox_extension.sh`.
