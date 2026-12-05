# macOS Ghostty Application

- Use `swiftlint` for formatting and linting Swift code.
- If code outside of `macos/` directory is modified, use
  `zig build -Demit-macos-app=false` before building the macOS app to update
  the underlying Ghostty library.
- Use `macos/build.nu` to build the macOS app, do not use `zig build`
  (except to build the underlying library as mentioned above).
  - Build: `macos/build.nu [--scheme Ghostty] [--configuration Debug] [--action build]`
  - Output: `macos/build/<configuration>/PaneJet.app` (e.g. `macos/build/Debug/PaneJet.app`)
- Run unit tests directly with `macos/build.nu --action test`

## Local UI tests

Run `macos/install-ui-test` from the checkout root to install
`~/.local/bin/panejet-ui-test`. Run the installer again after changes to
`macos/ui-test.c`. From any PaneJet checkout, run a single test with

```sh
panejet-ui-test -only-testing:GhosttyUITests/GhosttyTitleUITests/testTitle
```

The command defaults to the Ghostty scheme in the current checkout, runs
`GhosttyUITests`, and forwards Xcode options such as `-derivedDataPath` and
`-resultBundlePath`. Use `panejet-ui-test test-without-building -xctestrun PATH`
with an existing test build. Use `panejet-ui-test --current-input-source` to
read the selected source in the active graphical login session.

Before launching Xcode, the command confirms that Apple ABC is selected. It
restores the source that was active at launch after the tests finish or after
Xcode exits in response to HUP, INT, QUIT, or TERM. A second invocation in the
same login fails while a test holds the input-source lock. Restoration errors
appear on stderr, and the Xcode exit status is preserved. If the wrapper is
killed with SIGKILL or the session ends before cleanup, restore the source
manually in the input menu.

## AppleScript

- The AppleScript scripting definition is in `macos/Ghostty.sdef`.
- Guard AppleScript entry points and object accessors with the
  `macos-applescript` configuration (use `NSApp.isAppleScriptEnabled`
  and `NSApp.validateScript(command:)` where applicable).
- In `macos/Ghostty.sdef`, keep top-level definitions in this order:
  1. Classes
  2. Records
  3. Enums
  4. Commands
- Test AppleScript support:
  (1) Build with `macos/build.nu`
  (2) Launch and activate the app via osascript using the absolute path
      to the built app bundle:
      `osascript -e 'tell application "<absolute path to build/Debug/PaneJet.app>" to activate'`
  (3) Wait a few seconds for the app to fully launch and open a terminal.
  (4) Run test scripts with `osascript`, always targeting the app by
      its absolute path (not by name) to avoid calling the wrong
      application.
  (5) When done, quit via:
      `osascript -e 'tell application "<absolute path to build/Debug/PaneJet.app>" to quit'`
