# RailHost — A Linux Server on Your Android Phone

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/railhost-logo-white.svg" />
    <img src="assets/logo/railhost-logo-black.svg" alt="RailHost logo" width="160" />
  </picture>
</p>

**RailHost** turns an Android phone into a working Linux server. It runs
**Ubuntu 24.04 ARM64** inside the app and gives every project the pieces a
small hosting platform normally provides: **projects and services**,
**deployments with live logs**, **environment variables**, **databases**,
a **terminal**, a **code editor**, **metrics**, and **public access** through
the local network, a tunnel, or a custom domain. No root access and no cloud
account are required to get started.

> **Early development.** RailHost is at version 0.1.x. Expect bugs, keep
> exports of important volumes, and do not treat a phone as production
> hosting yet. Services share one Ubuntu environment; this is not a
> per-service sandbox.

> **Can a phone I already own host my project?**
> RailHost answers that with a complete server environment on the device
> itself: import a project, deploy it, connect a database, and share the
> result with a link.

<p align="center">
  <img src="https://img.shields.io/badge/Version-0.1.3-111111?style=for-the-badge" alt="Version 0.1.3" />
  <img src="https://img.shields.io/badge/Android-ARM64-111111?style=for-the-badge&logo=android&logoColor=white" alt="Android ARM64" />
  <img src="https://img.shields.io/badge/Flutter-Dart-111111?style=for-the-badge&logo=flutter&logoColor=white" alt="Flutter and Dart" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPLv3-111111?style=for-the-badge" alt="GPLv3 license" /></a>
</p>

- 📦 **Download:** [Latest release APK](https://github.com/arifrenggy/RailHost/releases/latest)
- 💻 **Repository:** https://github.com/arifrenggy/RailHost
- 🇮🇩 **Versi Bahasa Indonesia:** [README.id.md](README.id.md)

---

## Contents

- [About RailHost](#about-railhost)
- [Features](#features)
- [Specifications](#specifications)
- [Architecture](#architecture)
- [Getting Started](#getting-started)
- [Deploying a Project](#deploying-a-project)
- [Variables and Databases](#variables-and-databases)
- [Networking, Tunnels, and Custom Domains](#networking-tunnels-and-custom-domains)
- [Data Layout](#data-layout)
- [Building from Source](#building-from-source)
- [Project Structure](#project-structure)
- [Contributing](#contributing)
- [License](#license)

---

## About RailHost

Developers usually rent a server before they can show a project to anyone
else. The code runs on a laptop or a phone, while the public address, the
database, and the deployment process live somewhere else, behind an account
and a monthly bill.

RailHost puts those pieces on the phone:

1. Install the app and let it prepare Ubuntu on first launch.
2. Import a project from a folder, a ZIP archive, or individual files.
3. Deploy it and watch the build and runtime logs as they happen.
4. Attach a database, set variables, and open the service from the local
   network, a tunnel address, or your own domain.

Everything runs on the device. Projects, databases, variables, and files stay
in the app's own storage, and updates install in place without removing the
Ubuntu environment or the data inside it.

## Features

### Projects and deployments

- **Multiple projects**, each with its own services, settings, and activity
  history. Projects can be sorted by recent activity, creation date, or name,
  and shown as a grid or a list.
- **Project import** from a folder, a ZIP archive, or selected files, with a
  progress banner that reports the current stage, file count, and size while
  the project is copied into RailHost. Importing can be cancelled safely.
- **Runtime detection** for PHP, Node.js, and Python projects, including
  Laravel, Django, Flask, FastAPI, and Express layouts, plus static sites.
  Dependencies are installed and build steps run as part of deployment.
- **Deployments** with a persistent history. Every deployment keeps its own
  log, so a failed attempt remains readable after a later deployment
  succeeds. Logs stream live, can be searched, copied, and shared.
- **Stable ports.** Each service receives a public port between 10000 and
  59999 that stays the same across restarts and redeployments. A port changes
  only when a new one is chosen and saved in Networking settings.

### Packages and databases

- **Packages page** grouped into Runtime, Database, and Tools, with install,
  version selection, and uninstall for each package.
- **Runtimes**: PHP, Node.js, and Python, with selectable versions. A runtime
  installed once is reused by every deployment that needs it.
- **Databases**: MariaDB, PostgreSQL, SQLite, and Redis created from the
  Database section of New service, with generated credentials, connection
  variables, a table browser, and a SQL query editor inside the app.
- **Templates**: Laravel, Express, Flask, Django, FastAPI, and Next.js from
  the Templates section of New service. The scaffold, dependencies, and
  starter Variables are set up on first deploy, with progress in the
  deployment log.
- **Tools**: Git, Nginx, Composer, and the tunnel clients used for public
  access, installed on demand so the app download stays small.

### Variables and configuration

- **Variables page** for each service, with a plain name-and-value form and a
  raw editor for bulk edits.
- **Two-way `.env` synchronization.** Changes in Variables are written to the
  project's `.env` file, and edits to `.env` in the editor appear back in
  Variables. Comments and ordering in the file are preserved.
- **Database references** such as `${{mariadb.DATABASE_URL}}` resolve at
  deploy time, so a service follows its database when credentials change.
  Linking a database also fills the `DB_*` variables PHP and Laravel read.
- **Staged changes.** Edited variables wait behind a Deploy changes banner
  until a deploy is attempted. The banner hides while deploying and does
  not return after a failed attempt; a new edit stages changes again.

### Networking, tunnels, and custom domains

- **Local network access** through a clickable LAN address for every online
  service, reachable from other devices on the same Wi-Fi.
- **Tunnels** for a public address without configuring a router: Cloudflare
  quick tunnel and localhost.run work without an account, and ngrok works
  with a personal token.
- **Custom domains** through a named Cloudflare Tunnel. A hostname such as
  `app.example.com` can point at a service on the phone with a fixed HTTPS
  address, managed from DNS records in Cloudflare.
- **Per-service network counters** for traffic that passes through the
  service's public port.

### Terminal, files, and monitoring

- **Full terminal** with a real PTY, multiple sessions, a Termux-style
  shortcut bar, sticky CTRL and ALT keys, and pinch-to-zoom font size. The
  per-service Console opens the same terminal inside the project folder.
- **Explorer** with a file tree and a full-page code editor, plus upload,
  download, ZIP export, and delete with confirmation.
- **Metrics and observability**: CPU, memory, and network graphs per service,
  phone-level resource blocks, and searchable deployment, log, and activity
  history.
- **Supervision** with a memory limit, a healthcheck path, and a restart
  policy per service. RailHost attempts to restore services left running
  after a reboot, an app crash, or an app update; Android battery and
  background restrictions can still require reopening the app. Services
  stopped on purpose stay stopped.
- **Volumes page** showing each service's persistent data directory, its
  size, a ZIP backup action, and an empty-volume action with confirmation.
- **English and Indonesian interface** (partial translation, growing per
  screen), switchable in Settings, with technical terms kept in their
  standard form.

## Specifications

| Area | Specification |
| --- | --- |
| Platform | Android, ARM64 (`arm64-v8a`) |
| Linux environment | Ubuntu 24.04 ARM64, prepared on first launch |
| Interface | Flutter, English and Indonesian |
| Project import | Folder, ZIP archive, or individual files, up to 1 GB and 20,000 files |
| Runtimes | PHP, Node.js, Python, Go, static sites |
| Databases | MariaDB, PostgreSQL, SQLite, Redis |
| Public ports | One stable port per service, 10000–59999 |
| Local access | LAN address on the same Wi-Fi network |
| Tunnels | Cloudflare quick tunnel, localhost.run, ngrok |
| Custom domain | Named Cloudflare Tunnel with DNS hostname |
| Terminal | PTY sessions with shortcut bar and zoom |
| Persistent data | Per-service volume at `/root/data/<service>` |
| Updates | In-place APK updates; Ubuntu and data are preserved |
| License | GPLv3 |

## Architecture

RailHost is a Flutter application with a small native layer. The interface,
project management, and supervision live in Dart; the native side prepares
the Ubuntu environment, runs service processes, and keeps them alive in the
background.

```mermaid
flowchart TD
    subgraph App["RailHost app (Flutter)"]
        UI["Projects, Canvas, Packages,<br/>Volumes, Terminal, Settings"]
        SVC["Service detail: Deployments,<br/>Variables, Metrics, Console,<br/>Explorer, Settings"]
        SUP["Supervisor: healthcheck,<br/>memory limit, restart policy,<br/>auto-restart"]
    end

    subgraph Ubuntu["Ubuntu 24.04 ARM64 in app storage"]
        APPS["/root/apps/&lt;service&gt;<br/>project code"]
        DATA["/root/data/&lt;service&gt;<br/>persistent volume"]
        DB["MariaDB / PostgreSQL / SQLite / Redis"]
        TERM["PTY terminal sessions"]
    end

    subgraph Access["Access"]
        LAN["LAN address<br/>same Wi-Fi"]
        TUN["Tunnel address<br/>Cloudflare, localhost.run, ngrok"]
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

Notes on the design:

- **Code and data are separate.** Project files live in
  `/root/apps/<service>`; anything that must survive a redeployment belongs
  in the volume at `/root/data/<service>`, exposed to the service as
  `RAILHOST_VOLUME_PATH`.
- **Deployment is verified, not assumed.** A service is marked Online only
  after its process stays alive and answers an HTTP probe.
- **Configuration changes are migrated on launch.** When an update changes
  stored configuration, a Preparing data screen applies the migration once;
  otherwise the app opens straight to the dashboard.

## Getting Started

Requirements: an Android 8.0 or newer phone with an ARM64 processor, at
least about 1 GB of free storage for Ubuntu, base packages, and your
projects, and an internet connection for the first setup and for package
downloads. Ubuntu itself is about 30 MB; base packages and runtimes add
more, depending on what you install.

1. Download the APK from the
   [latest GitHub Release](https://github.com/arifrenggy/RailHost/releases/latest):
   open the release and take the `.apk` file from its Assets section.
2. Install it. Later versions install over the old one, keeping Ubuntu,
   projects, and data.
3. Open RailHost and allow the background permissions it requests. On first
   launch the app prepares Ubuntu before showing the dashboard.
4. Create a project, then add a service by importing a folder or ZIP archive,
   choosing a template, or creating an empty service.

## Deploying a Project

Importing a project copies it into `/root/apps/<service>` and detects how to
run it:

| Project contents | Detected runtime | Preparation |
| --- | --- | --- |
| `composer.json`, `artisan` | PHP / Laravel | Composer install, application key, asset build |
| `index.php` or other `.php` files | PHP | Served from `public/` when present |
| `package.json` | Node.js | Dependency install including build tools, build script when present |
| `manage.py` | Python / Django | Virtual environment, requirements, static files |
| `requirements.txt`, `pyproject.toml` | Python | Virtual environment and dependency install |
| HTML files only | Static | Served directly |

The start command, working directory, and port can be adjusted afterwards in
the service Settings. Deployment output, from dependency installation to the
first HTTP response, is visible in the deployment log.

## Variables and Databases

Variables are set per service and applied on deployment. A project that ships
an `.env.example` has it copied to `.env` on import, and its entries appear
in Variables ready to fill in. Empty example values are not forced into the
running process.

Creating a database from the Packages page produces a database service with
its own variables: `DATABASE_URL` plus the individual host, port, user,
password, and database name fields for its engine. Linking it to an app
service stages the reference variables in that service; deploying applies
them. The Database tab lists tables, shows rows, and runs SQL against the
selected database.

## Networking, Tunnels, and Custom Domains

Every online service has a LAN address such as `http://192.168.1.10:46767`,
shown as a clickable link in the service header and Networking settings. The
port is part of the service configuration and does not drift between
restarts.

For access from outside the local network, Networking settings offer three
tunnel providers:

| Provider | Account | Address |
| --- | --- | --- |
| Cloudflare quick tunnel | Not required | Temporary `*.trycloudflare.com` address |
| localhost.run | Not required | Temporary `*.app.lhr.life` address |
| ngrok | Personal token | Address from the ngrok account |

Tunnel clients are installed from the service Networking settings, or
automatically the first time a tunnel starts. Starting a tunnel shows its progress and log, and
the resulting public address appears in the service URLs.

A fixed address on your own domain uses a named Cloudflare Tunnel:

1. Manage the domain's DNS in Cloudflare.
2. In the Cloudflare dashboard, create a tunnel under Zero Trust, Networks,
   Tunnels, and copy its token.
3. Add a public hostname, for example `app.example.com`, pointing to
   `http://localhost:<service public port>`.
4. In RailHost, open the service's Networking settings, enter the hostname
   and the token, save, and start the custom domain.

The token is entered only in the app and stored in private app storage. The
custom domain is reported as working only after RailHost verifies that the
HTTPS address answers.

## Data Layout

```text
/root/apps/<service>/    Project code, edited in Explorer, run on deploy
/root/data/<service>/    Persistent volume: database files, uploads, app data
```

Replacing or redeploying code does not touch the volume. The Volumes page
reports the size of each volume and can export it as a ZIP with a checksum
manifest, or restore such a ZIP with checksum verification. Deleting
a service removes its code folder, volume, deployments, and references from
other services.

## Building from Source

Prerequisites (Linux x86_64 host): Flutter 3.27.4, JDK 17, Android SDK
platform 35, build-tools 35.0.0, NDK 27.2.12479018, plus `curl`, `unzip`,
`tar`, and `make` for the PRoot build.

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

The PRoot step is required: without it the APK has no `libproot.so` and
Ubuntu cannot run. A self-built APK is debug-signed unless you place your
own `android/app/railhost.jks` and set `RAILHOST_KEYSTORE_PASSWORD`,
`RAILHOST_KEY_ALIAS`, and `RAILHOST_KEY_PASSWORD`; a differently signed APK
cannot install over the official one.

Official releases are built by GitHub Actions from a version tag, with the
test suite, signing-certificate verification, and a `SHA256SUMS.txt`
checksum file. The official signing certificate SHA-256 fingerprint is
`a2e9b7c70cee1a9a63d87e367a60d3a077df499040e4f62039748bf53c19d9fa`.

## Project Structure

```text
RailHost/
├── lib/                  # Flutter application: interface, store,
│                         #   deployment, supervision, networking
├── android/              # Native layer: Ubuntu preparation, service
│                         #   processes, PTY terminal, boot handling
├── assets/logo/          # RailHost logo, black and white, SVG and PNG
├── docs/                 # Design notes and third-party attribution
├── scripts/              # Build helpers for bundled native components
├── test/                 # Flutter test suite
└── .github/workflows/    # Release build, tests, APK signing
```

## Contributing

Issues and pull requests are welcome. A useful report names the service type,
the RailHost version, and the deployment log up to the failure, with secrets
removed. Changes should keep the interface honest: a control that is shown
must work, and a status that is shown must be measured.

## License

[GPLv3](LICENSE). RailHost is free and open-source software; the Ubuntu
environment and the packages installed inside it keep their own licenses.
