// Browser-side script injected into ttyd's custom index.html.
//
// ttyd's frontend has no equivalent of code-server's VSCODE_PROXY_URI, so this
// script rewrites "localhost:<port>" links (bare text, http(s) URLs, and OSC 8
// hyperlinks) to route through the Sprites localhost-proxy service instead of
// the user's own machine.
//
// The proxy base URL is baked into the page by setup.sh as
// `window.__LOCALHOST_PROXY_BASE__`, and falls back to deriving it from the
// current host if that is missing.
(function () {
  'use strict';

  var SERVICE = window.__LOCALHOST_PROXY_SERVICE__ || 'localhost-proxy';

  // Derive https://<service>--<sprite>--<cluster>--<org>.sprites.app/<service>
  // from the page host (e.g. ttyd--tuno--default--pawin-vongmasa.sprites.app).
  function deriveBase() {
    var host = window.location.hostname || window.location.host || '';
    var m = host.match(/^(.+?)--(.+)$/);
    if (!m) return '';
    return 'https://' + SERVICE + '--' + m[2] + '/' + SERVICE;
  }

  var BASE = String(window.__LOCALHOST_PROXY_BASE__ || deriveBase() || '').replace(/\/+$/, '');
  if (BASE) {
    console.log('[ttyd] localhost links -> ' + BASE + '/<port>');
  }

  // http://localhost:3000/a?b#c, https://127.0.0.1:8080, localhost:5173/x,
  // 0.0.0.0:8080, [::1]:4173
  var URL_RE = /^(?:[a-zA-Z][a-zA-Z0-9+.-]*:\/\/)?(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):(\d{1,5})(\/[^\s]*)?$/;

  function mapLocalhostUrl(raw) {
    if (!BASE) return null;
    var s = String(raw || '').trim();
    if (!s) return null;
    var m = s.match(URL_RE);
    if (!m) return null;
    return BASE + '/' + m[2] + (m[3] || '');
  }

  var realOpen = window.open.bind(window);

  function openMapped(uri) {
    var target = mapLocalhostUrl(uri) || uri;
    realOpen(target, '_blank', 'noopener');
  }

  // ttyd's @xterm/addon-web-links default handler (and xterm's OSC 8 default
  // handler) open links via:
  //   const w = window.open(); w.opener = null; w.location.href = uri;
  // Intercept that two-step idiom to rewrite the destination, while passing
  // through every normal window.open(...args) call unchanged.
  window.open = function () {
    if (arguments.length === 0) {
      return {
        opener: null,
        location: {
          set href(uri) { openMapped(uri); },
          get href() { return ''; }
        }
      };
    }
    return realOpen.apply(null, arguments);
  };

  // Bare "localhost:<port>" text is not matched by WebLinksAddon (it only
  // detects http(s):// URLs), so register our own link provider for it.
  var BAR_RE = /(^|[^\w@./\\:-])(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):(\d{1,5})(\/[^\s'"<>]*)?/g;

  function registerLocalhostLinks(term) {
    // OSC 8 hyperlinks: route through our handler so localhost links skip the
    // default confirm() prompt and get rewritten.
    term.options.linkHandler = {
      activate: function (_event, uri) { openMapped(uri); }
    };

    term.registerLinkProvider({
      provideLinks: function (y, callback) {
        var line = term.buffer.active.getLine(y - 1);
        if (!line || line.isWrapped) { callback(undefined); return; }

        var text = line.translateToString(true);
        if (!text) { callback(undefined); return; }

        // Map character offsets -> cell columns (wide chars occupy 2 columns).
        var colMap = [];
        var offset = 0;
        var col = 0;
        for (var c = 0; c < line.length; c++) {
          var cell = line.getCell(c);
          if (!cell) break;
          var chars = cell.getChars();
          var width = cell.getWidth();
          for (var k = 0; k < chars.length; k++) colMap[offset + k] = col;
          offset += chars.length;
          col += width;
        }

        var links = [];
        var m;
        BAR_RE.lastIndex = 0;
        while ((m = BAR_RE.exec(text)) !== null) {
          var tokenStart = m.index + (m[1] ? m[1].length : 0);
          var tokenEnd = m.index + m[0].length - 1;
          var startX = (colMap[tokenStart] != null ? colMap[tokenStart] : tokenStart) + 1;
          var endX = (colMap[tokenEnd] != null ? colMap[tokenEnd] : tokenEnd) + 1;
          var token = m[2] + ':' + m[3] + (m[4] || '');
          links.push({
            range: { start: { x: startX, y: y }, end: { x: endX, y: y } },
            text: token,
            activate: function (_event, text) { openMapped(text); },
            decorations: { pointerCursor: true, underline: true }
          });
        }
        callback(links.length ? links : undefined);
      }
    });
  }

  function whenTermReady(cb) {
    var attempts = 0;
    var timer = setInterval(function () {
      attempts++;
      if (window.term) { clearInterval(timer); cb(window.term); }
      else if (attempts > 600) { clearInterval(timer); }
    }, 50);
  }

  whenTermReady(registerLocalhostLinks);

  // Debug/test handle.
  window.__ttydLocalhostLinks = { mapLocalhostUrl: mapLocalhostUrl };
})();
