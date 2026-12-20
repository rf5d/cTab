# cTab — Windows-style Alt+Tab for macOS

macOS's ⌘Tab switches between *apps*; cTab makes it switch between *windows*, in most-recently-used order, the way Alt+Tab works on Windows:

- every window gets its own tile — three browser windows are three tiles;
- a quick ⌘Tab jumps back to the previous **window**, even within the same app;
- minimized and hidden windows are listed and restored when you pick them;
- apps with no open windows are not listed.

cTab is tiny and fast: native Swift + AppKit, no dependencies, a few hundred KB, the window list is kept up to date in the background so the switcher appears instantly.

## Install

Download `cTab-x.y.z.zip` from [Releases](../../releases), unzip, move **cTab.app** to `/Applications` and open it.

On first launch macOS asks for **Accessibility** permission (System Settings → Privacy & Security → Accessibility). cTab needs it to see windows and to catch ⌘Tab. It starts working as soon as you allow it.

## Usage

| Keys | Action |
|---|---|
| ⌘Tab | next window (hold ⌘ to keep the switcher open) |
| ⌘⇧Tab | previous window |
| ← → ↑ ↓ | move the selection |
| release ⌘ / Return / click | switch |
| Esc | cancel |

The menu-bar icon has the settings:

- **Show Window Previews** — live thumbnails instead of app icons (macOS 14+, asks for Screen Recording permission; uses more memory, off by default).
- **Launch at Login**.
- **Quit** — the native ⌘Tab comes back immediately.

### Spaces and full-screen apps

Like Windows' default, cTab lists the windows on the **current desktop**. Apps whose windows are only on other Spaces — including full-screen apps — appear as one app tile at their place in the recency order; picking it takes you to that Space.

## Build from source

Requires macOS 13+ and Xcode or the Command Line Tools (`xcode-select --install`).

```sh
make run        # build a universal cTab.app into dist/ and launch it
```

Local builds are ad-hoc signed by default. macOS ties the Accessibility permission to the signature, so after each rebuild the old permission silently stops working (cTab shows ⚠︎ in the menu bar and the native ⌘Tab takes over). Either reset it with `tccutil reset Accessibility io.github.rf5d.cTab` and allow it again, or sign local builds with a stable certificate: put

```make
SIGN_ID = Apple Development: Your Name (XXXXXXXXXX)
```

into a `local.mk` file next to the `Makefile` (any identity from `security find-identity -v -p codesigning` works, including a self-signed one made in Keychain Access). Then the permission survives rebuilds.

### Releases

`make release SIGN_ID="Developer ID Application: …"` signs with Developer ID, notarizes and staples. The `Release` GitHub workflow does the same when you push a `v*` tag; the secrets it needs are listed at the top of `.github/workflows/release.yml`.

## How it works

- A session-level `CGEventTap` catches ⌘Tab before the Dock does; the system switcher is turned off while cTab runs and restored when it quits.
- Windows are tracked through Accessibility observers (created, focused, minimized, closed, retitled) and `NSWorkspace` notifications, so no other app has to answer anything when you press ⌘Tab.
- The switcher panel and its layers are created once and reused.
- A few private APIs (the same ones AltTab uses) are loaded at runtime with `dlsym`: if a future macOS removes one, cTab falls back to public Accessibility calls instead of crashing.

cTab can't be distributed through the Mac App Store: the App Store sandbox doesn't allow event taps or controlling other apps' windows.

## Roadmap

See [ROADMAP.md](ROADMAP.md).

## License

[GNU GPL v3](LICENSE) or later.
