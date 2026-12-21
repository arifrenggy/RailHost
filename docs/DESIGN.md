# RailHost design identity

Unslop pass, 2026-12-21. The test: cover the name. The screen should still
read as RailHost, not as any dark dashboard and not as Railway.

## What it is

A signal box on a phone. The product runs real services inside Ubuntu on
the user's own Android, so the visual material comes from that world:
trackside signs, signal lamps, track bed, monospace machine text.

- Warm black background (`#100F0D`), warm panels, warm grey text. No
  blue-black, no purple. Purple was Railway's colour, borrowed wholesale.
- Signal amber (`#E8A33D`) is the one accent: primary buttons (dark text
  on amber), selected nav indicator, card edge.
- Links are signal teal (`#7FC7B5`). Running is a lit green lamp, stopped
  is a hollow one; status text is monospace.
- Square corners: cards 0, buttons and inputs 4. Only filter chips stay
  pill-shaped, so shape carries meaning instead of being uniform.
- Cards have a 3px signal edge on the left, like a trackside sign.
- The canvas background is faint track bed (paired rails and sleepers),
  not a dotted grid.
- The logo mark is a small solid bullet train with no windows and no
  speed lines over one straight rail stripe, black and white only.
  Vector masters (transparent) live in `assets/logo/`; the launcher
  icon is the white mark on black, and the same mark is drawn in code
  for the top bar, install screen, and loading/Preparing-data screen.
- Bottom navigation is a full-width bar with an amber indicator on top,
  not a floating pill.
- Copy names the concrete thing and the phone it runs on. No desktop
  hints (Ctrl+K) on a phone screen.

## Kept on purpose

- Railway-like flow: Projects, Canvas, service tabs, Variables,
  Deployments. Arif asked for that usability; the identity change is in
  colour, shape, mark, and copy, not in navigation.
- Dark theme only. This is a server console used at night on a phone;
  a light theme is a separate decision, not part of this pass.
- Technical terms stay in English in the Indonesian UI (Deploy,
  Variables, Console), per Arif's instruction.

## Not checked here

Real-device rendering, largest font size, and screen-reader order need
Arif's Redmi 12C. Contrast of amber/dark and teal/dark pairs was chosen
for dark backgrounds but not measured with a tool in this pass.
