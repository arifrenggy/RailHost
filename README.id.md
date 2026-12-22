# RailHost — Linux Server di HP Android Kamu

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/railhost-logo-white.svg" />
    <img src="assets/logo/railhost-logo-black.svg" alt="Logo RailHost" width="160" />
  </picture>
</p>

**RailHost** mengubah HP Android menjadi Linux server yang benar-benar bisa
dipakai. Aplikasi ini menjalankan **Ubuntu 24.04 ARM64** di dalamnya dan
memberikan setiap proyek komponen yang biasanya disediakan platform hosting
kecil: **projects dan services**, **deployments dengan log langsung**,
**environment variables**, **database**, **terminal**, **editor kode**,
**metrics**, dan **akses publik** lewat jaringan lokal, tunnel, atau domain
sendiri. Tidak perlu root dan tidak perlu akun cloud untuk memulai.

> **Bisakah HP yang sudah saya punya menjadi server untuk proyek saya?**
> RailHost menjawabnya dengan lingkungan server lengkap di perangkat itu
> sendiri: impor proyek, deploy, sambungkan database, lalu bagikan hasilnya
> dengan sebuah tautan.

<p align="center">
  <img src="https://img.shields.io/badge/Versi-0.1.1-111111?style=for-the-badge" alt="Versi 0.1.1" />
  <img src="https://img.shields.io/badge/Android-ARM64-111111?style=for-the-badge&logo=android&logoColor=white" alt="Android ARM64" />
  <img src="https://img.shields.io/badge/Flutter-Dart-111111?style=for-the-badge&logo=flutter&logoColor=white" alt="Flutter dan Dart" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/Lisensi-GPLv3-111111?style=for-the-badge" alt="Lisensi GPLv3" /></a>
</p>

- 📦 **Unduh:** [APK rilis terbaru](https://github.com/arifrenggy/RailHost/releases/latest)
- 💻 **Repositori:** https://github.com/arifrenggy/RailHost
- 🇬🇧 **English version:** [README.md](README.md)

---

## Daftar Isi

- [Tentang RailHost](#tentang-railhost)
- [Fitur](#fitur)
- [Spesifikasi](#spesifikasi)
- [Arsitektur](#arsitektur)
- [Memulai](#memulai)
- [Deploy Proyek](#deploy-proyek)
- [Variables dan Database](#variables-dan-database)
- [Networking, Tunnel, dan Custom Domain](#networking-tunnel-dan-custom-domain)
- [Letak Data](#letak-data)
- [Build dari Source](#build-dari-source)
- [Struktur Proyek](#struktur-proyek)
- [Kontribusi](#kontribusi)
- [Lisensi](#lisensi)

---

## Tentang RailHost

Pengembang biasanya menyewa server sebelum bisa menunjukkan proyeknya kepada
orang lain. Kode berjalan di laptop atau HP, sedangkan alamat publik,
database, dan proses deployment berada di tempat lain, di balik sebuah akun
dan tagihan bulanan.

RailHost menaruh komponen-komponen itu di HP:

1. Pasang aplikasinya dan biarkan aplikasi menyiapkan Ubuntu pada pembukaan
   pertama.
2. Impor proyek dari folder, arsip ZIP, atau file pilihan.
3. Deploy proyek tersebut dan lihat log build serta runtime saat itu juga.
4. Pasang database, atur variables, lalu buka service dari jaringan lokal,
   alamat tunnel, atau domain kamu sendiri.

Semuanya berjalan di perangkat. Proyek, database, variables, dan file tetap
berada di penyimpanan aplikasi sendiri, dan update terpasang menimpa versi
lama tanpa menghapus lingkungan Ubuntu atau data di dalamnya.

## Fitur

### Projects dan deployments

- **Banyak project**, masing-masing dengan services, pengaturan, dan riwayat
  aktivitasnya sendiri. Project dapat diurutkan menurut aktivitas terakhir,
  tanggal pembuatan, atau nama, dan ditampilkan sebagai grid atau daftar.
- **Impor proyek** dari folder, arsip ZIP, atau file pilihan, dengan banner
  progress yang melaporkan tahap saat ini, jumlah file, dan ukuran selama
  proyek disalin ke RailHost. Impor dapat dibatalkan dengan aman.
- **Deteksi runtime** untuk proyek PHP, Node.js, dan Python, termasuk
  susunan Laravel, Django, Flask, FastAPI, dan Express, serta situs statis.
  Dependensi dipasang dan langkah build dijalankan sebagai bagian dari
  deployment.
- **Deployments** dengan riwayat yang tersimpan. Setiap deployment menyimpan
  lognya sendiri, jadi percobaan yang gagal tetap dapat dibaca setelah
  deployment berikutnya berhasil. Log tampil langsung, dapat dicari, disalin,
  dan dibagikan.
- **Port tetap.** Setiap service menerima port publik antara 10000 dan 59999
  yang sama sesudah restart dan redeploy. Port hanya berubah bila port baru
  dipilih dan disimpan di pengaturan Networking.

### Packages dan database

- **Halaman Packages** yang dikelompokkan menjadi Runtime, Database, dan
  Tools, dengan install, pilihan versi, dan uninstall untuk setiap package.
- **Runtime**: PHP, Node.js, dan Python, dengan versi yang dapat dipilih.
  Runtime yang sudah terpasang dipakai ulang oleh setiap deployment yang
  membutuhkannya.
- **Database**: MariaDB, PostgreSQL, SQLite, dan Redis dibuat dari bagian
  Database di New service, dengan kredensial yang dibuatkan otomatis,
  variables koneksi, penjelajah tabel, dan editor query SQL di aplikasi.
- **Templates**: Laravel, Express, Flask, Django, FastAPI, dan Next.js dari
  bagian Templates di New service. Scaffold, dependensi, dan Variables awal
  disiapkan saat deploy pertama, dengan progress di log deployment.
- **Tools**: Git, Nginx, Composer, dan klien tunnel untuk akses publik,
  dipasang saat dibutuhkan agar unduhan aplikasi tetap kecil.

### Variables dan konfigurasi

- **Halaman Variables** untuk setiap service, dengan formulir nama dan nilai
  yang sederhana serta raw editor untuk penyuntingan massal.
- **Sinkronisasi `.env` dua arah.** Perubahan di Variables ditulis ke file
  `.env` proyek, dan suntingan `.env` di editor muncul kembali di Variables.
  Komentar dan urutan di dalam file dipertahankan.
- **Referensi database** seperti `${{mariadb.DATABASE_URL}}` diterjemahkan
  saat deploy, jadi service mengikuti databasenya ketika kredensial berubah.
  Menyambungkan database juga mengisi variables `DB_*` yang dibaca PHP dan
  Laravel.
- **Perubahan bertahap.** Variables yang diubah menunggu di balik banner
  Deploy changes sampai deploy dicoba. Banner sembunyi selama deploy dan
  tidak kembali sesudah percobaan gagal; edit baru memunculkannya lagi.

### Networking, tunnel, dan custom domain

- **Akses jaringan lokal** melalui alamat LAN yang dapat diklik untuk setiap
  service yang Online, dapat dibuka dari perangkat lain di Wi-Fi yang sama.
- **Tunnel** untuk alamat publik tanpa mengatur router: Cloudflare quick
  tunnel dan localhost.run bekerja tanpa akun, dan ngrok bekerja dengan
  token pribadi.
- **Custom domain** melalui named Cloudflare Tunnel. Hostname seperti
  `app.example.com` dapat diarahkan ke service di HP dengan alamat HTTPS
  tetap, diatur dari DNS record di Cloudflare.
- **Penghitung network per service** untuk lalu lintas yang melewati port
  publik service tersebut.

### Terminal, file, dan pemantauan

- **Terminal penuh** dengan PTY sungguhan, banyak sesi, shortcut bar gaya
  Termux, tombol CTRL dan ALT yang menempel, dan ukuran font yang dapat
  diubah dengan cubitan. Console per service membuka terminal yang sama di
  dalam folder proyek.
- **Explorer** dengan pohon file dan editor kode satu halaman penuh, serta
  upload, download, ekspor ZIP, dan hapus dengan konfirmasi.
- **Metrics dan observability**: grafik CPU, memory, dan network per service,
  blok sumber daya tingkat HP, dan riwayat deployment, log, serta aktivitas
  yang dapat dicari.
- **Pengawasan** dengan batas memory, path healthcheck, dan restart policy
  per service. Service yang dibiarkan berjalan dipulihkan sesudah reboot,
  crash aplikasi, atau update aplikasi, sedangkan service yang dihentikan
  dengan sengaja tetap berhenti.
- **Halaman Volumes** yang menunjukkan direktori data persisten setiap
  service, ukurannya, aksi backup ZIP, dan aksi mengosongkan volume dengan
  konfirmasi.
- **Antarmuka bahasa Inggris dan Indonesia**, dapat diganti di Settings,
  dengan istilah teknis dipertahankan dalam bentuk standarnya.

## Spesifikasi

| Area | Spesifikasi |
| --- | --- |
| Platform | Android, ARM64 (`arm64-v8a`) |
| Lingkungan Linux | Ubuntu 24.04 ARM64, disiapkan pada pembukaan pertama |
| Antarmuka | Flutter, bahasa Inggris dan Indonesia |
| Impor proyek | Folder, arsip ZIP, atau file pilihan, hingga 1 GB dan 20.000 file |
| Runtime | PHP, Node.js, Python, situs statis |
| Database | MariaDB, PostgreSQL, SQLite, Redis |
| Port publik | Satu port tetap per service, 10000–59999 |
| Akses lokal | Alamat LAN di jaringan Wi-Fi yang sama |
| Tunnel | Cloudflare quick tunnel, localhost.run, ngrok |
| Custom domain | Named Cloudflare Tunnel dengan hostname DNS |
| Terminal | Sesi PTY dengan shortcut bar dan zoom |
| Data persisten | Volume per service di `/root/data/<service>` |
| Update | APK terpasang menimpa versi lama; Ubuntu dan data dipertahankan |
| Lisensi | GPLv3 |

## Arsitektur

RailHost adalah aplikasi Flutter dengan lapisan native yang kecil. Antarmuka,
pengelolaan project, dan pengawasan berada di Dart; sisi native menyiapkan
lingkungan Ubuntu, menjalankan proses service, dan menjaganya tetap hidup di
background.

```mermaid
flowchart TD
    subgraph App["Aplikasi RailHost (Flutter)"]
        UI["Projects, Canvas, Packages,<br/>Volumes, Terminal, Settings"]
        SVC["Detail service: Deployments,<br/>Variables, Metrics, Console,<br/>Explorer, Settings"]
        SUP["Supervisor: healthcheck,<br/>batas memory, restart policy,<br/>auto-restart"]
    end

    subgraph Ubuntu["Ubuntu 24.04 ARM64 di penyimpanan aplikasi"]
        APPS["/root/apps/&lt;service&gt;<br/>kode proyek"]
        DATA["/root/data/&lt;service&gt;<br/>volume persisten"]
        DB["MariaDB / PostgreSQL / SQLite / Redis"]
        TERM["Sesi terminal PTY"]
    end

    subgraph Access["Akses"]
        LAN["Alamat LAN<br/>Wi-Fi yang sama"]
        TUN["Alamat tunnel<br/>Cloudflare, localhost.run, ngrok"]
        DOM["Custom domain<br/>named Cloudflare Tunnel + DNS"]
    end

    UI --> SVC
    SVC --> APPS
    SVC --> DATA
    SVC --> DB
    SVC --> TERM
    SUP --> APPS
    APPS --> LAN
    APPS --> TUN
    APPS --> DOM
```

Catatan desainnya:

- **Kode dan data terpisah.** File proyek berada di `/root/apps/<service>`;
  apa pun yang harus bertahan sesudah redeploy tempatnya di volume
  `/root/data/<service>`, yang diberikan ke service sebagai
  `RAILHOST_VOLUME_PATH`.
- **Deployment diverifikasi, bukan diasumsikan.** Service ditandai Online
  hanya setelah prosesnya tetap hidup dan menjawab probe HTTP.
- **Perubahan konfigurasi dimigrasikan saat aplikasi dibuka.** Bila update
  mengubah konfigurasi tersimpan, layar Preparing data menerapkan migrasinya
  satu kali; selain itu aplikasi langsung membuka dashboard.

## Memulai

Persyaratan: HP Android dengan prosesor ARM64, ruang penyimpanan yang cukup
untuk Ubuntu dan proyek kamu, dan koneksi internet untuk penyiapan pertama
serta unduhan package.

1. Unduh APK dari
   [GitHub Release terbaru](https://github.com/arifrenggy/RailHost/releases/latest):
   buka rilisnya dan ambil berkas `.apk` dari bagian Assets.
2. Pasang APK tersebut. Versi berikutnya terpasang menimpa versi lama,
   dengan Ubuntu, proyek, dan data tetap utuh.
3. Buka RailHost dan izinkan izin background yang diminta. Pada pembukaan
   pertama aplikasi menyiapkan Ubuntu sebelum menampilkan dashboard.
4. Buat project, lalu tambahkan service dengan mengimpor folder atau arsip
   ZIP, memilih template, atau membuat service kosong.

## Deploy Proyek

Mengimpor proyek menyalinnya ke `/root/apps/<service>` dan mendeteksi cara
menjalankannya:

| Isi proyek | Runtime terdeteksi | Penyiapan |
| --- | --- | --- |
| `composer.json`, `artisan` | PHP / Laravel | Composer install, application key, build aset |
| `index.php` atau file `.php` lain | PHP | Dilayani dari `public/` bila ada |
| `package.json` | Node.js | Install dependensi termasuk alat build, build script bila ada |
| `manage.py` | Python / Django | Virtual environment, requirements, file statis |
| `requirements.txt`, `pyproject.toml` | Python | Virtual environment dan install dependensi |
| Hanya file HTML | Statis | Dilayani langsung |

Start command, direktori kerja, dan port dapat disesuaikan sesudahnya di
Settings service. Keluaran deployment, dari install dependensi sampai respons
HTTP pertama, terlihat di log deployment.

## Variables dan Database

Variables diatur per service dan diterapkan saat deployment. Proyek yang
menyertakan `.env.example` akan disalin menjadi `.env` saat impor, dan
isinya muncul di Variables siap diisi. Nilai contoh yang kosong tidak
dipaksakan ke proses yang berjalan.

Membuat database dari halaman Packages menghasilkan service database dengan
variablesnya sendiri: `DATABASE_URL` serta field host, port, user, password,
dan nama database untuk engine-nya. Menyambungkannya ke service aplikasi
menyiapkan variables referensi di service tersebut; deploy menerapkannya.
Tab Database menampilkan daftar tabel, isi baris, dan menjalankan SQL ke
database yang dipilih.

## Networking, Tunnel, dan Custom Domain

Setiap service yang Online memiliki alamat LAN seperti
`http://192.168.1.10:46767`, ditampilkan sebagai tautan yang dapat diklik di
header service dan pengaturan Networking. Port adalah bagian dari
konfigurasi service dan tidak bergeser di antara restart.

Untuk akses dari luar jaringan lokal, pengaturan Networking menyediakan tiga
penyedia tunnel:

| Penyedia | Akun | Alamat |
| --- | --- | --- |
| Cloudflare quick tunnel | Tidak perlu | Alamat sementara `*.trycloudflare.com` |
| localhost.run | Tidak perlu | Alamat sementara `*.app.lhr.life` |
| ngrok | Token pribadi | Alamat dari akun ngrok |

Klien tunnel dipasang dari halaman Packages, atau otomatis pada saat tunnel
pertama kali dimulai. Memulai tunnel menampilkan progress dan lognya, dan
alamat publik hasilnya muncul di daftar URL service.

Alamat tetap di domain sendiri memakai named Cloudflare Tunnel:

1. Kelola DNS domain tersebut di Cloudflare.
2. Di dashboard Cloudflare, buat tunnel di Zero Trust, Networks, Tunnels, dan
   salin tokennya.
3. Tambahkan public hostname, misalnya `app.example.com`, yang diarahkan ke
   `http://localhost:<port publik service>`.
4. Di RailHost, buka pengaturan Networking service, isi hostname dan token,
   simpan, lalu mulai custom domain.

Token hanya diisi di aplikasi dan disimpan di penyimpanan privat aplikasi.
Custom domain dilaporkan bekerja hanya setelah RailHost memverifikasi bahwa
alamat HTTPS-nya menjawab.

## Letak Data

```text
/root/apps/<service>/    Kode proyek, disunting di Explorer, dijalankan saat deploy
/root/data/<service>/    Volume persisten: file database, upload, data aplikasi
```

Mengganti atau men-deploy ulang kode tidak menyentuh volume. Halaman Volumes
melaporkan ukuran setiap volume dan dapat mengekspornya sebagai backup ZIP.
Menghapus service menghapus folder kodenya, volumenya, deployments-nya, dan
referensi dari service lain.

## Build dari Source

Prasyarat (host Linux x86_64): Flutter 3.27.4, JDK 17, Android SDK
platform 35, build-tools 35.0.0, NDK 27.2.12479018, plus `curl`, `unzip`,
`tar`, dan `make` untuk build PRoot.

```bash
git clone https://github.com/arifrenggy/RailHost.git
cd RailHost
export ANDROID_NDK_HOME=<sdk>/ndk/27.2.12479018
./scripts/build-proot-android.sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release --split-per-abi --target-platform android-arm64
```

Langkah PRoot wajib: tanpa itu APK tidak punya `libproot.so` dan Ubuntu
tidak bisa berjalan. APK hasil build sendiri memakai tanda tangan debug
kecuali kamu menaruh `android/app/railhost.jks` sendiri dan mengatur
`RAILHOST_KEYSTORE_PASSWORD`, `RAILHOST_KEY_ALIAS`, dan
`RAILHOST_KEY_PASSWORD`; APK dengan tanda tangan berbeda tidak bisa
dipasang menimpa APK resmi.

Rilis resmi di-build GitHub Actions dari tag versi, dengan suite pengujian,
verifikasi sertifikat penandatangan, dan berkas checksum `SHA256SUMS.txt`.
Fingerprint SHA-256 sertifikat penandatangan resmi adalah
`e86384ccb67d4379e46e4de6ba08026f81d3f93fafedb713a05c5bddbbc254fd`.

## Struktur Proyek

```text
RailHost/
├── lib/                  # Aplikasi Flutter: antarmuka, store,
│                         #   deployment, pengawasan, networking
├── android/              # Lapisan native: penyiapan Ubuntu, proses
│                         #   service, terminal PTY, penanganan boot
├── assets/logo/          # Logo RailHost, hitam dan putih, SVG dan PNG
├── docs/                 # Catatan desain dan atribusi pihak ketiga
├── scripts/              # Pembantu build komponen native bawaan
├── test/                 # Suite pengujian Flutter
└── .github/workflows/    # Build rilis, pengujian, penandatanganan APK
```

## Kontribusi

Issue dan pull request dipersilakan. Laporan yang berguna menyebutkan jenis
service, versi RailHost, dan log deployment sampai titik kegagalannya, dengan
rahasia dihapus. Perubahan sebaiknya menjaga kejujuran antarmuka: kontrol
yang ditampilkan harus bekerja, dan status yang ditampilkan harus terukur.

## Lisensi

[GPLv3](LICENSE). RailHost adalah perangkat lunak bebas dan open source;
lingkungan Ubuntu dan package yang dipasang di dalamnya mempertahankan
lisensinya masing-masing.
