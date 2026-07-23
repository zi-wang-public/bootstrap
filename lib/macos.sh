#!/usr/bin/env bash
# =============================================================================
# lib/macos.sh
# -----------------------------------------------------------------------------
# macOS-specific provisioning: Apple Command Line Tools, Homebrew under
# /opt/homebrew, and graphical applications via Homebrew casks.
#
# Runs NO Linux-specific tooling (apt, flatpak, lspci, ubuntu-drivers,
# systemd, GNOME). Never uses sudo for Homebrew and never touches Apple's
# system Python.
# =============================================================================

if [ -n "${_WSB_MACOS_LOADED:-}" ]; then
	return 0
fi
_WSB_MACOS_LOADED=1

# -----------------------------------------------------------------------------
# Apple Command Line Tools (provides git, clang, make, headers).
# -----------------------------------------------------------------------------
macos_clt_installed() {
	xcode-select -p >/dev/null 2>&1
}

macos_ensure_clt() {
	step "Apple Command Line Tools"
	if macos_clt_installed; then
		mark_present "Command Line Tools"
		return 0
	fi
	info "Requesting Command Line Tools installation (a GUI dialog will appear)"
	# `xcode-select --install` opens Apple's installer UI; it cannot be fully
	# automated. We trigger it and instruct the user to finish, then continue.
	xcode-select --install >/dev/null 2>&1 || true
	if macos_clt_installed; then
		mark_installed "Command Line Tools"
		return 0
	fi
	mark_warning "Command Line Tools not yet installed. Complete the Apple dialog, then re-run ./bootstrap.sh"
	return 1
}

# -----------------------------------------------------------------------------
# Homebrew under /opt/homebrew (Apple Silicon).
# -----------------------------------------------------------------------------
macos_install_homebrew() {
	step "Homebrew (macOS)"
	if brew_available; then
		brew_shellenv_eval || true
		mark_present "Homebrew ($(brew_bin))"
		return 0
	fi
	if ! confirm "Install Homebrew under ${HOMEBREW_PREFIX:-/opt/homebrew} (not as root)?" "y"; then
		mark_skipped "Homebrew install (declined)"
		return 1
	fi
	info "Running the official Homebrew installer (not as root)"
	if run_cmd env NONINTERACTIVE=1 /bin/bash -c \
		"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; then
		if brew_shellenv_eval && brew_available; then
			mark_installed "Homebrew (macOS)"
			return 0
		fi
	fi
	mark_failed "Homebrew (macOS) install"
	return 1
}

# -----------------------------------------------------------------------------
# Graphical applications via Homebrew casks. Parallel arrays:
#   cask token || application bundle name (for detecting non-Homebrew installs).
# -----------------------------------------------------------------------------
MACOS_CASK_DEFAULT_TOKENS=(
	vscodium
	keepassxc
	vlc
	localsend
	qbittorrent
	libreoffice
)
MACOS_CASK_DEFAULT_APPS=(
	VSCodium
	KeePassXC
	VLC
	LocalSend
	qBittorrent
	LibreOffice
)

MACOS_CASK_CREATIVE_TOKENS=(
	obs
	gimp
	krita
	inkscape
	kdenlive
	audacity
)
MACOS_CASK_CREATIVE_APPS=(
	OBS
	GIMP
	Krita
	Inkscape
	kdenlive
	Audacity
)

macos_install_casks() {
	if [ "${ENABLE_GUI_APPS:-true}" != "true" ]; then
		mark_skipped "GUI applications (disabled in packages.conf)"
		return 0
	fi
	if ! brew_available; then
		mark_skipped "GUI casks (Homebrew unavailable)"
		return 1
	fi
	step "Graphical applications (Homebrew casks)"
	local i
	i=0
	while [ $i -lt ${#MACOS_CASK_DEFAULT_TOKENS[@]} ]; do
		ensure_brew_cask "${MACOS_CASK_DEFAULT_TOKENS[$i]}" "${MACOS_CASK_DEFAULT_APPS[$i]}" || true
		i=$((i + 1))
	done

	if [ "${ENABLE_CREATIVE_APPS:-false}" = "true" ]; then
		step "Creative applications (Homebrew casks)"
		i=0
		while [ $i -lt ${#MACOS_CASK_CREATIVE_TOKENS[@]} ]; do
			ensure_brew_cask "${MACOS_CASK_CREATIVE_TOKENS[$i]}" "${MACOS_CASK_CREATIVE_APPS[$i]}" || true
			i=$((i + 1))
		done
	else
		mark_skipped "creative applications (disabled in packages.conf)"
	fi
}

# -----------------------------------------------------------------------------
# Informational note about manual, security-sensitive macOS permissions.
# -----------------------------------------------------------------------------
macos_permission_notes() {
	info "Note: some apps may later request macOS permissions (Full Disk Access,"
	info "      Accessibility, Screen Recording). Grant these manually in System"
	info "      Settings > Privacy & Security if and when an app asks."
}
