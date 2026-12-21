# Third-party components

- PRoot (Termux fork v5.1.107.105) — GPL-2.0-or-later, built in CI
  from pinned, checksum-verified source.
- talloc 2.4.2 — LGPL-3.0-or-later, statically linked.
- Ubuntu Base 24.04.5 ARM64 — downloaded at runtime from Canonical,
  SHA-256 pinned and verified before extraction.
- Termux terminal-emulator and terminal-view v0.118.0 — Apache-2.0,
  from https://github.com/termux/termux-app (Terminal Emulator for
  Android code). Provides the real PTY (JNI createSubprocess),
  VT100/xterm emulation and terminal rendering used by the Terminal
  page and service Console. RailHost itself is GPLv3, which is
  compatible with Apache-2.0. Attribution: Copyright the Termux
  project and Terminal Emulator for Android authors.
