# Dotfiles setup notes

The supported setup target is Linux x86-64 on Debian 13, Ubuntu 24.04,
Ubuntu 26.04 or Amazon Linux 2023. Run the scripts as the intended ordinary
user. In the connected workflow, run from the repository root. `setup-system`,
`setup-docker` and `setup-lxd` use `sudo` for host changes.
Release host preparation uses `dotfiles-release setup`,
while payload installation and selection never use `sudo`.

For repository maintenance, see [adding and removing tools](#adding-and-removing-tools)
and [managing OS support and offline publication](#managing-os-support-and-offline-publication).

## Container development

This is an independent installation path using a Debian 13 image on a Linux
host. Dockerfile installs the CLI tools, pinned tmux plugins and Neovim
dependencies. `compose.yaml` runs the everyday container; `compose.test.yaml`
runs an isolated container for development and tests. Taskfile uses direct
Docker and Compose commands.

### Host preparation

Choose the host daemon before starting Compose. For rootless Docker, follow
[rootless Docker on the host](#rootless-docker-on-the-host), then use:

```bash
docker context use rootless
export DOTFILES_DOCKER_SOCKET="$XDG_RUNTIME_DIR/docker.sock"
export DOTFILES_UID=0 DOTFILES_GID=0 DOTFILES_DOCKER_GID=0
docker info
```

For a regular Docker daemon, `task devcontainer:up` reads the host UID/GID and
the socket's group automatically. When using Compose directly, set them first:

```bash
export DOTFILES_UID="$(id -u)" DOTFILES_GID="$(id -g)"
export DOTFILES_DOCKER_GID="$(stat -c '%g' /var/run/docker.sock)"
```

The image creates the `devcontainer` account with these IDs when it starts.
The same published image works with different host IDs without rebuilding it.
Rootless runs the container as UID 0 in its user namespace, mapped to the
ordinary host user. This permits access to that user's socket and workspace.

`task devcontainer:up` creates the required host directories as the calling
user before building the image. For direct Compose use, create them yourself
as your ordinary user:

```bash
mkdir -p "$HOME/work" "$HOME/bin" \
  "${XDG_STATE_HOME:-$HOME/.local/state}/nvim2" \
  "${XDG_DATA_HOME:-$HOME/.local/share}/tmux/resurrect"
```

Compose requires these directories to exist. Automatic creation by a regular
Docker daemon would make them owned by root, so the container's ordinary user
could not write to them.

Use the [shared SSH agent](#shared-ssh-agent) below before
starting Compose.

The everyday workspace defaults to the host's `~/work` and is mounted at the
same absolute path so sibling containers created through the Docker socket can
use files there as bind sources. Compose opens shells in this directory.
It does not create a workspace link inside the HOME volume. Mounting only at
`/work` would require translating paths back to the host for those Docker commands.
Set `DOTFILES_WORKSPACE` only when you need a different existing absolute path.
The test container uses the image's private filesystem and does not mount a
host workspace.

### Shared SSH agent

Keep one agent on the host. Compose forwards its socket as `/run/ssh-agent`;
every container Bash or Fish terminal, tmux window and pane inherits that socket.
Adding a key on the host makes it available in all of them immediately.
The agent starts empty and asks for no passphrase until you run `ssh-add` on
the host.

For a host using only the image and Compose, start an ordinary OpenSSH agent
with a fixed socket. No repository checkout or systemd service is required:

```bash
mkdir -p -m 700 "${XDG_RUNTIME_DIR:-$HOME/.ssh}"
export SSH_AUTH_SOCK="${XDG_RUNTIME_DIR:-$HOME/.ssh}/dotfiles-ssh-agent.socket"
if [[ ! -S $SSH_AUTH_SOCK ]]; then
  eval "$(ssh-agent -a "$SSH_AUTH_SOCK" -s)"
fi
```

Compose uses this socket by default when `SSH_AUTH_SOCK` is unset. An existing
host agent can also be forwarded by exporting its socket in `SSH_AUTH_SOCK`.
Repeating the commands above reuses a running agent.

Alternatively, use the included `dotfiles-ssh-agent.service` on a host or VM
with a systemd user session. Full online/offline activation already registers
the service, and host Bash starts it when no working agent was inherited.
To also start it automatically with your user session, run these commands
on the host, from the dotfiles checkout:

```bash
systemctl --user link "$PWD/ssh/.config/systemd/user/dotfiles-ssh-agent.service"
systemctl --user add-wants default.target dotfiles-ssh-agent.service
systemctl --user start dotfiles-ssh-agent.service
export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/dotfiles-ssh-agent.socket"
```

Skip `link` if online/offline activation already registered the service.
Otherwise, keep the checkout available because `link` points to its unit file.
The unit has no `[Install]` section, so `add-wants` enables automatic startup
through `default.target`. Choose this service or the manual agent above before
starting Compose; both use the same socket path.

On Ubuntu hosts and LXD VMs, `XDG_RUNTIME_DIR` is normally `/run/user/$(id -u)`,
created for your logged-in user with mode `700`. The service stores its socket
there. Compose forwards it to `/run/ssh-agent`; container shells use
`SSH_AUTH_SOCK` and do not need their own systemd service or `XDG_RUNTIME_DIR`.

To start the user service at host or VM boot, before logging in, enable
lingering for your user:

```bash
sudo loginctl enable-linger "$(id -un)"
```

Lingering also keeps user services running after logout. It is optional and
is not enabled by setup scripts. Check the agent and its logs with:

```bash
systemctl --user status dotfiles-ssh-agent.service
journalctl --user -u dotfiles-ssh-agent.service -b
```

With either approach, unlock keys on the host, before or after starting the
container:

```bash
ssh-add "$HOME/.ssh/github" "$HOME/.ssh/bitbucket"
ssh-add -l
```

Use your actual key filenames. Run `ssh-add` on the host; Git in the container
authenticates through the forwarded socket. Private key files stay on the host.

The container keeps its own SSH configuration and `known_hosts` in its HOME
volume. On the first connection, verify the server fingerprint before
accepting it. Once trusted, it remains known after a container upgrade.

Systemd manages the agent's lifetime and restart when you use the service.
Container Bash preserves the forwarded agent instead of starting another one.

Stopping or restarting an agent, including after a reboot, clears its keys.
Systemd starts an empty agent and never asks for a passphrase. Run `ssh-add`
again to unlock your keys. For a stopped container after a host reboot, use
[restart after a host reboot](#restart-after-a-host-reboot).

If the agent socket is replaced while the container is still running, start
the host agent first, then recreate the container to refresh its socket mount:

```bash
docker compose up -d --no-build --pull never --wait --force-recreate
```

The existing HOME volume and host state mounts are retained.

### Everyday container and shared state

From the checkout, run:

```bash
docker compose up -d --wait
docker compose exec --user devcontainer dev fish
# Inside Fish:
tmux new-session -A -s work
```

`compose.yaml` defaults to `ghcr.io/surbanski-nr/dotfiles:latest` with
`pull_policy: always`, so each `up` checks the registry for that tag.
Development tasks build locally, then use `--pull never` when starting the
container. This keeps their newly built image selected instead of replacing it
with the published one.

Compose always mounts the host Neovim state, tmux-resurrect data, read-only
`~/bin` overrides and SSH agent. Neovim's ShaDa and Telescope history and tmux
saves can therefore follow you between the container and an online or offline
host installation.
The named HOME volume preserves Bash and Fish history, Kubernetes credentials and other
user files when the everyday container is replaced or upgraded. It contains
configuration links and additional mise installations. Bundled tools and
plugins remain in the image.

Shared paths follow the tools' defaults: Neovim uses `.local/state/nvim2`,
and tmux-resurrect uses `.local/share/tmux/resurrect`. The container's CLI tools
are managed by mise; `dotfiles-releases` belongs to host online/offline installations.

The workspace and shared state are bind mounts, not files stored in the HOME
volume. Each state bind covers just its target directory inside that volume;
the rest of `.local` remains private. Writes go to the host while the bind is
present. Recreating the container without that bind reveals the volume's
underlying directory and its own contents; it does not copy the host's state
into the volume.
The image prepares both state directories with write access, so they also work
without the host binds.

The state sources respect the host's `XDG_STATE_HOME` and `XDG_DATA_HOME`.
If the host still saves tmux sessions in `~/.tmux/resurrect`, change the
resurrect bind's source in `compose.yaml` to that directory; keep its container
target at `/home/devcontainer/.local/share/tmux/resurrect`. Saved working directories
must exist in both environments.

The SSH agent authenticates without copying private keys. The normal Compose
project name comes from the checkout directory. To stop the container while
keeping its HOME, run `docker compose down`. Add `--volumes` to also remove
that private HOME; the host bind directories remain.

Fish defines its environment, PATH, command shortcuts and terminal integrations
in Fish syntax. The devcontainer adds mise shims to PATH. The terminal
uses native zoxide navigation, Fish history, autosuggestions, fzf bindings and
the shared Oh My Posh theme. It inherits the SSH socket forwarded by Compose.
Use a Bash session for the Bash host diagnostic `dotfiles-check`. Neovim shell
commands use Bash.
`EDITOR`, `VISUAL` and `GIT_EDITOR` remain `vi`.
Compose sets `TERM=xterm-256color` for terminal applications.
`vim/setup` remains a manual helper in the checkout; setup scripts, releases
and images do not run or link it into HOME.
The tmux prefix remains `Ctrl+a`. If an outer host tmux uses the same prefix,
press `Ctrl+a Ctrl+a` before the inner tmux command. Leaving tmux keeps the
container running. Recreating it terminates its processes and tmux sessions.

`bstow` links `/opt/dotfiles/fish/.config/fish/config.fish` to the standard
user configuration path `~/.config/fish/config.fish`, just like the Bash files.
Put Fish-specific personal settings in `~/.extras.fish` and reload with
`source ~/.config/fish/config.fish` in Fish. Keep Bash personal settings in
`~/.extras`.
Compose sets `SHELL=${DOTFILES_SHELL:-/usr/bin/fish}` for programs choosing a
shell, and the entrypoint records it as the account's login shell. Scripts
retain their Bash/sh shebangs. `task devcontainer:enter` opens the selected
shell with `--login`.

To switch an existing instance to Bash, use the same host UID/GID and socket
settings as at startup:

```bash
export DOTFILES_SHELL=/bin/bash
docker compose up -d --no-build --pull never --wait
docker compose exec --user devcontainer dev sh -c 'exec "$SHELL" --login'
```

Store the override in the host environment or Compose's `.env` file.
Recreating updates the environment and login shell, so new tmux sessions use
Bash too. It terminates active sessions and retains HOME. No configuration
unlinking or manual `chsh` is needed. Unset the override and repeat `up` to
restore Fish. For just one Bash session, use
`docker compose exec --user devcontainer dev bash --login`.

Fish is installed through the official Fish 4 APT repository for Debian 13,
using HTTPS and a repository-scoped signing key. For terminal tests,
`task validate:fish` installs a separate pinned release from `validation.env`
into the checkout's `bin/` using the Fish archive recipe in `scripts/setup-recipes-lib`.
Online setup and offline releases use `tools.env`, which omits Fish.

Configuration lives in `/opt/dotfiles`, bundled mise tools in `/opt/mise`, Neovim
plugins and parsers in `/opt/nvim2`, and tmux plugins in
`/opt/tmux/plugins`. HOME contains configuration links created by `bstow`,
plus these directory links:

```text
~/.local/share/nvim2 -> /opt/nvim2
~/.tmux/plugins -> /opt/tmux/plugins
```

These links follow the selected image after an upgrade, while user state
persists. Docker copies the image's initial HOME into a new named volume.
If an upgrade adds, removes or renames configuration files, run ordinary
`bstow restow` inside that instance for the affected packages:

```bash
"$DOTFILES/bstow" -d "$DOTFILES" -t "$HOME" restow nvim2
```

New config packages also need links in an existing HOME volume. For example,
after upgrading to an image that includes Fish:

```bash
/opt/dotfiles/bstow -d /opt/dotfiles -t "$HOME" stow fish
```

Fish's default greeting and prompt after an upgrade can indicate that HOME
still contains its generated template instead of the configuration link.
If `~/.config/fish/config.fish` is a regular file, preserve it first, for example
with `mv -n ~/.config/fish/config.fish ~/.config/fish/config.fish.before-bstow`.
Then run the stow command above and reload with
`source ~/.config/fish/config.fish` in Fish. `bstow` preserves existing regular
files and reports conflicts; image upgrades do not replace personal configuration.

### Bash command-line editing

In Bash's default Readline Emacs mode, use these shortcuts at the prompt.

| Shortcut | Action |
| --- | --- |
| `Ctrl+W` | Delete backward to the previous whitespace-separated word boundary |
| `Alt+D` | Delete forward to the end of the current or next word |
| `Ctrl+U` | Delete from the cursor to the start of the line |
| `Ctrl+K` | Delete from the cursor to the end of the line |
| `Alt+B` | Move backward to the start of the current or previous word |
| `Alt+F` | Move forward to the end of the current or next word |

### Fish history

At each prompt, `history merge` picks up saved commands from other Fish
sessions using the same history name. Private sessions and disabled history
skip the hook. Fish's `history clear-session` uses the last merge as its
session boundary.

On Fish 4.1 and later, the first prompt and every 128 prompts thereafter check
`${XDG_DATA_HOME:-$HOME/.local/share}/fish/fish_history`. At 90,000 entries, the
check keeps the newest 10,000 in the active file and saves the rest in a private
`fish_history.d/history-*.fish` archive. The archive is written before replacing
the active file, under Fish's directory lock. Archives stay on disk until you
remove them. Fish still applies its own rules for repeated commands, and active
history searches only read the active file. You can run `shell-history.py archive-fish`
for a manual check. Fish archive and import writes need Python 3 and a local
filesystem where Fish takes the lock.

Run either command from Bash or Fish to import saved entries when needed.

```bash
shell-history.py bash-to-fish
shell-history.py fish-to-bash
```

For Bash, the script uses an exported `$HISTFILE` first, then
`$DOTFILES_SHELL_HISTORY`, and finally `~/.histfile`. For Fish it uses the
`fish_history` file. Use `--bash-file` or `--fish-file` to select a specific
file, including an archive. To select a
named Fish history, export `fish_history`. Imports add commands missing from
the destination and its archives. They keep timestamps and multiline commands
when the destination can represent them. Entries without a known date get an
epoch marker. The script reports skipped entries, such as Fish commands
containing a line that Bash would parse as a timestamp. Imports coordinate with the
dotfiles Bash history hook and Fish 4.1 or later. Close other writers when
importing into a live file used by an older or unconfigured shell.

### Share shell history with the host

By default, both histories live in the container's HOME volume. To share
history with Fish 4.1 or later on the host, create
`${XDG_DATA_HOME:-$HOME/.local/share}/fish` with `mkdir -p -m 700` and
uncomment the Fish history mount in `compose.yaml`. Fish then uses the host's
`fish_history` file in both environments when using the default history name.

To share Bash history with a host that uses the dotfiles Bash configuration,
close its Bash sessions and run this from the checkout in Fish or another
shell.

```bash
./scripts/shell-history.py migrate-bash
```

This prepares `${XDG_STATE_HOME:-$HOME/.local/state}/bash`, copies
`~/.histfile` and its archives if present, and keeps the originals. It
refuses to overwrite different files at the destination. Use `--bash-file`
if you previously set a custom history path.

Set `DOTFILES_SHELL_HISTORY` to the full path of the prepared Bash history
file in the host environment before starting Bash. For example, with the
default state directory, you can start a session from either Bash or Fish.

```bash
env DOTFILES_SHELL_HISTORY="$HOME/.local/state/bash/.histfile" bash --login
```

Uncomment both `DOTFILES_SHELL_HISTORY` and the Bash history mount in
`compose.yaml` to use that file in the container. An unset or empty
`DOTFILES_SHELL_HISTORY` defaults to `~/.histfile`.
After enabling either shell, use `task devcontainer:up` to build the updated
image and recreate the container. With a published image that includes the
change, use `docker compose up -d --wait` with your usual host UID/GID settings.
The directory mounts share the files, locks and archives and let rotation
replace active history files atomically.
Existing container history stays in the HOME volume. Save it separately first
if you want to import it into the shared history.

### Restart after a host reboot

For a container previously created with `docker compose up`, run this one-liner
on the host, beside the same `compose.yaml`, using the same user and Docker
context. It uses the fixed socket from [shared SSH agent](#shared-ssh-agent):

```bash
export SSH_AUTH_SOCK="${XDG_RUNTIME_DIR:-$HOME/.ssh}/dotfiles-ssh-agent.socket"; mkdir -p -m 700 "$(dirname "$SSH_AUTH_SOCK")" && { ssh-add -l >/dev/null 2>&1 || [[ $? -eq 1 ]] || { rm -f -- "$SSH_AUTH_SOCK" && eval "$(ssh-agent -a "$SSH_AUTH_SOCK" -s)"; }; } && ssh-add "$HOME/.ssh/github" && docker compose start && docker compose exec --user devcontainer dev sh -c 'exec "$SHELL" --login'
```

Use your actual key filename in place of `github`. The command starts or reuses
the host agent, unlocks the key, starts the existing container and opens its
selected login shell.
An empty agent returns status 1 from `ssh-add -l`, so it is reused. An unreachable
agent has its stale socket removed before a new agent is started.

The agent starts before the container because Docker binds the socket at
container startup. Starting a stopped container binds the current socket at
the original host path, including when the socket was recreated after reboot.

`docker compose start` retains the image, SHELL, UID/GID, Docker socket group and mounts
configured by the previous `up`. It needs no repeated UID/GID exports and does
not build or pull an image. HOME and shared host state are retained.
If you removed the container with `down`, or want to change its image or mounts,
use host preparation and `docker compose up` again.

### User IDs and ready images

Linux checks numeric UID/GID when accessing bind mounts. The host user can be
called `azureuser` and the container user `devcontainer`; the names do not need
to match. Compose defaults to `1000:1000`. On a regular Docker host, select your
IDs before starting an already built or downloaded image:

```bash
export DOTFILES_UID="$(id -u)" DOTFILES_GID="$(id -g)"
docker compose up -d --wait
docker compose exec --user devcontainer dev sh -c 'exec "$SHELL" --login'
```

The build prepares HOME and tools as root for the fixed `dotfiles` group
(GID 1000). The runtime account is created when the container starts, using the
selected UID/GID. `useradd --no-create-home` registers `devcontainer` without
creating, moving or changing ownership of HOME or host binds. The entrypoint
then runs the container command with the `dotfiles` and Docker socket groups.
It does not inherit the startup process's groups. Rootless uses the mapped
UID 0 described above.

The healthcheck reads only the account's UID, GID and HOME. Compose `--wait`
waits for account creation before opening a shell.

Always use `exec --user devcontainer` when opening another process: Docker exec
bypasses the entrypoint and otherwise starts it as root. `task devcontainer`
includes this option and detects host IDs for a regular daemon.

`task devcontainer:build` rebuilds tools and configuration for local development;
host user IDs are runtime settings. Copying only Compose to another host and
pulling the image is sufficient after host preparation.

Existing HOME files retain their ownership. If you move a populated volume to
a different UID, back it up and adjust that private volume's ownership or start
with a fresh volume. Host bind directories remain owned by the host user.

### Docker access and Kubernetes

Both containers use the host's Docker socket. kind, minikube and `docker run`
create sibling containers through that daemon. Access to the socket gives
access to its containers, volumes and permitted host mounts. A rootful daemon's
socket effectively grants root access to the host. A rootless daemon's socket
grants access within the permissions of the user running that daemon.

Compose uses host networking. Before Docker Engine 29.5, rootless host networking
uses the daemon's network namespace; RootlessKit forwards published ports to the
actual host. Since Docker Engine 29.5, `--network host` can use the actual host
network namespace. Rootless Kubernetes needs cgroup v2 and a Docker service with
cgroup delegation.

Inside Bash in the development container:

```bash
kind create cluster --name dev
# Rootless uses mapped UID 0, so minikube needs --force:
minikube start -p dev --driver=docker --container-runtime=containerd --force
cd "$DOTFILES"
task k9s
task k9s:clean
```

For a regular daemon's ordinary container user, omit minikube's `--force`.
Choose separate kind cluster names and minikube profiles for each instance.
Run k9s-preview in one instance at a time.

### Rootless Docker on the host

Rootless is an [official Docker Engine mode](https://docs.docker.com/engine/security/rootless/).
Both the daemon and containers run inside a user namespace. Container UID 0 maps
to the ordinary user running the daemon; other container IDs use that user's
subordinate UID/GID ranges. This differs from `userns-remap`, which keeps the
daemon running as host root.

#### Install on Debian or Ubuntu

These commands assume Docker CE is installed from Docker's official APT
repository. For a new host or an existing distribution `docker.io` installation,
first follow Docker's [Debian](https://docs.docker.com/engine/install/debian/)
or [Ubuntu](https://docs.docker.com/engine/install/ubuntu/) installation steps.
`setup-docker` installs Docker CE on a new host but deliberately keeps an
existing Docker installation, so it does not migrate `docker.io` for you.

Install the rootless helper and user-session prerequisites:

```bash
sudo apt-get update
sudo apt-get install -y \
  dbus-user-session \
  docker-ce-rootless-extras \
  slirp4netns \
  uidmap
```

Log in over SSH or through a normal login session as the intended ordinary user.
If `dbus-user-session` was newly installed, log out and back in first. The session
must provide `XDG_RUNTIME_DIR` and a working `systemctl --user` bus.
Check the mapping helpers and subordinate ID allocations:

```bash
command -v newuidmap newgidmap
cat /etc/subuid /etc/subgid
```

Your login must have at least 65,536 subordinate IDs in each file, for example
`azureuser:100000:65536`. The installer explains missing prerequisites, including
how to allocate ranges when they are absent. On Ubuntu 24.04 and later, the
APT installation uses the packaged AppArmor profile for `/usr/bin/rootlesskit`;
no global relaxation of user-namespace restrictions is needed.

#### Try a temporary daemon

You can test rootless without changing Docker contexts or stopping the system
daemon. Use Docker's `dockerd-rootless.sh` launcher: it prepares the user namespace
and its private `/run/docker`. Running `dockerd --rootless` directly skips that
preparation and can fail while the rootful daemon is running.

Run this as the ordinary user, in the same login shell throughout the test:

```bash
rootless_test_dir=$(mktemp -d /tmp/docker-rootless-test.XXXXXX)
printf '{}\n' >"$rootless_test_dir/daemon.json"
DOCKERD_ROOTLESS_ROOTLESSKIT_STATE_DIR="$rootless_test_dir/rootlesskit" \
  dockerd-rootless.sh \
    --config-file="$rootless_test_dir/daemon.json" \
    --data-root="$rootless_test_dir/data" \
    --exec-root="$rootless_test_dir/exec" \
    --pidfile="$rootless_test_dir/daemon.pid" \
    --host="unix://$rootless_test_dir/docker.sock" \
    >"$rootless_test_dir/daemon.log" 2>&1 &
rootless_test_pid=$!
```

Keep the test data outside `$XDG_RUNTIME_DIR`: the launcher's private `/run` can
introduce symlinks in root filesystem paths that the container runtime rejects.

Inspect the log with `tail -n 40 "$rootless_test_dir/daemon.log"`. Once it reports
`API listen`, check the daemon and run a container:

```bash
docker --host "unix://$rootless_test_dir/docker.sock" info
docker --host "unix://$rootless_test_dir/docker.sock" run --rm hello-world
```

The server's security options must include `rootless`. For the bind-mount example
below, use the same `--host` option with `docker run`. The temporary daemon has its
own socket, configuration and image/container data. Existing rootful containers
keep running.

When finished, stop only this daemon and remove its test data:

```bash
kill "$rootless_test_pid"
wait "$rootless_test_pid" || true
rootlesskit --net=host rm -rf -- "$rootless_test_dir"
unset rootless_test_dir rootless_test_pid
```

RootlessKit performs the removal inside the user namespace because image files
may belong to subordinate UIDs. This test does not install a service or change
the default Docker context.

#### Deploy the user service

Run the installer as the ordinary user, without `sudo`:

```bash
dockerd-rootless-setuptool.sh install --force
systemctl --user enable --now docker
sudo loginctl enable-linger "$(id -un)"
unset DOCKER_HOST DOCKER_CONTEXT
docker context use rootless
docker info
docker run --rm hello-world
```

`--force` allows installation alongside an active rootful daemon. It does not
grant host root privileges. `docker info` must show context `rootless` and
`rootless` under the server's security options. Lingering starts the user daemon
after a reboot and keeps it running after logout.

The user service is `~/.config/systemd/user/docker.service`, its configuration is
`~/.config/docker/daemon.json`, and data defaults to `~/.local/share/docker`.
Its socket is `$XDG_RUNTIME_DIR/docker.sock`. Use `systemctl --user restart docker`
to restart it and `journalctl --user -u docker` to inspect its logs.

#### Switch from the rootful daemon

Install and verify rootless as above before disabling the system daemon.
This creates a separate Docker installation with its own containers, images and
named volumes. Switching contexts does not move the existing devcontainer HOME.
The rootful data remains available when you switch back.

To copy the local development image while both daemons are running:

```bash
docker --context default image save ghcr.io/surbanski-nr/dotfiles:latest |
  docker --context rootless image load
```

Alternatively, pull or rebuild the image using the rootless context. If you want
to keep the old named HOME, stop its container and
[back up and restore the volume](https://docs.docker.com/engine/storage/volumes/#back-up-restore-or-migrate-data-volumes)
between the two contexts before starting Compose with rootless. Restore with
container UID 0 and `tar --no-same-owner`, so the restored files belong to the
rootless user. Shared host workspace, Neovim state and tmux saves stay at the same
host paths and need no copy.

When ready to replace the system daemon, stop it and its socket activation:

```bash
sudo systemctl disable --now docker.service docker.socket
```

This stops containers still using the system daemon. Follow
[host preparation](#host-preparation) to select the rootless socket and UID/GID 0
for Compose, then run `task devcontainer`. Rootless UID 0 is intentional here:
it maps to your host UID and can access your workspace and Docker socket.

#### Container root and host bind mounts

After verifying the rootless context, you can test a container with UID 0 and a
host `/root` bind mount:

```bash
docker run --rm \
  --user 0 \
  --network none \
  --mount type=bind,source=/root,target=/host-root \
  alpine:3.21.3 \
  sh -c 'id; ls -ldn /host-root; ls /host-root'
```

The bind mount itself can succeed. With the usual host ownership `root:root` and
permissions `0700`, listing or opening files below `/host-root` fails with
`Permission denied`; container root also cannot write there. An unmapped host
owner is commonly displayed as UID/GID 65534. A source below that directory,
such as `/root/example`, can fail before the container starts because the daemon
cannot traverse `/root`.

Mounting the host filesystem `/` has the same permission rules. World-readable
system files remain readable, and your own host files can remain writable.
Rootless protects host root privileges; it does not isolate your account's data
from a container that has bind mounts or access to its Docker socket. Even
`--privileged` stays within the rootless user namespace.

#### Return to the rootful daemon

```bash
systemctl --user disable --now docker
unset DOCKER_HOST DOCKER_CONTEXT DOTFILES_DOCKER_SOCKET
unset DOTFILES_UID DOTFILES_GID DOTFILES_DOCKER_GID
sudo systemctl enable --now docker.service docker.socket
docker context use default
docker info
```

The old rootful images and HOME volumes are still there. The rootless data is
also retained for a later switch back. Run the ordinary
[host preparation](#host-preparation) before starting Compose again.

### Image development and tests

Run `task dev` to edit this checkout in the development VM. Host versions remain
in `tools.env`; image CLI versions are in the root `mise.toml`. After changing
mise versions, regenerate the lock and qualify both installation paths:

```bash
task update:mise-locks
task validate
task test
task devcontainer
```

Skip `update:mise-locks` when only configuration changes. It regenerates the
root `mise.lock` with the Dockerfile's pinned mise. The lock task uses the
configured user IDs for its bind mount, including UID/GID 0 for rootless Docker.
Its temporary HOME lets signature verification cache trust roots even when
the numeric UID has no account in the build image.
It installs the uv, Python, Node and Go versions pinned in `mise.toml`, then
runs `mise lock` in the same disposable container. The first step accepts a new
pin before it has a lock entry. The lock records uv and Aube dependency graphs
alongside the pinned Python and npm tools.
Those generated files live under `.mise/locks` and Dockerfile copies them
alongside `mise.lock` for installation with `--locked`. The image makes them
readable by its runtime user because mise generates them with mode `600`.
Commit `mise.toml`, `mise.lock` and the generated `.mise/locks` files together.
Edit the TOML and regenerate the lock; do not edit generated files by hand.
`task test` runs `test:offline`, then `test:devcontainer`. The offline part requires
a clean committed checkout so the archive matches its recorded source commit.
Image builds and `task test:devcontainer` accept uncommitted changes.
Mise remains installed in the runtime image; use `mise` directly from its Fish shell.
Mise installs the CloudNativePG plugin from its official GitHub release.
Run `kubectl cnpg version` to check the installed plugin. It uses the same
upstream archive as the Krew index.

Mise supports several installed versions of one tool. The first entry in its
TOML array is the default. Keep the retained kubectl versions aligned with
`tools.env`: 1.37.4, 1.34.13 and 1.31.14. With a one-minor version skew
in either direction, these clients cover API servers from 1.30 through 1.38.
See the [Kubernetes version skew policy](https://kubernetes.io/releases/version-skew-policy/#kubectl).

Host installations and the devcontainer use Helm 3.22.2.
The 2.6.1 record in `tools.env` belongs to the separate `helm-schema` plugin.

The image applies Debian package updates at build time. Mise builds actionlint,
kubeconform, kubectx, kubens and yamlfmt from their pinned releases with the
image's Go toolchain so these binaries pick up Go standard library fixes.

Inside the container, select an installed version explicitly for one command:

```bash
mise exec kubectl@1.34.13 -- kubectl version --client
mise exec helm@3.22.2 -- helm version --short
```

To save a personal default for future shells and container recreations:

```bash
mise use --global kubectl@1.34.13
mise use --global helm@3.22.2
```

Mise saves these choices in `~/.config/mise/config.toml`, inside the named HOME
volume. The image defaults remain in `/etc/mise/config.toml`, and bundled tools
stay in `/opt/mise`. Additional versions installed with `mise use` go into
`~/.local/share/mise`, so HOME preserves their binaries too. Changing the image
updates its defaults for tools that you have not overridden.

A project's `mise.toml` takes priority over global defaults. To force a version
even in projects with their own configuration:

```bash
mise use --override kubectl@1.34.13
```

That selection is saved in `~/.config/mise/config.override.toml`. Remove your
selection to return to the project or image default:

```bash
mise use --global --remove kubectl
mise use --override --remove kubectl
```

List available, installed and currently selected versions:

```bash
mise ls-remote kubectl
mise ls-remote kubectl 1.34
mise ls --installed kubectl
mise ls --current kubectl
```

Or select it for commands in the current Fish session, including a tmux pane:

```fish
set -gx MISE_KUBECTL_VERSION 1.34.13
set -gx MISE_HELM_VERSION 3.22.2
# Restore the image defaults:
set -e MISE_KUBECTL_VERSION
set -e MISE_HELM_VERSION
```

Use these variables with the image's mise shims. The host installation's
`KUBECTL_VERSION` and `HELM_VERSION` belong to its offline launchers.

`task devcontainer` uses the everyday `compose.yaml`: it builds without cache,
starts the container and opens a login Fish shell. Exiting leaves the container
running, just as `task dev` leaves its VM running and `task k9s` leaves its cluster
running. These development tasks do not run tests.

The individual development tasks also use `compose.yaml`:

- `devcontainer:build` builds the local `latest` image without cache.
- `devcontainer:up` calls that build task, then starts the container.
- `devcontainer:enter` opens the selected login shell in the running container. `devcontainer` calls it after startup.
- `devcontainer:clean` removes the container and retains its HOME volume and shared host state.

`task test:devcontainer` uses `compose.test.yaml` to build `dotfiles:local`, start
its separate container and run functional checks. Task's `defer` removes that
container even when build, startup or tests fail. Its project is `dotfiles-test`.
The service uses `pull_policy: never` for the locally built image, including
one-off UID/GID probes. This also works with the image's Compose 2.26, whose
`run` command has no `--pull` option.
HOME, Neovim state, tmux saves and `bin` live in its disposable filesystem, with
no persistent volume, host workspace or SSH agent. It shares only the Docker
socket. The everyday container can keep running while you test another tool version.

Dockerfile owns installation: apt packages, mise, pinned tmux plugins,
configuration links and Neovim dependencies. Add a new image CLI tool to
`mise.toml` or the apt list. Neovim's LSP, formatter, linter and parser
configuration controls its editor dependencies. The devcontainer installs the
CLI tools with `mise install --locked`, starts Nvim2 with
`NVIM2_TOOL_PROVIDER=mise` and builds the parsers using
`:Nvim2ParsersInstallSync`. The image derives its plugin lock from the shared
lockfile by removing the Mason plugins. Connected and offline host installs
use Mason and `:Nvim2ToolsInstallSync`.

Mise installs the pinned tmux binary. Interactive Fish and Bash add the mise
shims to `PATH`, so you can run `tmux attach` from either shell. Debian supplies
terminfo, including `tmux-256color`. The config loads plugins pinned in
Dockerfile from `/opt/tmux/plugins` without TPM.

Azure CLI (`az`), AWS CLI (`aws`), Claude Code (`claude`), Codex (`codex`),
GitHub Copilot CLI (`copilot`) and GitHub CLI (`gh`) are included through mise.
Their image versions are pinned in `mise.toml`; regenerate `mise.lock` with
`task update:mise-locks` after changing them. These additions apply only to the
devcontainer and leave the host online/offline tool lists unchanged.

The apt list covers the runtime commands from `system.env`, including Debian
tools such as `ip` and `vi`. It also installs Midnight Commander and the
Docker and Compose clients. It does not reproduce the complete host setup
list: the image uses mise installations and needs neither a systemd service
nor a Docker daemon. Host libraries used only to compile asdf tools are also
unnecessary; `build-essential` and `pkg-config` remain for editor dependencies.

Dockerfile steps use `RUN` with `&&` and line continuations. Each tmux plugin
has its own step. Neovim installs in headless Ex mode so installation errors
fail the build.

In the devcontainer, the locked uv environment for `ansible-lint` exposes
the `ansible-core` commands on PATH. The debugger uses `debugpy-adapter`
from mise and chooses the interpreter for the program from the project.
TypeScript 7 provides the devcontainer's language server through
`tsc --lsp --stdio`. Neovim uses a project's TypeScript 7 or newer when
available and falls back to the version pinned in mise. Host installations
use the Mason-managed TypeScript Language Server.
The devcontainer runs `eslint` after save through `nvim-lint`. It prefers the
executable in the project and falls back to the version pinned in mise.

In offline builds, Mason's `bin` exposes three links for
`ansible`, `ansible-config` and `ansible-playbook`. The connected
Ansible LSP receives the Mason virtual environment in its `cmd_env.PATH`.

`tests/container_tools_runner.sh` runs inside the image via
`test:devcontainer`. It uses the functional cases under `tests/tools/` shared
with `tests/offline_tools_runner.sh`, plus the full Nvim2 runner. It checks tool
behavior, locked mise installations, Bash history, Fish PTY sessions with fixtures and
real image integrations, tmux configuration and plugins, and Neovim from tmux Fish.
The test container defaults to UID/GID 1001
to exercise a ready image with non-default host IDs. It also checks writable
HOME and tool directories, runtime groups and SSH account lookup.
It also starts a private test agent, adds a temporary key from one Bash shell
and verifies signing from Bash and Fish after reload and from a tmux Fish pane.
It also executes Bash syntax through Neovim's shell command interface from Fish.
This check uses no host SSH keys or host agent.
Before the full checks, short-lived containers also check startup with GIDs
1000 and 0, which already exist in the image. UID/GID 0 checks account startup.
Testing the actual rootless daemon requires
[rootless Docker on the host](#rootless-docker-on-the-host).
Shared runtime requirements come from
`SYSTEM_RUNTIME_COMMANDS` in `system.env`. CLI version probes come from
`TOOL_CHECKS` in `tools.env` and `SYSTEM_PROBES` in `system.env`;
the image's mise tool selection remains in `mise.toml`.
Kubectl and Helm functional checks run for every configured image version.
Mason expectations come from the enabled Neovim configuration through its
existing runner. There is one image tools runner; Task invokes it directly.

`k9s_preview_test.sh` uses fakes by default to check failures and recovery;
its explicit `integration` mode runs `task k9s` through the current login shell
and opens the real k9s TUI on kind. Its private fixture copies only the required
source directories, without validation binaries or build caches. It uses tmux
with an empty configuration solely to supply a terminal and capture TUI output;
tmux configuration and plugins are checked by `tests/tools/tmux.sh`.
After `task test:devcontainer` has built the image, start a fresh test container
for the real preview check:

```bash
docker compose --file compose.test.yaml up -d --no-build --wait
docker compose --file compose.test.yaml exec --user devcontainer dev \
  fish --login -ic 'bash /opt/dotfiles/tests/k9s_preview_test.sh integration'
docker compose --file compose.test.yaml down
```

The test removes its own kind cluster and retains logs inside the container
until Compose removes it. Functional checks run locally after building; the
image publication workflow builds and publishes the image.

### Published images and release Compose

`.github/workflows/dotfiles-image.yml` runs on Ubuntu 26.04, independently of
the offline package workflow. Publishing a GitHub release or manually selecting
an existing release tag starts the workflow. It resolves the GitHub release ID
and checks out that release's commit, including on manual runs. Starting on
`release.published` ensures the release already exists
when assets are attached. Both workflows use this event for `dotfiles-*`
releases; pushing a tag alone does not start either workflow. They can run in
parallel because the image workflow attaches `compose.yaml` and its checksum,
while the offline workflow attaches platform archives and the standalone
manager. Manual runs also require an existing release. If GitHub's API returns
HTTP 404 for the release lookup, both preflights make up to six attempts,
waiting 10 seconds between them to allow for API visibility delays. Other API
errors fail immediately; a release still missing after the final attempt also
fails preflight instead of silently skipping publication.
The image workflow publishes the image as
`ghcr.io/surbanski-nr/dotfiles:COMMIT`, with the full commit SHA, and updates
`latest` to that same image. If GitHub Packages already contains the commit tag,
the workflow skips building and publishing the image. Neither the commit tag
nor `latest` is changed on reruns. The workflow delegates release checks and
missing Compose uploads to `scripts/dotfiles-image-ci`, as the offline workflow
does with `scripts/dotfiles-release-ci`.
The `ci/` prefix in both workflows is their checkout directory, rather than
another script directory in the repository.

It attaches missing `compose.yaml` and `compose.yaml.sha256` assets to that
release ID, preserving existing files. A missing checksum is calculated from
the existing Compose; a missing Compose is checked against an existing checksum
before upload. `task validate:workflows` tests publication and recovery with
mocked GitHub and Docker clients. This generated Compose uses the exact commit
image and omits the local build instruction, so it can run outside a checkout.
Download it into its own
directory, after the host preparation above:

```bash
mkdir -p "$HOME/dotfiles-container"
cd "$HOME/dotfiles-container"
gh release download dotfiles-SHORT_SHA --repo surbanski-nr/dotfiles \
  --pattern 'compose.yaml*'
sha256sum --check --strict compose.yaml.sha256
docker compose up -d --wait
docker compose exec --user devcontainer dev fish
```

The repository Compose follows `latest`; the release Compose stays on its
commit. To upgrade or roll back a release installation, replace Compose with
the file from the desired release and run `docker compose up -d --wait` again.
The named HOME and host state mounts are retained.

After first publication, set the GHCR package visibility to public in GitHub
Packages. Public container images are free under the
[GitHub Packages billing policy](https://docs.github.com/en/billing/concepts/product-billing/github-packages).
For transport without registry access:

```bash
docker save ghcr.io/surbanski-nr/dotfiles:COMMIT | gzip > dotfiles-image.tar.gz
gzip -dc dotfiles-image.tar.gz | docker load
```

### Image provenance in GitHub Packages

GitHub Packages can display both `linux/amd64` and `unknown/unknown` under one
image tag. `linux/amd64` is the runnable image. BuildKit also attaches a small
JSON document describing the build, called a provenance attestation, in the
SLSA format. Its manifest uses `unknown/unknown` because these metadata have no
operating system or architecture.

The current record contains:

- the Dockerfile and BuildKit Dockerfile frontend;
- the source repository and exact Git commit;
- the pinned Debian base image and its SHA256 digest;
- the builder platform, build start and finish times, and invocation ID.

For example, this is a fragment of `runDetails.metadata` from a published build:

```json
{
  "buildkit_metadata": {
    "vcs": {
      "revision": "286e3dbe833d6b0f3db75d73a97d6ac835f44f95",
      "source": "https://github.com/surbanski-nr/dotfiles"
    }
  },
  "startedOn": "2026-11-15T10:33:15.793894907Z",
  "finishedOn": "2026-11-15T10:38:35.503105717Z"
}
```

The dependency list in this record contains only the pinned Debian base image.
Packages installed by apt and tools downloaded by mise or Mason are not
enumerated individually.

Read the complete provenance without pulling the image layers, replacing
`COMMIT` with the image's full commit tag:

```bash
docker buildx imagetools inspect \
  ghcr.io/surbanski-nr/dotfiles:COMMIT \
  --format '{{json .Provenance}}'
```

The digest shown for `unknown/unknown` identifies the metadata manifest.
To pull the runnable image, use the commit tag, the image index digest, or the
`linux/amd64` manifest digest.

## Development VM host (LXD)

The `task dev` workflow requires an initialized LXD installation. On a new
Debian 13, Ubuntu 24.04 or Ubuntu 26.04 x86-64 host, run:

```bash
./setup-lxd
```

The script installs the LXD snap from the channel in `system.env`, initializes
the `default` pool with the `dir` backend and the `lxdbr0` bridge, and adds the
invoking user to the `lxd` group. The group grants root-equivalent access.
The script skips installation with a warning if the host is unsupported or
cannot open `/dev/kvm`. If the host is itself a VM, enable nested virtualization
in its hypervisor.

Log out and back in to apply group membership and the Snap executable path.
Check the installation and open a development VM:

```bash
lxc info
lxc storage list
lxc network list
bash scripts/install-validation-tool task
./bin/task dev
```

`setup-lxd` leaves an existing installation unchanged. Pass `DEV_PROJECT`,
`DEV_STORAGE` and `DEV_NETWORK` to the task when your installation uses values
other than `default`, `default` and `lxdbr0`. Platform images and the default OS
are configured in `platforms.env`.

When Docker starts before LXD, including after a reboot, Docker's forwarding
policy can block outbound traffic from LXD guests. For hosts that run both,
see the [LXD and Docker firewall notes](https://documentation.ubuntu.com/lxd/stable-5.21/howto/network_bridge_firewalld/#prevent-connectivity-issues-with-lxd-and-docker).

`DEV_CPUS`, `DEV_MEMORY` and `DEV_DISK` at the top of `Taskfile.yml` set the
resources for new VMs: 8 CPUs, 16 GiB RAM and an 80 GiB disk. Override them
for one new VM with:

```bash
./bin/task dev DEV_CPUS=4 DEV_MEMORY=8GiB DEV_DISK=40GiB -- ubuntu2404
```

Reopening an existing VM preserves its resources. To increase CPU allocation
without restarting it, run these commands on the LXD host, replacing
`VM_NAME` with its name from `lxc list`. Linux may leave hotplugged CPUs
offline, so the second command brings them online and prints the usable count:

```bash
lxc config set VM_NAME limits.cpu 8
lxc exec VM_NAME -- bash -c '
  set -euo pipefail
  for cpu_online in /sys/devices/system/cpu/cpu*/online; do
    if [[ $(<"$cpu_online") == 0 ]]; then
      printf "1\n" >"$cpu_online"
    fi
  done
  nproc
'
```

If a guest under nested virtualization logs RCU stalls, missing timer wakeups
or `soft lockup` before losing the shell or restarting, test a fixed host CPU
set. This helped on the Azure host used for development; a larger numeric CPU
limit alone did not. The range `0-7` keeps eight vCPUs, starts them together and
pins each to a host CPU. Check that those CPU numbers exist on your host:

```bash
lscpu --extended=CPU,ONLINE
lxc stop VM_NAME --timeout 30
lxc config set VM_NAME limits.cpu 0-7
lxc start VM_NAME
```

This is a setting for that VM, not a Taskfile default. To return to an ordinary
CPU count, stop the VM, set `limits.cpu` to `8`, then start it again.

Each checkout and platform has its own persistent VM. The guest account is
`devvm`, with the checkout owner's numeric UID/GID. If an image or an older VM
already has an account with that UID, preparation renames it and preserves its
existing HOME path and files. Close existing sessions and user services for that
account before the first rename. Exiting the shell keeps the VM running. A PAM
login supplies the systemd user session needed by the shared SSH agent after
the Bash/SSH configuration has been installed.

`scripts/dev-vm-setup` does not set a root password. In the Debian cloud image,
root's password is locked in `/etc/shadow`; there is no default root password.
The bootstrap writes `devvm ALL=(ALL) NOPASSWD: ALL` to
`/etc/sudoers.d/dotfiles-dev`, so `devvm` can open a root shell with `sudo -i`.
The VM runs a full guest OS, and `task dev` opens Bash as `devvm`.
Docker installed by `setup-docker` uses the regular system daemon; rootless
Docker requires separate configuration.

Remove a development VM, including its private guest HOME and disk, with:

```bash
./bin/task dev:clean
./bin/task dev:clean -- ubuntu2404
```

Cleanup selects the current checkout, configured LXD project and platform. It
refuses ambiguous matches and unexpected checkout mounts.

## Connected machine

Clone the repository, then run:

```bash
cd "$HOME/github.com/surbanski/dotfiles"
./setup-system
./setup-tools
# Project runtimes used by the current Neovim features:
./setup-asdf terraform nodejs terragrunt
./dotfiles-release set online
# Additional packages outside the managed installation:
./bstow --dry-run -v -t "$HOME" stow \
  mc gnupg codex
./bstow -v -t "$HOME" stow \
  mc gnupg codex

source "$HOME/.bashrc"
hash -r
# Install the configured editor tools and parsers once, or after changing them:
nvim --headless '+Nvim2ToolsInstallSync' '+qa!'
dotfiles-check
```

Both flows publish managed commands through the same selection:

```text
~/dotfiles-releases/
  current -> online or dotfiles-COMMIT
  online/
    bin/                  command links and optional asdf shims
    tools/                retained versions and complete runtime trees
    dotfiles -> CHECKOUT   editable repository configuration
    state/                installer ownership records
    config/ and share/    editor configuration and data, tmux plugins
    release.env           generated TOOLS selection and version metadata
  dotfiles-COMMIT/         prepared offline package with a frozen checkout
```

The repository's public manager is `./dotfiles-release`. If an existing online
installation's manager link still points to its former `scripts/` location,
update that link once before running `setup-tools` again:

```bash
readlink "${DOTFILES_RELEASE_ROOT:-$HOME/dotfiles-releases}/online/bin/dotfiles-release"
# If it prints ../dotfiles/scripts/dotfiles-release:
ln -sfn \
  ../dotfiles/dotfiles-release \
  "${DOTFILES_RELEASE_ROOT:-$HOME/dotfiles-releases}/online/bin/dotfiles-release"
```

Use an absolute `DOTFILES_RELEASE_ROOT` to relocate the whole store. Both
connected installers always write `online`, even while an offline package is
selected. Setup prepares tools; `./dotfiles-release set online` selects
them and links base Bash, Git, SSH and Vim configuration plus selected tools'
configuration into HOME. The same manager handles offline selection, backups,
recovery and uninstall. Online configuration follows edits and pulls in the Git
checkout; offline configuration stays frozen. Online editor data is retained
when switching away and back.

Activation saves existing files or directories as `<path>.before-dotfiles-release`
and refuses conflicting backups and unsafe parent paths. This includes existing
Bash startup files and SSH configuration. Review the saved originals when
merging local settings. Additional `bstow` packages keep their own ownership and
conflict checks.

`~/bin` contains your executable overrides in both flows. The installers do
not publish tools there. After preparing `online`, use
`dotfiles-release set online`, `dotfiles-release set ID`,
`dotfiles-release health [ID]` and `dotfiles-release uninstall [ID]`.
`dotfiles-check` delegates to the selected installation's health checks.

### Moving from the former connected layout

Stop older installers before using the shared store. Review old `~/bin` links
and payloads: they now take priority as user overrides. Move or remove only the
old managed entries you identify, retaining personal scripts and overrides.
The new installers create fresh ownership records under `online/state`; they
do not adopt old payloads or delete old XDG state.

Older offline packages using `OFFLINE_TOOLS` must be rebuilt. If you need to
remove one, use its original manager before selecting `online`. The current
manager accepts the current metadata layout rather than keeping a permanent
compatibility path.

Interactive Bash shells preserve a working inherited agent, including SSH
forwarding. Otherwise they use the fixed socket of `dotfiles-ssh-agent.service`.
Starting the user service is idempotent, so Bash and tmux panes using this
socket share keys added in any one of them. The service waits for ssh-agent's
parent to create the socket before reporting that startup has finished, so
the start/export command can be followed by `ssh-add` or Compose immediately.
The managed SSH config selects `~/.ssh/github` and `~/.ssh/bitbucket`.
Enter the passphrase in a terminal with `ssh-add ~/.ssh/github ~/.ssh/bitbucket`,
or on the first SSH connection, which
adds the key automatically. Systemd starts the empty agent and never prompts
for passphrases. Keys remain unlocked only until the agent stops; restarting
the agent or rebooting requires adding them again. User lingering is not
enabled automatically. Activation backs up a pre-existing `~/.ssh/config`;
review it before relying on the managed host settings.

Both deployment flows default to `~/.histfile` for interactive Bash history.
Set `DOTFILES_SHELL_HISTORY` in the shell environment to select a different
file. The default path is outside the repository and release payloads. Before
each prompt, synchronization takes `"$HISTFILE.lock"` and uses `history -a`
to append this shell's new commands.
After a successful save, `history -c` clears only the in-memory list and
`history -r` reloads the shared file. This avoids missed or duplicated entries
when several shells append between prompts, including after archiving. A
failed save leaves commands in memory; an unset or empty `HISTFILE` disables
synchronization. The first prompt accepts a missing history file when there
are no commands to save; the first command creates it. Normal exits append
under the same lock and disable Bash's
implicit exit write. A failed append, or a failed exit lock, also preserves a
private `~/.histfile-unsaved.*` memory snapshot (or a temporary-directory fallback)
and prints its path. Review that copy manually; it is not merged automatically.
Bash can reset its pending-entry counter even after a failed disk write, so
this copy protects commands that a later refresh could otherwise discard.
If both recovery locations fail, refresh keeps the memory list until a copy
can be saved; repeated sourcing does not remove that protection. If storage
still cannot accept a copy at exit, the warning cannot guarantee recovery.
Reloading `.bashrc` preserves unrelated prompt and EXIT hooks without adding
duplicates or changing the exit status. These are hooks from other shell
integrations, such as zoxide and Oh My Posh, or your own `~/.extras` cleanup
commands; they belong to the same shell, not to other users.

No systemd service or timer is used for history. At the first prompt and then
at most once every five minutes per shell, `scripts/bash-history-archive`
checks the shared file under the same lock. At 90000 or more entries it archives
the oldest 80000 into a private `history-*.hist` file under `"$HISTFILE.d"`
and leaves every remaining entry, including any threshold overshoot.
Timestamps and multiline commands stay together. The archive is fully written
and flushed before atomically replacing the live file. A failed check warns and lets
synchronization continue; an interruption between publication and replacement
can leave duplicate entries in an archive, not lose their only copy. Archives
are retained without an automatic expiry policy and do not appear in Up-arrow
searches. Inspect them with `less "$HISTFILE.d"/history-*.hist`, or run a manual
check with `bash "$DOTFILES/scripts/bash-history-archive" "$HISTFILE"`.

The per-prompt archive trigger is only a Bash time comparison, not a file count.
Each actual check has a 20-second deadline. Writer locks wait up to two seconds
and archive locks up to five seconds. `HISTSIZE=100000` bounds only memory;
`HISTFILESIZE=-1` prevents Bash's line-based truncation from deleting unarchived
commands. Close or reload every older shell before relying on coordinated
archiving: older writers do not take this lock. Unsaved commands in a forcibly
killed shell cannot be recovered. Do not remove the lock file to bypass a lock.

Commands beginning with a space are omitted, consecutive duplicates are
skipped, and older repetitions are removed from the in-memory list when
recording commands with `HISTCONTROL=ignoreboth:erasedups`. Imported entries are
not filtered, so repeated executions already saved in the shared file can
reappear after a refresh. Synchronization does not deduplicate the file.

`tools.env` owns tool lists, release records, version checks and asdf/tmux
plugin pins. It stores direct releases in `TOOL_RELEASES`. Each tool has ordered
`version|full_URL|SHA256` records, and the first record is the default. A
required default without an artifact is an error, with no fallback to a later
record. Actionlint, ShellCheck and Task are also regular development tools;
their records supply connected setup and offline releases. `dotfiles-check`
checks this development catalog. Repository validation has independent pins
in `validation.env`. Mason ShellCheck remains an independent editor pin.
`ASDF_PLUGINS` and `TMUX_PLUGINS` both map plugin names to `repository|commit`.
Git plugins use commit identity, not an archive version or a separate SHA-256
ownership record.

Yamllint has no prebuilt executable archive. Repository validation installs
the exact `YAMLLINT_VERSION` from `validation.env` with pip in an isolated
venv. Offline releases use the Nvim Python lock and expose that executable
in `release/bin`.

`TOOLS` and `OFFLINE_RELEASE_TOOLS` are the authoritative tool lists, with
one tool per line. Each includes tmux-sensible, tmux-resurrect and tmux-continuum
as separate Git-backed tools, in startup order. The tmux binary remains a
separate source-archive tool. Both include `fd`, installed from its verified official
Linux musl archive rather than an OS package. GNU `find` remains a system
prerequisite for scripts that depend on its semantics.

Both lists must contain at least one tool. An empty list is a configuration
error and stops setup before installation. A single tool is supported, subject
to the explicit offline dependencies below.

Both lists include Mike Farah's yq `4.52.4` as the verified upstream Go
binary, independently of the Python package also named yq.

Both lists also include the full official Go SDK, verified with its
upstream SHA-256. Connected setup keeps it under `online/tools/go-VERSION` and selects
`go` and `gofmt` together with relative links. The SDK includes its compiler,
tools and standard library. No asdf Go plugin or OS Go package is required.

`setup-tools` downloads and installs direct online tools from these exact
official release records. Python runtime management delegates to uv as described
below. It supports only connected installation; offline
deployment uses the complete release described below. Without names, it
installs all of `TOOLS`, including kubectl, Helm and the three tmux plugins.
It announces each tool and version before installation, along with Python and
tmux plugin operations, so long-running steps are visible.
A named `./setup-tools tmux` request installs only the binary; plugin names are
selected independently. Optional online
`setup-asdf` reads runtime versions from the same catalog, but plugin repository
and commit data from `ASDF_PLUGINS`, whose keys are also the supported tool
list and the alphabetical no-argument install order; plugin downloads and
verification remain asdf's responsibility. It selects the first version for
each runtime as the home default. A project `.tool-versions` file continues to
override those defaults.
`setup-asdf` reuses only binaries whose SHA256 matches its installation record.
Existing binaries or links without that record are rejected without being
changed; there is no automatic adoption.

Entry scripts explicitly source the sibling libraries they use and coordinate
their calls. There is no chain of implicit library imports:

- `scripts/setup-lib` supplies configuration loading, common errors,
  prerequisites, list membership, locking and cleanup. `report_error()` returns
  failure; the caller decides whether to return, recover or end the process.
- `scripts/setup-catalog-lib` validates tool catalogs, selects release
  and Git plugin records, and writes tool metadata from those records.
- `scripts/setup-recipes-lib` describes artifact layouts and prepares concrete
  payloads: hashing, extraction, executable checks and source compilation.
  It receives the version, asset name, digest and paths from its caller.
- `scripts/setup-tools-lib` declares shared command, dependency, configuration,
  metadata-field and payload rules, and checks tool inventories.
- `scripts/setup-online-lib` manages the connected store, its lock, directories
  and publication. The caller supplies the checkout and prepared metadata.
- `scripts/setup-system-lib` validates platforms and owns OS detection and
  package roles.
- `scripts/setup-tmux-lib` installs and verifies tmux Git checkouts using the
  repository and commit supplied by setup-tools or the builder.
- `scripts/dotfiles-release-lib` supplies shared release metadata parsing,
  verification and health checks. The `dotfiles-release` CLI owns activation
  transactions, rollback, uninstall and its process lifecycle.

For kubectl, the entry script selects a catalog record, downloads its URL and
passes its version, asset and SHA-256 to the recipe. Shared tool rules declare
the `kubectl` command and `KUBECTL_VERSIONS` field. The entry script then
publishes the prepared payload and metadata. Node's additional npm archive and
tmux's Git pins are also selected explicitly by their entry scripts.
Libraries can reuse common helpers; catalog validation does not call recipes,
and recipes do not select catalog records.

`load_config(PATH)` in `scripts/setup-lib` reads trusted Bash configuration from
an explicit repository or source-snapshot path. Entry scripts use it for
`tools.env`, `validation.env`, `system.env` and `platforms.env`, then call the
appropriate library to validate or select their data. Generated package
`release.env` is parsed as strict metadata by `dotfiles-release-lib`; it is never
sourced as code.
There is no configuration registry or cache. Sourcing a library only defines
functions; it does not set shell options, initialize installer state, register
traps or load configuration. Entry scripts own those decisions.
Asdf still installs its own executable and delegates plugins/runtimes to asdf.
The standalone manager embeds common runtime checks, without online installers
or artifact recipes.

Edit OS package lists and their expected commands in `system.env`. Common
runtime packages are included in every role; build and setup roles add
their own common and distribution-specific packages. These packages have no
version pins and use the current apt/dnf repository candidates. The same file
lists commands each connected entry point requires before installation.
Package names and command names are separate, since packages such as
`diffutils` provide commands such as `cmp`. Amazon Linux's full GnuPG swap
remains part of the connected installation procedure.
Host setup and the offline builder share package lists. The builder stops on
package-manager errors and passes `--no-install-recommends` to APT.

The runtime role is the minimal OS baseline for running a prepared offline
release, including OS-managed jq for JSON schema overlay merges. Normal setup
inherits jq too; it is not a second bundled CLI. The build role adds compilers
and libraries for disposable release builders. The setup role adds download
and verification tools, interactive utilities such as mc, and headers for
remaining asdf runtime builds and native project dependencies. Use
`./setup-docker` to prepare a Docker host for local containers and release builds.

`TOOL_CHECKS` in `tools.env` maps command names to
`release_metadata_field|version_arguments` for `setup-tools`, shell diagnostics
and release runtime checks. Arguments are whitespace-separated; empty arguments use
`--version`. The metadata field is empty for kubectl and Helm, whose retained
versions are checked through separate lists. Commands such as `node` and `uvx`
have their own entries even when their releases share a tool record. The
builder embeds this map, the shared rules from `scripts/setup-tools-lib` and
checks from `scripts/dotfiles-release-lib` in the standalone manager, alongside
the runtime OS configuration and common setup helpers, so it works outside the
checkout. Edit the repository sources and rebuild; do not edit generated
managers.

Kubectl and Helm are installed directly by `setup-tools`, not `setup-asdf`.
You can select just those tools:

```bash
./setup-tools kubectl helm
"$HOME/dotfiles-releases/online/bin/kubectl-1.31.14" version --client
"$HOME/dotfiles-releases/online/bin/helm-3.22.2" version --short
```

Versioned installations remain in `online/tools`. For each requested tool, setup
installs every catalog version, then points the relative canonical command links
at the first record. `setup-tools: selected NAME VERSION` reports that link
selection. `setup-tools: reuse NAME VERSION` means the recorded installation
passed its integrity check and needs no download or rebuild.

To change the default, move the desired complete record first in
`TOOL_RELEASES[TOOL]` in `tools.env`, then rerun `./setup-tools TOOL`. Running
setup from an older reviewed repository revision can also select a retained
version. For a temporary change, point the link at an already installed version:

```bash
readlink -- "$HOME/dotfiles-releases/online/bin/kubectl"
ln -sfn -- ../tools/bin/kubectl-1.31.14 "$HOME/dotfiles-releases/online/bin/kubectl"
kubectl version --client
```

The next `./setup-tools kubectl` restores the first catalog record. Connected
setup uses ordinary symlinks; `KUBECTL_VERSION` and `HELM_VERSION` affect only
the [offline client launchers](#selecting-a-bundled-kubernetes-client).
Terraform and Terragrunt use optional `setup-asdf` in this connected flow.
Htop and tmux are compiled by `setup-tools` from their checksum-verified
official source archives. Those pinned upstream releases provide source archives
rather than Linux executables; building against the host libraries keeps the
catalog versions independent of apt/dnf package candidates.
The Go SDK is a direct setup tool so the editor and
offline builds use the same reviewed runtime. The offline package uses Node 24,
the last LTS line that includes the Corepack command. The devcontainer pins
its Node version independently in `mise.toml`.

### Python through uv

`./setup-tools python` installs the pinned uv/uvx pair and every Python version
listed in `TOOL_RELEASES[python]`. The first record sets uv's global default in
`${XDG_CONFIG_HOME:-$HOME/.config}/uv/.python-version`. uv uses its own
release-frozen download catalog and verifies its prebuilt standalone Python
downloads; the Python archive URL and SHA-256 in `tools.env` continue to supply
the immutable offline build. No Python compilation or asdf plugin is needed.
The shared online and offline Python pin has to be available in the pinned
uv release. It uses Python 3.14 while the pinned offline Mason `ansible-lint`
needs a private `dataclasses` symbol removed in Python 3.15. Normal
`./setup-tools` includes this step.

Offline metadata records the standalone build date as `PYTHON_BUILD`, derived
from the default Python archive URL. It has no separate pin in `tools.env`.

Setup never edits project `.tool-versions`, `.python-version` or dependency
files. uv does not read asdf's Python entries. Existing uv project pins and
`requires-python` constraints still take precedence over the global default;
without those project overrides, the catalog's first version is used. Use uv
or activate an ordinary project environment:

```bash
uv venv
source .venv/bin/activate
python --version
```

Setup uses `uv python install --no-bin`, so it does not create extra Python
links or shims and does not replace the OS Python. Outside a venv, use
`uv run --no-project python` for the uv-selected interpreter. Bash still
preserves active venv precedence. Old asdf interpreters, shims and dependent
venvs are not deleted: review them before removing the old provider. Recreate
old project or Mason venvs before deleting an interpreter they still reference.

Neovim's Python debugger and Pyright use the existing project `.venv`; no uv
resolver is added to Neovim. Connected Mason can keep using OS `python3` from
`setup-system` for its isolated tool venvs. Ruff is a standalone executable,
and Pyright runs on Node.js. Offline editor venvs keep using the bundled private
Python and hashed wheels independently of uv or any project.

### Docker

When Docker is absent, both `./setup-docker` and `dotfiles-release setup`
install Docker Engine, Compose and Buildx and enable and start the Docker and
containerd systemd services. Use `./setup-docker` by itself to prepare a fresh
devcontainer host.
Debian and Ubuntu use Docker's
[official apt repository](https://docs.docker.com/engine/install/debian/),
including the Compose and Buildx plugins. Amazon Linux 2023 uses the
[distribution's Docker package](https://docs.aws.amazon.com/serverless-application-model/latest/developerguide/install-docker.html)
as recommended by AWS. On Amazon Linux, both entry points download the plugins
from Docker's official GitHub releases, using the URLs and SHA-256 hashes in
`system.env`. Docker OS packages use current repository candidates.

For a new installation, the script adds the invoking ordinary user to the
`docker` group, preserving existing groups. When invoked through `sudo`, it
uses `SUDO_USER`; a new installation run directly as root without an ordinary
target user is rejected. Membership grants
root-equivalent access to the host. Log out and back in, then verify:

```bash
docker info
docker compose version
docker buildx version
```

The installer checks the local daemon through its Unix socket without pulling
images. It does not open a TCP listener or modify Docker daemon settings.
An existing Docker command or installed Docker/container runtime package makes
the scripts skip Docker setup without probing its daemon or changing packages,
services or user groups. This includes a
conflicting provider such as distribution Docker, Podman compatibility or a
standalone containerd. Configure access to an existing runtime separately.
For a regular local Docker daemon whose socket belongs to the `docker` group,
add the intended ordinary user to that group:

```bash
sudo usermod --append --groups docker -- "$(id -un)"
```

Log out and back in before running `docker info` or `task k9s`. Reloading
`.bashrc` updates PATH but does not refresh the current process's group
membership. In the development VM, exit its shell and reopen it with `task dev`.
Rootless Docker uses the user-owned socket described above and does not need
membership in the system `docker` group.

Without an installed runtime, a legacy `docker.list` or differing
`docker.sources` still stops new Docker installation rather than being
overwritten.
Existing images, containers and volumes are not deleted.

The Debian/Ubuntu installation packages follow Docker's current documentation;
the shared conflict list is the union of their documented incompatible packages.
Amazon Linux's conflict list is a local protection against replacing another
provider, not an upstream Docker instruction.

Full VM installations use systemd by default. Both Docker installation paths ensure
the `systemctl` prerequisite, then start the services; installing the package
does not make a minimal container boot systemd. Use a VM for host setup.
Disposable release builder/runtime images deliberately do not install Docker
or systemd. Docker and container images are not bundled; kind is included as a
CLI tool and needs a separately available container runtime.

### Reruns and recovery

`setup-system` and `dotfiles-release setup` repeat the ordinary package-manager
operation. `setup-docker` and `dotfiles-release setup` skip Docker once it is
present. OS package operations have a
600-second deadline, signing
key downloads 120 seconds, Docker service startup 180 seconds and the local
daemon check 30 seconds. Timed-out commands are killed after another five seconds.
Host setup names each apt/dnf operation before starting it and streams command
output as it runs. APT setup runs `apt-get update` followed by `apt-get install`
for the configured packages.
Package commands ignore `SIGTTOU`, so restoring terminal settings cannot stop
APT after its final `libc-bin` trigger when sudo owns the terminal's foreground
process group. Terminal input remains available, including sudo's password prompt.
`setup-docker` returns a failure status if a download or service check times out
or encounters a network error. The package setup scripts report those failures
as warnings, continue independent steps, try package installation even if
an index refresh failed, and report missing prerequisites after a network
failure. Docker setup requires a downloaded signing key before it adds the APT
repository and installs Docker. A warning summary replaces the "ready"
message, and setup exits successfully so other bootstrap steps can continue.
Restore network access and rerun setup before using the prepared release.
On Debian and Ubuntu, an interrupted package transaction can also leave dpkg
needing repair. If a rerun reports "dpkg was interrupted", run
`sudo dpkg --configure -a`, then rerun host setup. This package-manager recovery
is separate from the user-tool publication recovery described below.
Invalid arguments, unsupported hosts, missing commands without prior network
failures, unsafe repository configuration, signing/integrity failures and
other installation errors remain fatal. `dotfiles-release` still rejects
missing system prerequisites and invalid or incomplete packages; warnings do
not bypass its verification or health checks. Release builds remain strict.

For binary tools, `setup-tools` reuses
intact recorded payloads, completes intact pending payloads without downloading,
and reinstalls inactive partial payloads. A failed multi-command selection
attempt restores the prior links; after a killed process, rerunning reconciles
each link to the first configured version. This is not a transaction across
all requested tools: earlier successfully selected tools remain selected.

`setup-asdf` records verified binary ownership before publishing the binary, then
selects it with an atomic replacement of `online/bin/asdf`. That link is the only
selected-version record. Rerunning finishes interrupted publication, verifies
retained binary content, reuses installed runtimes and regenerates shims. It can
restore a missing command link and accepts a manual selection of another intact,
recorded binary before selecting the catalog pin again. Obsolete `asdf-target`
and `pending-selection` files are ignored and left untouched. Partial runtime
builds remain the asdf plugin's responsibility; a broken provider installation
may require provider-specific repair. Home defaults are changed only after all
requested runtime installations succeed.

Both installers and the release manager share one nonblocking process-held
lock on the release root directory itself. This serializes `setup-tools`,
`setup-asdf` and release installation, selection or removal, even for different
tools or a custom store. There is no lock file or separate XDG lock location.
The kernel releases the lock when the last holding descriptor closes, including
after a killed process; a running child may retain an inherited lock until it
exits. Do not rename or replace the store to bypass an active lock.

Modified managed binaries, malformed ownership state, foreign paths and dirty
plugin checkouts fail safely instead of being overwritten. Do not delete state
to bypass those checks. These are process-interruption guarantees, not a promise
of power-loss durability on every filesystem.

System `vi` is explicitly installed in the runtime baseline; normal setup adds
`less`. Operational helpers have their own prerequisites: `checkbackups` needs
`jq`, and `postgres-db-list` needs `psql`. The minimal offline baseline does not
install those optional clients.

### Optional local k9s skin preview

Inside the development VM, [task k9s](tool-updates.md#k9s-tasks-inside-the-development-vm)
creates or reuses a single-node kind cluster with preview workloads and a
private kubeconfig. Existing configuration and skin files are symlinked from
the checkout; generated k9s data stays in a private profile outside it.
Closing k9s leaves the cluster running. `task k9s:clean` removes the cluster and
profile explicitly. `./setup-docker` provides Docker; log out and back
in before using it without sudo. `./setup-tools kubectl kind k9s` and offline
releases provide the clients. Cluster creation and image downloads remain opt-in.

## Adding and removing tools

The lists in `tools.env` select tools whose installation is already implemented.
Adding a new name also requires an artifact recipe and verification support.
The steps below use `mytool` as a placeholder for an ordinary standalone CLI.
OS support is managed separately in the [platform instructions](#managing-os-support-and-offline-publication).

An ordinary single executable usually needs changes only in `tools.env` and
the shared artifact recipe in `scripts/setup-recipes-lib`, plus its functional test.
The existing installers and version checks handle it without a new setup
script, Task entry or workflow. The additional steps below cover exceptions
such as runtime trees, plugins and configuration files.

### Selecting or disabling an existing tool

Edit the existing arrays in `tools.env`, keeping one tool per line:

- `TOOLS` selects the default connected installation and required connected
  `dotfiles-check` diagnostics.
- `OFFLINE_RELEASE_TOOLS` selects the next offline archive's executables,
  launchers, plugins and tool-specific configuration.

The lists are independent. Comment a tool in one list to disable only that
flow, or in both to disable both. Keep its release records and implementation
for an easy reversal. Both lists must remain nonempty; a single tool is valid
when its dependencies are satisfied. Dependencies are not automatically
removed with the tool: review the remaining selection and run
`bin/task validate:tools`.

Selection is membership in the corresponding list. An offline archive freezes
`OFFLINE_RELEASE_TOOLS` under the same name in its generated `release.env`.
Online metadata records `TOOLS`. The manager and functional runner use the
selected installation's saved list. Later edits affect the next setup/build.

After commenting a connected entry, run `./setup-tools` without names.
It removes that tool's authenticated command links from `online/bin` while
retaining versioned payloads and ownership records for rollback. Named requests
install only the requested tools and do not prune other commands.
Then run `./dotfiles-release set online` to reconcile HOME configuration
with the new selection. User overrides in `~/bin` and optional asdf/provider
data are preserved. To remove the whole online installation, use
`dotfiles-release uninstall online`; the editable checkout stays outside it.

For individual disk cleanup, inspect `type -a mytool` and
`ls -la "$HOME/dotfiles-releases/online/bin"`. Remove only inactive, reviewed
payloads under `online/tools` and their matching records under
`online/state/setup-tools`. Keep versions that links or processes still use.
Additional configuration managed separately by `bstow` is removed separately:

```bash
./bstow --dry-run -v -t "$HOME" unstow mytool
./bstow -v -t "$HOME" unstow mytool
hash -r
```

Removing an offline entry affects newly built archives. Build a new package,
then install or select it normally. Selection removes obsolete managed HOME
links and restores saved originals while preserving user data. Existing
archives and retained installations are not rewritten or automatically deleted.

To restore a tool, uncomment its selection and rerun connected setup, or build
and select a new offline archive. When permanently deleting implementation,
first uninstall retained packages that require it, using their original
embedded manager. A newer manager need not keep removed tool rules just to
recognize those packages. Do not delete a release record still used by another
selection or an asdf plugin.

### Adding a standalone tool

1. In [tools.env](../tools.env), add an ordered `TOOL_RELEASES[mytool]`
   record with its exact version, full HTTPS artifact URL and upstream SHA-256.
   Add the name to `TOOLS`, `OFFLINE_RELEASE_TOOLS`, or both.
   Add `TOOL_CHECKS[mytool]='MYTOOL_VERSION|'`; empty arguments mean
   `--version`. Supply different version arguments after the separator when
   needed. Keep the metadata name uppercase and ending in `_VERSION`.
   Connected setup retains every direct version; offline builds normally
   bundle the first. Kubectl and Helm bundle every listed version in both flows.
2. In [scripts/setup-recipes-lib](../scripts/setup-recipes-lib), extend
   `artifact_layout()`. Reuse an existing format where possible: `yq` is raw,
   `zoxide` is a gzip member, `rg` has a nested member and `terraform` is a zip
   member. The recipe declares extraction members, versioned `SPEC_DESTS` and
   public `SPEC_LINKS`. For a standalone executable, follow
   `mytool:mytool-$version`; the shared normalization puts its payload in
   `tools/bin/mytool-VERSION` and makes `bin/mytool` point there.
   Both flows select and download the catalog record in their entry script,
   then call the same
   `prepare_tool_artifact(name, version, asset, sha256, archive, stage)` for
   hashing, extraction, executable checks and any source build, followed by
   `publish_tool_artifact()`.
   A source recipe sets `SPEC_BUILD=true` and extends `compile_tool_source()`
   if it needs different configure flags. Declare build dependencies in the
   setup/build roles in `system.env`. An ordinary CLI needs no branch in
   `setup-tools` or `build-dotfiles-release`.
3. In [scripts/setup-tools-lib](../scripts/setup-tools-lib), review
   `tool_commands()`, `tool_metadata_fields()`, `tool_payload_paths()` and
   `tool_dependencies()`. Their defaults cover a single command matching the
   tool name, a payload under `tools/bin`, one version field and no dependencies.
   Add branches only for additional commands, shared version fields, runtime
   trees or required companions. Additional aliases such as `node`, `npm` and
   `uvx` must not become separately selected tools in `known_tool_names()`.
   Metadata writers in `setup-catalog-lib` and the manager follow these
   declarations; there is no separate metadata allowlist or ordinary-tool
   builder category.
4. Add special integration only when the tool needs it. Map repository
   configuration in `tool_config_package()`; offline packing follows that
   mapping, while online uses the editable checkout. Declare HOME paths in
   `release_projection()` in
   [scripts/dotfiles-release-lib](../scripts/dotfiles-release-lib) and
   `managed_home_links()` in
   [dotfiles-release](../dotfiles-release), guarded by selection,
   so the shared manager can activate, remove and restore them in both flows.
   Keep mutable user data outside frozen offline payloads. A plugin, private
   editor dependency or custom launcher may need a focused builder or runtime
   hook. Put downloads and compilation in setup/the builder; offline target
   installation consumes prepared payloads.
5. Add the relevant [tool tests and qualification](#tool-tests-and-qualification)
   below. Usually this means a functional `tests/tools/mytool.sh` suite and
   extending an existing installer scenario, without a new setup script,
   runner, Task entry or workflow. Update this guide when default selection or
   installation behaviour changes; use [tool-updates.md](tool-updates.md) for
   version changes and rollback.

A wrapper such as `scripts/offline-mytool` is needed only when the tool
requires release-specific environment, state paths or runtime selection.
Simple executables use relative symlinks. If a wrapper is necessary, install
it through the builder's `write_launchers()` and extend
`tests/offline_launchers_test.sh`, or the existing focused wrapper test
when it needs its own behaviour. Do not hand-edit the generated
`dotfiles-release`, payload `release.env`, checksums or installed manifests.
`scripts/build-standalone-script` embeds repository sources during a normal
build; no new embedding step is needed for an ordinary tool.

### Tool tests and qualification

Verification has separate jobs:

- `bin/task validate:tools` checks catalogs, selections, dependencies and
  artifact recipes without downloading.
- Connected `setup-tools` verifies staged executable versions and recorded
  payload integrity. Active `dotfiles-check` delegates to `dotfiles-release health`,
  which uses saved selection and `TOOL_CHECKS` in both flows. Before activation,
  its checkout diagnostics read `TOOLS` directly. Ordinary tools need no branch.
- Offline `dotfiles-release verify` validates metadata, exact public commands,
  selected configuration, manifests and safe symlinks without executing tools.
  `install`, `set` and `health` also use `check_runtime()` from
  `scripts/dotfiles-release-lib` for presence, isolated execution and versions.
  These checks normally follow the shared tool rules and `TOOL_CHECKS`; add
  manager branches only for special payload structure or runtime behaviour.
- `tests/offline_tools_runner.sh` first calls the packaged manager's public `health`
  command, then runs extended functional checks during offline qualification.
  It loads shared read-only helpers, without sourcing the manager CLI or taking
  over its traps and transaction state. A source-only, non-executable
  `tests/tools/mytool.sh` registers its suite automatically for a selected
  tool. Define `health_mytool()` with the executable directory and disposable
  HOME as its two arguments; replace hyphens with underscores in function
  names. Invoke `"$bin/mytool"`, prepare inputs
  under that disposable HOME, assert useful output or behaviour, and propagate
  failures. Keep package metadata in the runner; pass extra arguments only
  when a suite needs selected versions or configuration paths. The uv suite
  also accepts a Python executable; the offline runner passes the private
  `tools/python/bin/python3` instead of exposing Python in `bin/`. These cases can
  also be called by `tests/container_tools_runner.sh` for an image tool.
  Tests must work without network access. Tools without a dedicated
  functional suite still receive the common presence and version checks.
  Bash always has an integration suite; uv's Python-management suite additionally
  requires selected Python.

Keep installer scenarios grouped by operation. Extend existing cases under
`tests/setup_tools/` for connected installation, archive handling,
ownership, recovery or locking, and under `tests/dotfiles_release/` for
verification, selection, HOME links, health or recovery. Extend their
`fixture.sh` when a fake executable or archive needs a new layout. For a
new tool, cover successful installation and the relevant missing or invalid
payload, plus a reduced selection that omits the tool and its configuration.
Changes to connected diagnostics or Bash integration belong in
`tests/bash_test.sh`; editor functionality stays under
`nvim2/.config/nvim2/tests/`.
`tests/setup_architecture_test.sh` protects source-only library behaviour and
the separation between catalog validation, recipes and CLI lifecycle.

No new top-level test runner is needed for an ordinary tool or OS.
`scripts/validate` already finds `tests/tools/*.sh` and the existing
installer scenario directories for linting. If a distinct new scenario really
needs a file, register its name in `tests/setup_tools_runner.sh` or
`tests/dotfiles_release_runner.sh`. A separate top-level `tests/*_test.sh`
needs both the shell-file list and a bounded `run_test` call in
`validate_scripts()`; merely creating that file does not run it.

During development, use the relevant existing scenarios, then run full
repository validation:

```bash
bash tests/setup_tools_runner.sh install
bash tests/setup_tools_runner.sh archives
bash tests/setup_tools_runner.sh configuration
bash tests/dotfiles_release_runner.sh selection
bash tests/dotfiles_release_runner.sh verification
bash tests/dotfiles_release_runner.sh health
bash tests/dotfiles_release_runner.sh online
bin/task validate
```

In an isolated connected development VM, follow the
[connected setup](#connected-machine), install the new tool explicitly with
`./setup-tools mytool`, and rerun that command to check reuse.
`dotfiles-check` expects the complete current `TOOLS` selection, so install
that selection before its final check. For offline qualification, use a clean
committed test checkout containing the new tool and run
`bin/task test -- debian13` while debugging, then `bin/task test` for all
selected platforms before publication. The existing
[reduced tool selections](#complete-offline-release) can be used for occasional
smaller-package qualification. There is no need for a matrix of every possible
tool combination.

Neither `Taskfile.yml` nor `.github/workflows` needs a per-tool entry for
ordinary installation or release tests: they invoke the existing runners.
Repository validation tools are the separate exception described below.

### OS packages, plugins and editor tools

An OS-provided tool such as MC belongs in `system.env`, not
`TOOL_RELEASES`. Add or remove it in the appropriate common or family-specific
`SYSTEM_*_PACKAGES` role and update `SYSTEM_RUNTIME_COMMANDS`,
`SYSTEM_SETUP_COMMANDS` or `SETUP_PREREQUISITES` when the required commands
change. Runtime-role packages are host prerequisites, not copied binaries in
the archive; build-role packages prepare the builder; setup-role packages
prepare connected hosts. Review fixed system diagnostics in
`bash/.bash_aliases` when changing that baseline and extend
`tests/setup_system_test.sh`. Package-list removal does not uninstall
already installed OS packages.

An asdf runtime needs its records in `TOOL_RELEASES` and a pinned
`repository|commit` entry in `ASDF_PLUGINS`. Those keys already determine
the supported arguments and default runtime list in `setup-asdf`; no new
entry script is needed. A delegated `version|-|-` record is valid for
asdf and cannot supply a directly installed
online or offline tool. Asdf itself is not included in offline releases.

A tmux Git plugin uses `TMUX_PLUGINS` and the desired online/offline lists.
Its shared checkout installer is `scripts/setup-tmux-lib`; no per-plugin
installer is needed. For a new plugin, extend the explicit commit-field,
dependency and private-payload cases in `setup-tools-lib`, the manager's
metadata allowlist and the tmux startup configuration. Extend
`tests/setup_tools/plugins_test.sh` and the relevant tmux/release checks.
The existing [tmux plugin instructions](#tmux-plugins) cover pins and loading.

For a Mason tool, edit `M.tools` and, where needed, `M.tool_probes` in
`nvim2/.config/nvim2/lua/custom/lsp.lua`, then configure its LSP, formatter,
linter or debugger in the existing editor modules. Do not add a private
Mason package to the standalone lists just to satisfy editor checks.
`custom.tools` derives inventories and provider dependencies; the builder
and manager consume them. Existing npm, PyPI and Go providers use the
declared Node.js, Python and Go runtimes. A tool needing another external
runtime also needs its requirement in `custom.tools.requirements()`,
corresponding runtime support and acceptance in `verify_nvim_inventory()`
in `setup-tools-lib`. Add a representative editor functional case for a
new feature. Python-backed package changes also require
`bin/task update:python-locks`; never edit generated locks by hand.
Follow the [language guide](../nvim2/.config/nvim2/guide.md#temporarily-disabling-language-support)
for disabling activation, optional `MasonUninstall`, restoration and checks,
and the [offline editor notes](../nvim2/.config/nvim2/offline-releases.md#language-dependencies-and-reduced-tool-selections)
for private runtimes and inventories.

A tool used to validate this repository needs an entry in
`VALIDATION_TOOLS` and an independent pin in `VALIDATION_RELEASES` in
`validation.env`, supported artifact preparation in `setup-recipes-lib`, and,
when necessary, an internal Task bootstrap dependency using
`scripts/install-validation-tool`. Extend
`tests/install_validation_tool_test.sh` for new installation behaviour.
Development-tool and Mason pins do not select the repository validation version.

## Complete offline release

For a restricted host, use the complete platform artifact. This is the only
supported offline installation route; `setup-tools` and `setup-asdf` are not
used. The default artifact contains an immutable snapshot of shared and selected
configuration together
with Neovim and its complete tool set, Node.js, private standalone Python, the
complete Go SDK,
ripgrep, fd, tmux and plugins, htop, Oh My Posh, gh, k9s, kind, uv/uvx, zoxide,
kubectx, kubens, kubeconform, Kyverno, Trivy, Task, actionlint, ShellCheck,
yamllint, yq, fzf and Terraform,
plus every kubectl and Helm version listed in `tools.env` and the ready-to-run
`helm schema` plugin `2.4.0` with its license material.
Each release owns its complete tool payload, even when another retained release
contains the same versions. Asdf, its plugins and its shims are not part of the
offline package. Optional online `setup-asdf` remains available independently.

Edit `OFFLINE_RELEASE_TOOLS` to remove tools from the next package. The list
selects binaries, launchers, plugins and tool configuration. The archive contains
the shared Bash/Git/SSH/Vim files and selected tool packages, rather than the whole
repository. For example, removing k9s removes its binary, configuration and skins;
unselected MC configuration and local-share files are not bundled.

Nvim stays in the default list but can be removed as a whole, including its
configuration, plugins, Mason payload and editor tests. Its default configuration requires
Node.js, Python, Go, ripgrep and Terraform. Terraform is required by the editor's
Terraform formatter and language server. These are separate tools: removing
Nvim does not automatically remove them. Reduced editor requirements follow
its selected Mason packages and active features. Tool-list dependencies are
checked before downloads; editor dependencies are checked after plugin bootstrap,
before Mason installation.
`yamllint` currently uses Nvim's Mason environment, so remove it too when omitting
Nvim. Tmux plugins require tmux, and `helm-schema` requires Helm. npm belongs to
Node.js. Private Mason dependencies remain owned by the editor: removing the
standalone actionlint tool leaves the editor's independently pinned copy.

When selected, Mason's `ansible-lint` environment contains
the locked `ansible-core`; offline builds expose `ansible`, `ansible-config` and
`ansible-playbook` through `share/nvim2/mason/bin`. Bash adds that directory to
PATH. These commands disappear when that Mason package is omitted. `setup-system` does not
install Ansible. Online Ansible LSP finds these commands directly in Mason's
venv, after any commands supplied by the project's environment. That venv is
not added to the interactive shell PATH; expose project Ansible commands
through an activated project venv when needed.

To pause editor support or optionally remove Mason packages on a connected
machine, follow the [language support guide](../nvim2/.config/nvim2/guide.md#temporarily-disabling-language-support).
The [Nvim offline notes](../nvim2/.config/nvim2/offline-releases.md#language-dependencies-and-reduced-tool-selections)
describe how builder, installer and functional tests follow those declarations
for reduced editor tool selections.

Archives record the complete selection, including tmux plugins, in
`OFFLINE_RELEASE_TOOLS`. Required version fields, payload checks and public links follow
that selection. Selecting fewer tools
removes obsolete managed HOME links and restores saved originals in the same
transaction as switching `current`; it preserves user state and caches.

The manager supports one current archive contract, without `RELEASE_FORMAT`
or `NVIM_TOOLS_FORMAT` flags. Archives containing those flags, implicit plugins
or missing Neovim inventories are rejected. Rebuild from current sources
instead of adding migration branches or rewriting published archives. For an
installation using an older contract, use its original embedded manager to
uninstall retained releases before installing the rebuilt package. Keep user
state and caches.

The private Python interpreter lives only under `tools`. Adding `current/bin`
to PATH does not select it as your shell's Python.

The supported setup and qualification platforms are `debian-13-x86_64`,
`ubuntu-24.04-x86_64`, `ubuntu-26.04-x86_64` and `amzn-2023-x86_64`.
For a complete local qualification, run from a clean committed checkout on a
connected machine with Docker access:

```bash
bin/task test:offline
# Show usage and the location of the platform configuration:
bin/task --summary test:offline
# Build and qualify just one platform:
bin/task test:offline -- ubuntu2404
```

`task test` runs this offline task, then `test:devcontainer` for the independent
development image. The offline task uses `scripts/dotfiles-release-ci test` and the immutable images from
`platforms.env`. By default it builds every platform in
`OFFLINE_TEST_PLATFORMS` in parallel, waits for all builds to finish, then
prepares and verifies successful builds in parallel.
The number of workers is the smaller of `nproc` and the selected platform
count. It is fixed when the task starts; increasing VM CPUs affects the
worker count on the next run.
Each installation uses a fresh container, an ordinary user and `--network none`.
Each job verifies the archive, installs it with the downloaded manager, then
runs `tests/offline_tools_runner.sh` from the trusted workflow checkout.
That CI-only checker runs the full functional suites and verifies installed
content before and after them. It is not needed on the target host.
The task prints a retained `.cache/dotfiles-qualification.XXXXXX` directory
inside the checkout. Git ignores it. When running in the devcontainer through
the host Docker socket, this keeps artifacts in the shared workspace, visible
at the same absolute path to both the client and the daemon. If you set
`TMPDIR`, that directory must also be shared at the same absolute path.
`output/PLATFORM/` contains the archive and standalone installer with their
`.sha256` files;
`dotfiles-evidence/PLATFORM/` contains build, prerequisite-preparation and
offline-install logs, including complete `build-only.log` and `verify.log`
output for each worker; `summary.md` contains successful package sizes and hashes.
Worker output goes to those files while the task waits. Use `tail -f` with the
printed worker log path to follow long builds and integrity checks.
Failure on one platform does not stop the others. The task prints each
platform's build and verification exit codes and log directory at the end,
and adds these results to `summary.md`. Verification is skipped only for a
platform whose build failed. The task returns a failure after all work finishes
if any selected platform failed. It preserves packages and logs from successful
and failed jobs while cleaning up containers and temporary runtime images.
No GitHub release or credentials are required, and nothing is published.
`task validate` runs the repository's local
fixture tests, including reduced tool lists, rather than this full qualification.

### Managing OS support and offline publication

Platform selection and pinned image configuration live in `platforms.env`:

- `PLATFORM_ALIASES` maps names such as `ubuntu2404` to platform IDs such as
  `ubuntu-24.04-x86_64`. Both `task dev -- NAME` and `task test -- NAME` use it.
  `DEFAULT_DEV_PLATFORM` selects the alias used by `task dev` without an argument.
- `LXD_IMAGES` selects development VM images by platform ID.
  Remote images use `remote:fingerprint`; direct QCOW2 downloads, currently
  Amazon Linux, use `"HTTPS_URL|SHA256"` in the same map. The LXD fingerprint
  identifies the complete LXD image; the QCOW2 checksum verifies the downloaded
  disk file before it is imported.
- `DOCKER_IMAGES` pins the container images used for building and qualification
  by platform ID. These are independent of the VM images.
- `OFFLINE_TEST_PLATFORMS` selects the platforms built and installed by the
  default `task test`. Explicit qualification also requires membership in this
  list. `task dev` is independent of it.
- `OFFLINE_RELEASE_PLATFORMS` selects artifacts published by the GitHub
  offline-release workflow.

`Taskfile.yml` forwards the chosen name to the scripts; it contains no platform
map or image tags. VM resources such as CPU, memory, storage and network remain
Task variables. Host installation support remains in `scripts/setup-system-lib`,
`system.env` and the `setup-system`, `setup-docker` and `setup-lxd` entry points.
The builder, installer and validators share
`system_validate_platform_name()` and `system_validate_release_host()` from
`setup-system-lib`; the generated standalone manager includes that library.
Supported OS identities are declared once there, separately from image pins
and the lists selecting development, qualification and publication.

Keep at least one qualification platform; the release list may be empty.
The release list must be a subset of the test list. `scripts/validate` and the
release workflow reject duplicates, unknown qualification platforms and release
platforms that are not tested. The first release platform also supplies the
standalone `dotfiles-release` asset, so keep a stable primary platform first.

Ubuntu 24.04 remains supported and qualified, but its artifact publication is
currently paused. This is represented by one commented line in
`OFFLINE_RELEASE_PLATFORMS`. To publish it again, uncomment that line. Do not
remove its image entries, alias, test-list entry or setup logic. Run
`task validate` and `task test -- ubuntu2404` before triggering the release
workflow. Commenting every release-list entry disables artifact publication;
local qualification continues to follow the test list. Existing GitHub release
assets are not deleted.

To stop qualifying an OS while keeping its development VM and host support,
comment its entries in both offline platform lists. Keep its alias and images.
To change the default development VM, edit only `DEFAULT_DEV_PLATFORM`, for
example `DEFAULT_DEV_PLATFORM=ubuntu2604`. An image change affects newly created
VMs; existing VMs continue to be reused with their current image and resources.
Use `task dev:clean -- NAME` followed by `task dev -- NAME` to recreate one with
the updated image or resources.

To refresh the development VM pins, resolve the latest image from each
configured remote. Keep `--vm`: a container image has a different fingerprint.
Check that the output describes the intended OS and x86-64 architecture, then
copy its full `Fingerprint` into the matching `LXD_IMAGES` entry and update
the alias/build-date comment:

```bash
lxc image info images:debian/13/cloud --vm
lxc image info ubuntu:24.04 --vm
lxc image info ubuntu:26.04 --vm
```

Remote servers can retire old builds. Refresh a pin if it no longer resolves.
`task validate` checks the pin format locally and does not contact LXD.

The `runs-on: ubuntu-24.04` values under `.github/workflows` select GitHub-hosted
CI runners. They do not select Ubuntu 24.04 as an offline package target and do
not need to change when its artifact publication is paused.

To add a future platform such as Ubuntu 28.04 or Debian 14:

1. In `scripts/setup-system-lib`, extend `system_validate_platform_name()`
   with the new `ID-VERSION_ID-x86_64` platform and `system_install_docker_repository()`
   for its Debian/Ubuntu repository suite. Review runtime, build and setup
   package roles and expected commands in `system.env` against the new
   distribution. Update the supported-host help in the setup scripts and
   the platform help in `scripts/build-dotfiles-release`.
   `system_validate_release_host()` derives the expected OS ID and version
   from the platform name, then checks `/etc/os-release` and x86-64.
   The builder, installer, CI and catalog validation need no separate
   platform cases.
2. Review package-family support in `scripts/setup-system-lib` and `system.env`.
   A new Debian/Ubuntu version reuses the existing package family. An entirely
   new distribution family also needs package roles and package-manager support
   in `system.env` and `setup-system-lib`, plus the runtime/Docker arrays
   embedded by `scripts/build-standalone-script`. Add that family's bootstrap
   prerequisites in `scripts/dev-vm-setup`; its existing Debian/Ubuntu branch
   already covers new versions of those distributions.
3. In `platforms.env`, add its short alias to `PLATFORM_ALIASES`, its pinned
   Docker image to `DOCKER_IMAGES` and its VM image to `LXD_IMAGES`.
   Use `remote:fingerprint` or `"HTTPS_URL|SHA256"`. The tasks, CI image
   selection and image validation use these maps without OS-specific edits.
4. Add focused cases to `tests/setup_system_test.sh`,
   `tests/dev_vm_test.sh` and `tests/dotfiles_release_ci_test.sh`.
   Cover archive platform acceptance and host mismatch in the existing
   `tests/dotfiles_release/verification_test.sh` scenarios and fixtures.
   These are extensions to existing scripts; a new `setup-OS`, `dev-OS`
   or top-level test script is not needed. Update the
   supported-platform text in `README.md`, this guide,
   `maintenance/tool-updates.md` and
   `nvim2/.config/nvim2/offline-releases.md`.
5. Add it to `OFFLINE_TEST_PLATFORMS`, run `bin/task validate`, and
   check connected setup inside `bin/task dev -- NEW_ALIAS` using
   `./setup-system`, `./setup-tools` and `dotfiles-check` after linking
   the configuration. Run full local offline qualification with
   `bin/task test -- NEW_ALIAS`. Add it to `OFFLINE_RELEASE_PLATFORMS`
   only after these checks succeed.

Fully retiring an OS requires reversing those additions in `platforms.env` and
`scripts/setup-system-lib`, updating the help in `setup-system` and
`scripts/build-dotfiles-release`, then removing its focused cases and
supported-platform documentation listed above. If it is the default VM, select
another alias in `DEFAULT_DEV_PLATFORM`. Package arrays in
`system.env` only need removal when the retired OS was the last member of that
distribution family; also remove that family's embedded arrays from
`scripts/build-standalone-script` and its bootstrap branch from
`scripts/dev-vm-setup` when retiring the whole family.
`.github/workflows/dotfiles-release.yml` receives its
artifact matrix from the release list, so it has no OS target list to edit.
The shared platform rules are embedded so the standalone manager can recognize
an archive without a checkout. Task aliases, VM and container image
metadata, publication and default qualification are centralized in `platforms.env`.
The workflow reads `DOCKER_IMAGES` from the selected release's source snapshot.
Snapshots with older individual image variables are unsupported; use a release
tag from current sources.

To build only one platform, select its image from `platforms.env` and keep the
checkout read-only in the builder:

```bash
set -euo pipefail
test -z "$(git status --porcelain --untracked-files=normal)"
source scripts/setup-lib
load_config "$PWD/platforms.env"
platform=debian-13-x86_64
image=${DOCKER_IMAGES[$platform]}
output=${1:-"$PWD/offline-output"}
mkdir -p "$output"

docker pull "$image"
timeout --signal=TERM --kill-after=30s 5400s docker run --rm --init \
  --volume "$PWD:/workspace:ro" \
  --volume "$output:/out" \
  --env BUILDER_IMAGE="$image" \
  "$image" \
  bash /workspace/scripts/build-dotfiles-release \
    build "$platform" /workspace /out
```

The builder verifies every downloaded archive, compiles tmux and htop against the
target distribution libraries, starts from empty Neovim data, and runs the
tool-enabled editor checks. The official Node archive initially contains its
upstream npm, then the builder installs the separately pinned and hashed npm
archive. The standalone CPython runtime contains the standard library but not
ansible-lint, yamllint, ansible-core or debugpy. Separate generated hashed locks and a
complete wheelhouse supply those dependencies. The target installer creates
ordinary isolated venvs at their final retained paths using only those wheels.
It does not need sudo, a distribution Python, a host C compiler or network
access. Go projects compile with the bundled SDK; CGO projects still require
their own compatible C toolchain and libraries.

Python debugging adds four locked Neovim plugins and Mason's pinned `debugpy`
package. The builder supplies its hashed wheel and portable launchers; the
existing installer recreates its isolated venv at the final retained path.
It adds no Python-specific OS packages or project runtimes. For a connected
Nvim2 installation, run
`:Nvim2ToolsInstallSync` after installing the configuration. The debugger's Python
is separate from a project's `.venv`; project dependencies still belong to the
project and are not bundled. No browser, GPU or TypeScript debug adapter is
required. See the [Python debugger guide](../nvim2/.config/nvim2/guide.md#python-debugger).

Go adds pinned gopls, goimports, golangci-lint and Delve through Mason, the
locked `nvim-dap-go` plugin and Go/manifest Treesitter parsers. Mason builds
gopls, goimports and Delve with the bundled SDK in the connected builder;
golangci-lint uses its upstream binary. These tools are built with CGO disabled
and arrive ready to run on the restricted host. No additional OS package or
`setup-asdf` dependency is added. The Go launcher pins the physical SDK with
`GOTOOLCHAIN=local`, preventing automatic toolchain downloads. Application
modules and a project's different SDK version are not bundled: prepare vendor
or module-cache dependencies separately before disconnecting. See the
[Go guide](../nvim2/.config/nvim2/guide.md#go-development-and-debugger).

`scripts/build-dotfiles-release` is the connected build and runtime-image
preparation entry point. Each archive and GitHub release includes standalone
`dotfiles-release` and its `.sha256` file; no separate offline setup script is
published. `scripts/build-standalone-script` generates the manager from the
matching release sources: runtime and Docker configuration from `system.env`,
tool probes from `tools.env`, `scripts/setup-lib`, `scripts/setup-system-lib`,
`scripts/setup-tools-lib`, `scripts/dotfiles-release-lib` and the
root `dotfiles-release` CLI. `##### BEGIN SOURCE #####` and
`##### END SOURCE #####` comments identify each embedded block. Edit the
repository sources, not generated scripts; there is no second offline
installer implementation. The published manager is extracted from the
qualified Debian archive and is shared by all four platforms. The manager
has seven commands: `setup`, `verify`, `list`, `health`, `install`, `uninstall` and `set`.
None needs the builder or a Git checkout on the target.

Release preflight uses GitHub asset names to select incomplete platforms without
downloading packages. Before publishing missing assets, the platform job verifies
the existing archive, checksums and standalone manager. Completing a missing
manager or checksum does not rebuild the archive. It always extracts the
manager from the matching archive, never from a newer workflow checkout.
A published script or checksum that differs is rejected, not overwritten.

The artifact contains selected paths from a Git archive of the matching commit,
without the repository history. The default selection also contains the full
Neovim runtime tree, pinned plugin Git metadata, parsers, queries, Mason receipts,
tmux plugins, Python locks and the temporary wheelhouse.
`release.env`, `build-manifest.txt` and `SHA256SUMS` record source identity,
layout, versions, inputs and content.
The generated payload-root `release.env` records installation metadata. Platform
configuration and builder image pins live in the source repository's
`platforms.env`, which is not bundled.
After venv creation the retained installation removes the wheelhouse and
records a new local manifest covering file contents, modes and symlink targets.

Download the manager, matching platform archive and their `.sha256` files from
the same GitHub release, then prepare the target while approved repositories
are available. No repository checkout, separate config or helper file is needed.

`dotfiles-release setup` installs the release's system prerequisites and, when
Docker is absent, Engine, Compose and Buildx. The bundled tools are installed
by `dotfiles-release install`. Host setup needs access to apt/dnf and to Docker's
package repository on Debian/Ubuntu or GitHub releases on Amazon Linux for a new
Docker installation. It detects the host OS without an archive
or platform argument and never installs or activates a release. The connected
`setup-system` entry point uses the same `scripts/setup-system-lib` with its
broader normal-host package set. `setup-docker` shares the Docker installer.
Neither selects a tool list: `setup-tools` selects `TOOLS`, and the builder selects
`OFFLINE_RELEASE_TOOLS`. The archive retains the metadata key `OFFLINE_RELEASE_TOOLS`.
It lists the complete selection, including Git plugins; the installer never
adds tools that are absent from that list.
Selected plugin commits are recorded in `release.env`; repository and commit
identities also remain in `build-manifest.txt`, with files in `SHA256SUMS`.
No published archive, tag or release needs to be rewritten.

On a connected machine, download these release assets into one directory with
`gh`, then transfer them to the target:

```bash
tag=dotfiles-COMMIT
platform=debian-13-x86_64
archive=dotfiles-COMMIT-$platform.tar.gz
gh release download "$tag" --repo surbanski-nr/dotfiles \
  --pattern dotfiles-release --pattern dotfiles-release.sha256 \
  --pattern "$archive" --pattern "$archive.sha256"
```

Replace `COMMIT` in the tag with its actual suffix and in the archive name with
the first 12 characters of the full commit SHA.

On the target, first verify the installer and prepare OS packages while the
repositories are reachable. Run as the intended ordinary user so new Docker
group membership is assigned correctly:

```bash
sha256sum --check --strict dotfiles-release.sha256
bash ./dotfiles-release setup
```

Review any warnings and rerun `setup` if preparation was incomplete. On an
already prepared host, skip this step and install directly; no `--skip-system`
flag is needed. The manager embeds its runtime package lists and helpers, so
this route needs no dotfiles checkout or separate setup script.

After disconnecting external networking, run the downloaded installer as the intended
ordinary user. It derives identity from that account and does not require a
particular user name, UID or `/home` path:

```bash
sha256sum --check --strict dotfiles-release.sha256 \
  dotfiles-COMMIT-debian-13-x86_64.tar.gz.sha256
bash ./dotfiles-release verify \
  "$PWD/dotfiles-COMMIT-debian-13-x86_64.tar.gz"
bash ./dotfiles-release install \
  "$PWD/dotfiles-COMMIT-debian-13-x86_64.tar.gz"
source "$HOME/.bashrc"
hash -r
dotfiles-release list
dotfiles-release health
```

`verify ARCHIVE` checks the single release root, safe archive paths and links,
required payload, complete metadata and file inventory against `SHA256SUMS`.
It reads the platform from payload-root `release.env`, not the archive name,
so renaming the archive is harmless. It does not require a matching host
platform, run package programs, install files or change the user's HOME.
Checksums detect corruption; they do not make an untrusted archive trustworthy.

`install ARCHIVE` repeats structural verification and requires the package's
platform to match the host. It never runs `setup`, installs OS packages, downloads
tools or uses sudo. It checks system prerequisites and managed-path
conflicts, creates isolated Python venvs at their final retained paths, removes
the wheelhouse and records `installed.sha256`, `installed.modes` and
`installed.symlinks`. These local manifests cover generated venvs as well as
the original payload. Light runtime checks cover Python isolation and
dependencies, bundled tool versions and the Helm schema plugin. Install then activates the
release through the same code used by `set ID`. Reinstalling an unchanged
retained ID reuses it after integrity and runtime checks.

Extended functional cases are grouped by tool in `tests/tools/` and run by
`tests/offline_tools_runner.sh` according to the package's declared selection.
Bash integration checks follow that selection too; full Nvim tests stay in the
editor's test directory. A missing selected program is a failure, not a skipped
test. Installer tests remain grouped by verification, installation, switching,
recovery, integrity and locking. The functional checks still run
with networking disabled before publication, but are not part of target
installation or archive verification. There is no `--skip-tests` switch.

The fast installer tests cover empty-list rejection, single-tool selections,
smaller tool lists and switching back to the full selection. `task test` qualifies
the current `OFFLINE_RELEASE_TOOLS` on the requested platforms; it does not run
a matrix of every tool combination. For occasional checks of smaller real
archives, use four cumulative selections:

```bash
tmux_profile=(tmux tmux-sensible tmux-resurrect tmux-continuum)
search_profile=("${tmux_profile[@]}" fzf zoxide rg fd)
editor_profile=(
  "${search_profile[@]}"
  nvim nodejs python go terraform
)
kubernetes_profile=(
  "${editor_profile[@]}"
  k9s kind kubectl kubens kubectx helm
)
```

Put one of these selections in `OFFLINE_RELEASE_TOOLS` in a clean committed
test checkout and run `bin/task test -- debian13` there. Bash/Git/SSH/Vim are
shared configuration and do not need entries in the list. The editor selection
retains its private Mason tools even though standalone development tools and
`yamllint` are omitted. Helm's optional `helm-schema` plugin is also omitted in
these examples. The four checks build archives, verify them, install them on a
minimal runtime and run the selected functional tests without network access.

`health [ID]` checks the installed structure, content, modes, symlinks and those
same light runtime probes, defaulting to `current`. For the selected release it
also checks that all managed HOME links exist, point through `current` and have
valid targets. An inactive ID is checked only within its own payload; its tools
must resolve in the isolated release PATH and run without borrowing host tools.
Health does not activate a release, repair links or run the extended CI suite. Runtime probes
use a disposable HOME and a UTF-8 locale without touching user data. An error
leaves the current selection unchanged. `install` and `set` run the shared
probes before activation; a failed candidate therefore never becomes current.

For diagnostic work, `install --skip-health ARCHIVE` and
`set --skip-health ID` skip only runtime probes. Archive verification,
platform compatibility, installed integrity, path conflict checks, backups
and failure cleanup still apply. The bypass is reported explicitly. It does
not permit editing the retained payload or regenerating its manifests; repair
user configuration outside the release, or build and install a corrected
archive. A later `health` checks the selected release again.

These are installation checks, not a repeat of development qualification.
Health does not load personal shell startup files or examine aliases, shell
command caches, intentional `~/bin` overrides or project venvs. It cannot
change the PATH of an already running shell; reload `.bashrc` and run `hash -r`
after selection. Full Bash initialization, plugin features, formatting, LSP
and debugger behavior remain covered by the offline CI functional checker.

Releases are retained under `~/dotfiles-releases/dotfiles-COMMIT`. Override the
store with an absolute `DOTFILES_RELEASE_ROOT` when needed. `current` is the
only selection link; there is no `previous`, ownership database, pending
journal or completion flag. `list` displays prepared offline directories with installed manifests and the
prepared `online` installation, marking the selected ID. An unfinished import is not listed and
cannot be selected; remove its exact ID with `uninstall ID` before retrying.
`set` validates metadata, manifests and runtime rather than trusting a flag.

Before replacing a managed path, activation moves its original file, link or
directory to `<path>.before-dotfiles-release`. Backups stay on the same
filesystem and survive later selections. A conflicting existing backup or
symlink parent stops activation; foreign links are backed up like other
originals. This deliberately needs no setup-tools or bstow ownership records.
Only configuration links, packaged k9s skins and the three tmux plugin paths
are managed. Release commands are available directly from `current/bin` on
PATH. `~/bin` is user-owned in both flows: the manager never creates it, scans
its contents, backs up its files or changes its links. Private k9s files,
kubeconfig inputs and unrelated tmux plugins are also untouched.

Use the manager for every selection change:

```bash
dotfiles-release list
dotfiles-release set dotfiles-COMMIT
dotfiles-release health
dotfiles-release health dotfiles-OLDERID12
dotfiles-release uninstall
dotfiles-release uninstall dotfiles-INACTIVE12
```

`set ID` selects an installed unit, including older releases. It never installs
an archive. `uninstall ID` deletes that retained directory, including damaged
or unfinished imports. If it is current, uninstall also removes the release's
configuration links, restores adjacent original-file backups and removes `current`;
it does not automatically select another release. Plain `uninstall` means the
current ID. Other retained releases remain available for a later `set`.
Uninstall preserves a managed path that the user replaced with another file
or foreign link; its adjacent original backup then stays for manual recovery.
Close processes still using the ID before deletion. The manager does not guess
process ownership or terminate applications. Keep the downloaded standalone
script outside managed links so it remains available after active uninstall.

`install`, `set`, `uninstall` and `health` share one non-blocking lock on the store
directory, with no persistent lock file. `verify` and `list` are read-only and
do not take that lock. Health locks an existing store only to prevent deletion
or switching during diagnostics and does not create a store. Normal failures,
Ctrl+C and TERM undo changed links and restore originals using a temporary
in-memory undo list. A failed new install
removes its candidate after a successful undo. If undo itself fails, the
manager preserves the candidate and temporary backups and reports their paths.
There is no automatic journal recovery after SIGKILL or power loss. Inspect
adjacent backups and temporary link paths, select a known-good ID with `set`
and explicitly remove an unfinished ID before reinstalling. Do not hand-edit
installed payloads or generated manifests, and never move a completed venv.

When migrating an installation created by the older stateful manager, first
use a saved copy of that manager to run its plain `uninstall` and restore the
original baseline. Its backup names and ownership database are not read by the
new manager. Then install a newly built archive with the new downloaded script.
Stale legacy state is not used for recovery. No automatic migration of old
`~/bin` links is performed; the cleanup command below is optional.

The shell PATH contains `current/bin` literally, and configuration links also
point through `current`. An ordinary offline A-to-B upgrade needs no migration
or manual deletion of command links: install B or select it with `set`. The
PATH cleanup on Bash startup removes physical release paths inherited from
older application processes; it does not modify either release's payload.
The Nvim, tmux and Kubernetes client launchers resolve
one physical release when each process starts. After a switch, reload
Bash with `source "$HOME/.bashrc" && hash -r`; new shells and applications use
the new release, while an existing Nvim process and tmux server remain on their
old physical configuration and plugins. `prefix` + `Shift-R` reloads that
server's physical config through `source-file -F`; it does not switch an A
server to B. Finish or safely stop the old server before expecting a new one to
use the newly selected release.

Mutable Nvim state, including ShaDa, undo, project marks and
Telescope history, stays under `XDG_STATE_HOME` or `~/.local/state/nvim2`.
The first activation copies legacy Telescope history files only when
the new destination is absent and preserves the source. zoxide data,
tmux-resurrect sessions, caches, kubeconfig and credentials also remain outside
the immutable payload. The Nvim launcher remembers the user's original
`XDG_CONFIG_HOME` and `XDG_DATA_HOME` before selecting physical release data.
An interactive terminal Bash restores those values before integrations start.
Direct Nvim jobs use an explicit `_ZO_DATA_DIR`, defaulting to the user's
original data home, so zoxide never writes into retained release data. Explicit
`_ZO_DATA_DIR`, paths with spaces, nested launches and another `NVIM_APPNAME`
remain supported.

The offline eslint_d launcher runs its bundled ESLint fallback without a daemon,
because native daemon state would modify the immutable installation. A project's
own ESLint still uses the native daemon. CI qualification verifies installed
content both before and after its functional checks.

The release does not own anything in `~/bin`. Standalone Python is private to
its tool payload, available explicitly as `current/tools/python/bin/python3`;
neither `python` nor `python3` is exposed in `current/bin`. kubectl and Helm
are public release commands.
Cluster access still needs the appropriate network, kubeconfig, credentials
and any external authentication executables. Krew plugins and optional k9s
helpers are not automatically bundled.

### Selecting a bundled Kubernetes client

The first kubectl or Helm record in `tools.env` is the default. The builder
includes every record for those two tools; other tools use only their default.
Launchers resolve one physical release and run its client without using asdf,
searching `.tool-versions`, downloading tools or detecting the cluster version.

```bash
kubectl version --client
helm version --short

# Select an exact version for one command:
KUBECTL_VERSION=1.34.13 kubectl get nodes
HELM_VERSION=3.22.2 helm list

# Select versions for this shell and commands started from it:
export KUBECTL_VERSION=1.34.13 HELM_VERSION=3.22.2
kubectl get pods
helm list

# Return to defaults from the active release:
unset KUBECTL_VERSION HELM_VERSION
```

Unset or empty variables select the default. A version may use one optional
leading `v`: `HELM_VERSION=v3.22.2` and
`HELM_VERSION=3.22.2` select the same executable as the default. An invalid or unbundled
version fails clearly, without falling back to another tool
provider. Explicit binaries such as `current/bin/kubectl-1.34.13` also work
and are on the release PATH alongside the canonical client launchers.
`release.env` records ordered `KUBECTL_VERSIONS` and `HELM_VERSIONS` lists.
Installation checks every version and the default independently of the
caller's selection. CI also reads an isolated kubeconfig and renders a local
chart offline.

Client selection is inherited by subprocesses that invoke `kubectl` or `helm`
through these launchers. It does not change Kubernetes/Helm libraries embedded
inside other programs. kubectl must be within one minor version of the cluster
API server, as described in the upstream version-skew policy.

Bash keeps asdf shims below `current/bin` in both deployment workflows.
Bundled commands take priority over those shims; commands missing from the
release can fall back to asdf. Executables in `~/bin` take priority over both
providers, so review intentional overrides with `type -a TOOL`.

### Helm schema plugin and project validation

Managed Helm defaults to `share/helm/plugins` in its resolved release when
`HELM_PLUGINS` is unset or empty. The packaged `schema` plugin is built from
the verified `losisin/helm-values-schema-json` release with a minimal manifest
without installation/update download hooks. Host plugins are left in place.
A nonempty `HELM_PLUGINS` selects your own complete plugin directory; it opts
out of the bundled default. A direct versioned Helm executable bypasses that
launcher policy. Older releases without the plugin keep their original
discovery and never borrow a plugin from a newer release.

CI qualification selects the bundled plugin directory explicitly, checks the version
and manifest, generates a local schema with `$ref`, `--bundle` and
`--bundle-without-id` for every bundled Helm version, and exercises yq YAML
documents and jq overlay merging. These checks use no network or user plugins.
Missing or wrong-version tools prevent activation; broken functional behavior
fails CI qualification before publication.

Switch between retained packages with `dotfiles-release set ID`. Both packages
must use the current archive contract described above; rebuild packages with
obsolete layouts. Let the manager update selection; do not edit retained
payloads or `current` by hand.

For NetReveal chart validation, offline means delivery of executables.
Chart repositories, schema endpoints and project pip dependencies may still
use the network. Run validation in a disposable project clone because it
cleans generated outputs, builds dependencies and regenerates schemas. From
that project's root, reread `tool-versions.env` and select its pins for the
whole Task invocation, not just one helper:

```bash
# Create this environment only if it does not already exist.
if [[ ! -e .venv-dotfiles ]]; then
  "$HOME/dotfiles-releases/current/tools/python/bin/python3" -m venv .venv-dotfiles
fi

(
  export PATH="$PWD/.venv-dotfiles/bin:$HOME/bin:$HOME/dotfiles-releases/current/bin:/usr/bin:/bin"
  unset HELM_PLUGINS
  export HELM_CONFIG_HOME="$PWD/.validation-helm/config"
  export HELM_CACHE_HOME="$PWD/.validation-helm/cache"
  export HELM_DATA_HOME="$PWD/.validation-helm/data"
  set -a
  source ./tool-versions.env
  set +a
  python3 --version
  helm version --short
  helm schema version
  yq --version
  jq --version
  task --version
  kubeconform -v
  task validate
)
```

Inspect and reuse an existing suitable `.venv-dotfiles`; never replace it
silently. The private release interpreter is Python `3.14.10`; no public
`python3` is exposed on the release PATH. For PR parity, run `task split-generate` before
`task validate` in the same subshell; its `PyYAML==6.0.2` download is allowed.
The offline package supplies Task `3.55.0` and kubeconform `0.8.0`.
Run the project workflow to verify any differences from its pins.
No chart/schema mirror, Trivy database or live cluster is added.

### User executable overrides

`~/bin` holds your trusted tools, wrappers and executable overrides. Bash
puts an active `VIRTUAL_ENV/bin` first, then `~/bin`, then the selected
release's `current/bin` and remaining providers. Nvim2 keeps the same user
priority ahead of its physically pinned release and Mason tools. Missing
directories are ignored safely, so the connected flow works without a release
store. Bash uses the same provider order whether its configuration comes from
the repository or a release. It does not detect a repository/release mode or
automatically disable asdf; existing shims remain below `current/bin` as a fallback.
For a nondefault store, export `DOTFILES_RELEASE_ROOT` before starting or
reloading Bash; its location is not inferred from the configuration.
Switching between repository and release deployment is a manual choice, not
a startup migration.
Connected `setup-tools` and `setup-asdf` publish commands in `online/bin`;
the shared manager selects them through `current/bin`. Both flows leave `~/bin`
untouched. The old `bin-extras` directory
is no longer added to PATH. The private `~/.extras` configuration hook is separate.

```bash
mkdir -p "$HOME/bin"
# Put an executable here using the command name to override.
source "$HOME/.bashrc"
hash -r
type -a helm
type -P helm
```

Your own `helm` bypasses the release launcher's version selection and plugin
defaults. Its owner supplies that behavior. Remove or move an override and run
`hash -r` to return to the managed executable; reinstalling is unnecessary.
New tmux panes load Bash normally. Existing panes need the same deliberate
reload. Noninteractive jobs and shells that do not load this configuration
receive their inherited PATH.

To start the offline Nvim2 without user-bin overrides, use:

```bash
DOTFILES_IGNORE_USER_BIN=1 "$HOME/dotfiles-releases/current/bin/nvim"
```

In an existing Bash session, export that variable and reload `.bashrc` to
rebuild PATH. Prefixing an arbitrary command with the variable does not rebuild
its inherited PATH. Release runtime checks, builds and repository checks enforce this
setting so local replacements cannot hide a broken payload. With either online
or offline selected, `dotfiles-check` delegates to its managed `health` check.
Online checks use saved `TOOLS` and the optional asdf catalog; offline checks use
saved `OFFLINE_RELEASE_TOOLS` and the package's inventories. Removing a connected
tool takes effect after a full `setup-tools` run and `set online`; retained payloads,
provider data and separately stowed configuration remain. Managed health checks
ignore intentional `~/bin` overrides. Use `type -a TOOL` or
`type -P TOOL` to inspect your interactive selection.

Aliases, absolute executable paths and project-local tools such as
`node_modules` have their own selection rules. The offline launcher's core
Neovim runtime remains fixed; personal `NVIM_APPNAME` profiles retain their
own configuration. Older retained Bash/Neovim configurations can restore older
PATH behavior, and existing processes retain their inherited PATH after a
selection change. `set` and uninstall leave `~/bin` untouched.

Older installers may have left `~/bin/TOOL` links pointing through
`dotfiles-releases/current/bin/TOOL`. They still follow selection, but can
dangle when the new release lacks that tool. There is no automatic cleanup.
After reviewing `ls -la "$HOME/bin"`, this optional command removes only links
with the exact old release target and matching command name. It leaves your
executables, foreign links and `.before-dotfiles-release` backups alone. If
`~/bin` itself is a symlink, review its destination separately instead:

```bash
release_root=${DOTFILES_RELEASE_ROOT:-$HOME/dotfiles-releases}
if [[ -d $HOME/bin && ! -L $HOME/bin ]]; then
  for link in "$HOME/bin/"*; do
    [[ -L $link ]] || continue
    target=$(readlink -- "$link") || continue
    if [[ $target == "../dotfiles-releases/current/bin/${link##*/}" ||
      $target == "$release_root/current/bin/${link##*/}" ]]; then
      printf 'Removing %s -> %s\n' "$link" "$target"
      unlink -- "$link"
    fi
  done
fi
hash -r
```

Restore any original-file backups manually only after reviewing them. A
restored executable in `~/bin` takes priority over the release by design.

The historical 2026-10-01 qualification of source commit
`d4536234f5730fdb0e1f43335f9e0d5c0e79e935` measured the following apparent
sizes with `du -sb`. It did not measure allocated filesystem blocks:

| Platform | Outer archive | Retained `du -sb` | Regular-file bytes |
| --- | ---: | ---: | ---: |
| Debian 13 | 483,095,534 B (460.72 MiB) | 1,628,221,711 B (1.516 GiB) | 1,628,205,324 B |
| Ubuntu 24.04 | 483,098,178 B (460.72 MiB) | 1,628,132,819 B (1.516 GiB) | 1,628,116,432 B |
| Ubuntu 26.04 | 483,173,129 B (460.79 MiB) | 1,628,365,783 B (1.517 GiB) | 1,628,349,396 B |
| Amazon Linux 2023 | 479,423,683 B (457.21 MiB) | 1,642,467,571 B (1.530 GiB) | 1,613,590,766 B |

The post-review qualification of source commit
`57d5a1aaad3878e964825f43d9342da946f475ce`, tree
`507f7bc0e8f64362013703a6bd90380dca13e778`, measured both apparent size and
allocated blocks on the Docker overlay filesystem:

| Platform | Outer A archive | Regular-file bytes | Apparent size | Allocated blocks |
| --- | ---: | ---: | ---: | ---: |
| Debian 13 | 483,131,912 B (460.75 MiB) | 1,628,324,530 B | 1,628,340,927 B (1.517 GiB) | 1,818,140,672 B (1.693 GiB) |
| Ubuntu 24.04 | 483,121,613 B (460.74 MiB) | 1,628,225,590 B | 1,628,241,979 B (1.516 GiB) | 1,818,042,368 B (1.693 GiB) |
| Ubuntu 26.04 | 483,213,756 B (460.83 MiB) | 1,628,458,552 B | 1,628,474,941 B (1.517 GiB) | 1,818,165,248 B (1.693 GiB) |
| Amazon Linux 2023 | 479,465,185 B (457.25 MiB) | 1,613,691,294 B | 1,642,568,099 B (1.530 GiB) | 1,803,411,456 B (1.680 GiB) |

After retaining both complete A and B releases, the corresponding release
store measurements were:

| Platform | Regular-file bytes | Apparent size | Allocated blocks |
| --- | ---: | ---: | ---: |
| Debian 13 | 3,256,654,783 B | 3,256,687,619 B (3.033 GiB) | 3,636,289,536 B (3.387 GiB) |
| Ubuntu 24.04 | 3,256,458,021 B | 3,256,490,841 B (3.033 GiB) | 3,636,097,024 B (3.386 GiB) |
| Ubuntu 26.04 | 3,257,018,226 B | 3,257,051,046 B (3.033 GiB) | 3,636,461,568 B (3.387 GiB) |
| Amazon Linux 2023 | 3,227,487,917 B | 3,285,253,857 B (3.060 GiB) | 3,606,958,080 B (3.359 GiB) |

On Debian, sampling every 0.2 seconds during the A to B upgrade observed a
peak of 3,276,613,163 apparent bytes (3.052 GiB) and 3,657,785,344 allocated
bytes (3.406 GiB). The two read-only input archives occupy another 966,274,252
bytes (921.51 MiB) outside the release store. Combining those inputs with the
measured allocated peak gives 4,624,059,596 bytes (4.306 GiB). Import staging
is created under the measured release store, so it is included when sampled
and must not be added a second time; no staging entry remained after success.
The fresh qualification had no retained legacy installation, which would be
an additional cost on an upgraded host.

The historical approximately 460 MiB archive is the whole offline release, not the
standalone Python archive. Archive sizes remain within the original 435-475
MiB estimate. Allocated retained sizes, unlike the earlier apparent-only
figures, are within the original 1.65-1.90 GiB estimate per release. These
measurements predate bundled kubectl and Helm; refresh them for the new payload.

The [Nvim2 offline notes](../nvim2/.config/nvim2/offline-releases.md) describe the
editor-specific runtime, qualification checks and state behavior. `tool-updates.md`
describes how a new source revision becomes a separately qualified immutable
release.

## Prepared runtime data

Executable installation does not provide service credentials, cluster data,
vulnerability databases or package indexes. Prepare these on a connected
machine and copy them separately.

For Trivy, populate all data needed by version 0.74.0:

```bash
trivy image --cache-dir "$HOME/trivy-cache" --download-db-only
trivy image --cache-dir "$HOME/trivy-cache" --download-java-db-only
trivy config --cache-dir "$HOME/trivy-cache" ./local-config-fixtures
```

Record `db/metadata.json`, `java-db/metadata.json` and
`policy/metadata.json`, including their update and download times. A restricted
filesystem scan uses the prepared data without disabling vulnerability checks:

```bash
trivy filesystem --cache-dir "$HOME/trivy-cache" --scanners vuln \
  --skip-db-update --skip-java-db-update --skip-check-update \
  --offline-scan ./local-filesystem-fixture
trivy config --cache-dir "$HOME/trivy-cache" --skip-check-update \
  ./local-config-fixtures
```

Prepare Kubernetes JSON schemas at an immutable source revision. Validate both
a known valid file and a deliberately invalid file. Add required CRD schemas
explicitly and do not use `-ignore-missing-schemas`:

```bash
kubeconform -strict \
  -schema-location "$HOME/kube-schemas/{{ .ResourceKind }}{{ .KindSuffix }}.json" \
  -schema-location "$HOME/kube-schemas/{{ .ResourceKind }}_{{ .ResourceAPIVersion }}.json" \
  ./manifests
```

Use local inputs for the remaining checks:

```bash
helm template local ./chart
kyverno apply ./policy.yaml --resource ./resource.yaml
KUBECONFIG="$HOME/disposable-kubeconfig" kubectx
KUBECONFIG="$HOME/disposable-kubeconfig" kubens NAMESPACE --force
uv venv --offline --no-python-downloads \
  --python "$HOME/dotfiles-releases/current/tools/python/bin/python3" "$HOME/offline-venv"
uv pip install --python "$HOME/offline-venv/bin/python" \
  --offline --no-index --find-links "$HOME/wheels" PACKAGE
uvx --offline --no-index --from "$HOME/wheels/TOOL.whl" TOOL
```

`gh auth status` distinguishes a working executable from GitHub API access.
K9s needs a reachable Kubernetes API and credentials for interactive use.
Remote Helm repositories, OCI registries and Kyverno image or cluster
operations need their own approved endpoints.

## Local Kubernetes helper inputs

`checkbackups` reads Kubernetes context names from
`~/kube-backup-contexts.txt`. `dumplogs` reads stable pod-name prefixes from
`~/kube-log-prefixes.txt`; do not put generated full pod names in this file.
Both files use the same format: one literal value per line. Blank lines and
full-line comments are ignored, surrounding whitespace and CRLF are accepted,
and duplicates keep their first position. Values are never evaluated as shell
code or split into extra command arguments.

Example contexts:

```bash
cat >"$HOME/kube-backup-contexts.txt" <<'EOF'
# Personal test clusters
development
staging
EOF
```

Example stable pod prefixes:

```bash
cat >"$HOME/kube-log-prefixes.txt" <<'EOF'
# Application pod prefixes
api-
worker-
EOF
```

These files are private operational inputs. Setup and `bstow` do not create,
move or replace them. `checkbackups` needs `kubectl` and `jq`; it queries each
context with `--context` and leaves the current context unchanged. `dumplogs`
needs `kubectl`, queries the current namespace once, and accepts an optional
duration such as `dumplogs 30m`. It writes completed downloads under a
timestamped `*_kubernetes-logs` directory and returns nonzero if any selected
pod fails.

`findpodsonnodepool LABEL_SELECTOR` lists pods on matching nodes without
changing context. `curr` prints the current context and namespace.
`postgres-db-list` uses the current `psql` connection settings and returns a
JSON array of database names. `day` stores daily notes under
`$NOTES/periodic-notes/daily-notes`, falling back to `SECOND_BRAIN` for older
private configuration, and opens them with Nvim2.

## Tmux redraws

The configuration enables synchronized redraws for `xterm-256color` clients.
Terminals supporting this mode display each redraw as one frame, including
cursor visibility changes, so activity in another pane does not flash the
cursor. Reattach the client after changing terminal features; the session and
pane processes keep running.

Reloads append these terminal entries again; duplicate entries are accepted.

## Tmux eye-break timer

Press `Ctrl+a`, release it, then press `t` to open the local eye-break timer
menu. This replaces tmux's built-in clock mode; the status bar still shows
the time. The timer starts disabled and uses 60 minutes by default:

- `s`: start, resume a paused timer, or start a new countdown after completion.
- `p`: pause and show `|| ◷ MM:SS`.
- `r`: reset to the configured duration and wait for Start.
- `m`: enter whole minutes from 1 to 1440 and immediately start a new countdown.
- `o`: hide and disable the timer.

The countdown appears as `◷ MM:SS` before the IP. The clock is a Unicode
character and does not require a patched font. While the timer is visible,
clock/date disappear below 90 columns and the IP disappears below 60; the hostname still
requires 160 columns. At the end, the countdown disappears and the entire
status bar becomes red with white text. This colour is the only completion
signal; there is no extra label or notification. It remains until you start
again, reset, set minutes, or turn the timer off.

The script supplies timer text and state to tmux's native status bar. Layout
and colours stay in `.tmux.conf`, alongside the existing IP and clock.

One timer is shared by all sessions and windows on the same tmux server.
Reloading the config preserves it. Time continues while clients are detached;
the completion colour appears when a client reattaches. Killing the server
clears its state. The timer uses the existing status refresh interval, normally
five seconds with tmux-sensible, so completion may appear up to one interval
late. Paused and disabled timers run no status job; there is no background
countdown loop. The local script is included in both connected installations
and offline releases and requires Bash and `flock` from util-linux.

Run its focused integration checks with a private tmux server and terminal:

```bash
timeout 60s bash tests/tmux_timer_test.sh
```

They also run as part of `task validate:tmux` and `task validate`.

## Tmux plugins

Connected setup and offline builds use the same pinned Git-checkout installer.
`TMUX_PLUGINS` in `tools.env` owns the repository and commit of each plugin;
`TOOLS` and `OFFLINE_RELEASE_TOOLS` select them and define startup order.
New offline releases freeze that selection and order in `OFFLINE_RELEASE_TOOLS` in
`release.env`, which the loader reads when starting tmux.
There is no TPM install/update step or first-session plugin download.

The normal `./setup-tools` installs the binary and all three plugins. Select
the complete tmux setup or an individual plugin explicitly with:

```bash
./setup-tools tmux tmux-sensible tmux-resurrect tmux-continuum
./setup-tools tmux-resurrect
```

Connected checkouts live under `online/share/tmux/plugins/PLUGIN`.
`set online` links selected plugins into `~/.tmux/plugins/PLUGIN`. Relocate the
store with `DOTFILES_RELEASE_ROOT`. Tmux plugin directories must not contain
whitespace: upstream save/restore commands embed their paths without shell
quoting. If HOME contains spaces, choose a store without spaces before setup;
configuration and user data may still live under HOME. The loader uses the
selected checkouts exposed at `~/.tmux/plugins`; in the container, this path
points to `/opt/tmux/plugins` from the image. It resolves each entry point to
its physical path before starting the plugin, so projection links under a
HOME with spaces work with a store without spaces.
`DOTFILES_TMUX_PLUGIN_DIR` is a runtime override for an independently managed
plugin root, not an installer destination. This replaces the TPM-specific
`TMUX_PLUGIN_MANAGER_PATH` setting.

The installer verifies the repository, selected commit and executable entry
point. It refuses symlinks, non-Git paths, different origins and tracked/staged
edits before installing any requested tool. Untracked and ignored files are
preserved; a conflicting file stops a checkout. A selected pin is reused without
network access. A failed clone leaves no partially published plugin directory.
Plugin-only requests prepare the online store and manager link without binary
ownership records. The common release-root lock serializes all installers.
Session data under `~/.tmux/resurrect` or the plugin's XDG data path is untouched.

Offline builds place the same checkouts under `release/share/tmux/plugins`.
The shared `tmux/.tmux/load-plugins.sh` reads the catalog beside the loaded
configuration and runs selected plugin entries directly.
For offline sessions it uses the launcher's physical release path, ignoring the
online plugin-root override. Startup and reload never fetch or update plugins.
An explicit `tmux -f FILE` is authoritative in both flows.

An existing `~/.tmux/plugins/tpm` is left untouched and is no longer loaded.
Start a new server when moving from TPM to this configuration: a server that
previously loaded TPM may retain its old key bindings until it exits.
Do not use TPM's former install/update keys to manage these pinned checkouts.

## Krew

Krew remains separate from `setup-tools`. Read its first release record,
download and verify `krew-linux_amd64.tar.gz`, extract `krew-linux_amd64`, then
install the manager:

```bash
set -euo pipefail
source scripts/setup-lib
source scripts/setup-catalog-lib
source scripts/setup-recipes-lib
load_config "$PWD/tools.env"
select_default_release TOOL_RELEASES krew
archive=$(mktemp)
work=$(mktemp -d)
trap 'rm -f "$archive"; rm -rf "$work"' EXIT
download_file "$RELEASE_URL" "$archive"
verify_sha256 "$archive" "$RELEASE_SHA256"
tar -xzf "$archive" -C "$work"
"$work/krew-linux_amd64" install krew
"$HOME/.krew/bin/kubectl-krew" version
```

Install and pin needed kubectl plugins through Krew. For a restricted machine,
transfer the manager and each complete plugin installation; a copied kubectl
executable does not include plugins.

## Validation

`validation.env` owns `VALIDATION_TOOLS`, `VALIDATION_RELEASES` and
`YAMLLINT_VERSION`. Task and GitHub Actions install their check tools from
this manifest directly into the Git-ignored root `bin/` directory. Yamllint's
private Python environment lives under `bin/yamllint-VERSION`; `bin/yamllint`
links to its executable.
`VALIDATION_RELEASES[python]` independently pins the standalone Python runtime
used by all Python-backed validation. `install-validation-tool python` checks
the archive SHA-256 and installs it under `bin/python-VERSION`; `bin/python`
is a private directory link. Task prepares it automatically, and installing
Yamllint directly also prepares it. No `python` or `python3` executable shim is
created in `bin/`, `~/bin` or a release's `current/bin`.
Changes to development tools in `tools.env` or editor Python locks do not
select new repository validation versions.

OS prerequisites belong to the normal setup role in `system.env`, not the
validation version manifest. Run `./setup-system` to prepare `script` for
private terminals and `ps`/`pkill` for process checks and cleanup.
Debian/Ubuntu provide `script` through `bsdutils` and process tools
through `procps`; Amazon Linux uses `util-linux` and `procps-ng`. The minimal
offline runtime does not include repository-only validation prerequisites.

Validation uses `bin/python/bin` on every supported platform, including Amazon
Linux, so the OS Python version and its venv/pip packages do not affect it.
Normal setup still provides OS Python and venv support for connected Mason.
Yamllint venvs reference the versioned private interpreter, not the moving
`bin/python` link. A new Python pin rebuilds Yamllint's venv even if its own pin
is unchanged; installation failure preserves the previous venv and interpreter.
Previously published Python runtimes and venvs are kept because existing venvs
can still reference them. There is no ownership database or previous/pending state.

Tmux for configuration tests comes from the existing PATH, including the
selected installation's `current/bin` and user overrides in `~/bin`. Validation prepends
its private Python bin and pinned tool directory without hiding those providers.
Empty PATH entries are removed to avoid resolving programs from the working directory.

Run the repository checks through Task:

```bash
bash scripts/install-validation-tool task
bin/task validate
```

Release manager and connected tool tests run in separate scenarios with fresh
temporary homes. Run a focused scenario while investigating a failure:

```bash
bash tests/dotfiles_release_runner.sh lifecycle
bash tests/setup_tools_runner.sh recovery
```

Repository-owned shell sources are linted from their real checked-in paths.
`validate:bash` retains batch logic tests and also runs actual Bash prompt loops
on private pseudo-terminals. Those sessions exercise Ctrl-L, generated fzf
Readline bindings, recall of another shell's commands, repeated startup loading,
foreign prompt/EXIT hooks and automatic archiving while another shell is open.
External prompt and fzf initialization is supplied by deterministic fixtures;
release qualification separately exercises the packaged tools. Task supplies
the private Python; util-linux `script` is required, with no host-dependent test skips. Each run uses
temporary homes and cleans up its shells on failure or interruption.

`validate:fish` checks Fish syntax and uses the same PTY process, timeout and
cleanup support for separate Fish scenarios. It proves plain/login startup,
shared configuration, directory aliases, argument and exit-code preservation,
Ctrl-L, Ctrl-R/fzf, Ctrl-C, persistent history and accepted autosuggestions.
Reload checks preserve PATH and prevent duplicate prompt hooks. The pinned
standalone Fish release in `validation.env` makes this validation work without
Docker. Container qualification additionally runs those scenarios against
actual fzf, zoxide, kubectl and Oh My Posh installations, including Ctrl-T file
selection and its Bash preview command.

The Bash startup also conditionally loads distribution-owned Midnight
Commander and bash-completion files. Their paths differ by supported
platform, so each distribution qualification uses the actual packaged files
and exercises startup there; upstream package contents are not copied into the
repository or replaced with empty lint fixtures. Generated Python and uv
activation scripts are exercised in isolated prompt tests.

fzf key bindings use `fzf --bash` from the managed version. Old distribution
key-binding files and `~/.fzf.bash` are no longer sourced. Missing optional
integration tools are skipped; failed initialization emits a warning without
aborting startup. A plain or colored fallback prompt remains available when
Oh My Posh is absent or fails.

Ctrl+T inserts a selected file path into the Bash command line and previews
the file with the same bat/batcat/sed selection as `ff`, limited to 500 lines.
Esc cancels without replacing the command you were typing. The dotfiles set
`FZF_CTRL_T_OPTS` when loading `.bash_aliases`; private `.extras` can override
these options after startup. Ctrl+R and history synchronization are unchanged.

`gl` shows the current branch's Git history, one line per commit: short hash,
branch/tag decorations, subject, author and author date in `DD.MM.YYYY`.
Colors are automatic in a terminal and omitted when redirecting output.
An optional first number limits the commits; remaining arguments go to `git log`:

```bash
gl
gl 5
gl 5 --graph
gl 10 --all
gl 5 --author='Jan Kowalski'
```

In Bash and Fish, `gsh` shows `HEAD`. A number selects an ancestor, so
`gsh 1 --stat` runs `git show HEAD~1 --stat`. Other arguments go to Git.

`gc 'message'` creates a commit from staged changes. `gca` amends the last
commit with staged changes, preserving its message without opening an editor.
`gca 'message'` also replaces the message. Neither shortcut runs `git add` or
pushes. Amend changes the commit ID, so avoid it for commits other people
already use.

```bash
gc 'initial message'
gca
gca 'corrected message'
```

Tmux's `Ctrl+a c`, `Ctrl+a %` and `Ctrl+a "` create a window or split in the
active local pane's current directory. This does not discover a remote SSH
session's directory. `validate:tmux` exercises all three actual key bindings,
including a directory containing spaces and quotes, as well as config reload
and the eye timer.

`~/.extras` is an optional private input outside repository static analysis.
It is loaded only when present; a load failure emits a warning without aborting
startup. Its contents remain the user's responsibility.

Workflow validation runs locally without GitHub credentials. Set `GH_TOKEN`,
`GITHUB_TOKEN` or use an active `gh` login to additionally enable Zizmor's
online audits. The GitHub Actions workflow supplies its repository token.
