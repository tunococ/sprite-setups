# code-server

Set up `code-server` by executing this:

```
curl -fsSL https://raw.githubusercontent.com/tunococ/sprite-setups/refs/heads/main/services/code-server/setup.sh | bash -s
```

`VSCODE_PROXY_URI` is resolved from the `localhost-proxy` service's public URL
(`sprite-env services get localhost-proxy`) and set to
`https://localhost-proxy--<sprite>--<cluster>--<org>.sprites.app/localhost-proxy/{{port}}`,
so links to `localhost:<PORT>` (PORTS tab, terminal links, `asExternalUri`) are
opened through `localhost-proxy`. Set up `localhost-proxy` first so the service
exists and the port proxy is running:

```
curl -fsSL https://raw.githubusercontent.com/tunococ/sprite-setups/refs/heads/main/services/localhost-proxy/setup.sh | bash -s
```

If `localhost-proxy` was registered under a different name, set
`LOCALHOST_PROXY_SERVICE` when running this script (e.g.
`LOCALHOST_PROXY_SERVICE=my-proxy bash -s`). You can also override
`VSCODE_PROXY_URI` directly.
