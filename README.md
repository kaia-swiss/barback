# Barback

Hide menu bar icons behind a dot on macOS 26 and 27, using the system's own "Allow in the Menu Bar" switch. Free, one Swift file, MIT.

Hidden: only the dot and the icons right of it stay.

![Menu bar with icons hidden behind the filled dot](docs/hidden.png)

Shown: click the dot and the hidden icons come back (outlined dot).

![Menu bar with all icons shown and the outlined dot](docs/shown.png)

## Why it exists

The classic way to hide menu bar icons (Ice, Hidden Bar and similar apps) is a very wide divider item that pushes the icons off the screen.

On macOS 27, in our tests on a screen without a notch, macOS drops status items wider than about half the screen. The trick no longer hides anything there.

Barback does something else. It flips the switch in System Settings › Menu Bar › "Allow in the Menu Bar" for each app you want hidden.

## Highlights

- About 400 lines of Swift in one file.
- No Screen Recording permission.
- No click interception.
- Icons keep their positions.
- Quitting restores everything.

## Install

1. Download `Barback.zip` from GitHub Releases. It is signed and notarized.
2. Move `Barback.app` to Applications and open it.

On the first run, two things happen:

- **An Open dialog** with `group.com.apple.controlcenter.plist` preselected. Click Open. This is a one-time grant to that single file, saved as a security-scoped bookmark.
- **The Accessibility prompt.** Allow it so Barback can read icon positions. Without it, Barback hides the same set as last time.

A new dot may first appear left of all your icons. Nothing is hidden until you drag icons to the left of it.

## Use

- Cmd-drag icons left of the dot to hide them. Drag them right of it to keep them visible.
- Click the dot to show the hidden icons. They hide again after 10 s, but not while the pointer is on the menu bar or a menu is open (Barback checks again every 2 s).
- Right-click or Ctrl-click the dot for the menu: Open at Login, Quit. Quitting shows all icons.
- A filled dot means icons are hidden. An outlined dot means they are shown.
- `pkill -USR1 -x Barback` toggles hide and show. Use it from scripts, Raycast or hotkey tools.

To change which icons are hidden, click the dot to show everything, move the icons, then let Barback hide again. Positions are read at the moment of hiding.

## How it works

- macOS keeps the "Allow in the Menu Bar" list as the `trackedApplications` value in the `group.com.apple.controlcenter` preferences. It is a binary plist of alternating key and value entries, with an `isAllowed` flag per app.
- Barback writes that value through cfprefsd, using the private functions `_CFPreferencesCopyValueWithContainer`, `_CFPreferencesSetValueWithContainer` and `_CFPreferencesSynchronizeWithContainer`, resolved with `dlsym`.
- MenuBarAgent applies the change within about a second.
- Icon positions come from Accessibility (`AXExtrasMenuBar`). Barback compares each icon's distance from the screen's right edge with the dot's.
- Helper apps are mapped to their parent app, so an icon that belongs to a helper inside an app bundle counts for that app.

## Limits

- **Private API.** Barback uses private API and an undocumented list format. A macOS update can break hiding. Icons then simply stay visible, and Quit restores them.
- **No Mac App Store.** Private API rules it out.
- **Some icons can't be hidden.** System icons that aren't in that list: Spotlight/Search, Control Center items, the Game Mode rocket, the clock.
- **It works per app.** An app with several icons hides all of them.
- **The list fills over time.** An app appears in it only after it has shown an icon at least once.
- **Tested on macOS 27.2 only.** macOS 26 has the same setting but is untested. Reports are welcome.

## Safety and restore

- Barback remembers what it switched off. It switches those apps back on when you quit, on SIGTERM, and at the next launch after a crash.
- Apps you switched off yourself in System Settings stay off.
- If Barback is deleted while icons are hidden: open System Settings › Menu Bar and switch them on.

## Build from source

You need Xcode's command line tools (`swiftc`).

```sh
./build.sh
```

This builds, signs, installs to `~/Applications` and starts Barback.

- It picks the signing identity automatically: `BARBACK_SIGN_ID` if set, else a Developer ID Application certificate, else Apple Development, else ad hoc.
- A stable certificate keeps the file grant and the Accessibility grant valid across rebuilds. With ad hoc signing, macOS asks again after every rebuild.
- The app icon needs full Xcode 26 or later (`actool`). Without it, the build skips the icon.

For maintainers, `./build.sh release` makes a signed, notarized `Barback.zip`. It needs a Developer ID Application certificate and `BARBACK_NOTARY_PROFILE`, the name of a keychain profile created with `xcrun notarytool store-credentials`.

## Troubleshooting

Read Barback's saved settings (keys `chosen`, `hiddenByBarback`, `listBookmark`):

```sh
defaults read swiss.kaia.barback
```

Read its log:

```sh
/usr/bin/log show --last 10m --predicate 'subsystem == "swiss.kaia.barback"'
```

If icons stay hidden after Barback is gone, see Safety and restore above.

## Contributing

Issues and pull requests are welcome. Ideas: a keyboard shortcut, hiding system icons.

## License

MIT. See [LICENSE](LICENSE).
