## 0.1.0

- First release: `Weloop` loads the widget in a WebView that stays alive
  while the app runs, signs the user in with a JWT from your backend, and
  opens full screen on a chosen screen with an optional prefilled message.
- `WeloopLauncher`: a floating button badged with unread replies.
- Links to other sites open in the user's browser, so the sign-in token
  never reaches another page.
- `Weloop.events`, `Weloop.unreadCount`, `triggerSurvey`, `setAttributes`
  and `reset` for sign-out.
