# Start the game

You can work on mods in the game itself, or on a dedicated server that you join. Launch options change
how either one starts, for example to turn on the remote console.

## Start it from Steam

Press **Play**. To add launch options:

1. Right-click Brickadia in your library and choose **Properties**.
2. Under **General**, type them into **Launch Options**, with a space between them:

   ```text
   -RemoteConsole -AllowMissingMods
   ```

Steam uses them every time you press **Play**, until you remove them.

To use some options only once, start the game from a terminal:

```powershell
& "C:\Program Files (x86)\Steam\steam.exe" -applaunch 2199420 -RemoteConsole
```

On Linux, that is `steam -applaunch 2199420 -RemoteConsole`.

## Start a server with omegga

[omegga](https://omegga.brickadia.dev) downloads the dedicated server, starts it, and keeps it up to date.
[Install it](https://omegga.brickadia.dev/install/), then make a folder for your server and start it there:

```sh
mkdir my_server
cd my_server
omegga
```

- The first start asks for a hosting token. You can make one at
  [brickadia.com/account/tokens](https://brickadia.com/account/tokens).
- Mods go in `data/Saved/Mods`, and worlds in `data/Saved/Worlds`.
- `/w use <world>` picks the world that loads when the server starts.
- You can type [console commands](modding/commands.md) such as `br.Content.Reload` right into omegga.
- The [remote console](modding/remote-console.md) is already on.

To add launch options, put them in `omegga-config.yml`:

```yaml
server:
  port: 7777
  publiclyListed: false # keeps a test server out of the server list
  launchArgs: -AllowMissingMods
```

## Start a server yourself

Download the dedicated server with [SteamCMD](https://developer.valvesoftware.com/wiki/SteamCMD). You don't
need a Steam account for it:

```sh
steamcmd +force_install_dir <folder> +login anonymous +app_update 3017590 +quit
```

The program to start is inside that folder:

| System | Program |
|---|---|
| Windows | `Brickadia\Binaries\Win64\BrickadiaServer-Win64-Shipping.exe` |
| Linux | `Brickadia/Binaries/Linux/BrickadiaServer-Linux-Shipping` |

Give it a hosting token and a world. On Linux, for example:

```sh
./BrickadiaServer-Linux-Shipping -log -Token="<hosting token>" -World="My World" -port=7777
```

Anyone with your hosting token can host servers as you, so don't share it or put it in a script that you
publish.

## Launch options

For the game and for servers:

| Option | What it does |
|---|---|
| `-AllowMissingMods` | Loads a world even if mods that it needs are missing or have the wrong version. The world then runs without them. |
| `-RemoteConsole` | Turns on the [remote console](modding/remote-console.md#turn-it-on), which has more options of its own. |

For the game only:

| Option | What it does |
|---|---|
| `-windowed` | Starts in a window. |
| `-ResX=<width>`, `-ResY=<height>` | Sets the size of the window, such as `-ResX=1600 -ResY=900`. |

For servers only. omegga sets these itself, from its own settings:

| Option | What it does |
|---|---|
| `-World="<world>"` | Loads this world from `Saved/Worlds` at the start. Leave out `.brdb`. |
| `-Environment="<name>"` | Starts an empty world with this environment, such as `Plate`. Use it in place of `-World`. |
| `-port=<port>` | Uses this port. The usual one is 7777. |
| `-Token="<token>"` | The hosting token. |
| `-UserDir="<folder>"` | Keeps the `Saved` folder in this folder, so that each server can have its own mods and worlds. |
| `-NoRemoteFileAccess` | Turns off remote access to the server's files. |
| `-log` | Shows the log in the terminal, on Linux. |

The game has no option to open a world. Load it from the menu, or send
[`br.World.Load <world>`](modding/commands.md) once the game is running.
