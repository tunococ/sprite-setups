# Setting up VS Code Server and localhost

Here's a command to pull [`setup.sh`](setup.sh) and execute it from inside a
Sprite:

```
curl -fsSL https://raw.githubusercontent.com/tunococ/sprite-setups/main/vscode/setup.sh | bash
```

## What `setup.sh` goes

[`setup.sh`](setup.sh) will set up the following paths for your Sprite
URL:

- `/code:<XXX>`: This opens up VS Code on the web with directory `~/XXX` inside
  your Sprite as the working directory. If the directory is not specified, it
  defaults to the home directory.
- `/localhost:<XXX>`: This goes to `localhost` at port `XXX` inside your
  Sprite. If the port is not specified, it defaults to `80`.

Note:

- VS Code will actually be served at `localhost:18080`, so do not use port
  18080 for any other purposes. If you really need to use port 18080, you will
  have to modify [`setup.sh`](setup.sh) and change the VS Code service to a
  different port to avoid collision.
