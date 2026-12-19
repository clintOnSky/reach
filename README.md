# Reach

See and control this Mac from your iPhone or Android phone, or use an Android TV / Google TV as its screen and
remote, on the same Wi‑Fi (or anywhere, with Tailscale). Reach is a menu-bar app on the Mac; the phone side is a web
app it serves, which you add to your home screen, and TVs use the small Reach TV app (see
[Android TV as a monitor](#android-tv-as-a-monitor)).

What you can do: watch and control the Mac's screen with touch, a trackpad or a TV remote; type and dictate into it;
play its sound on the phone or TV; add an extra display for the phone or TV; open apps and menus; share the clipboard,
files and screenshots; lock, unlock and sleep the Mac; use the phone as the Mac's microphone for calls.

Reach is free and open source under the [GPL-3.0](LICENSE). Get the latest installer from
[Releases](https://github.com/clintOnSky/reach/releases). Bug reports, ideas and pull requests are welcome: see
[CONTRIBUTING.md](CONTRIBUTING.md).

## Build
`./build.sh` builds, signs and installs `/Applications/Reach.app`, and makes `dist/Reach.dmg`, the installer.
It signs with a *Developer ID Application* certificate when one is in the keychain, then has Apple notarize the app
and the installer (a few minutes; `--no-notarize` skips it for a quick local build). That needs the notary login
saved once: `xcrun notarytool store-credentials reach-notary --apple-id <Apple ID> --team-id <Team ID>`, with an
app-specific password from account.apple.com. Without a Developer ID certificate it signs with "Reach Signing", a
certificate it makes on the first build (backed up to `~/Documents/Signing Certificates/Reach Signing.p12`).
Keep whichever certificate you use: macOS ties Reach's Screen Recording and Accessibility permissions to it, so
every update signed with it keeps them.

## Releasing an update
1. Raise the version in `VERSION` and add a `## <version> · <date>` section to `CHANGELOG.md`.
2. `./build.sh`, then commit and push to `main`.
3. `scripts/release.sh local` uploads `dist/Reach.dmg` to GitHub Releases (it checks the installer is signed with
   the Developer ID certificate, notarized, and built from the pushed code). `scripts/release.sh github`, which had
   GitHub build it, is off until GitHub can notarize too.

To update a Mac: open the dmg and drag Reach onto Applications (replace). Permissions and paired phones and TVs stay.

## Install on a Mac
Needs macOS 14 (Sonoma) or newer, on an Apple silicon or Intel Mac (Intel from 1.5.1).
1. Download `Reach.dmg` from the latest release, open it and drag Reach into Applications.
2. Open Reach. From 1.5.2 Reach is notarized by Apple, so it opens like any other app; macOS may ask once whether
   to open an app downloaded from the internet. (1.5.1 and older weren't: macOS said it couldn't verify them, and
   they needed **Open Anyway** in System Settings › Privacy & Security.)
3. A Reach window opens. Reach then lives in the menu bar as a phone icon. On a MacBook with a full menu bar the
   icon can hide behind the notch: open Reach again from Applications (or Spotlight) and its window comes back.

**Reach doesn't open, and macOS says it's in use when you bin it?** That was seen with 1.5.1 and older, which
weren't notarized: macOS held Reach at its security check (0 MB in Activity Monitor). Quit Reach in Activity
Monitor (select it, click ⊗, Force Quit), then install the latest version. If an old copy still won't open, this
tells macOS you trust it, then opens it:

    xattr -dr com.apple.quarantine /Applications/Reach.app && open /Applications/Reach.app

## First run on the Mac
Updating from 1.5.1 or older? 1.5.2 is signed with a new certificate, so macOS asks once more for Screen Recording
and Accessibility (in System Settings, turn Reach off and on again if it's listed but doesn't work).

Click the phone icon in the menu bar (or open Reach again to get its window), then **Allow** next to Screen Recording and Accessibility.

Optional, also in the menu:
- **Open Reach when this Mac starts (at login)**: off unless you tick it. If macOS asks you to approve it, turn Reach on under System Settings › General › Login Items (the menu's *Open…* button goes there).
- **Copy from this Mac › Allow…**: on macOS 15.4 and later, the Mac asks before apps read the clipboard. Choose *Always Allow* so the phone can fetch what you copied on the Mac.
- **Keep the Mac quiet while the device plays it** (macOS 14.2+): mutes the Mac's speakers while its sound plays on the phone or TV. The first time, macOS asks to allow audio capture. Keyboard-sound apps (Klack, Mechvibes, Tickeys) keep playing on the Mac.
- **Darken other screens with the extra display**: while a phone or TV shows an extra (virtual) display, the Mac's other screens go dark. They light up again as soon as someone touches the Mac's keyboard or mouse, or the phone or TV leaves.

The Mac advertises itself on the local network as `_reach._tcp`, and scrolling follows the Mac's natural-scrolling setting until you change it on the phone.

## Set up a phone (once per phone)
1. Phone and Mac on the same Wi‑Fi. Scan the QR code in Reach's menu (it opens a setup page over plain http).
2. **iPhone:** tap *Download profile* → Settings › Profile Downloaded › Install. Then Settings › General ›
   About › Certificate Trust Settings → turn on *Reach Local CA*.
   **Android:** tap *Download certificate* → Settings › Security › Encryption & credentials › Install a
   certificate › CA certificate → pick `reach-ca.crt`.
3. Back on the setup page, tap **Open Reach**. It pairs with the code automatically.
4. Add it to the home screen, so it opens straight from its icon without the browser: More › **Install app** shows
   the steps (or the install prompt, on Android). Safari: Share › Add to Home Screen; Chrome/Brave: ⋮ › Install app.
   If no icon appears on Android, allow the browser to add home-screen shortcuts (Xiaomi and others block it by
   default: Settings › Apps › Brave › Other permissions › Home screen shortcuts). On iPhone, check the App Library.
   The home-screen copy may ask for the 6-digit code once.

The certificate only lets your phone trust this Mac's own server; Reach never connects to the internet.
When a phone or TV pairs, the Mac asks **Allow “iPhone” to control this Mac?** (with the device's name): the code alone isn't enough. The QR code and setup link carry the code after `#`, so it never crosses the network.
The copy buttons next to the QR code put the setup link or the app link on the Mac's clipboard, so you can send it to the phone yourself.

## Android TV as a monitor
TV mode shows only the Mac's screen, for a TV (or a spare tablet) used as a monitor.

**With the Reach TV app (recommended).** It needs no browser and no certificate on the TV, and it works over Tailscale too.
1. On the TV, install **Downloader** (by AFTVnews) from the Play Store. The first time, the TV asks you to let
   Downloader install apps: allow it (Settings › Apps › Security & restrictions › Unknown sources on most TVs).
2. In Downloader, enter `github.com/clintOnSky/reach/releases/latest/download/ReachTV.apk` and install it.
3. Open **Reach** from the TV's apps. It lists the Macs running Reach on your Wi-Fi; pick yours (or type its address),
   then enter the 6-digit code from the Mac's menu bar with the remote, and choose Allow on the Mac.

After that, opening Reach on the TV goes straight to that Mac. Back leaves it (hold Back to go straight to the list of
Macs); hold OK on a Mac in the list to forget it. **Over Tailscale**, install Tailscale on the TV too, signed in to
the same account, and type the Mac's Tailscale address (100.…) in Reach TV. When a newer Reach TV is out, the list of
Macs says so; install it the same way, over the old one.

The app trusts only your Mac: the first time it connects, it saves your Mac's Reach certificate, and from then on it
refuses any server that certificate didn't sign (and says so if the Mac's certificate ever changes).

**In a browser instead.** Android TV, Google TV and Fire TV turn TV mode on by themselves; anything else can turn it on
in More › Settings › TV.
1. Install a browser on the TV (Android TV has none built in), for example TV Bro from the Play Store.
2. Open the setup page's address on the TV: it's the link Reach's menu copies, typed into the TV's browser. Install
   the certificate as for Android above (look under the TV's Settings › Security; the place varies by TV). Most
   TVs have no certificate setting at all; on those, use the Reach TV app.
3. Open Reach and enter the 6-digit code from the Mac's menu bar with the remote.

On the remote: **OK** brings up a bar of controls along the bottom, over the picture: play/pause, rewind and forward,
previous and next, the Mac's volume, Space, Esc and full screen. The arrows move between them and Back hides the bar
(it also hides itself after a few seconds). From the bar:
- **Pointer**: the arrows move the Mac's pointer (hold to go faster), OK clicks, holding OK right-clicks, Back ends it.
- **Apps**: a row of the Mac's apps; OK opens one, holding OK pins it to the front of the row.
- **Screen**: which of the Mac's displays to show, or *Extra display for this TV* to extend onto the TV instead of
  mirroring. The TV remembers the choice and asks for the extra display again each time it connects.
- **Fit / Zoom / Stretch**: how the Mac's screen fills the TV. Fit leaves black bars; Zoom fills it and crops a little
  off the top and bottom; Stretch fills it by widening the picture slightly. Remembered too.
- **Sound on TV**: the Mac's sound plays on the TV.
- **Remote**: the TV stops showing the Mac's screen, so Netflix, the Apple TV app and other protected video (which go
  black on any captured screen) play normally on the Mac, and the bar stays up as a remote. *Exit Remote* goes back.
- **Fit / Zoom / Stretch** also holds **Quality**: Auto (the default), Low, Normal or Sharp, as on the phone.
- **Sleep timer**: the Mac goes to sleep after 15 minutes to 1½ hours. The Mac keeps the time, so it still sleeps if the
  TV is turned off first.

With the bar hidden, the remote's own play/pause, skip and fast-forward/rewind keys go to the Mac, and ← → ↑ ↓ are the
Mac's arrow keys (in most video players: skip and volume).

## Away from home (Tailscale)
With [Tailscale](https://tailscale.com) signed in on the Mac and the phone (same account), Reach works from any network.
Reach's menu lists a **Tailscale · 100.x.x.x** address. Pick it, then on the phone (while it's still at home) open that setup link,
tap **Open Reach** and choose Allow on the Mac. That makes a second home‑screen copy that uses the Tailscale address. It works
on any Wi‑Fi or mobile data as long as Tailscale is on in the phone and the Mac is awake. No certificate step this time:
the phone already trusts Reach's certificate, which covers the Tailscale address too.
The Mac itself can't open its own Tailscale address (a Tailscale limitation on macOS), so test it from the phone.

If the network changes (Tailscale connects, Wi‑Fi switches), Reach restarts its server and retries until the ports are free.

## Using it
- **Landscape:** the Mac screen fills one side and the controls sit on the other. The ⇄ button in the top bar swaps sides; the choice is also in More › Settings › Landscape.
- **Hide the browser's bars (the window-with-arrow button):** takes away the browser's address bar and the phone's status bar but keeps every Reach control, for more room. Tap it again, or use Android's back gesture, to bring them back. iPhone browsers can't do this for a page: add Reach to the Home Screen and open it from there, where it has no browser bars at all (the button hides itself there).
- **Picture quality (More › Settings):** Auto, the default, follows the network: on slow Wi-Fi the picture gets softer instead of stuttering, and sharper again when the network recovers. Low always uses less data; Normal stays the same whatever the network; Sharp is for good Wi-Fi. The same setting is under Fit / Zoom / Stretch on a TV.
- **Full screen (⛶):** hides Reach's controls and the browser's bars so only the Mac's screen shows; the screen stays awake. The buttons fade after 3 s and come back on any touch (touches still reach the Mac). In landscape, the fill button removes black bars by cropping the edges. Leave with the button or Android's back gesture. On iPhone, use the home-screen copy to hide Safari's bars.
- **Phone as the Mac's microphone (🎤 in the top bar):** for calls on the Mac while you're away from it. Your voice
  goes from the phone to **Reach Microphone**, a microphone Reach adds to the Mac. Set it up once: in Reach's menu,
  next to *Use the phone as this Mac's microphone*, click **Install…**. macOS asks for your password and the Mac's
  sound stops for a second while it adds the microphone. Then tap 🎤 on the phone (it turns red while on). With
  *Use the phone's microphone as this Mac's* ticked (the default), the Mac switches to it while it's on and back to
  your usual microphone after, so calls pick it up on their own; untick it to choose **Reach Microphone** in each call
  app instead. Use headphones if the phone also plays the Mac's sound, so the other person doesn't hear themselves.
  The delay is about a tenth of a second. Remove it any time from the same place in the menu.
- **Remote (the remote button in the top bar):** for watching on the Mac itself. Reach stops sending the Mac's screen and
  sound, and the screen area becomes a remote: play/pause, back/forward (← →), previous/next, volume, mute, Esc,
  full screen (⌃⌘F) and Space. The trackpad and keys still work. Use it for the Apple TV app, Netflix/Disney+ in
  Safari and other protected video: macOS blacks that video out while anything captures the screen, Reach included.
  Tap the button again to see the screen. The phone remembers the choice.
- **Three- and four-finger gestures:** on the trackpad, and on the screen in either touch mode, three or four fingers
  do what they do on the Mac's own trackpad, as set in System Settings › Trackpad: swipe up for Mission Control,
  down for the app's windows (if that's on), pinch four fingers together for Apps (Launchpad) and spread them apart
  for the desktop. Three fingers left or right go back and forward or switch desktops, as on the Mac; change it in
  Settings › Trackpad. Four fingers always switch desktops. Back and forward use ⌘[ and ⌘] in Safari, Finder and
  Apple's other apps, and the mouse back and forward buttons elsewhere (Chrome, Brave, Firefox, Edge, VS Code…).
  On an iPad, four and five fingers belong to iPadOS, so use three.
  Some Android phones (Xiaomi, Redmi and POCO among them) keep three-finger touches for their own screenshot
  gestures, so Reach never sees them: a "3 fingers" label that flashes and goes, or none at all, means the phone took
  the touch. Turn off the phone's three-finger gestures (on Xiaomi: Settings › Additional settings › Gesture
  shortcuts), or use four fingers, which do the same things.
- **Key row:** swipe it sideways to scroll; a key only fires if your finger didn't move. Hold a key to keep it down or to repeat it.
- **Screenshot (More → Windows, or a key you add to the key row):** Reach takes a picture of the screen you're
  viewing and sends it to the phone. Save, share or copy it there, or copy it on the Mac or save it to the Mac's
  screenshot folder (the Desktop unless you picked another in the Screenshot app). For a drag-to-pick area, add
  the "Screenshot area" shortcut (⇧⌘4).
- **Your own shortcuts:** tap **+** at the end of the key row. Pick modifiers and a key, give it a name, try it on the Mac, then add it. Quick-add chips cover common ones (Find, New tab, Spotlight, Screenshot area…).
  Choose **Every app**, or **Only <app>** for the app in front on the Mac (⌘J and ⌘P for VS Code, say): those keys
  show in the key row, with a coloured underline, only while that app is in front. The list groups them by app.
- **Type:** **Send** types the text on the Mac and presses Return, so a chat message goes out in one tap (with the box empty, it just presses Return); **Type** only types it, for a document or a search box. The phone keyboard's Return key works like Send. Line breaks inside the text go in as Shift-Return, so they stay new lines in chat apps. A History entry goes back into the box, to send again or change first; × clears the box. The 🎤 button keeps dictating until you tap it again, so it doesn't stop on pauses the way the phone keyboard's mic can. Android asks for microphone access the first time.
- **Sheets:** drag the handle down to close (sideways in landscape), or tap outside.
- Reach waits 150 ms before pressing Return after typing, so terminals don't take the text as a paste and add a stray `\`.

## Shortcuts / automation
With a phone's token (More › Settings › Shortcuts), any HTTPS client can call
`https://<mac>:8781/api/action?a=lock|sleep|displaysleep|wake|unlock|status` with header
`Authorization: Bearer <token>`. Files can be POSTed to `/api/upload?name=<file>` (saved to ~/Downloads/Reach).

## Files
- `Sources/Reach` — the Mac app: HTTPS + WebSocket server, screen streaming (H.264, JPEG fallback), input,
  clipboard, apps/menus/windows, lock/unlock, virtual display.
- `web/` — the phone and TV app (the page Reach serves).
- `android-tv/` — Reach TV, the Android TV app: a full-screen view of that page that trusts only your Mac.
- `Icon/render-icon.swift` draws the icons (a Mac and a phone; a touch on the phone ripples across the Mac's screen).
- `scripts/` — release tools; `.github/workflows/release.yml` builds a release on GitHub when started by hand.
- Settings and pairings: `~/Library/Application Support/Reach`.

## Contributing
See [CONTRIBUTING.md](CONTRIBUTING.md) for building, testing and sending pull requests. Report security problems
privately as [SECURITY.md](SECURITY.md) describes, not as issues. Everyone taking part follows the
[code of conduct](CODE_OF_CONDUCT.md).

## License
Copyright © 2026 clintOnSky and contributors.

Reach is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License,
version 3 or (at your option) any later version. It comes with no warranty. See [LICENSE](LICENSE). An app built on
Reach that's shared with others must also be released, with its source, under the GPL.
