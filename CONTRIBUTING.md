# Contributing to Reach

Thanks for helping. Bug reports, ideas and pull requests are all welcome.

## Before you start

- **Bugs and ideas:** open an issue with the templates. For a bug, the Reach version, the Mac, and the phone and
  browser make it much quicker to find.
- **Bigger changes:** open an issue first and say what you have in mind, so we can agree on the approach before you
  spend time on it. Small fixes can go straight to a pull request.
- **Security problems:** don't open an issue. See [SECURITY.md](SECURITY.md).

## Building

You need a Mac with macOS 14 or later and Xcode (or the Xcode command line tools).

- `swift build` then `.build/debug/Reach` runs a development copy. It serves the phone app straight from `web/`,
  so a change to the phone side only needs a reload on the phone. Run it with
  `-httpsPort 9781 -setupPort 9780` to keep it apart from an installed Reach on 8781/8780.
- `./build.sh` builds the full app, including the "Reach Microphone" audio driver, and installs it to
  `/Applications/Reach.app`. Unless you have a Developer ID certificate, it signs with a "Reach Signing" certificate
  it makes in your login keychain the first time, and skips notarizing. That certificate is yours, not the project's. macOS ties Screen Recording and Accessibility permission to it, so keep
  it if you want rebuilds to keep those permissions.

- `android-tv/build.sh` builds the Reach TV app (`dist/ReachTV.apk`), the Android TV app that shows the phone page
  without a browser. It needs the Android SDK (build-tools 35 and platform android-35) and a JDK 17, but no Gradle or
  Android Studio. The first build makes a signing key for you in `~/Documents/Signing Certificates`; Android only
  updates an app over one signed with the same key, so to try your build on a TV that has the released app, uninstall that first.
  The app is plain Java with no libraries: keep it that way.

The phone side is plain HTML, CSS and JavaScript modules in `web/`, with no build step and no dependencies. Please
keep it that way. The Mac side is Swift with no package dependencies.

## Testing

There are no automated tests yet. CI checks that the app and the driver build and that the JavaScript parses. Please
try your change on at least one real phone, and say which in the pull request. If you can, try both an iPhone and an
Android phone: they differ in fullscreen, the keyboard, audio and installing to the home screen.

For browser-driven tests, `REACH_TEST_CODE=<6 digits>` fixes the pairing code and `REACH_TEST_APPROVE=allow` approves
new phones without the dialog, and `REACH_SUPPORT_DIR=<folder>` keeps the copy's paired phones and certificates in
that folder instead of the real ones. Use them only on a development copy. A test that drives the phone app can type, click
and press keys on the Mac running Reach, so don't point one at a Mac you're working on.

## Pull requests

- Keep each pull request to one change, and explain it the way someone using Reach would notice it.
- Follow the style of the code around you. Text people read in the app should be short and plain, without jargon.
- Anything that acts on the Mac (input, audio, files, power) has to stay behind pairing and the
  "Let phones control this Mac" setting.
- Don't change `VERSION`, `android-tv/VERSION` or `CHANGELOG.md`. The maintainer does that when releasing.

## License

Reach is licensed under the [GNU General Public License v3.0](LICENSE). By sending a pull request, you agree that your
contribution is licensed the same way.
