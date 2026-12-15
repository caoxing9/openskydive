# Contributing

Thanks for helping. OpenSkydive is a single Swift package with no dependencies.

Its source lives in [Aries](https://github.com/caoxing9/aries) (`openskydive/`), which ships it inside the Aries app, and is copied here after every change. Pull requests and issues here are welcome all the same: an accepted pull request is applied there, with you as its author, and comes back here with the next copy.

## Build and run

```sh
swift build                  # debug build
make install                 # MCP server → ~/.local/bin/openskydive
make install-app             # the app → ~/Applications/OpenSkydive.app
openskydive doctor           # permissions and what it can see
openskydive probe gemini "hi"  # one round with a live model
```

`make app` signs with your Developer ID or Apple Development certificate when you have one, so macOS keeps the permissions across rebuilds; without one it signs ad hoc and asks again after each build. The app writes a log to `~/Library/Logs/OpenSkydive.log`.

## Where things are

| File | What |
| --- | --- |
| `Tools.swift` | MCP tools, targets, `act`, settling |
| `AXTree.swift` | Accessibility reading and the outline |
| `Input.swift` | Mouse and keyboard (CGEvent), the pointer glide |
| `Screen.swift` | ScreenCaptureKit, coordinates |
| `Launcher.swift` / `Arrange.swift` | Opening apps; laying things out in shapes |
| `LiveSession.swift`, `GeminiLive.swift`, `OpenAIRealtime.swift`, `LocalModel.swift` | Live voice sessions |
| `Realtime.swift` | The live model's instructions |
| `HUD.swift`, `Onboarding.swift`, `AppController.swift` | The app's UI |

## Pull requests

- Keep changes focused, and say in the description how you checked them (the MCP smoke test in CI, `probe`, or what you tried by hand).
- UI changes: attach before/after images; `openskydive setup-preview <dir> en` renders the setup guide.
- Comments explain why, not what.

## Good first issues

- Pause automatically when the person moves the mouse or types
- More shapes for `arrange`; window layouts
- App-specific tips for apps whose content isn't in the Accessibility tree
- Translations of the interface strings (`L("English", "中文")`)
