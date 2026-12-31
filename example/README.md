# weloop_flutter example

A Flutter app that shows the Weloop widget with the `weloop_flutter` package:
a floating launcher with the unread badge, a news button in the app bar, a
prefilled feedback form, a survey trigger and a survey on its own.

## Run it

You need Flutter 3.47 or later, Node.js 18 or later, and two values from
the Weloop dashboard, under **Settings** > **Install**: your project ID and
your project's signing secret.

1. Start the development token server. It stands in for your backend and signs
   tokens for one fixed test user:

   ```sh
   WELOOP_IDENTIFY_SECRET=<signing secret> node tool/token_server.mjs
   ```

2. Run the app on an emulator or a device:

   ```sh
   flutter run \
     --dart-define=WELOOP_PROJECT_ID=<PROJECT_ID> \
     --dart-define=WELOOP_TOKEN_URL=http://localhost:8787/weloop-token
   ```

   On an Android emulator, `localhost` is the emulator itself. Forward the port
   first with `adb reverse tcp:8787 tcp:8787`, or use
   `http://10.0.2.2:8787/weloop-token`. Debug builds allow plain HTTP to
   `localhost` and `10.0.2.2` only; release builds stay HTTPS-only.

3. Select the floating button. The widget opens, signed in as "Flutter
   Example".

Do not deploy `tool/token_server.mjs`: it signs a token for anyone who asks.
Your real endpoint signs for the user authenticated on the request.
