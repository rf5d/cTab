# cTab roadmap

## Before the first release (v0.1)

- [ ] Field-test the core behaviour:
  - [ ] ⌘Tab while a password field has focus (macOS hides keystrokes from event taps there; the native switcher is off, so ⌘Tab may do nothing)
  - [ ] full-screen apps show up as an app tile and switching takes you to their Space
  - [ ] minimized windows and apps hidden with ⌘H are restored when picked
  - [ ] no stray app tiles for apps that have no windows (off-Space detection is a heuristic)
  - [ ] quitting from the menu gives the native ⌘Tab back immediately
- [ ] Set the final bundle ID in the `Makefile` (`BUNDLE_ID`) — it must not change after release: macOS ties the Accessibility permission to it
- [ ] App icon
- [ ] Developer ID certificate and App Store Connect API key added to the repository secrets
- [ ] Tag `v0.1.0` and check the signed, notarized build from GitHub Releases on a clean Mac

## Discoverability

"ctab" alone is drowned in search results by the chemical CTAB and an Arma 3 mod, so the project always goes by its full tagline:

> **cTab — Windows-style Alt+Tab for macOS**

- [x] README title
- [ ] GitHub repository description (same tagline)
- [ ] GitHub topics: `macos`, `alt-tab`, `cmd-tab`, `window-switcher`, `app-switcher`, `swift`, `appkit`
- [ ] Homebrew cask `ctab` (name free as of Dec 2026) with the tagline as `desc`
- [ ] Release notes and any announcement post start with the tagline
- [ ] Submit to awesome-macos and similar lists

## Later

- [ ] Fix whatever the field tests above turn up (e.g. fall back to the native switcher while secure input is on)
- [ ] Russian README
- [ ] Localized menu (English, Russian)
- [ ] Optional experimental mode: windows from all Spaces (private SkyLight APIs, fragile across macOS versions)
