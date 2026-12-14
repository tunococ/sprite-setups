# Setting up services

Here's a command to pull [`setup.sh`](setup.sh) and execute it from inside a
Sprite:

```
curl -fsSL https://raw.githubusercontent.com/tunococ/sprite-setups/main/scripts/setup.sh | bash
```

## What `setup.sh` does

[`setup.sh`](setup.sh) will set up the following paths for your Sprite
URL:

- `/localhost:<XXX>`: This goes to `localhost` at port `XXX` inside your
  Sprite. If the port is not specified, it defaults to `80`.
- `/terminal:<XXX>`: This goes to a `ttyd` terminal, starting at the
  directory `~/XXX`. If the directory is not specified, it defaults to `~`.
- `/code:<XXX>`: This opens up VS Code on the web with working directory
  `~/XXX`. If the directory is not specified, it defaults to `~`.

### Allocated `localhost` port numbers

The services mentioned above are exposed at the following `localhost` ports:

- `ttyd` terminal service: `28671`
- VS Code service: `28670`

Avoid using these ports in your development.
If you absolutely need to use these ports, you should modify `setup.sh` to
change these port numbers before running it.
