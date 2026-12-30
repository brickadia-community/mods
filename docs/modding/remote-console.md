# Use the remote console

With the remote console you can send commands and Luau to your running game from a terminal, and see
what comes back. It saves you typing the same things in game while you work on a mod. For example, you can
reload your mod with one key in your editor, or load a test world and run your checks in one go.

Anyone who has its key can run any command or script in your game, so keep the key to yourself.

## Turn it on

It's off by default. Start the game or the server with `-RemoteConsole`:

- **The game:** in Steam, right-click Brickadia, choose **Properties**, and put `-RemoteConsole` in
  **Launch Options**.
- **A dedicated server:** add it to the command that starts the server.
- **[omegga](https://omegga.brickadia.dev):** it turns the console on by itself, on a free port.

The log then has `Remote console listening on port 7785, for this machine only.` You need that port to
connect.

| Option | What it does |
|---|---|
| `-RemoteConsolePort=<port>` | Uses another port than 7785. |
| `-RemoteConsoleKey=<key>` | Uses this key in place of the one in the key file. |
| `-RemoteConsoleListenAll` | Lets other computers connect too. See [Keep it safe](#keep-it-safe). |
| `-NoRemoteConsole` | Keeps it off, whatever else is set. |

To run a game and a server on the same computer, give each its own port. The console doesn't start on a
port that is already in use.

The key is in `Saved/RemoteConsole/key.txt`. The game makes a random one the first time. You can also write
your own there before you start the game, with at least 16 characters.

## Send something to the game

This Python script sends one command or script and prints the answer. Install the package it needs with
`pip install msgpack`, and save it as `remote.py`:

```python
import hashlib
import hmac
import socket
import struct
import sys

import msgpack  # pip install msgpack

HOST = "127.0.0.1"


def read_exact(sock, count):
    data = b""
    while len(data) < count:
        chunk = sock.recv(count - len(data))
        if not chunk:
            raise ConnectionError("the game closed the connection")
        data += chunk
    return data


def receive(sock):
    size = struct.unpack("<I", read_exact(sock, 4))[0]
    frame = read_exact(sock, size)
    return frame[:1], msgpack.unpackb(frame[1:], raw=False)


def send(sock, kind, message):
    body = kind + msgpack.packb(message, use_bin_type=True)
    sock.sendall(struct.pack("<I", len(body)) + body)


port, key_file, verb, *words = sys.argv[1:]
text = " ".join(words)
sys.stdout.reconfigure(encoding="utf-8")
with open(key_file, encoding="utf-8") as file:
    key = file.read().strip().encode()

with socket.create_connection((HOST, int(port)), timeout=10) as sock:
    _, hello = receive(sock)
    if hello["version"] != 4:
        sys.exit(f"this script knows version 4, and the game has {hello['version']}")
    digest = hmac.new(key, hello["nonce"], hashlib.sha256).digest()
    send(sock, b"K", {"digest": digest, "log_start": 3})
    _, verdict = receive(sock)
    if not verdict["accepted"]:
        sys.exit("wrong key")

    sock.settimeout(60)  # a busy game takes longer to answer
    send(sock, b"R", {"request": 1, "verb": verb, "text": text})
    while True:
        kind, message = receive(sock)
        if kind == b"L" and verb == "exec":
            print(message["message"])
        elif kind == b"A":
            print(message["value"])
            sys.exit(message["status"])
```

Give it the port, the key file, what to do, and the text for that. Run it in the folder that has `Saved` in
it, or give the full path of the key file:

```sh
python remote.py 7785 Saved/RemoteConsole/key.txt eval "return #Game.Players()"
python remote.py 7785 Saved/RemoteConsole/key.txt exec "br.Content.Reload"
python remote.py 7785 Saved/RemoteConsole/key.txt info
```

| What to do | What happens |
|---|---|
| `eval` | Runs the text as Luau on the server, and shows what it printed and returned. |
| `exec` | Runs the text as a console command, and shows what the command says. |
| `info` | Shows what the game is doing: whether it's still loading, which world is open, how many players there are, and more. |
| `screenshot` | Saves a picture of the game and shows where it is. A dedicated server can't. |
| `quit` | Closes the game. |

- Inside the Luau for `eval`, use single quotes, as in `eval "return require('@my_lib/server/api')"`. Windows
  PowerShell drops double quotes there.
- What you send with `exec` ends up in the log, so don't put anything secret in it.
- A global that you set with `eval` is still there the next time, until another world loads. See
  [Try things in the console](sharing-code.md#try-things-in-the-console).
- A script with `task.wait()` in it answers when it first waits, so you don't see what comes after. Put the
  result in a global, and look at that with a second `eval`.
- The game stands still while a script runs, and a server shuts down when one takes longer than about 30
  seconds. Split long work into short pieces with `task.wait()`.
- `br.World.Load` answers before the world is there. Wait a few seconds, then check with `info` that it's
  the world you wanted. If it isn't, the log says why.

## Connect to the game you play in

The console of your own game works in the same way. On Windows, its files are in
`%LOCALAPPDATA%\Brickadia\Saved`: the port is in `Logs\Brickadia.log`, and the key in
`RemoteConsole\key.txt`.

While you're on a server, it answers for your game only:

- `eval` doesn't work, and says `This world runs no scripts.` The scripts run on the server, so send your Luau
  to the server's own console.
- `info` has `'netmode': 'client'`, and `None` for the world. That's how you can tell that you're
  connected to your game and not to the server.
- `exec` works. A name that the game doesn't know gives `Command not recognized.`

To find out what a command does without running it, put a `?` after its name. For a setting, that shows its
value too, and the name alone shows only the value:

```sh
python remote.py 7785 Saved/RemoteConsole/key.txt exec "br.Content.Reload ?"
python remote.py 7785 Saved/RemoteConsole/key.txt exec "br.DrawDebug.Colliders"
```

## Keep it safe

- Never share the key. Leave `key.txt` out of screenshots, and out of the repo when you publish your code.
- The connection isn't encrypted, so don't use `-RemoteConsoleListenAll` over the internet. To reach a
  server on another computer, use an SSH tunnel, then connect to port 7785 on your own computer:

  ```sh
  ssh -L 7785:localhost:7785 user@example.com
  ```

- On Linux, other users of the computer can see a key given with `-RemoteConsoleKey`. Use the key file
  there.
- A tool from someone else that has your key can do anything on your server. Only give it to one you
  trust.
