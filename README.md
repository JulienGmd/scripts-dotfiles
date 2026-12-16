# dotfiles

Sync your dotfiles across machines with one bash script and a git repository.
No symlinks, no framework: your files stay where they are.

```console
$ dotfiles push
Changes to the remote:
 .config/niri/config.kdl | 2 +-
 .zshrc                  | 1 +
 2 files changed, 2 insertions(+), 1 deletion(-)
Push these changes? [Y/n/d=diff] y
Pushed.
```

- **One file to edit**: list the paths to sync in a plain text file.
- **Nothing happens behind your back**: push and pull show what changes and ask first.
- **Optional login sync**: a notification when the remote has changes, or a safe automatic pull.
- **Safe by default**: pull never deletes a file, and only touches the files the remote changed.
- **Just bash and git**: one file to download, nothing else to install.

## Install

```sh
curl -fsSL --create-dirs https://raw.githubusercontent.com/JulienGmd/scripts-dotfiles/master/dotfiles.sh -o ~/.local/bin/dotfiles
chmod +x ~/.local/bin/dotfiles
```

## Usage

Create an empty repository (e.g. a private one on GitHub), then:

```sh
dotfiles init   # give it the repository URL
dotfiles edit   # list the paths to sync
dotfiles push
```

On another machine:

```sh
dotfiles init
dotfiles pull
```

The list lives in `~/.config/dotfiles.conf` (`dotfiles edit` opens it):

```
.config/dotfiles.conf
.zshrc
.config/niri/
!.config/niri/noctalia.kdl
```

One path per line, relative to `~`. Prefix with `!` to exclude. The list syncs itself, so your other machines get it too.

## At login

The `login` line of the list says what to do at login when the remote has changes, on every machine:

```
login = pull
```

- `notify`: a notification to run `dotfiles pull`.
- `pull`: pulls them and sends a notification. When one of these files also changed on this machine since the last push or pull, it pulls nothing and only notifies.
- `off`, or no `login` line: nothing.

`dotfiles init` sets up `~/.config/autostart/dotfiles.desktop`, which desktops like GNOME, KDE and niri start at login. It runs `dotfiles auto`.

## Development

```sh
bash test.sh       # run the tests
python3 demo.py    # replay every scenario in a sandbox
```
