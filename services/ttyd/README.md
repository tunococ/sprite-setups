# ttyd

Set up `ttyd` by executing this:

```
curl -fsSL https://raw.githubusercontent.com/tunococ/sprite-setups/refs/heads/main/services/ttyd/setup.sh | bash -s
```

## Localhost links

ttyd's frontend has no built-in equivalent of code-server's `VSCODE_PROXY_URI`,
so this setup injects a small script into a custom `--index` page that rewrites
`localhost:<port>` links (bare text, `http(s)://localhost:<port>`, and OSC 8
hyperlinks) to route through `localhost-proxy`:

```
https://localhost-proxy--<sprite>--<cluster>--<org>.sprites.app/localhost-proxy/<port>
```

which registers the port and redirects to
`https://localhost-<port>--<sprite>--<cluster>--<org>.sprites.app`.

Set up `localhost-proxy` first so the service exists and the port proxy is
running:

```
curl -fsSL https://raw.githubusercontent.com/tunococ/sprite-setups/refs/heads/main/services/localhost-proxy/setup.sh | bash -s
```

The proxy URL is resolved from the `localhost-proxy` service via
`sprite-env services get localhost-proxy`. If it was registered under a
different name, set `LOCALHOST_PROXY_SERVICE` when running this script (e.g.
`LOCALHOST_PROXY_SERVICE=my-proxy bash -s`). You can also override the base URL
directly with `LOCALHOST_PROXY_URL`.

### How it works

The setup script fetches the exact `index.html` served by the installed `ttyd`
binary (the Debian package auto-starts a service on `127.0.0.1:7681`), injects
a config value plus `localhost-links.js` before `</body>`, and passes `--index`
to ttyd. Re-run the setup after upgrading `ttyd` so the injected script matches
the new frontend.
