# cTab roadmap

## Before the first release (v0.1)

- [ ] Field-test the core behaviour:
  - [ ] ⌘Tab while a password field has focus (handled with registered hot keys, which should work there)
  - [ ] full-screen apps show up as an app tile and switching takes you to their Space
  - [ ] minimized windows and apps hidden with ⌘H are restored when picked
  - [ ] apps whose windows are all closed are dimmed, at the end, and reopen their window when picked
  - [ ] quitting from the menu gives the native ⌘Tab back immediately
  - [ ] taking the permission away while cTab runs gives the native ⌘Tab back
  - [ ] granting the permission from scratch on macOS 27.3
- [x] Final bundle ID: `io.github.rf5d.cTab` — it must not change after release, macOS ties the permission to it
- [ ] App icon
- [ ] Developer ID certificate and App Store Connect API key added to the repository secrets
- [ ] Tag `v0.1.0` and check the signed, notarized build from GitHub Releases on a clean Mac

## Discoverability

"ctab" alone is drowned in search results by the chemical CTAB and an Arma 3 mod, so the project always goes by its full tagline:

> **cTab — Windows-style Alt+Tab for macOS**

- [x] README title
- [x] GitHub repository description (same tagline)
- [x] GitHub topics
- [ ] Homebrew cask `ctab` (name free as of Dec 2026) with the tagline as `desc`
- [ ] Release notes and any announcement post start with the tagline
- [ ] Submit to awesome-macos and similar lists

## Later

- [ ] Full-screen windows of an app that also has windows on the current desktop (today only the latter are listed)
- [ ] Windows of menu-bar apps
- [ ] Russian README
- [ ] Localized menu (English, Russian)
- [ ] Optional experimental mode: windows from all Spaces (private SkyLight APIs, fragile across macOS versions)
