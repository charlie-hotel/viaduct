# Viaduct

Viaduct is a native macOS app for configuring keyboards that run VIA, Vial or ZMK Studio firmware. I think it looks pretty nice:

![Viaduct](images/viaduct.png)

## Rationale

Why Mac only? This came about because Vial didn't have an Apple Silicon build and we're rapidly approaching the point that Intel code will no longer run on macOS. I opened a PR with them to add a new arch target, but it was ignored. So that's a dead end, which meant I started looking at this in the "JFDI" mindset. Once that started, I was able to think about things as I wanted them. Put frankly, I don't like cross platform UI stuff on my system, and I don't like being forced to run a Chromium web browser. These are my north stars when approaching stuff like this, and therefore this is unapologetically a macOS application. I will not expand platform support nor take PRs adding additional OS platforms. If you want that, I suggest you fork, or somehow convince the Vial maintainers to start paying attention to their repository again.

I ended up bundling ZMK and VIA support because these are the keyboards that I have. I am open to taking PRs for other kinds of firmware with dynamic remapping but I'm not aware of any. Surprise me though!

I am mildly unsure about breaking from VIA/VIAL UI paradigms and doing keymapping from the sidebar, but I was more trying to follow the macOS HIG. So, we'll see how that goes longterm.

I'll be adding Sparkle support to this in v1.2, so please check back - after that's done you'll get automatic updates.

## Supported keyboards

| Firmware | Connection            |
| -------- | --------------------- |
| VIA      | USB, Bluetooth        |
| Vial     | USB                   |
| ZMK      | USB serial, Bluetooth |

For VIA and Vial keyboards, Viaduct can edit everything you could edit in the official UIs. Sections only appear when the keyboard's firmware supports it.

For ZMK Studio keyboards, Viaduct edits the keymap. You'll need to unlock a ZMK keyboard before you can use it with the appropriate keybind, so make sure you have that mapped and know where it is. God knows I didn't.

If you add a VIA json for a keyboard that supports VIA but isn't in the official tree, it's saved permanently.

## Requirements

- macOS 27.0 or later
- Xcode 27.3 to build
- No System Preferences privacy crap in order to run, Viaduct's CI builds are signed. You may need to provide Input Monitoring permissions if you want to use remapping over Bluetooth.

## Building

Open `Viaduct.xcodeproj` in Xcode and run the `Viaduct` scheme.

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen).

The package can also be built and tested from the command line:

```sh
swift build
swift test
```

## License

Viaduct is licensed under the GNU General Public License v3.0. See `LICENSE`.

## AI Disclosure

Yes, I sat in the cuck chair. However, I have gone to great manual pains to make sure you're not exposed to any vomitous LLM output text and that the UI of this application isn't covered in wacky gradients and pointless greeblies, and that it's performant and most importantly, functional.
