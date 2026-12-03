# Everview

A macOS menu bar app that keeps your wallpaper fresh. Describe a view ("misty mountain lakes at dawn"). Everview finds matching photos on Unsplash and changes the wallpaper on the schedule you choose, until you describe something new. The lock screen can have its own description (experimental, see below).

## Setup

1. Install **Xcode** from the App Store and open it once.
2. Connect the app to photos, in one of two ways:
   - **Key server (normal):** deploy `server/worker.js` to Cloudflare (see [server/README.md](server/README.md)), then set `EVERVIEW_SERVER_HOST` in `Config/Base.xcconfig`. The app then contains no API keys.
   - **Direct keys (development only):** `cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig` and fill in `GEMINI_API_KEY` and `UNSPLASH_ACCESS_KEY`. This file is gitignored. It's only used when no server host is set.
3. Generate the Xcode project (only after changing `project.yml` or adding files):
   ```sh
   brew install xcodegen   # once
   xcodegen
   ```
4. Open `Everview.xcodeproj` and press Run. The app runs from the menu bar and has no Dock icon.

## Layout

| Path | What it holds |
| --- | --- |
| `Everview/` | The app: SwiftUI views, `AppState`, and the system services (wallpaper, lock screen, scheduler) |
| `Packages/EverviewCore/` | Logic with no UI: Unsplash search, Gemini query expansion, downloads, `RotationEngine` |
| `Config/` | Build settings. `Secrets.xcconfig` holds the keys and is gitignored |
| `Everview-icons/`, `Everview – Menu Bar Layout-png/` | Source designs and icons |

Core logic tests (no Xcode needed):

```sh
cd Packages/EverviewCore && swift test
```

With only the Command Line Tools installed (no Xcode), `swift test` sometimes can't find the Swift Testing macros. In that case, point it at them:

```sh
swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

In Xcode, run the tests with ⌘U.

## How it works

- **Description → photos.** Gemini turns the description into about 6 varied search queries. `RotationEngine` searches Unsplash across all of them, mixing the results, and skips photos it has already shown. When the results run out, it asks Gemini for new angles, then starts allowing repeats.
- **Schedule.** `Scheduler` stores the next change time and checks it every 20 s and on wake, so sleep doesn't break the schedule.
- **Storage.** Photos are saved to `~/Pictures/Everview` (you can change this in Settings), and older ones are pruned. The theme and queue are saved to `~/Library/Application Support/Everview/`.

## Making a release

```sh
./scripts/make-dmg.sh
```

This builds the Release app without any API keys (the script checks), then packs `build/Everview.dmg` with an Applications shortcut. The app is ad-hoc signed, so on first launch users click **Done**, then **System Settings → Privacy & Security → Open Anyway**. The website explains this. Attach the `.dmg` to a GitHub Release.

## Lock screen (experimental)

macOS has no public API for setting a lock screen picture separate from the wallpaper. Since Sonoma, the lock screen shows the desktop picture. Everview swaps the desktop picture to the lock screen photo when the Mac locks, the screensaver starts, or the displays sleep, and swaps it back on unlock.

To test it, turn the feature on, press ⌃⌘Q, and watch Console.app (filter by subsystem `app.everview`, category `LockScreen`). If the lock screen doesn't change, macOS drew it before the swap happened.

## Known limits

- **Spaces:** macOS only lets apps set the wallpaper of the Space that is showing. Everview re-applies the photo whenever you switch Space, wake the Mac, or connect a display. The first time you swipe to a Space after a change, the old picture can show for a moment before it switches.
- Unsplash demo apps get 50 requests per hour across all users (the server caches repeated searches for an hour). Apply for Unsplash production access once the app is public.
