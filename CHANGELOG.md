## Unreleased

- New `Weloop.showSurvey` shows one survey on its own, in a sheet over your app.
  It takes the ID that the `survey` event carries.
- New `survey` event: a survey delivered as **Embedded in a page**, in the Weloop
  dashboard, is due for the user. Before, such a survey appeared only on the
  widget's home screen.
- iOS: an answer that Weloop takes more than a second to give now reaches your
  app while the widget is closed, such as the unread count after a sign-in or a
  survey due after a trigger. iOS puts a hidden page to sleep, so the answer
  waited for the next call to the widget. The page now stays awake for 30
  seconds after a sign-in, `triggerSurvey` or `setAttributes`.
- Android: the panel is no longer blank when it opens again while the last one
  slides out.
- `open` works again after the app has replaced its whole widget tree under an
  open panel.

## 0.3.0

- When the user cannot be signed in, because Weloop refuses the token, gives
  no session or cannot be reached, the next `start` or `open` asks
  `tokenProvider` for a new token. The widget used to stay signed out until
  `reset()`. The `identify-error` event still reports the failure on
  `Weloop.events`. A widget already open stays on screen while the new token
  comes.
- Closing the panel no longer closes the app page below it. After the back
  button or the panel's close button, the widget's `close` event popped the
  page the app had shown before `open`. When the widget closes under a page
  the app pushed over the panel, only the panel goes.
- The Android back button goes back inside the widget instead of closing it:
  it closes a dialog or returns to the previous screen, and closes the widget
  from its first screen. Before the widget is open, the back button closes
  the panel as before. It also closes the panel when the call to the widget
  fails, when an earlier call has hung for a second or more, or when a
  self-hosted install serves a widget too old to go back.

## 0.2.0

- `open` shows the panel at once, with a progress indicator and a close button
  until the widget is open. The close button also shows when the widget cannot
  load, so iOS users always have a way out.
- A failed load no longer lasts until `reset()`: the next `start` or `open`
  loads the page again. A load that takes more than 30 seconds counts as
  failed, and so does an HTTP error page. Opening the panel again after 10
  seconds starts a stuck load over.
- When `tokenProvider` fails or takes more than 15 seconds, the next `start` or
  `open` asks for a new token.
- The panel opens on the root navigator, over the tab bar of an app with one
  navigator per tab.
- The package no longer depends on a Material library, so it works in apps that
  use `flutter/material.dart` and in apps that use `material_ui`.
- `reset` during a load no longer asks `tokenProvider` for a token after
  sign-out.
- Android: the file picker offers the camera, for a photo or a video.
- Android: files stream to the widget. The app no longer runs out of memory on
  a large video, and the package no longer depends on `file_selector`.
- Android: a file picker that fails is reported on `Weloop.events` and can be
  opened again.
- New `Weloop.closeLabel` and `Weloop.backgroundColor`.
- **Breaking:** `WeloopLauncher` no longer reads your theme. Pass
  `backgroundColor` and `foregroundColor` to match your app.
- **Breaking:** a widget call that fails, such as `triggerSurvey` with no
  network, reports its error on `Weloop.events` instead of throwing.
- iOS apps need `NSMicrophoneUsageDescription`: see "Platform setup".

## 0.1.0

- First release: `Weloop` loads the widget in a WebView that stays alive
  while the app runs, signs the user in with a JWT from your backend, and
  opens full screen on a chosen screen with an optional prefilled message.
- `WeloopLauncher`: a floating button badged with unread replies.
- Links to other sites open in the user's browser, so the sign-in token
  never reaches another page.
- `Weloop.events`, `Weloop.unreadCount`, `triggerSurvey`, `setAttributes`
  and `reset` for sign-out.
