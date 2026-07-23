# workstation-bootstrap

A production-quality, portable bootstrap that converges a fresh **Ubuntu** or
**macOS** machine toward a consistent, Homebrew-first development environment —
with a single command:

```bash
./bootstrap.sh
```

The same command is used for the **first run**, **after a reboot**, **after an
interrupted run**, or just to **verify** the machine still matches the desired
state. There are no subcommands (`install`, `resume`, `doctor`, …) and no
required flags. The script detects your platform and the *actual* installed
state, installs and configures only what is missing, and is safe to run over
and over (idempotent).

---

## Table of contents

- [Supported systems](#supported-systems)
- [Design goals](#design-goals)
- [Quick start](#quick-start)
- [What one run does](#what-one-run-does)
- [Automatic platform & hardware detection](#automatic-platform--hardware-detection)
- [Package-manager strategy (Homebrew-first)](#package-manager-strategy-homebrew-first)
- [Installed tools](#installed-tools)
- [FFmpeg & media tooling](#ffmpeg--media-tooling)
- [Python & uv workflow](#python--uv-workflow)
- [Shell & dotfile management](#shell--dotfile-management)
- [Git configuration](#git-configuration)
- [Graphical applications](#graphical-applications)
- [NVIDIA auto-detection (Ubuntu)](#nvidia-auto-detection-ubuntu)
- [Reboot & automatic continuation](#reboot--automatic-continuation)
- [Configuration: `config/packages.conf`](#configuration-configpackagesconf)
- [Repeated-run behavior (idempotency)](#repeated-run-behavior-idempotency)
- [Logs, state & backups](#logs-state--backups)
- [Repository layout](#repository-layout)
- [Actions intentionally left manual](#actions-intentionally-left-manual)
- [Security considerations](#security-considerations)
- [Troubleshooting](#troubleshooting)
- [Testing & validation](#testing--validation)
- [Limitations](#limitations)

---

## Supported systems

| Platform token         | OS                         | Architecture        |
| ---------------------- | -------------------------- | ------------------- |
| `macos-apple-silicon`  | macOS on Apple Silicon     | arm64               |
| `ubuntu-x86_64`        | Ubuntu Desktop             | x86-64              |
| `ubuntu-arm64`         | Ubuntu Desktop             | ARM64 (where practical) |

Ubuntu machines are supported **with or without** an NVIDIA GPU. Intel macOS is
recognized on a best-effort basis, but Apple Silicon is the officially
supported macOS target. Any other OS (a non-Ubuntu Linux, Windows, …) prints a
clear *unsupported platform* message and exits **without making changes**.

You never select a platform manually. Detection uses `uname`, `/etc/os-release`,
`dpkg`, `sw_vers`/`sysctl`, `lspci`, and the available package-manager commands.

## Design goals

- **Consistency** across Ubuntu and macOS via Homebrew as the primary manager.
- **Safety** — never destructive; asks before privileged/security-sensitive steps.
- **Portability** — one script, both platforms; even runs under macOS's bash 3.2.
- **Idempotency** — the machine's *actual state* is the source of truth; a state
  file is used only for continuation/logging, never as the sole authority.

## Quick start

```bash
git clone <repository-url>
cd bootstrap
./bootstrap.sh
```

After an Ubuntu reboot (e.g. following an NVIDIA driver install), simply run the
same command again:

```bash
./bootstrap.sh
```

> Do **not** run it with `sudo`. It refuses to run as root and will ask for
> elevated privileges only for the specific system steps that need them.

## What one run does

1. **Detect** platform, architecture, desktop, GPU, package managers, shell.
2. **Inspect** what is already installed (real machine state).
3. **Plan** — print a concise summary of the changes that remain.
4. **Confirm** — only for actions that are privileged, security-sensitive, or
   destructive (APT installs, Homebrew install, NVIDIA driver, changing shell).
5. **Install/configure** only the missing components.
6. **Verify** installed components (`--version` checks, `nvidia-smi`, FFmpeg caps).
7. **Log** everything to a timestamped file.
8. **Report** whether a reboot is required.
9. **Exit successfully** — quickly — when everything relevant is already present.

## Automatic platform & hardware detection

Detection logic lives in [`lib/detect.sh`](lib/detect.sh) and is built from small
**pure** functions so it can be unit-tested without touching the real machine:

- `classify_platform "$(uname -s)" "$(uname -m)" "$os_release_id"` →
  `macos-apple-silicon` / `ubuntu-x86_64` / `ubuntu-arm64` / `unsupported`.
- On Linux, the distribution ID is read from `/etc/os-release`. **Only Ubuntu**
  is accepted; any other distro is reported as unsupported and no changes are made.
- On macOS, Apple Silicon is identified from `uname -m` (`arm64`).
- The GPU is described from `lspci` (Linux) or reported as the Apple integrated
  GPU (macOS). NVIDIA presence is a separate, explicit check.

Example detection summaries:

```text
==> Detection
Operating system: macOS 15.5
Architecture:     Apple Silicon arm64
Package manager:  Homebrew
Homebrew prefix:  /opt/homebrew
GPU:              Apple integrated GPU
NVIDIA setup:     skipped (not applicable on macOS)
```

```text
==> Detection
Operating system: Ubuntu 24.04.1 LTS
Architecture:     x86_64
Desktop:          GNOME
Package managers: APT, Homebrew, Flatpak
Homebrew prefix:  /home/linuxbrew/.linuxbrew
GPU:              NVIDIA Corporation TU104 [GeForce RTX 2070 SUPER]
NVIDIA driver:    missing
NVIDIA setup:     required
```

## Package-manager strategy (Homebrew-first)

**Homebrew is the primary package manager on both platforms.** Every portable
command-line tool, developer utility, media tool, and language manager comes
from Homebrew (see the [`Brewfile`](Brewfile)), so the same executable names and
versions are available on Ubuntu and macOS alike — you use `fd` and `bat`, never
Ubuntu's `fdfind`/`batcat`, and no compatibility symlinks are created.

**APT is reserved for Ubuntu-specific, system-level components only:**

- Homebrew prerequisites (`build-essential`, `procps`, `curl`, `file`, `git`, `ca-certificates`)
- login-shell integration (`zsh`, registered in `/etc/shells`)
- Flatpak + GNOME Software Flatpak integration, GNOME Tweaks (when GNOME present)
- firewall (`ufw`), firmware updates (`fwupd`), PCI tools (`pciutils`)
- NVIDIA driver + `ubuntu-drivers-common` (only when an NVIDIA GPU is present)
- archive helpers and other base system utilities

Portable tools such as **FFmpeg, MediaInfo, yt-dlp, GitHub CLI, ShellCheck,
tmux, ripgrep, fd, bat, eza, …** are **never** installed through APT. The test
suite enforces this (see [Testing](#testing--validation)).

**Homebrew installation locations:**

| Platform                | Prefix                        |
| ----------------------- | ----------------------------- |
| macOS (Apple Silicon)   | `/opt/homebrew`               |
| Ubuntu / Linuxbrew      | `/home/linuxbrew/.linuxbrew`  |

Homebrew is installed via its official installer, **never as root**, and only
when it is not already present. Its environment is loaded through the managed
Zsh block (below) using `brew shellenv`, with the prefix detected at runtime — so
one shell block works unchanged on both platforms.

The Brewfile is applied convergently:

```bash
brew bundle check  --file Brewfile          # if satisfied, do nothing
brew bundle install --file Brewfile --no-upgrade   # install only what's missing
```

`--no-upgrade` means bootstrap **never force-upgrades** unrelated, already-working
packages on a repeat run.

## Installed tools

Declared in [`Brewfile`](Brewfile), installed via Homebrew on both platforms:

`git`, `gh`, `git-delta` (delta), `lazygit`, `starship`, `tmux`, `zoxide`,
`direnv`, `fzf`, `ripgrep` (rg), `fd`, `bat`, `eza`, `tree`, `jq`, `yq`, `btop`,
`dust`, `duf`, `ncdu`, `shellcheck`, `just`, `hyperfine`, `tldr`, `httpie` (http),
`parallel`, `wget`, `rsync`, `ffmpeg` (+ `ffprobe`), `mediainfo`, `yt-dlp`, `uv`.

Zsh itself is provided by the system (APT on Ubuntu, the built-in Zsh on macOS)
because the login shell must be registered with the OS.

## FFmpeg & media tooling

FFmpeg is installed **through Homebrew on both Ubuntu and macOS** — never through
APT:

```bash
brew install ffmpeg   # (declared in the Brewfile)
```

Verification runs:

```bash
ffmpeg -version
ffprobe -version
mediainfo --Version
yt-dlp --version
```

On **Ubuntu with a working NVIDIA driver**, bootstrap inspects the Homebrew
FFmpeg build for hardware capabilities and reports what it finds — it does **not**
assume NVENC is present:

```bash
ffmpeg -hide_banner -encoders   # looks for h264_nvenc / hevc_nvenc
ffmpeg -hide_banner -hwaccels   # looks for cuda / nvdec
```

If the standard Homebrew formula lacks NVENC, that limitation is reported
clearly. Bootstrap never adds untrusted taps or custom FFmpeg builds. On
**macOS**, VideoToolbox encoder availability is reported similarly.

## Python & uv workflow

`uv` is the primary Python installer and project/tool manager, installed through
Homebrew (never via the standalone curl installer when Homebrew is available).

Bootstrap will, only when needed:

- provision a user-managed Python via `uv` (prefers **Python 3.14**, falls back
  cleanly to the newest stable Python if 3.14 is unavailable);
- install common dev tools as isolated uv tools — `ruff`, `pytest`,
  `pre-commit`, `ipython` — each only if its executable and `uv tool list` entry
  are missing.

It **never** uses `sudo pip` and **never** modifies the OS-managed Python.

Everyday usage:

```bash
uv init                 # start a project
uv venv                 # create a virtual environment
uv add requests         # add a dependency
uv run python main.py   # run inside the project environment
uv tool list            # show installed uv tools
```

## Shell & dotfile management

- **Zsh** is the preferred interactive shell. The login shell is changed to Zsh
  **only if it isn't already Zsh**, after verifying the target is listed in
  `/etc/shells`. `chsh` is never run redundantly. (Toggle via `packages.conf`.)
- **`~/.zshrc`** is managed through a clearly delimited block:

  ```text
  # >>> workstation-bootstrap >>>
  ...
  # <<< workstation-bootstrap <<<
  ```

  Everything **outside** the markers is preserved untouched. On each run the
  block is inserted (if absent), replaced (if its content changed), or left
  **byte-for-byte unchanged** (if it already matches — the file isn't even
  rewritten). The block initializes Homebrew (runtime-detected prefix),
  `~/.local/bin`, Starship, zoxide, direnv, and fzf, and adds a few safe aliases
  (`ls`/`ll`/`la`/`lt` via eza, `cat` via bat, `gs`/`gd`/`gl`). No alias ever
  shadows a destructive command like `rm`, `cp`, or `mv`.
- **Starship** (`~/.config/starship.toml`) and **tmux** (`~/.tmux.conf`) are
  installed as **symlinks** into the repo. An existing symlink pointing at the
  right target is left alone; a conflicting file/symlink is **backed up** first.

Configuration files are backed up **before their first modification** into a
timestamped directory (see [Logs, state & backups](#logs-state--backups)); no
new backup is made on a run that changes nothing.

## Git configuration

Bootstrap adds an `[include]` of [`config/gitconfig`](config/gitconfig) to your
`~/.gitconfig` — exactly once — providing non-personal defaults (default branch
`main`, delta diffs, sensible pull/fetch/push behavior, `rerere`, remote
pruning, histogram diffs). It **never** sets or overwrites your name, email,
signing key, credential helper, GitHub identity, or SSH keys. Because it's an
*include*, anything you set in your own `~/.gitconfig` takes precedence and all
unrelated configuration is preserved.

## Graphical applications

Installed **only** if `ENABLE_GUI_APPS=true` (default) and gated so the same app
is never installed twice from different managers:

- **Ubuntu** → Flatpak (Flathub), by exact application ID.
- **macOS** → Homebrew casks.

Default set (broadly useful): VSCodium, KeePassXC, VLC, LocalSend, qBittorrent,
LibreOffice — plus **Flatseal** and **Extension Manager** on Ubuntu GNOME.

Optional creative set (`ENABLE_CREATIVE_APPS=true`): OBS Studio, GIMP, Krita,
Inkscape, Kdenlive, Audacity.

Before installing, bootstrap checks the relevant source (Flatpak app IDs on
Ubuntu; cask list **and** `/Applications` + `~/Applications` bundles on macOS)
and skips anything already present. Flathub is added once, for your user, and
never duplicated.

## NVIDIA auto-detection (Ubuntu)

Fully automatic and Linux-only ([`lib/nvidia.sh`](lib/nvidia.sh)):

1. Detect a physical NVIDIA GPU with `lspci`. No GPU → **every** NVIDIA action is skipped.
2. If a GPU is present, check for a working driver with `nvidia-smi`.
3. Working driver → **left untouched** (never reinstalled or upgraded).
4. Missing/broken driver → install via Ubuntu's own `ubuntu-drivers autoinstall`.
5. A reboot is then flagged (see below).

Bootstrap **never** downloads or runs NVIDIA `.run` installers, **never**
installs the full CUDA toolkit by default, and makes no NVIDIA assumptions on
ARM64 (that stack differs). If a freshly installed module fails to load and
**Secure Boot** is enabled, bootstrap explains the MOK-enrollment requirement.
On macOS, all NVIDIA logic is skipped; the Apple GPU is reported for information.

## Reboot & automatic continuation

Some Ubuntu changes (NVIDIA driver, kernel) need a reboot. Bootstrap:

- finishes all safe work it can before the reboot;
- records pending state under `~/.local/state/workstation-bootstrap/`;
- tells you clearly that a reboot is required — but **never reboots on its own**.

After you reboot, run **the same command** again:

```bash
./bootstrap.sh
```

It re-inspects the real machine, verifies the driver is now active (clearing the
pending-reboot state), and continues. If you run it again *before* rebooting, it
detects the still-inactive driver, reminds you a reboot is pending, and does
**not** reinstall anything. There is no `--resume` flag.

## Configuration: `config/packages.conf`

Optional software is toggled in [`config/packages.conf`](config/packages.conf).
The defaults are useful out of the box — you shouldn't need to edit anything.

| Variable                     | Default  | Effect                                             |
| ---------------------------- | -------- | -------------------------------------------------- |
| `ENABLE_GUI_APPS`            | `true`   | Broadly-useful desktop apps (Flatpak/casks)        |
| `ENABLE_CREATIVE_APPS`       | `false`  | Larger creative/media apps                         |
| `ENABLE_PODMAN`              | `false`  | Rootless Podman container tooling (Homebrew)       |
| `ENABLE_UV_TOOLS`            | `true`   | Provision Python + ruff/pytest/pre-commit/ipython  |
| `PYTHON_PREFERRED_VERSION`   | `3.14`   | Preferred uv-managed Python (falls back if absent) |
| `ENABLE_SET_DEFAULT_SHELL`   | `true`   | Change the login shell to Zsh (only if not already)|

**Container tooling:** with `ENABLE_PODMAN=true`, Podman is installed via
Homebrew. Docker is never installed automatically, and never alongside Podman.
On macOS you're told how to initialize a Podman VM manually (bootstrap never
recreates an existing machine); on Ubuntu, rootless Podman is preferred.

## Repeated-run behavior (idempotency)

Idempotency is a primary acceptance criterion. Running `./bootstrap.sh` again is
always safe and normally finishes quickly:

- APT: only genuinely-missing packages are installed (checked with `dpkg-query`);
  no install command runs when the set is empty; `apt-get update` runs at most
  daily; `apt full-upgrade` is never run.
- Homebrew: `brew bundle check` short-circuits the whole bundle when satisfied;
  otherwise only missing formulae are added, with no unrelated upgrades. Already
  installed formulae and casks are detected and skipped.
- Flatpak: apps already installed (by exact ID) are skipped; Flathub is never
  re-added.
- Config: identical managed blocks and config files are **not rewritten**;
  correct symlinks are left as-is.
- A deleted or stale state file changes nothing — the machine is always
  re-inspected, so nothing is needlessly reinstalled.

When there's nothing to do, you'll see:

```text
Workstation is already configured.
No packages were installed.
No configuration files were changed.
Reboot required: no
```

## Logs, state & backups

Everything lives under `~/.local/state/workstation-bootstrap/`:

```text
~/.local/state/workstation-bootstrap/
├── state.env                 # detected platform/arch, last run, reboot flags
├── reboot-required           # present only while a reboot is pending
├── logs/bootstrap-<ts>.log   # one timestamped log per run
└── backups/<ts>/             # copies of files taken before first modification
```

Logs capture the detected platform/architecture, package-manager paths, Homebrew
prefix, GPU, planned/executed actions, skipped items, warnings, failures, the
reboot requirement, and verification results. **Secrets are never logged** (no
passwords, tokens, keys, or credential-bearing URLs). State is written
atomically and is **never** the sole source of truth — the machine is always
re-verified.

## Repository layout

```text
bootstrap/
├── bootstrap.sh          # single entry point; orchestrates all phases
├── Brewfile              # canonical cross-platform Homebrew formula set
├── README.md
├── config/
│   ├── starship.toml     # prompt config (symlinked to ~/.config)
│   ├── gitconfig         # non-personal git defaults (included, not overwritten)
│   └── packages.conf     # optional-feature toggles
├── dotfiles/
│   ├── zshrc.block       # content of the managed ~/.zshrc block
│   └── tmux.conf         # tmux config (symlinked to ~/.tmux.conf)
├── lib/
│   ├── common.sh         # logging, state, backups, atomic writes, managed blocks
│   ├── detect.sh         # OS/arch/desktop/GPU detection (pure, testable)
│   ├── packages.sh       # APT/Homebrew/Flatpak/uv idempotent helpers
│   ├── config.sh         # shell block, starship/tmux symlinks, git, chsh
│   ├── ubuntu.sh         # APT baseline, Linux Homebrew, Flatpak apps
│   ├── macos.sh          # Command Line Tools, Homebrew, casks
│   └── nvidia.sh         # NVIDIA detection + Ubuntu driver handling
└── tests/
    └── bootstrap_tests.bats
```

## Actions intentionally left manual

- **Git identity** (name, email, signing key) — never set for you.
- **Rebooting** — always your explicit choice.
- **macOS Command Line Tools** — Apple's GUI installer can't be fully automated;
  bootstrap triggers it and asks you to finish, then continue.
- **macOS privacy permissions** (Full Disk Access, Accessibility, Screen
  Recording) — granted by you in System Settings when an app requests them.
- **Secure Boot / MOK enrollment** for NVIDIA modules — explained, not automated.
- **Podman VM on macOS** — you decide when to `podman machine init`.

## Security considerations

Bootstrap will **not**: format/repartition disks, modify bootloaders, disable
Secure Boot, disable macOS security controls, install NVIDIA software on macOS,
install NVIDIA drivers without an NVIDIA GPU, install the full CUDA toolkit by
default, install FFmpeg via APT, install Homebrew-managed CLI tools via APT, use
`sudo pip`, run Homebrew as root, overwrite whole dotfiles, delete unrelated user
config, change your Git identity, log secrets, or reboot without confirmation.

It refuses to run as root, requests `sudo` only for the specific system steps
that need it, and asks for confirmation before privileged/security-sensitive
actions. The only network-fetched-and-executed script is Homebrew's **official**
installer, run non-interactively and never as root.

## Troubleshooting

- **"Do not run as root"** — run `./bootstrap.sh` as your normal user (no `sudo`).
- **`brew` not found after install** — open a new terminal (so the managed Zsh
  block runs `brew shellenv`) or run `eval "$(<prefix>/bin/brew shellenv)"`.
- **`nvidia-smi` fails after driver install** — reboot, then run bootstrap again.
  If it still fails with Secure Boot enabled, enroll the MOK key or disable
  Secure Boot in firmware.
- **A GUI app didn't appear on Ubuntu** — ensure Flatpak/Flathub are set up
  (they are added automatically) and check `flatpak list --app`.
- **Shell didn't change** — `chsh` needs your password; if it was skipped, run
  `chsh -s "$(command -v zsh)"` and log out/in.
- **See the full log** — `~/.local/state/workstation-bootstrap/logs/`.

## Testing & validation

The project is validated with:

- `bash -n` (syntax) on every shell file.
- **ShellCheck** on `bootstrap.sh` and all `lib/*.sh` (clean).
- A **Bats** suite ([`tests/bootstrap_tests.bats`](tests/bootstrap_tests.bats),
  36 tests) covering platform classification (Apple Silicon / Ubuntu x86_64 /
  Ubuntu arm64 / unsupported), `/etc/os-release` parsing, managed-block
  insert/replace/no-op + backup, `ensure_file_content`/symlink helpers, APT/
  Homebrew/Flatpak/uv detection (via mocked commands), NVIDIA present/absent and
  the macOS skip path, reboot/interrupted-state handling, the "state isn't the
  sole source of truth" guarantee, cross-platform isolation (macOS code invokes
  no Linux tools and vice-versa), and the policy that FFmpeg/portable tools are
  never APT-managed.

Run them yourself:

```bash
bash -n bootstrap.sh lib/*.sh
shellcheck --shell=bash bootstrap.sh lib/*.sh
bats tests/bootstrap_tests.bats
```

Non-interactive/CI note: set `BOOTSTRAP_ASSUME_YES=1` to auto-confirm privileged
steps. Normal users never need it. `NO_COLOR=1` disables color; `WSB_DEBUG=1`
adds verbose output.

## Limitations

- Symlinked configs (`starship.toml`, `tmux.conf`) point into the cloned repo;
  keep the repository in place (moving/deleting it breaks the symlinks — re-run
  bootstrap after moving to relink).
- The standard Homebrew FFmpeg formula may not include NVENC on Linux; bootstrap
  reports this rather than building a custom FFmpeg.
- ARM64 NVIDIA driver installation is not automated (the stack differs from
  desktop x86_64).
- macOS Command Line Tools and certain permissions require a manual step by design.
- Intel macOS works on a best-effort basis; Apple Silicon is the supported target.
```
