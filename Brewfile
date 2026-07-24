# =============================================================================
# workstation-bootstrap :: Brewfile
# =============================================================================
#
# Canonical declaration of the portable, cross-platform command-line toolchain.
# Every formula below installs cleanly through Homebrew on BOTH:
#   * macOS (Apple Silicon, prefix /opt/homebrew)
#   * Ubuntu / Linuxbrew (prefix /home/linuxbrew/.linuxbrew)
#
# bootstrap.sh installs from this file with:
#     brew bundle check  --file Brewfile   # skip if already satisfied
#     brew bundle install --file Brewfile --no-upgrade   # add only what's missing
#
# `--no-upgrade` is deliberate: bootstrap converges the machine toward this
# declared set, installing what is missing WITHOUT forcing unrelated upgrades
# of packages that are already present and functional.
#
# GUI applications are intentionally NOT declared here. They are installed as
# Homebrew casks on macOS and Flatpaks on Ubuntu by the platform-specific code,
# gated through config/packages.conf. Keeping the Brewfile to formulae keeps
# `brew bundle` cross-platform and side-effect-light.
# =============================================================================

# --- Version control & forge -------------------------------------------------
brew "git"          # Homebrew git preferred for cross-platform consistency
brew "gh"           # GitHub CLI
brew "git-delta"    # provides the `delta` pager used by config/gitconfig
brew "lazygit"      # terminal UI for git

# --- Shell & prompt ----------------------------------------------------------
brew "starship"     # cross-shell prompt
brew "tmux"         # terminal multiplexer
brew "zoxide"       # smarter `cd`
brew "direnv"       # per-directory environments
brew "fzf"          # fuzzy finder
brew "zsh-autosuggestions"      # fish-like inline suggestions (sourced by the zsh block)
brew "zsh-syntax-highlighting"  # command syntax highlighting (sourced by the zsh block)

# --- Modern CLI replacements & search ---------------------------------------
brew "ripgrep"      # `rg`
brew "fd"           # `fd` (consistent name across platforms; not `fdfind`)
brew "bat"          # `bat` (consistent name across platforms; not `batcat`)
brew "eza"          # modern `ls`
brew "tree"

# --- Data & text -------------------------------------------------------------
brew "jq"
brew "yq"

# --- System & disk introspection --------------------------------------------
brew "btop"
brew "dust"         # `dust` (du replacement)
brew "duf"          # disk usage / free
brew "ncdu"

# --- Developer utilities -----------------------------------------------------
brew "shellcheck"
brew "just"         # command runner
brew "hyperfine"    # benchmarking
brew "tldr"         # simplified man pages
brew "httpie"       # provides `http`
brew "parallel"     # GNU parallel

# --- Networking & transfer ---------------------------------------------------
brew "wget"
brew "rsync"        # up-to-date rsync (newer than some system versions)

# --- Media toolchain (Homebrew only; never APT) ------------------------------
brew "ffmpeg"       # also provides ffprobe
brew "mediainfo"
brew "yt-dlp"

# --- Language tooling --------------------------------------------------------
brew "uv"           # Python installer / project & tool manager
