# Weloop for Flutter

Adds the [Weloop](https://weloop.ai) feedback widget to your Flutter app. Your
users send feedback, answer surveys and read your news without leaving the
app, already signed in.

- Open the widget from a ready-made floating button, from your own UI, or
  both.
- Land on a chosen screen: home, the feedback form, news or notifications.
- Badge your own button with the number of unread replies.
- Trigger surveys from your app's events.

The package shows the Weloop widget in a WebView, so your users get every
Weloop release without an app update.

## Requirements

- Flutter 3.47 or later (Dart 3.13).
- Android 7.0 (API level 24) or later.
- iOS 13 or later.
- A Weloop project with JWT sign-in turned on.

## Install

```sh
flutter pub add weloop_flutter
```

Then apply the platform setup in the section called "Platform setup".

## Quick start

```dart
import 'package:weloop_flutter/weloop_flutter.dart';

// Once your user has signed in:
final weloop = Weloop(
  projectId: '<PROJECT_ID>',
  tokenProvider: () => myApi.fetchWeloopToken(),
);
await weloop.start();

// A floating button, badged with unread replies:
Scaffold(
  floatingActionButton: WeloopLauncher(weloop: weloop, tooltip: 'Feedback'),
);

// Or your own entry point:
weloop.open(context, screen: WeloopScreen.announcements);
```

In the Weloop dashboard, find the project ID under **Settings** > **Install**.

Create one `Weloop` per signed-in user and call `start()` right after sign-in:
the widget then loads in the background, so it opens instantly and the unread
count is ready before the first open.

## Sign users in

`tokenProvider` returns a JSON Web Token (JWT) that your backend signs for the
signed-in user. The package calls it on every sign-in, because a token signs in
once. Never cache the token, and never ship the signing secret in the app:
anyone can extract it from an app binary and sign in as any user.

Your backend signs the token with HS256 and the project's signing secret,
found under **Settings** > **Install** in the Weloop dashboard:

| Claim            | Type     | Required | Description                                                     |
| ---------------- | -------- | -------- | --------------------------------------------------------------- |
| `user_id`        | string   | Yes      | Your stable ID for the user                                     |
| `email`          | string   | Yes      | The user's verified email address                               |
| `email_verified` | boolean  | Yes      | Must be `true`                                                  |
| `exp`            | number   | Yes      | Expiry in Unix seconds: 5 to 15 minutes, never more than 1 hour |
| `jti`            | string   | Yes      | A new random UUID for every token, which makes it single use    |
| `name`           | string   | No       | Display name                                                    |
| `locale`         | string   | No       | Interface language, for example `fr`                            |
| `iat`            | number   | No       | Issue time, recommended                                         |
| `groups`         | string[] | No       | Your groups for the user (50 at most), for project access rules |

[`example/tool/token_server.mjs`](example/tool/token_server.mjs) shows how to
sign one.

When your user signs out, call `reset()` so the next user does not see their
conversations, then `dispose()`:

```dart
await weloop.reset();
weloop.dispose();
```

`reset()` clears the cookies of every WebView in your app: the platforms offer
no per-site removal.

## Open the widget

```dart
weloop.open(context); // home screen
weloop.open(context, screen: WeloopScreen.notifications);
weloop.open(
  context,
  screen: WeloopScreen.feedback,
  message: 'The checkout page ',
  tags: ['checkout'],
);
```

The widget opens full screen, over your whole app, and closes with its own
close button. The Android back button goes back inside the widget: it closes a
dialog or returns to the previous screen, and from the widget's first screen it
closes the widget. It closes the panel when the widget does not take the call,
or when an earlier one has hung for a second. Until the widget is open, the
panel shows a progress indicator and a close button, and the back button closes
it. `open` completes when it closes. Links to other sites, such as a link in a
news post, open in the user's browser.

The panel takes its few texts and colors from you, not from your theme:

```dart
Weloop(
  projectId: '<PROJECT_ID>',
  tokenProvider: fetchToken,
  closeLabel: 'Fermer', // Read by screen readers. Defaults to 'Close'.
  backgroundColor: const Color(0xFFFFFFFF), // Defaults to white or dark.
);

WeloopLauncher(
  weloop: weloop,
  tooltip: 'Feedback',
  backgroundColor: Theme.of(context).colorScheme.primary,
  foregroundColor: Theme.of(context).colorScheme.onPrimary,
);
```

## Network failures

When the page cannot load within 30 seconds, or `tokenProvider` throws or takes
more than 15 seconds, `events` reports an error. The next `start` or `open`
tries again. To recover before the user opens the widget, call `start()` when
your app is back online.

## Unread replies

`weloop.unreadCount` is a `ValueListenable<int>` of the conversations with a
reply the user has not read. It updates while the widget is closed, once
`start()` or `open()` has run. Unread news is not counted. `WeloopLauncher` shows it as a badge. To badge
your own button:

```dart
ValueListenableBuilder<int>(
  valueListenable: weloop.unreadCount,
  builder: (context, count, _) => Badge.count(
    count: count,
    isLabelVisible: count > 0,
    child: const Icon(Icons.forum_outlined),
  ),
);
```

## Surveys and news

Surveys (NPS, CSAT, questionnaires) that are due for the user appear on the
widget's home screen. In the Weloop dashboard, deliver them by the widget card
or by email, not **Embedded in a page**.

To ask a survey configured for "after an event" to show, raise its trigger ID
from your app:

```dart
weloop.triggerSurvey('order-completed');
```

Your news appears under `WeloopScreen.announcements`.

## Events

```dart
weloop.events.listen(
  (event) {
    if (event.name == 'submit') {
      analytics.track('feedback_sent', event.payload);
    }
  },
  onError: (Object error) => log('Weloop: $error'),
);
```

| Event            | Fires when                                                                                          | Payload                     |
| ---------------- | --------------------------------------------------------------------------------------------------- | --------------------------- |
| `ready`          | The widget has loaded                                                                               | None                        |
| `open`           | The widget opens                                                                                    | None                        |
| `close`          | The widget closes                                                                                   | None                        |
| `submit`         | Weloop saved a new piece of feedback                                                                | `{ feedbackId, kind }`      |
| `unread`         | The number of conversations with an unread reply changes                                            | `{ count }`                 |
| `identify-error` | The user could not be signed in: Weloop refused the token, gave no session, or could not be reached | `{ code, message, status }` |

The stream reports an error when `tokenProvider` fails, the page cannot load or
a call to the widget fails. After a failed sign-in the widget stays usable
signed out. A token that Weloop refuses comes as an `identify-error` event
instead, with a code from the section called "Troubleshooting". `status` is 0
when Weloop could not be reached, and `code` and `message` are null when
Weloop answered without them, as with an error page that is not JSON. After
either failure, the next `start` or `open` signs in again with a new token.

## Sign-in attributes

When a user works with one value among several, such as a subsidiary, tell the
widget which one is active:

```dart
weloop.setAttributes({'subsidiary': 'Singapore'});
```

## Platform setup

Android, in `android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.INTERNET"/>
```

iOS, in `ios/Runner/Info.plist`. The widget's file picker offers to take a
photo or a video, and iOS stops the app when these keys are missing:

```xml
<key>NSCameraUsageDescription</key>
<string>Take a photo to attach to your feedback.</string>
<key>NSMicrophoneUsageDescription</key>
<string>Record the sound of a video you attach to your feedback.</string>
<key>NSPhotoLibraryUsageDescription</key>
<string>Choose a photo to attach to your feedback.</string>
```

The package provides the Android file picker, which Android WebView lacks. It
offers the camera next to the files, and needs no permission for it. If your
app declares the `CAMERA` permission for its own use, Android requires the user
to grant it first, so the picker asks for it once. When the user refuses, the
picker offers files only.

In debug builds the package sends the WebView console to the Flutter logs, and makes the
WebView inspectable from `chrome://inspect` (Android) or the Safari **Develop**
menu (iOS 16.4 and later).

## Limitations

- Screenshots, screen recordings and session replay are off: in a WebView
  they would only capture the empty page behind the widget. Users can still
  attach photos and files.
- Surveys delivered as **Embedded in a page** do not appear. Use the widget
  card or email delivery.

## Self-hosted Weloop

Pass the origin your install serves `widget.js` from:

```dart
Weloop(
  projectId: '<PROJECT_ID>',
  tokenProvider: fetchToken,
  scriptOrigin: Uri.parse('https://weloop-assets.example.com'),
);
```

## Troubleshooting

When the widget stays on its sign-in screen, the widget's console shows
`[weloop] widget identify failed:` followed by the HTTP status and a code. On
Android, debug builds copy it to the Flutter logs. On iOS, read it in the
Safari **Develop** menu, in the console of the widget frame. The
`identify-error` event on `Weloop.events` carries the same code and status,
with `code` null when the answer is not JSON, such as an error page from a
proxy.

| Code                                   | Cause                                                                                    |
| -------------------------------------- | ---------------------------------------------------------------------------------------- |
| `JWT_INVALID`                          | Wrong secret, edited token, an algorithm other than HS256, or a missing or invalid claim |
| `JWT_EXPIRED`                          | `exp` is in the past, or the server clock is off                                         |
| `JWT_INVALID_CLAIMS`                   | `exp` is missing                                                                         |
| `JWT_EXPIRY_TOO_FAR`                   | `exp` is more than 1 hour away                                                           |
| `WIDGET_JWT_REPLAYED`                  | The token was already used: sign a new one with a new `jti`                              |
| `WIDGET_JWT_EMAIL_NOT_IN_ORGANIZATION` | The email belongs to a Weloop account in another organization: contact Weloop            |
| `AUTH_METHOD_DISABLED`                 | JWT sign-in is not turned on for the project: contact Weloop                             |
| `NETWORK_ERROR`                        | The sign-in request could not reach Weloop, and `status` is 0: check the network         |
| `NO_SESSION`                           | Weloop answered the sign-in without a session: contact Weloop                            |

When the panel shows its failure icon after 30 seconds on a working network,
check the project ID first, then that the network allows `js.weloop.ai` and
`widget.weloop.ai`.

## Example

[`example/`](example) is a runnable app with a development token server. Read
its README to run it.

## License

[MIT](LICENSE)
