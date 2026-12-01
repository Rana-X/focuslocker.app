# Focus Locker rebuild: website blocker

**Goal:** make YouTube (and any site you add) near-impossible to open in any browser on this Mac.

## TL;DR

| What | How |
|---|---|
| **Blocks** | `/etc/hosts` + forced browser policy (Chrome, Brave, Edge, Chromium, Vivaldi, Arc, Firefox) |
| **Who enforces** | A **root daemon** (`com.focuslocker.enforcer`), not the app |
| **Re-applies** | Every **30 s** + instantly when hosts or policy files change |
| **Add a site** | Free, instant |
| **Remove / pause / uninstall** | **Tap 1000 times** (2-min window, 1 action) OR **24-hour timer** |
| **App locking** | Still works (Apps tab) |

## Install (you run this, needs your Mac password)

```bash
cd ~/ninja/focuslocker.app
# Build (already done once; re-run after code changes)
xcodegen generate
xcodebuild -project FocusLocker.xcodeproj -scheme FocusLocker -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath .build/xcode build

# Install (copies app to /Applications, installs + starts the daemon)
sudo ./scripts/install.sh
```

Then:

1. Open **Focus Locker** → **Websites** tab → should say **Protected**.
2. **Quit and reopen** Chrome / Brave / Edge. Check `chrome://policy` → `URLBlocklist`.
3. macOS may say **"Background Items Added"**. That is the daemon. Leave it **on**.
4. Do the **Screen Time** layer below.

**Upgrading** over a running install: same two commands. `install.sh` boots out the old daemon first.
Old `state.json` with a friend-passcode hash loads fine: list + 24h timer kept, hash dropped on next save.

Remove later: tap 1000 times in the app, then within **2 min** `sudo ./scripts/uninstall.sh`.
Otherwise it refuses: "Open Focus Locker and tap 1000 times first."

## Architecture

```
FocusLocker.app (UI, user)  ──XPC (Mach service, code-sign checked)──▶  com.focuslocker.enforcer (root)
   Websites tab / Apps tab                                                  │  every 30s + on file change
                                                                            ├─ /etc/hosts managed block
                                                                            ├─ /Library/Managed Preferences/<browser>.plist
                                                                            ├─ Firefox policies.json (if installed)
                                                                            └─ re-writes its own LaunchDaemon plist if deleted
State: /Library/Application Support/FocusLocker/state.json  (root:wheel 600)
```

| Piece | Path |
|---|---|
| Shared logic (tested) | `Sources/BlockerCore/` |
| Root daemon + CLI | `Sources/FocusLockerEnforcer/` |
| App UI + XPC client | `Sources/FocusLockerKit/SiteBlocker*.swift`, `EnforcerClient.swift` |
| Tests | `Tests/BlockerCoreTests/` (temp files only) |
| Installed binary | `/Library/PrivilegedHelperTools/com.focuslocker.enforcer` |
| LaunchDaemon | `/Library/LaunchDaemons/com.focuslocker.enforcer.plist` (`KeepAlive`, `RunAtLoad`) |
| Logs | `log show --predicate 'subsystem == "com.focuslocker.enforcer"' --last 1h` |

**Why a classic LaunchDaemon, not `SMAppService.daemon`:**
- SMAppService daemons run **from inside the app bundle**. Trash the app → protection dies.
- Classic daemon binary lives in `/Library/PrivilegedHelperTools`, **independent of the app**.
- Works with dev signing. No Login Items approval dance.

**Anti-cheat rules live in the daemon** (`EnforcerService.swift`, `TapChallenge.swift`):

| Tap 1000 times | Rule |
|---|---|
| **Nonce** | Daemon issues a fresh random one per tap. Only the latest works. |
| **Speed floor** | Taps < **250 ms** apart: ignored, count kept. |
| **Idle reset** | No valid tap for > **10 s** → count back to **0**. |
| **Goal** | **1000** valid taps → unlock window opens. |
| **Window** | **2 min**, **one** action (remove, pause, or uninstall). Then locked. |
| **Memory only** | Progress + window are not saved. Daemon restart = locked (fails closed). |
| **Clock** | Uses boot-continuous time. Changing the system clock doesn't help. |
| **UI** | Button jumps to a random spot each tap. No keyboard shortcut (holding Return does nothing). |

- 24h timer: request → wait **24h** → unlocked for **1h** (any number of actions) → locks again. Cancel any time.
- Timer uses **boot-continuous time** too, so moving the clock forward doesn't help.
- "Lock now" closes both windows. Always free.
- Missing / corrupt state → **default list** (fails closed).
- Pause: max **2 hours**, needs an open window. Ends early for free.
- XPC: daemon only accepts clients signed by **team PN9G8W86X6** as `com.focuslocker.app` / `.enforcer`.
- Killing the daemon does **not** unblock: hosts block + policies stay on disk.

## How each browser is covered

| Browser | Layer | Notes |
|---|---|---|
| **Chrome** | Forced policy + hosts | `URLBlocklist` (blocks all subdomains, so `googlevideo.com` covers `*.googlevideo.com`), `DnsOverHttpsMode=off`, `BuiltInDnsClientEnabled=false`. **Restart Chrome** after install. Verify at `chrome://policy`. |
| **Brave / Edge** | Same keys, own plist | `com.brave.Browser`, `com.microsoft.Edge`. Restart browser. |
| **Chromium / Vivaldi / Arc / Chrome Beta/Canary** | Same keys, best effort | Written even if not installed, so installing one later doesn't bypass. Arc policy support unverified. |
| **Firefox** | `policies.json` `WebsiteFilter` + DoH off | Only if `/Applications/Firefox.app` exists. Firefox updates wipe it → daemon rewrites in ≤30 s. |
| **Safari** | **hosts only** | Blocks exact names + `www.` / `m.`. **No wildcard** → see gaps. Add Screen Time layer. |
| **Any other app** | hosts | Works unless the app uses its own DNS (DoH) or a proxy. |

**Hosts can't wildcard.** `*.googlevideo.com` video servers (`rr3---sn-xxx.googlevideo.com`) are **not** blocked in Safari by hosts. Safari still can't load `youtube.com` itself, so the site doesn't open — but embedded videos on other sites may play. Screen Time closes this.

**Managed Preferences note:** macOS may clear `/Library/Managed Preferences` files not backed by an MDM profile (e.g. at reboot/login). The daemon watches the folder and re-writes within seconds.

## Known bypasses left (ranked)

1. **Admin account** — `sudo launchctl bootout` + edit hosts, or toggle the item off in Login Items. **Fix: make your daily account Standard; someone else holds the admin password.**
2. **Auto-clicker** — a mouse-macro tool can do the 1000 taps (~4+ min at the 250 ms floor). Friction, not a lock.
3. **Safari + googlevideo wildcard / embedded players** — hosts has no wildcards. **Fix: Screen Time web filter.**
4. **iCloud Private Relay / VPN / proxy / Tor** — proxies resolve names remotely, skipping hosts. Chrome-family still blocked by `URLBlocklist`. Safari isn't. **Fix: Screen Time; turn off Private Relay; a friend-held admin stops new VPN installs.**
5. **YouTube mirrors** (Invidious, Piped, yewtu.be, etc.) — not on the default list. Add them as you find them (adding is free).
6. **Other devices** (phone, iPad, TV) — out of scope.
7. **Booting another OS / Recovery** — admin-level. Out of scope.

## Recommended manual layer (do this — 5 minutes, needs your friend)

**Screen Time web filter** (covers Safari wildcard gap + Private Relay):

1. System Settings → **Screen Time** → turn on.
2. **Content & Privacy** → on → **Store, Web, Siri & Game Center Content** → **Web Content** → **Limit Adult Websites**.
3. Under **Restricted** add: `youtube.com`, `www.youtube.com`, `m.youtube.com`, `youtu.be`, `youtube-nocookie.com`, `googlevideo.com`.
4. Screen Time → **Lock Screen Time Settings** → **friend types the passcode**.

**Make your daily account non-admin** (closes bypass #1):

1. Friend creates a new **Administrator** account (System Settings → Users & Groups). Friend keeps the password.
2. Log in as that admin once. Change **your** account to **Standard**.
3. Now `sudo`, Login Items toggles, and clock changes need the friend.

## UI (design: `~/ninja/brand/DESIGN.md`)

| What | Where |
|---|---|
| **Design system** (colors light/dark, type, buttons, cards, lock glyph) | `Sources/FocusLockerKit/DesignSystem.swift` |
| **Window** (sidebar: Websites / Apps / Settings, ⌘1–3) | `ManagerView.swift`, `ManagerWindowController.swift` |
| **Websites + tap sheet** | `SiteBlockerView.swift` |
| **App icon** (from `brand/icon-mac-1024.png`) | `AppResources/Assets.xcassets` (app + agent) |
| **Demo data** (DEBUG only, no daemon) | `FocusLocker -FLDemo protected [-FLTab apps] [-FLSheet tap] [-FLAppearance dark]` |

Demo states: `protected`, `tapping`, `unlocked`, `waiting`, `paused`, `empty`, `notInstalled`, `update`.
Screenshots: `~/ninja/brand/screens/mac-*.png`.

## Tests

`xcodebuild test -project FocusLocker.xcodeproj -scheme FocusLocker -destination 'platform=macOS' -derivedDataPath .build/xcode`

**48 tests.** Covers: hosts block (idempotent, keeps other lines, repairs damage), domain normalization (scheme/path/port/www, junk rejected), tap challenge (counting, 250 ms floor, 10 s reset, wrong/old nonce, window at 1000, 2-min expiry, one action), 24h timer (clock-change proof), pause, uninstall gate, old-state migration, policy merge/teardown. **All in temp folders — never real `/etc/hosts` or `/Library`.**
