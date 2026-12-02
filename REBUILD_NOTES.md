# Focus Locker rebuild: website blocker

**Goal:** make YouTube (and any site you add) near-impossible to open in any browser on this Mac.

## TL;DR

| What | How |
|---|---|
| **Blocks** | `/etc/hosts` + forced browser policy (Chrome, Brave, Edge, Chromium, Vivaldi, Arc, Firefox) |
| **Who enforces** | A **root daemon** (`com.focuslocker.enforcer`), not the app |
| **Re-applies** | Every **30 s** + instantly when hosts or policy files change |
| **Add a site** | Free, instant |
| **Remove / pause / uninstall** | **Tap 1000 times** (2-min window, 1 action). **Only way.** No timer (removed in daemon 3.2.0). |
| **App locking** | Still works (Apps tab) |
| **Time Vault** | Daemon holds your Mac admin + Screen Time codes. **Request → wait 24h → see 10 min.** No friend needed. |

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
Old `state.json` loads fine: list + pause kept. Friend-passcode hash and old 24h site timer (`unlockRequest`) ignored, dropped on next save. An old timer, even an "open" one, unlocks nothing.

Remove later: tap 1000 times in the app, then within **2 min** `sudo ./scripts/uninstall.sh`.
Otherwise it refuses: "Open Focus Locker and tap 1000 times first." The script itself also checks `--status` for an open tap window, so an older daemon's 24h timer can't be used.

## Time Vault (no friend needed) — daemon 3.1.0, app 2.0.0

**Do these in order. You run them; nothing runs on its own.**

| # | What | Command / where |
|---|---|---|
| 1 | Build | `cd ~/ninja/focuslocker.app && xcodegen generate && xcodebuild -project FocusLocker.xcodeproj -scheme FocusLocker -configuration Debug -destination 'platform=macOS' -derivedDataPath .build/xcode build` |
| 2 | Upgrade daemon to 3.1.0+ (keeps list, vault) | `sudo ./scripts/install.sh` |
| 3 | Mac Screen Time code (while still admin) | App → **Vault** → Mac Screen Time → **Set up** → digit guide → **Done, seal it** |
| 4 | iPhone Screen Time code | App → Vault → iPhone → Set up → digit guide → seal |
| 5 | Test the lock, changes nothing | `sudo ./scripts/lockdown.sh --dry-run` |
| 6 | Lock your Mac account | `sudo ./scripts/lockdown.sh` |

**Rules (all in the root daemon, `TimeVault.swift`):**

| Rule | Value |
|---|---|
| Wait after **Request** | **24h** (stored in vault, can only go **up**; no UI/XPC lowers it) |
| Visible window | **10 min**, then hidden. New request = new 24h. |
| Cancel | Any time, free |
| Clock tricks | Boot-continuous time (`DelayTimer.swift`) |
| Screen Time codes | 4 random digits. While **unsealed**: digit guide, one digit at a time, twice (enter + confirm). **"Done, seal it"** = sealed forever. "Make a new code" while unsealed. |
| Mac admin password | 24 chars, `A–Z 2–9` minus look-alikes (no I L O 0 1), from `SecRandomCopyBytes`. **Never shown at creation.** Only root (lockdown.sh) gets it, over XPC (caller uid 0). Only root seals it. |
| Storage | `/Library/Application Support/FocusLocker/vault.json`, root:wheel **0600**. Saved before a secret is handed out. Corrupt file → moved aside (`vault.corrupt-*.json`), never deleted. |
| Uninstall | **Keeps `vault.json`** (may hold the only copy of the lockadmin password). |

**`scripts/lockdown.sh` order** (any failure = stop, you stay admin):
1. root, daemon running ≥ 3.1.0, `$SUDO_USER` set and not root.
2. you are admin; no `lockadmin` yet (or `--resume`).
3. `enforcer --vault-create-admin-secret` → password in a shell variable only.
4. `sysadminctl -addUser lockadmin -fullName "Focus Locker Admin" -password … -admin`; `dscl . create /Users/lockadmin IsHidden 1`.
5. verify **3 ways**: `dscl . -authonly`, `dseditgroup checkmember`, vault on disk matches (password via **stdin**). Fail → delete lockadmin.
6. `enforcer --vault-seal macAdmin`.
7. **Last**: `dseditgroup -o edit -d <you> -t user admin`, verify you're Standard.

- **argv exposure**: `sysadminctl` and `dscl -authonly` only take the password as an argument → visible to `ps` for milliseconds. You're the only user and still admin then. Never printed, logged, or written to disk.
- **Secure token**: skipped (needs your password typed in). Not needed: your account keeps its token and unlocks FileVault.
- `--resume`: lockadmin exists from a half-finished run → re-verifies with the saved password, seals, demotes. Never deletes an account it didn't create.
- Tests: `./scripts/tests/test_lockdown.sh` (stub commands, temp dir, refuses root) — **114 checks** (incl. daemon 3.2.0): order, rollback, dry-run makes no changing call, password never in output.

**Getting admin back:** Vault → Mac admin password → **Request** → 24h → **Show** (10 min). Then System Settings → Users & Groups → you → "Allow this user to administer this computer" (sign in as lockadmin), or `su lockadmin` then `sudo dseditgroup -o edit -a <you> -t user admin`.
**Reinstall after lockdown:** `su lockadmin` then `sudo ~/ninja/focuslocker.app/scripts/install.sh`.
**Emergency:** macOS Recovery → reset password with Apple Account or FileVault recovery key. Your own account still logs in.

**Honest gaps:**
- iPhone Screen Time code can be reset with your Apple Account password.
- Mac Screen Time may accept your login password instead of the code to change it (Apple docs unclear).
- macOS asks admins turning on a Screen Time passcode to convert/keep admin → pick **"Allow this user to administer this computer"**; lockdown.sh demotes you after.
- While you're still admin, root can read `vault.json`. The lock is only real after step 6.

CLI (root, for the script): `--daemon-version`, `--vault-phase <entry>`, `--vault-create-admin-secret`, `--vault-read-admin-secret`, `--vault-check-admin-secret` (stdin), `--vault-seal <entry>`.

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

- **No 24h site timer** (removed in daemon 3.2.0 / app build 201). Tapping is the only unlock. The Vault's 24h wait is separate and unchanged.
- "Lock now" closes the tap window. Always free.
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

1. **Admin account** — `sudo launchctl bootout` + edit hosts, or toggle the item off in Login Items. **Fix: `sudo ./scripts/lockdown.sh` (Time Vault holds the admin password).**
2. **Auto-clicker** — a mouse-macro tool can do the 1000 taps (~4+ min at the 250 ms floor). Friction, not a lock.
3. **Safari + googlevideo wildcard / embedded players** — hosts has no wildcards. **Fix: Screen Time web filter.**
4. **iCloud Private Relay / VPN / proxy / Tor** — proxies resolve names remotely, skipping hosts. Chrome-family still blocked by `URLBlocklist`. Safari isn't. **Fix: Screen Time; turn off Private Relay; a friend-held admin stops new VPN installs.**
5. **YouTube mirrors** (Invidious, Piped, yewtu.be, etc.) — not on the default list. Add them as you find them (adding is free).
6. **Other devices** (phone, iPad, TV) — out of scope.
7. **Booting another OS / Recovery** — admin-level. Out of scope.

## Recommended manual layer (do this — 5 minutes; Vault holds the passcode)

**Screen Time web filter** (covers Safari wildcard gap + Private Relay):

1. System Settings → **Screen Time** → turn on.
2. **Content & Privacy** → on → **Store, Web, Siri & Game Center Content** → **Web Content** → **Limit Adult Websites**.
3. Under **Restricted** add: `youtube.com`, `www.youtube.com`, `m.youtube.com`, `youtu.be`, `youtube-nocookie.com`, `googlevideo.com`.
4. Screen Time → **Lock Screen Time Settings** → type the code from **Vault → Mac Screen Time** (digit guide).

**Make your daily account non-admin** (closes bypass #1): `sudo ./scripts/lockdown.sh` — see Time Vault above.

## UI (design: `~/ninja/brand/DESIGN.md`)

| What | Where |
|---|---|
| **Design system** (colors light/dark, type, buttons, cards, lock glyph) | `Sources/FocusLockerKit/DesignSystem.swift` |
| **Window** (sidebar: Websites / Apps / Vault / Settings, ⌘1–4) | `ManagerView.swift`, `ManagerWindowController.swift` |
| **Vault** (rows, lock sheet, digit guide, reveal) | `VaultView.swift`, `SiteBlockerModel+Vault.swift` |
| **About panel / version / licenses** | `AboutInfo.swift` (app menu → About; Settings footer → Licenses) |
| **Websites + tap sheet** | `SiteBlockerView.swift` |
| **App icon** (from `brand/icon-mac-1024.png`) | `./scripts/make-app-icon.sh` → `AppResources/AppIcon.icns` (all 10 sizes, used by app + agent) + `Assets.xcassets` slots. actool's own icns is thinned (4 sizes), so `ASSETCATALOG_COMPILER_APPICON_NAME` is empty on purpose. |
| **Menu bar icon** | `NSImage.lockTemplate` — template (black + alpha), 1x + 2x bitmaps, 16–18 pt |
| **Demo data** (DEBUG only, no daemon) | `FocusLocker -FLDemo protected [-FLTab apps\|vault] [-FLSheet tap\|lock\|digit\|reveal] [-FLVault mixed\|fresh\|setup] [-FLAppearance dark] [-FLSnapshot p.png]`, `-FLAbout`, `-FLMenuIcon p.png` |

Demo states: `protected`, `tapping`, `unlocked`, `paused`, `empty`, `notInstalled`, `update`.
Screenshots: `~/ninja/brand/screens/mac-*.png` (vault: `mac-vault*.png`; `mac-about*.png`; `mac-menubar-icon.png` is a rendered preview, not a screen capture).

## Daemon 3.2.0 / build 201: taps only

| What | Change |
|---|---|
| **Site unlock** | Tap 1000 times only. 24h timer gone: daemon, XPC (`requestUnlock` removed), app card, CLI text. |
| **Kept** | `cancelUnlock` XPC name (= "Lock now"), so a new app can still talk to an old daemon. |
| **Old state** | `unlockRequest` key ignored, dropped on next save. State version 2 → 3. |
| **Status JSON** | No `unlockState` / `unlockOpensAt` / `unlockClosesAt`. Old daemon's extra keys still decode. |
| **uninstall.sh** | Refuses unless `--status` shows an open tap window, then asks the daemon. |
| **Vault** | Unchanged: request → 24h → 10 min. `UnlockPolicy` etc. now live in `DelayTimer.swift`. |
| **Upgrade** | `sudo ./scripts/install.sh` (same as before; keeps list + vault). |

## Release 2.0.0

| What | Where |
|---|---|
| Version | `MARKETING_VERSION 2.0.0`, `CURRENT_PROJECT_VERSION 201` in `project.yml` (app, agent, enforcer). Daemon protocol version is separate: `EnforcerService.version` = 3.2.0. App shows "Update needed" while the running daemon is older. |
| License | `LICENSE` (proprietary). `THIRD_PARTY_NOTICES.md` (Sparkle 2.10.1 MIT + its bundled bsdiff, sais-lite, ed25519, SUSignatureVerifier) — bundled in app Resources. |
| Copyright | `NSHumanReadableCopyright` "© 2026 Focus Locker. All rights reserved." |

## Tests

`xcodebuild test -project FocusLocker.xcodeproj -scheme FocusLocker -destination 'platform=macOS' -derivedDataPath .build/xcode`

**86 tests** (+ 114 lockdown.sh stub checks: `./scripts/tests/test_lockdown.sh`). Vault: 24h gate, 10-min window, cancel, per-entry, clock change, delay only up, sealed vs unsealed, root-only admin, setup reveal refused for admin, save-before-reveal, corrupt file kept, 0600 file. Also covers: hosts block (idempotent, keeps other lines, repairs damage), domain normalization (scheme/path/port/www, junk rejected), tap challenge (counting, 250 ms floor, 10 s reset, wrong/old nonce, window at 1000, 2-min expiry, one action), delay timer (clock-change proof, used by the vault), pause, uninstall gate (taps only; waiting a day does nothing), old-state migration (passcode hash, old 24h timer ignored even when "open"), old daemon status decodes, policy merge/teardown. **All in temp folders — never real `/etc/hosts` or `/Library`.**
