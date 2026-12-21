<img src="Resources/AppIcon.svg" width="128" alt="">

# cTab — Windows-style Alt+Tab for macOS

macOS's ⌘Tab switches between *apps*; cTab makes it switch between *windows*, in most-recently-used order, the way Alt+Tab works on Windows:

- every window gets its own tile — three browser windows are three tiles;
- a quick ⌘Tab jumps back to the previous **window**, even within the same app;
- minimized and hidden windows are listed and restored when you pick them;
- apps that keep running with all their windows closed wait at the end of the list, dimmed; picking one reopens its window, like a click in the Dock.

cTab is tiny and fast: native Swift + AppKit, no dependencies, a few hundred KB. It keeps the window list up to date from system events, without polling, so the switcher has nothing to wait for. And while the switcher is closed, cTab sees none of your typing: it only owns ⌘Tab and ⌘⇧Tab.

## Install

Download `cTab-x.y.z.zip` from [Releases](../../releases), unzip, move **cTab.app** to `/Applications` and open it.

cTab needs one permission, to see and switch windows and to read the keyboard while the switcher is open. It lives in System Settings → Privacy & Security, under a name that depends on your macOS:

| macOS | Page | How |
|---|---|---|
| 27.3 and later | **System & App Protection Override** | cTab opens the page on first launch: click **+**, choose cTab, then **Override System Protections**, and confirm |
| 27.0 – 27.2 | **Device Control and Data Access** | follow the system prompt and switch cTab on |
| 13 – 26 | **Accessibility** | follow the system prompt and switch cTab on |

cTab starts working as soon as you allow it. Until then its menu-bar icon is ⚠︎ and the native ⌘Tab keeps working. On macOS 27.3 and later, choosing only specific apps isn't enough, and the system may show an indicator in the menu bar while cTab uses the permission.

## Usage

| Keys | Action |
|---|---|
| ⌘Tab | next window (hold ⌘ to keep the switcher open) |
| ⌘⇧Tab | previous window |
| ← → ↑ ↓, mouse, scroll | move the selection |
| release ⌘ / Return / click | switch |
| Esc | cancel |

The menu-bar icon has the settings:

- **Show Window Previews** — live thumbnails instead of app icons (macOS 14+, asks for Screen Recording permission; uses more memory while in use, off by default).
- **Launch at Login**.
- **Quit** — the native ⌘Tab comes back immediately.

### Spaces and full-screen apps

Like Windows' default, cTab lists the windows on the **current desktop**. Apps whose windows are only on other Spaces — including full-screen apps — appear as one app tile (marked ↗) at their place in the recency order; picking it takes you to that Space.

## Build from source

Requires macOS 13+ and Xcode or the Command Line Tools (`xcode-select --install`).

```sh
make run        # build cTab.app for this Mac into dist/ and launch it
make app        # build a universal (Apple silicon + Intel) cTab.app
```

Local builds are ad-hoc signed by default. macOS ties the permission to the signature, so after each rebuild the old permission silently stops working (cTab shows ⚠︎ in the menu bar and the native ⌘Tab takes over). Either reset it with `tccutil reset Accessibility io.github.rf5d.cTab` and allow it again, or sign local builds with a stable certificate: put

```make
SIGN_ID = Apple Development: Your Name (XXXXXXXXXX)
```

into a `local.mk` file next to the `Makefile` (any identity from `security find-identity -v -p codesigning` works, including a self-signed one made in Keychain Access). Then the permission survives rebuilds.

### Releases

`make release SIGN_ID="Developer ID Application: …"` signs with Developer ID, notarizes and staples. The `Release` GitHub workflow does the same when you push a `v*` tag; the secrets it needs are listed at the top of `.github/workflows/release.yml`.

## How it works

- ⌘Tab and ⌘⇧Tab are ordinary registered hot keys; the system switcher is turned off while cTab runs and restored when it quits. An event tap reads the rest of the keyboard (arrows, Esc, releasing ⌘) only while the switcher is open, so cTab is never in the path of normal typing.
- Windows are tracked through Accessibility observers (created, focused, minimized, closed, retitled) and `NSWorkspace` notifications. Nothing polls while cTab waits for ⌘Tab.
- The switcher panel and its layers are created once and reused.
- A few private APIs (the same ones AltTab uses) are looked up at runtime with `dlsym`: turning the system switcher off, matching windows to their ids, raising a single window, telling which windows are on other Spaces.
- cTab makes no network connections and stores nothing but its settings.

cTab can't be distributed through the Mac App Store: the App Store sandbox doesn't allow event taps or controlling other apps' windows.

## Troubleshooting

- **⌘Tab does nothing after cTab was force-quit.** macOS remembers that the native switcher is off. cTab restores it when it quits, is terminated or crashes, but a force quit (`kill -9`) gives it no chance: open cTab and quit it from the menu.
- **The native switcher shows up instead of cTab.** cTab has lost its permission; look for ⚠︎ in the menu bar.
- **No previews of minimized windows.** macOS can't capture them; cTab shows the last preview it has, or the app icon.

## Roadmap

See [ROADMAP.md](ROADMAP.md).

## License

[GNU GPL v3](LICENSE) or later.
