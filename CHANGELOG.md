# Changelog

What changed in each Reach release. The newest is at the top.
Add a section for the new version before releasing: `scripts/release.sh` publishes that section as the
release notes, and stops if it is missing.

## 1.7.8 · 2026-12-19

- Reach keeps a log at ~/Library/Logs/Reach.log (open it in Console), including each gesture's action, so problems can be traced. It records what the app does, never what you type, copy or your passwords.

## 1.7.7 · 2026-12-19

- Mission Control, App Exposé and Show Desktop now open through macOS's own Mission Control app, so the gestures (and the Mission Control key) work even where the keyboard shortcuts don't.
- Switching desktops presses Control the way a keyboard does (down, arrow, up), which macOS's desktop shortcuts need.
- The first fingers of a three- or four-finger swipe no longer scroll the Mac before the rest land.
- A two-finger touch that moved is never taken as a two-finger tap (right-click).

## 1.7.6 · 2026-12-19

- Three- and four-finger gestures are much easier to trigger: each finger counts from where it landed, so a finger slipping off the glass partway, fingers landing one after another, or a thumb that travels further than the fingers in a pinch no longer spoils the gesture. Shorter swipes and pinches count.
- A small label at the top shows how many fingers the phone sees, then what the gesture did ("Mission Control", "Desktop →", "Apps"…), or "Off on the Mac" when that gesture is turned off in the Mac's trackpad settings.

## 1.7.5 · 2026-12-19

- Three- and four-finger gestures follow the Mac's own trackpad settings, on the trackpad and now also on the screen in either touch mode: swipe up for Mission Control, down for the app's windows (if that's on), sideways to switch desktops, pinch four fingers together for Apps (Launchpad) and spread them apart for the desktop.
- Three fingers left or right can go back and forward instead (Settings › Trackpad), as with "Swipe between pages" on a Mac; four fingers then switch desktops. Back and forward use ⌘[ / ⌘] in Safari, Finder and Apple's other apps, and the mouse back and forward buttons in other apps, so a text editor never gets an indent instead.

## 1.7.4 · 2026-12-19

- The Type box has two buttons instead of a "Press Return" checkbox: **Send** types the text and presses Return, so a message goes out in one tap; **Type** only types it, for a document or a search box. With the box empty, Send just presses Return. The phone keyboard's Return key works like Send.
- Tapping an entry in History puts it back in the Type box, to Send or Type again (or change first), instead of typing it straight away.

## 1.7.3 · 2026-12-19

- Pasting several lines into the Type box sent each line as its own message in chat apps (Claude, Slack, WhatsApp…), because every line break pressed Return. Line breaks now go in as Shift-Return, a new line in chat apps and a plain new line elsewhere, and a line break at the end of pasted text is dropped. "Press Return after sending" still sends it.
- Making the extra display the Mac's main display (or moving displays around in System Settings) left the pointer lost: it disappeared, stopped short of the edges, or showed on two screens. Reach now follows the new arrangement.
- TV: the phone's layout no longer flashes up for a moment when the app opens.
- TV: leaving remote mode goes straight back to the extra display, without the main display or an old picture flashing up first. The button is now called *Exit Remote*.
- Changing picture quality keeps the current picture up until the new one is ready, instead of blanking or jumping in between.
- TV: holding left or right in the apps row walks along it smoothly, one app at a time, and keeps the chosen app in view.
- Reach's menu says "device" instead of "phone" wherever a TV works too: *Add a device*, *Let devices control this Mac*, *Play Mac sound on the device*, *Paired devices* (with a TV icon for TVs), and the Allow prompt on the Mac. The microphone and file settings still say phone, since only a phone does those.
- *Open Reach when this Mac starts (at login)* is now first among the menu's settings (it was "Start Reach when I log in", lower down). Off unless you turn it on. If macOS wants it approved, the menu says so, with a button to the Login Items settings.
- Less lag on a busy network: the picture now drops frames once it's about 0.4 s behind the Mac (it used to let up to 2 s pile up), and Auto turns the data rate down sooner.

## 1.7.2 · 2026-12-19

- Normal picture quality is back, next to Auto: Auto, Low, Normal and Sharp, on the phone and the TV. Normal is the steady quality from before 1.7.1; Auto still follows the network and stays the default.
- The choice buttons in the phone's More sheet (picture quality, display size) have room on both sides of their labels, and move under their title when the screen is too narrow for them.

## 1.7.1 · 2026-12-19

- Picture quality on the TV: Auto, Low or Sharp, under Fit / Zoom / Stretch in the bar. It was only on the phone.
- Auto quality now follows the network, on phones and TVs: when the Wi-Fi slows down the picture gets softer instead of stuttering or lagging, and it sharpens again once the network recovers. Each new connection starts fresh. The phone's "Normal" setting is now called Auto.
- A home-screen app left open while Reach on the Mac is updated now reloads by itself, so it never keeps running an old version. (Apps opened before this update need closing once in the app switcher.)
- Reach's menu and messages say "phone or TV" where TVs work too: *Add a phone or TV*, *Let phones and TVs control this Mac*, *Paired phones and TVs*, and so on. The extra display is now called "Extra display" (on the Mac: "Reach Display").

## 1.7.0 · 2026-12-19

TV mode's controls, redone. Nothing to reinstall on the TV: it picks this up from the Mac.
- OK on the remote brings up a bar along the bottom, over the picture, instead of a panel covering the whole screen. It hides itself after a few seconds.
- Pointer: the remote's arrows move the Mac's pointer, faster the longer you hold them. OK clicks, holding OK right-clicks.
- Apps: open the Mac's apps from the TV. Hold OK on one to pin it to the front.
- Picture: Fit, Zoom to fill, or the new Stretch to fill, which covers the black bars by widening the picture slightly. The TV remembers the choice.
- Remote mode works on the TV now. It was showing the phone's layout; now the bar stays up as a remote while the Mac plays protected video like Netflix. An extra display is put away while it's on, and comes back after.
- Sleep timer: the Mac goes to sleep after 15 minutes to 1½ hours. The Mac keeps the time, so it still sleeps if the TV turns itself off first.
- The TV remembers when it was an extra display, and becomes one again when it reconnects, instead of going back to mirroring.

## 1.6.0 · 2026-12-18

- Reach TV, an app for Android TV and Google TV (ReachTV.apk, below). It shows your Mac on the TV with no browser and no certificate to install, which most TVs can't do anyway. It finds the Macs running Reach on your Wi-Fi, works over Tailscale when you type the Mac's Tailscale address, and opens straight to your Mac after the first time. The remote's play/pause and skip buttons go to the Mac. Install it with the Downloader app: see "Android TV as a monitor" in the README.
- The phone page can be opened through the Reach TV app (it carries the connection to the Mac securely itself).

## 1.5.4 · 2026-12-18

- Dictation on iPhone: 1.5.3 could stay on "Starting…" for good, because the iPhone doesn't always say when it starts listening. Reach now shows "Listening…" after a moment anyway.
- If the phone's recognizer doesn't respond at all, Reach suggests the keyboard's mic after 10 seconds.

## 1.5.3 · 2026-12-18

- Dictation keeps everything you say. The phone's speech recognizer stops by itself every so often (after a pause, or about a minute) and Reach restarts it; the words it hadn't finished with were thrown away, so parts of what you said went missing. They're kept now, and words the phone repeats are added only once.
- Dictation no longer cuts off your first words: after you tap the mic it says "Starting…" until the phone is really listening, then "Listening…" (with a tap you can feel).
- If dictation can't run on a phone (no internet for the recognizer, or it keeps stopping at once), it says so instead of silently restarting.

## 1.5.2 · 2026-12-18

- Notarized by Apple: Reach is now signed with a Developer ID certificate and checked by Apple, so it opens on any Mac without "can't be verified" or Open Anyway. This should also fix Reach hanging at launch on some Macs (0 MB in Activity Monitor, "in use" when you try to bin it).
- After updating, macOS asks once more for Screen Recording and Accessibility, because the signature changed. If Reach is already listed there but doesn't work, turn it off and on again.

## 1.5.1 · 2026-12-18

- Runs on Intel Macs too: Reach was built for Apple silicon only, so on an Intel Mac it wouldn't open.
- Opening Reach shows its window: the first time, and whenever it's opened again from Applications, Launchpad or Spotlight while it's running. Before, Reach lived only in the menu bar, so it seemed not to open, and on a MacBook with a full menu bar its icon could be hidden behind the notch with no way to reach it.
- README: how to install on a Mac, including the "Open Anyway" step.

## 1.5.0 · 2026-12-18

- TV mode: use an Android TV (or a spare tablet) as a monitor for the Mac. Only the Mac's screen shows. OK on the remote opens big buttons for play/pause, back/forward, previous/next, volume, Space, Esc, full screen, which display to show, an extra display to extend onto, and the Mac's sound on the TV. The remote's own media keys go to the Mac. TVs turn it on by themselves; anything else can in More › Settings › TV.

## 1.4.5 · 2026-12-18

- The pointer now moves across displays, like a mouse: swipe past an edge where another display sits (as arranged in System Settings › Displays) and the pointer carries on, and the phone switches to show that display. Edges with nothing beside them still stop the pointer.
- Smoother trackpad: the pointer no longer jumps back mid-swipe. Reach used to ask macOS where the pointer was before each move, and macOS sometimes answered with where it had been a moment earlier.
- The cursor drawn on the phone no longer snaps back and forth while you swipe.

## 1.4.4 · 2026-12-18

### Fixed
- **Turning off "Play Mac sound on the phone" stops the sound right away.** The Mac now checks the setting before
  sending every bit of sound. Before, the phone could keep playing the Mac's sound after it was unticked.
- The screen picture restarts cleanly when several changes come at once (connecting, a quality or display change,
  the sound switch). Before, an older restart could finish last and bring back its settings, or leave a second
  screen capture running in the background.

## 1.4.3 · 2026-12-18

### Changed
- **Reach is open source**, under the GPL-3.0. The repository now has contributing and security guides, issue and
  pull request templates, and a check that runs on every pull request.
- The app no longer contains the folder it was built in.

## 1.4.2 · 2026-12-18

### Fixed
- **Back closes the sheet.** The phone's back button or edge swipe closes an open sheet instead of leaving Reach for
  the previous web page. A sheet opened from another (More, then Settings) goes back to the one it came from.

## 1.4.1 · 2026-12-18

### Changed
- **The phone can't be the Mac's microphone while control is off.** A voice can give the Mac commands (Voice
  Control, Siri), so with *Let phones control this Mac* turned off, the phone's microphone button now says why and
  stays off. Turning control off while the microphone is on stops it.

## 1.4.0 · 2026-12-18

### New
- **Install app (More › Share).** Puts Reach on the phone's home screen so it opens straight from its icon, full
  screen, without going through the browser. On Android it brings up the browser's own install prompt (and offers it
  once on its own); on iPhone it shows the steps. It also covers what to do when no icon appears: phones like
  Xiaomi block browsers from adding icons until you allow it, and iPhone may put the icon in the App Library.

## 1.3.1 · 2026-12-18

### Fixed
- **The dictation button in Type was gone.** The new top-bar microphone button shared its internal name, so the
  dictation button never switched on, and tapping the top-bar one could start dictation too. Each one now does only
  its own job: the one in Type turns speech into text, the one in the top bar lets the Mac hear you.

## 1.3.0 · 2026-12-18

### New
- **The phone as the Mac's microphone.** Tap the new microphone button in the top bar and the Mac hears your voice
  through the phone, for calls on the Mac while you're away from it. It comes in as **Reach Microphone**, a microphone
  Reach adds to the Mac: set it up once from Reach's menu (*Install…*, which asks for your password). While it's on,
  the Mac uses it as its microphone and switches back afterwards; you can turn that off and pick it in each call app.
- **Hide only the browser's bars.** A new top-bar button takes away the browser's address bar and the status bar
  but keeps all of Reach's controls, for more room. The existing full screen still hides everything. On iPhone,
  where browsers can't do this, it explains how to open Reach from the Home Screen instead, which has no bars.

## 1.2.1 · 2026-12-18

### Fixed
- **Landscape: the top bar and key row came back hidden.** They folded away whenever the Type box was selected on a
  short screen, even with the keyboard closed (closing it with Back leaves the box selected). Reach now watches for
  the keyboard itself. The top bar always stays; the key row and tabs fold away only while the keyboard is up.

## 1.2.0 · 2026-12-18

### New
- **Shortcuts for one app.** When you make a shortcut, choose Every app or Only the app in front on the Mac (⌘J and
  ⌘P for VS Code, say). The key row shows each app's own shortcuts only while that app is in front, marked with a
  coloured underline, and the shortcut list groups them by app.

### Changed
- **Typing in landscape:** with the keyboard up, the top bar, key row and tabs fold away smoothly so the Type box gets
  the room, and slide back when the keyboard closes. Send stays pinned on screen.

## 1.1.3 · 2026-12-18

### Fixed
- **Typing in landscape keeps the tabs and the Send button on screen.** With the phone keyboard up, the Trackpad /
  Keys / Type / More row was hidden and Send was pushed past the edge. The row now stays (as compact icons), Send is
  pinned to the right edge, "Press Return" shortens to "Return", and if the chips still don't fit they scroll sideways.

## 1.1.2 · 2026-12-18

### Fixed
- **Turning off "Play Mac sound on the phone" works right away.** It used to wait for the phone to reconnect, so the
  sound kept playing. Now the phone goes quiet (and the Mac plays its own sound again) as soon as you switch it off,
  and the sound comes back when you switch it on.

## 1.1.1 · 2026-12-18

### Fixed
- **Screenshot works from the phone.** It used to press the Mac's drag-to-pick screenshot shortcut, which waited for a
  drag on the Mac and left the picture on the Mac's clipboard. Reach now takes the screenshot itself and sends it to
  the phone, where you can save, share or copy it, or copy it on the Mac or save it to the Mac's screenshot folder.

## 1.1.0 · 2026-12-18

### New
- **Remote.** A button in the top bar turns Reach into a remote for watching on the Mac: the Mac's screen and sound
  aren't sent, so the Apple TV app and other protected video keep playing instead of going black. The screen area
  shows play/pause, back/forward, previous/next, volume, mute, Esc, full screen and Space; the trackpad and keys
  still work. Tap it again to see the screen.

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
