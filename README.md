# FanFlip

Flip through your open Mac windows in a 3D stack with live previews, in the spirit of Windows 7's Flip 3D.

![FanFlip showing a tilted stack of sample windows](docs/screenshot.png)

## Using it

Hold <kbd>⌥ Option</kbd> and press <kbd>Tab</kbd>. Let go of Option to switch to the window at the front.

| While holding Option | |
|---|---|
| <kbd>Tab</kbd> / <kbd>⇧ Shift</kbd> <kbd>Tab</kbd> | Next / previous window. Hold Tab to keep flipping |
| Arrow keys or scroll | Move through the stack |
| Click a window | Switch to it |
| <kbd>W</kbd> | Close the front window |
| <kbd>Q</kbd> | Quit its app (for Finder, close its windows in the stack) |
| <kbd>Esc</kbd> | Cancel |

A quick tap of ⌥ Tab switches to the previous window without showing the stack. W and Q ask the app to close normally, so it can still prompt you to save.

FanFlip lives in the menu bar. From there you can change the shortcut to ⌃ Tab, open it at login, or try it with sample windows before granting any permissions.

## Installing

You need macOS 14 or later. So far FanFlip has only been tested on macOS 27 with Apple silicon.

1. Download the zip from the [latest release](https://github.com/CastinCrowns77/FanFlip/releases/latest) and open it.
2. Move FanFlip to your Applications folder, then open it from there.
3. macOS blocks it the first time, because it isn't notarized by Apple. Go to **System Settings → Privacy & Security** and click **Open Anyway**.

### Building it yourself

With Xcode 15.3 or later:

```bash
./build.sh --install
```

This builds FanFlip and puts it in `/Applications`, replacing any copy already there. Leave out `--install` to get `build/FanFlip.app` instead, or set `UNIVERSAL=1` to include Intel Macs.

## Permissions

FanFlip asks for these when it opens:

- **Screen Recording** (required) shows what's in each window. Capture runs only while the stack is open or about to open.
- **Accessibility** (recommended) brings the exact window you pick to the front, and closes windows with W. Without it, FanFlip can only switch to the app.

FanFlip has no network code. Previews stay in memory and are never saved.

If a permission looks on but FanFlip still asks for it, remove FanFlip from that list with the minus button, then turn it on again. This happens after rebuilding, because an unsigned build looks like a new app to macOS. To avoid it, sign with your own code signing certificate by putting its name in a file called `.signing`:

```bash
echo 'SIGN_ID="My Certificate"' > .signing
```

## Limits

- Minimized windows and windows on other Spaces are left out on purpose.
- The front eight windows update live. The rest show a still image.

## Working on it

The look of the stack (angle, spacing, speed) is in `Style` at the top of `Sources/FanFlip/StackScene.swift`.

```bash
FanFlip=build/FanFlip.app/Contents/MacOS/FanFlip
mkdir -p /tmp/frames && $FanFlip --snapshot /tmp/frames   # render sample frames and run the stack checks
$FanFlip --demo                                           # sample windows, no permissions needed
```

`swift make-icon.swift AppIcon.iconset && iconutil -c icns AppIcon.iconset` redraws the icon.

## License

[MIT](LICENSE)
