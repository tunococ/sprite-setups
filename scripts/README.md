# Setting up services

Here's a command to pull [`setup.sh`](setup.sh) and execute it from inside a
Sprite:

```
curl -fsSL https://raw.githubusercontent.com/tunococ/sprite-setups/main/scripts/setup.sh | bash
```

## What `setup.sh` does

[`setup.sh`](setup.sh) will set up the following paths for your Sprite
URL:

- `/localhost:<XXX>`: This goes to `localhost:XXX` inside your Sprite.
  If the port is not specified, it defaults to `80`.
- `/terminal:<XXX>`: This goes to a `ttyd` terminal, starting at the
  directory `~/XXX`. If the directory is not specified, it defaults to `~`.
- `/code:<XXX>`: This opens up VS Code on the web with working directory
  `~/XXX`. If the directory is not specified, it defaults to `~`.
  Anything you can do in `/terminal` can be done in the integrated terminal of
  VS Code too. (That means you don't really need `/terminal`.)
- `/dev:<XXX>`: This goes to `localhost:XXX/dev:XXX` inside your
  Sprite. If the port is not specified, it defaults to `80`.
  This path is meant to be used by frontend frameworks (e.g. Vite).
  It also sets the Host request header to `127.0.0.1`, so the development
  server will not block the request.

Additionally, it adds the following executables to `/usr/local/bin`:

- `code`: This is the VS Code CLI. You can use it inside the integrated
  terminal in a VS Code browser tab that was opened with `/code` to open
  another `/code` tab, but you cannot do this inside the terminal tab that was
  opened with `/terminal`.
  
- `vite-dev`: This runs a Vite server with a randomly picked free port and
  exposes it at `/dev:<PORT>`. You must have the Vite binary available at
  `./node_modules/.bin/vite`, relative to the directory you are executing
  `vite-dev` from. This is meant to be used inside the `"scripts"` section of
  `package.json`.

  This file is a Bash script file. You can use it as a template for something
  else. For example, if you use Rsbuild instead of Vite, you can make
  `rsbuild-dev` by changing the Vite-specific code of `vite-dev` (which is
  just the last command).

- `ttyd-shell`: This is a startup script that is run when you connect to
  `/terminal:<DIR>`. It simply sets the starting directory to `<DIR>`.

### Allocated `localhost` port numbers

The services mentioned above are exposed at the following `localhost` ports:

- `ttyd` terminal service: `28671`
- VS Code service: `28670`

Avoid using these ports in your development.
If you absolutely need to use these ports, you should modify `setup.sh` to
change these port numbers before running it.
