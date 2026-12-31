/// JavaScript added to `host.html`, so that the app can show one survey alone.
///
/// The widget hands the page each due survey that is delivered as **Embedded
/// in a page**. The script keeps them and posts, on the same channel as the
/// widget's events:
///
/// - `survey` with `{id, kind}`: this survey is due. No other field: reading
///   one counts as a view of the survey.
/// - `survey-card` with `{id, height}`: the height of the survey's card, in
///   logical pixels. Null once the card has closed, or when the page does not
///   have this survey.
///
/// The app answers with `weloopNativeSurveys`: `show(id)` draws the card,
/// `hide()` takes it away, and `dismiss()` also tells Weloop that the user
/// refused the survey.
///
/// The script leaves a page that already has `weloopNativeSurveys` alone, so
/// `host.html` can take it over without a release of the package.
const String weloopSurveyScript = r'''
(function () {
  if (window.weloopNativeSurveys) return;
  var due = {};
  var shown = null;

  // The card has the page to itself: the widget can open on its own, or show
  // some news. A card taller than the page scrolls inside its frame, not with
  // it: since Chrome 144, its `overscroll-behavior: contain` keeps the gesture.
  var style = document.createElement('style');
  style.textContent =
    '#weloop-native-survey { position: fixed; inset: 0; overflow: auto; }' +
    '#weloop-native-survey iframe { max-height: 100vh; }' +
    '.weloop-native-survey body > :not(#weloop-native-survey)' +
    ' { visibility: hidden !important; }';
  document.head.appendChild(style);

  function post(event, payload) {
    WeloopNative.postMessage(JSON.stringify({ event: event, payload: payload }));
  }

  function hide() {
    if (!shown) return;
    shown.sizes.disconnect();
    shown.styles.disconnect();
    shown.card.unmount();
    shown.box.remove();
    shown = null;
    document.documentElement.classList.remove('weloop-native-survey');
  }

  function show(id) {
    hide();
    var survey = due[id];
    if (!survey) return post('survey-card', { id: id, height: null });

    var box = document.createElement('div');
    var slot = document.createElement('div');
    box.id = 'weloop-native-survey';
    box.appendChild(slot);

    // The card grows in steps while it loads: wait for the last one. A page
    // that was never on screen has no width, and the card no real height.
    var timer;
    function measure() {
      clearTimeout(timer);
      timer = setTimeout(function () {
        var size = slot.getBoundingClientRect();
        // The height the widget gives the frame, which the page may cap.
        var frame = slot.querySelector('iframe');
        var height = (frame && parseFloat(frame.style.height)) || size.height;
        if (size.width > 0 && height > 0) {
          post('survey-card', { id: id, height: Math.ceil(height) });
        }
      }, 60);
    }
    var sizes = new ResizeObserver(measure);
    var styles = new MutationObserver(measure);
    sizes.observe(slot);
    styles.observe(slot, { attributes: true, subtree: true });
    var card = survey.mount(slot, {
      // The cross, or the end of the thanks: the widget has told Weloop.
      onClose: function () {
        delete due[id];
        hide();
        post('survey-card', { id: id, height: null });
      },
    });
    // Last: an error above leaves the page as it was.
    document.body.appendChild(box);
    document.documentElement.classList.add('weloop-native-survey');
    shown = { id: id, box: box, card: card, sizes: sizes, styles: styles };
  }

  function dismiss() {
    if (!shown) return;
    var survey = due[shown.id];
    delete due[shown.id];
    hide();
    survey.dismiss();
  }

  weloop('on', 'survey', function (survey) {
    due[survey.id] = survey;
    post('survey', { id: survey.id, kind: survey.kind });
  });
  window.weloopNativeSurveys = { show: show, hide: hide, dismiss: dismiss };
})();
''';
