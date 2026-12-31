# AGENTS.md

Rules for AI agents and contributors working on `weloop_flutter`. Read
`README.md` first for what the package does and how apps use it.

## How it works

The package does not render the widget itself. It loads
`https://js.weloop.ai/v1/<projectId>/host.html` in one WebView and talks to
it in both directions:

- **App to widget:** `weloop(...)` calls run through
  `WebViewController.runJavaScript`, built by `weloopCallScript` with
  `jsonEncode`. Never build the script by string concatenation.
- **Widget to app:** `host.html` posts each event as the JSON string
  `{"event": "<name>", "payload": <JSON or null>}` to the `WeloopNative`
  JavaScript channel. `parseWeloopEvent` reads it.

`host.html` and `widget.js` live in the Weloop monorepo (`apps/snippet`), not
here. Their contract is documented in that app's README, section "Native apps
(`host.html`)". To use a new event or call, change the snippet first, deploy
it, then release the package. Old app releases stay in the stores for years,
so the contract only grows: never rename or remove an event.

One exception: `host.html` does not pass on the surveys delivered as **Embedded
in a page**. The package adds a script for them after each load, in
`weloop_survey_script.dart`. It does nothing on a page that already has
`weloopNativeSurveys`, so `host.html` can take it over.

## Layout

| File                           | Owns                                                                            |
| ------------------------------ | ------------------------------------------------------------------------------- |
| `lib/weloop_flutter.dart`      | The public API: every exported symbol                                           |
| `lib/src/weloop.dart`          | `Weloop`: the WebView, JWT sign-in, events, unread count, reset, file picker    |
| `lib/src/weloop_panel.dart`    | The full-screen route that shows the WebView, back button, loading and failure cover |
| `lib/src/weloop_launcher.dart` | `WeloopLauncher`: the floating button with the unread badge                     |
| `lib/src/weloop_survey_sheet.dart` | The sheet that shows one survey on its own, from its loading to its way out  |
| `lib/src/weloop_survey_script.dart` | The script added to `host.html`: due surveys, and the height of a card     |
| `test/weloop_test.dart`        | Unit tests for the pure helpers and `handleMessage`                             |
| `test/weloop_panel_test.dart`  | Behavior tests: loading, failures, sign-in, navigation, on `fake_webview.dart`   |
| `test/weloop_survey_test.dart` | Behavior tests of surveys: events, sheet, refusals, a page asleep on iOS         |
| `android/`                     | `WeloopPlugin.kt`: the Android file picker and camera, and its `FileProvider`    |
| `example/`                     | A runnable app and `tool/token_server.mjs`, a development JWT signer            |

## Rules

- **One WebView per `Weloop`.** The controller lives as long as the instance.
  The panel and a survey's sheet only attach it, so closing them keeps the
  widget loaded and the unread count live. One at a time: on Android, a WebView
  attached twice stays blank.
- **Only the host page loads in the WebView.** `_onNavigationRequest`
  opens any other page in the browser, and `_identify` checks the page before
  it passes the token: a token must never reach another site.
- **One accepted token per page load.** Each JWT is single use (`jti`), so
  call `tokenProvider` on every load. Ask it again only when no token signed
  the user in: `tokenProvider` failed, the `identify` call failed, or the
  widget posted `identify-error`. Never cache, store or log the token.
- **No visible strings in the package.** Apps pass their own text, as
  `WeloopLauncher.tooltip` and `Weloop.closeLabel` do, so the package needs no
  translations.
- **Only `widgets.dart` in `lib/`.** Apps use `flutter/material.dart` or
  `material_ui`, whose themes and localizations are distinct types. A lookup in
  one fails in an app that uses the other.
- **A way out at all times.** iOS has no back button: until the widget reports
  `ready` and `open`, the panel shows its own close button. A survey's sheet
  never covers the whole screen, and closes on a tap beside it.
- **A hidden page sleeps on iOS.** WebKit suspends a page that is in no window
  about a second after the last call, and an answer from Weloop then waits for
  the next one. `_keepAwake` calls the page while an answer can come, and a
  survey loads in the window, under the bottom edge of the screen. Neither a
  simulator nor Android shows the problem.
- **Debug-only diagnostics.** Console forwarding and WebView inspection stay
  behind `kDebugMode`.
- **Never name a JavaScript channel `weloop`.** WebViews install channels as
  `window.<name>`, which would replace the widget's `weloop` function.
- **Platform code only for the Android file picker.** `WeloopPlugin.kt` exists
  because `file_selector` reads each file into memory, which crashes the app on
  a large video, and offers no camera. Everything else native comes from
  `webview_flutter` and `url_launcher`.
- **Never upload the app's own files.** The WebView reads any link the picker
  returns, so `WeloopPlugin.kt` drops links to the app's own providers, except
  the photo or video it asked for.
- **Keep the public API small.** Export new symbols from
  `lib/weloop_flutter.dart` only when an app needs them, with a doc comment.

## Commands

```sh
flutter pub get
dart format .
flutter analyze
flutter test
# The Android file picker, after one `flutter build apk` in `example/`:
(cd example/android && ./gradlew :weloop_flutter:testDebugUnitTest)
flutter pub publish --dry-run
```

CI (`.github/workflows/ci.yml`) runs the format check, analyze, tests and
`pana`. Run the same before you push.

To test on a device, follow `example/README.md`. On an Android emulator,
forward the token server with `adb reverse tcp:8787 tcp:8787`. To test a
snippet change before it is deployed, serve the built `widget.js` and
`host.html` locally and pass `--dart-define=WELOOP_SCRIPT_ORIGIN=<origin>`.

Post test feedback only into a project made for testing.

## Releases

1. Bump `version` in `pubspec.yaml` with semantic versioning. A breaking
   change to the public API needs a new major version (a new minor version
   before 1.0).
2. Add the version's entry at the top of `CHANGELOG.md`, written for app
   developers.
3. Merge to `main`, then push the tag `v<version>`. Apps install the package
   from git, at that tag.

The package is not on pub.dev, so the publish workflow
(`.github/workflows/publish.yml`) is turned off in the repository's Actions
settings. To publish there, release the first version by hand, then turn it on.

GitHub Actions are pinned to commit SHAs. Dependabot updates them weekly; do
not replace a SHA with a tag.

## Writing style

- Comments explain why, not what.
- Docs use U.S. English, sentence case headings, and "sign in", not "log in".
- Commit subjects are short and imperative, for example
  `Add a sign-out button to the example`.
