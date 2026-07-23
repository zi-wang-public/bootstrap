#!/usr/bin/env bash
# =============================================================================
# lib/packages.sh
# -----------------------------------------------------------------------------
# Package-manager detection and idempotent installation helpers for APT,
# Homebrew (formulae + casks + bundle), Flatpak, uv (Python), and Podman.
#
# Every helper inspects ACTUAL machine state (dpkg-query, brew list, flatpak
# list, application bundles) rather than trusting a state file. Installation
# functions build a "missing" set and act only on it.
# =============================================================================

if [ -n "${_WSB_PACKAGES_LOADED:-}" ]; then
	return 0
fi
_WSB_PACKAGES_LOADED=1

# =============================================================================
# APT (Ubuntu system packages only)
# =============================================================================

apt_package_installed() {
	# True only if dpkg reports the package as fully installed.
	local pkg="$1" status
	command_exists dpkg-query || return 1
	status="$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)"
	case "$status" in
		"install ok installed") return 0 ;;
		*) return 1 ;;
	esac
}

# apt_missing_from_list PKG... -> echoes the subset that is NOT installed.
apt_missing_from_list() {
	local pkg
	for pkg in "$@"; do
		apt_package_installed "$pkg" || printf '%s\n' "$pkg"
	done
}

# apt_refresh_metadata: `apt-get update`, but only if the cache looks stale
# (older than ~24h) or absent. Avoids hammering the mirrors on repeat runs.
apt_refresh_metadata() {
	local stamp="/var/lib/apt/periodic/update-success-stamp"
	local lists="/var/lib/apt/lists"
	local need=1
	if [ -d "$lists" ] && [ -n "$(ls -A "$lists" 2>/dev/null)" ]; then
		# Consider fresh if any list file was modified in the last day.
		if find "$lists" -maxdepth 1 -type f -mmin -1440 2>/dev/null | grep -q .; then
			need=0
		fi
	fi
	[ -f "$stamp" ] && find "$stamp" -mmin -1440 2>/dev/null | grep -q . && need=0
	if [ "$need" = "1" ]; then
		info "Refreshing APT package metadata"
		as_root apt-get update -y >>"${LOG_FILE:-/dev/null}" 2>&1 || \
			warn "apt-get update reported an error (continuing)"
	else
		debug "APT metadata is fresh; skipping apt-get update"
	fi
}

# apt_install_if_missing PKG... : install only the missing packages, in one
# apt-get invocation. No-op (and no metadata refresh) when nothing is missing.
apt_install_if_missing() {
	local missing
	missing="$(apt_missing_from_list "$@" | tr '\n' ' ')"
	missing="$(printf '%s' "$missing" | sed -E 's/^ +//; s/ +$//')"
	if [ -z "$missing" ]; then
		return 0
	fi
	info "APT packages to install: $missing"
	apt_refresh_metadata
	# shellcheck disable=SC2086 # intentional word-splitting of the package list
	if run_cmd as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y $missing; then
		local p
		for p in $missing; do
			if apt_package_installed "$p"; then
				mark_installed "apt:$p"
			else
				mark_failed "apt:$p"
			fi
		done
		return 0
	fi
	mark_failed "apt install ($missing)"
	return 1
}

# =============================================================================
# Homebrew
# =============================================================================

# brew_available: functional brew on PATH or at the platform prefix.
brew_available() {
	command_exists brew && return 0
	[ -n "${HOMEBREW_PREFIX:-}" ] && [ -x "${HOMEBREW_PREFIX}/bin/brew" ]
}

# brew_bin: absolute path to the brew executable, or empty.
brew_bin() {
	if command_exists brew; then
		command -v brew
	elif [ -n "${HOMEBREW_PREFIX:-}" ] && [ -x "${HOMEBREW_PREFIX}/bin/brew" ]; then
		printf '%s' "${HOMEBREW_PREFIX}/bin/brew"
	fi
}

# brew_shellenv_eval: load brew into the CURRENT process so later brew/formula
# commands resolve even before the login shell has sourced the managed block.
brew_shellenv_eval() {
	local b
	b="$(brew_bin)"
	[ -n "$b" ] || return 1
	eval "$("$b" shellenv)" 2>/dev/null || return 1
	return 0
}

brew_formula_installed() {
	local f="$1" b
	b="$(brew_bin)" || return 1
	[ -n "$b" ] || return 1
	"$b" list --formula --versions "$f" >/dev/null 2>&1
}

brew_cask_installed() {
	local c="$1" b
	b="$(brew_bin)" || return 1
	[ -n "$b" ] || return 1
	"$b" list --cask --versions "$c" >/dev/null 2>&1
}

# brew_bundle_satisfied FILE : true if every dependency in the Brewfile is
# already installed (so we can skip `brew bundle install` entirely).
brew_bundle_satisfied() {
	local file="$1" b
	b="$(brew_bin)" || return 1
	[ -n "$b" ] || return 1
	"$b" bundle check --file "$file" >/dev/null 2>&1
}

# install_brew_bundle FILE : converge to the declared set. Skips work when the
# bundle is already satisfied; otherwise installs ONLY missing formulae without
# upgrading unrelated packages (`--no-upgrade`).
install_brew_bundle() {
	local file="$1" b
	b="$(brew_bin)" || { mark_failed "Homebrew bundle (brew unavailable)"; return 1; }
	if [ ! -f "$file" ]; then
		mark_warning "Brewfile not found at $file"
		return 1
	fi
	if brew_bundle_satisfied "$file"; then
		mark_present "Homebrew bundle (all formulae satisfied)"
		return 0
	fi
	info "Installing missing Homebrew formulae from Brewfile (no upgrades)"
	if run_cmd "$b" bundle install --file "$file" --no-upgrade; then
		if brew_bundle_satisfied "$file"; then
			mark_installed "Homebrew bundle"
		else
			mark_warning "Homebrew bundle install ran but some formulae remain missing"
		fi
		return 0
	fi
	mark_failed "Homebrew bundle install"
	return 1
}

# ensure_brew_formula NAME : install a single formula if missing (used for uv,
# podman, etc.). Reports status. Returns non-zero only on install failure.
ensure_brew_formula() {
	local f="$1" b
	b="$(brew_bin)" || { mark_failed "brew:$f (brew unavailable)"; return 1; }
	if brew_formula_installed "$f"; then
		mark_present "brew:$f"
		return 0
	fi
	if run_cmd "$b" install "$f"; then
		if brew_formula_installed "$f"; then
			mark_installed "brew:$f"
			return 0
		fi
	fi
	mark_failed "brew:$f"
	return 1
}

# ensure_brew_cask NAME [APP.app] : install a cask if neither the cask nor an
# existing application bundle of the given name is present (macOS only).
ensure_brew_cask() {
	local cask="$1" appname="${2:-}" b
	b="$(brew_bin)" || { mark_failed "cask:$cask (brew unavailable)"; return 1; }
	if brew_cask_installed "$cask"; then
		mark_present "cask:$cask"
		return 0
	fi
	if [ -n "$appname" ] && macos_app_installed "$appname"; then
		mark_present "app:$appname (present outside Homebrew)"
		return 0
	fi
	if run_cmd "$b" install --cask "$cask"; then
		if brew_cask_installed "$cask"; then
			mark_installed "cask:$cask"
			return 0
		fi
	fi
	mark_failed "cask:$cask"
	return 1
}

# =============================================================================
# Flatpak (Ubuntu graphical apps)
# =============================================================================

flatpak_available() { command_exists flatpak; }

flatpak_remote_exists() {
	local name="$1"
	command_exists flatpak || return 1
	flatpak remotes --columns=name 2>/dev/null | grep -Fxq "$name"
}

# ensure_flathub: add the Flathub remote once, for the current user. Never adds
# a duplicate remote and never runs on macOS.
ensure_flathub() {
	command_exists flatpak || return 1
	if flatpak_remote_exists flathub; then
		mark_present "flathub remote"
		return 0
	fi
	if run_cmd flatpak remote-add --if-not-exists --user \
		flathub https://flathub.org/repo/flathub.flatpakrepo; then
		mark_configured "flathub remote"
		return 0
	fi
	mark_failed "flathub remote"
	return 1
}

flatpak_app_installed() {
	local id="$1"
	command_exists flatpak || return 1
	flatpak list --app --columns=application 2>/dev/null | grep -Fxq "$id"
}

# flatpak_install_app ID [LABEL] : install a Flatpak app by exact ID if absent.
flatpak_install_app() {
	local id="$1" label="${2:-$1}"
	command_exists flatpak || { mark_skipped "$label (flatpak unavailable)"; return 1; }
	if flatpak_app_installed "$id"; then
		mark_present "flatpak:$label"
		return 0
	fi
	if run_cmd flatpak install --user --noninteractive --assumeyes flathub "$id"; then
		if flatpak_app_installed "$id"; then
			mark_installed "flatpak:$label"
			return 0
		fi
	fi
	mark_failed "flatpak:$label"
	return 1
}

# =============================================================================
# macOS application bundles
# =============================================================================

# macos_app_installed NAME : NAME may be "VLC" or "VLC.app"; checks the two
# standard Applications directories.
macos_app_installed() {
	local name="$1"
	case "$name" in
		*.app) ;;
		*) name="${name}.app" ;;
	esac
	[ -d "/Applications/$name" ] && return 0
	[ -d "$HOME/Applications/$name" ] && return 0
	return 1
}

# =============================================================================
# uv / Python
# =============================================================================

uv_tool_installed() {
	local tool="$1"
	command_exists uv || return 1
	uv tool list 2>/dev/null | awk '{print $1}' | grep -Fxq "$tool"
}

# ensure_uv_tool NAME : install a uv-managed CLI tool if its executable is not
# already available AND it is not already tracked by `uv tool list`.
ensure_uv_tool() {
	local tool="$1"
	command_exists uv || { mark_skipped "uv-tool:$tool (uv unavailable)"; return 1; }
	if command_exists "$tool" || uv_tool_installed "$tool"; then
		mark_present "uv-tool:$tool"
		return 0
	fi
	if run_cmd uv tool install "$tool"; then
		mark_installed "uv-tool:$tool"
		return 0
	fi
	mark_failed "uv-tool:$tool"
	return 1
}

# uv_has_any_python : true if uv already manages at least one Python.
uv_has_any_python() {
	command_exists uv || return 1
	uv python list --only-installed 2>/dev/null | grep -q . && return 0
	# Older uv versions: fall back to a plain listing check.
	uv python list 2>/dev/null | grep -qi 'installed' && return 0
	return 1
}

# ensure_uv_python : provision a user-managed Python via uv when none exists.
# Prefers PYTHON_PREFERRED_VERSION and falls back to the newest stable Python.
ensure_uv_python() {
	command_exists uv || { mark_skipped "uv python (uv unavailable)"; return 1; }
	if uv_has_any_python; then
		mark_present "uv python (user-managed Python already present)"
		return 0
	fi
	local pref="${PYTHON_PREFERRED_VERSION:-3.14}"
	info "Installing Python $pref via uv"
	if run_cmd uv python install "$pref"; then
		mark_installed "python $pref (uv)"
		return 0
	fi
	warn "Python $pref unavailable via uv; falling back to newest stable"
	if run_cmd uv python install; then
		mark_installed "python (newest stable, uv)"
		return 0
	fi
	mark_failed "uv python provisioning"
	return 1
}

# =============================================================================
# Podman (optional container tooling)
# =============================================================================

podman_present() { command_exists podman; }
