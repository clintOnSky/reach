# Changelog

What changed in each Reach release. The newest is at the top.
Add a section for the new version before releasing: `scripts/release.sh` publishes that section as the
release notes, and stops if it is missing.

## 1.0.1 · 2026-12-18

### Fixed
- **Typing in landscape came out backwards.** With the phone keyboard up, the Type box was squeezed out of view,
  so Android put each letter at the start. Now the Type box and Send take the whole controls column while the
  keyboard is up; the key row and tabs come back when it closes.

## 1.0.0 · 2026-12-18

The first release on GitHub.

- See and control your Mac from an iPhone or Android phone: screen (H.264, with a JPEG fallback), mouse,
  keyboard, scrolling, the Mac's sound, the clipboard, apps, menus, windows, lock/unlock and a virtual display.
- Pairing is safe on shared networks: the setup link keeps the code to the phone, and the Mac asks you to
  **Allow** each new phone.
- Works away from home over Tailscale.
- Landscape layout with the controls on either side, full screen for watching, your own key shortcuts,
  a Type box with continuous dictation, and sheets you drag to close.
- Reach restarts its server by itself when the network changes.
- New icon: a Mac and a phone; a touch on the phone ripples across the Mac's screen.
