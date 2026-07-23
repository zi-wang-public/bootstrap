#!/usr/bin/env bash
# =============================================================================
# lib/ubuntu.sh
# -----------------------------------------------------------------------------
# Ubuntu-specific provisioning: the APT system-package baseline (only what
# Ubuntu should own), the Linux Homebrew bootstrap, Flatpak/Flathub setup, and
# graphical applications via Flatpak.
#
# Deliberately DOES NOT install any portable CLI tool through APT — those come
# from Homebrew (see Brewfile). The APT list below is limited to build/runtime
# prerequisites, login-shell integration, hardware/firmware, firewall, Flatpak,
# and GNOME integration.
# =============================================================================

if [ -n "${_WSB_UBUNTU_LOADED:-}" ]; then
	return 0
fi
_WSB_UBUNTU_LOADED=1

# -----------------------------------------------------------------------------
# APT baseline. These are exposed as arrays (not inline lists) so the test
# suite can assert that Homebrew-managed tools never appear here.
# -----------------------------------------------------------------------------

# Core prerequisites for compiling/running Homebrew packages and for a usable
# system. Installed on every supported Ubuntu machine.
UBUNTU_APT_CORE=(
	build-essential
	procps
	curl
	file
	git
	ca-certificates
	gnupg
	software-properties-common
	unzip
	zip
	rsync
	zsh
	ufw
	flatpak
	pciutils
	fwupd
)

# GNOME integration extras, installed only when a GNOME desktop is detected.
UBUNTU_APT_GNOME=(
	gnome-software-plugin-flatpak
	gnome-tweaks
)

# NVIDIA driver-detection helper, installed only when an NVIDIA GPU is present.
# shellcheck disable=SC2034 # consumed by lib/nvidia.sh
UBUNTU_APT_NVIDIA=(
	ubuntu-drivers-common
)

# ubuntu_apt_baseline: install the core APT set (+ GNOME extras if applicable).
ubuntu_apt_baseline() {
	step "Ubuntu system packages (APT)"
	local pkgs
	# Build the effective list.
	set -- "${UBUNTU_APT_CORE[@]}"
	if is_gnome; then
		set -- "$@" "${UBUNTU_APT_GNOME[@]}"
	fi
	pkgs="$*"

	local missing
	missing="$(apt_missing_from_list "$@" | tr '\n' ' ')"
	missing="$(printf '%s' "$missing" | sed -E 's/^ +//; s/ +$//')"
	if [ -z "$missing" ]; then
		mark_present "APT baseline (all present)"
		return 0
	fi
	info "Missing APT packages: $missing"
	if ! confirm "Install ${missing} via apt-get (requires sudo)?" "y"; then
		mark_skipped "APT baseline install (declined)"
		return 1
	fi
	# shellcheck disable=SC2086 # intentional word splitting
	apt_install_if_missing $pkgs
}

# -----------------------------------------------------------------------------
# Homebrew on Linux (Linuxbrew).
# -----------------------------------------------------------------------------
ubuntu_install_homebrew() {
	step "Homebrew (Linux)"
	if brew_available; then
		brew_shellenv_eval || true
		mark_present "Homebrew ($(brew_bin))"
		return 0
	fi
	# Prerequisites required by the Homebrew installer.
	info "Installing Homebrew prerequisites via APT"
	if ! confirm "Install Homebrew prerequisites and Homebrew for Linux (requires sudo)?" "y"; then
		mark_skipped "Homebrew install (declined)"
		return 1
	fi
	apt_install_if_missing build-essential procps curl file git ca-certificates || true

	info "Running the official Homebrew installer (not as root)"
	# The official installer is the canonical, trusted install method. It is run
	# non-interactively and never as root.
	if run_cmd env NONINTERACTIVE=1 /bin/bash -c \
		"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; then
		if brew_shellenv_eval && brew_available; then
			mark_installed "Homebrew (Linux)"
			return 0
		fi
	fi
	mark_failed "Homebrew (Linux) install"
	return 1
}

# -----------------------------------------------------------------------------
# Flatpak + Flathub.
# -----------------------------------------------------------------------------
ubuntu_flatpak_setup() {
	step "Flatpak / Flathub"
	if ! command_exists flatpak; then
		mark_skipped "Flathub (flatpak not installed yet)"
		return 1
	fi
	ensure_flathub
}

# -----------------------------------------------------------------------------
# Graphical applications via Flatpak. IDs are exact current Flathub app IDs.
# Default set is broadly useful; the creative set is gated by packages.conf.
# -----------------------------------------------------------------------------

# Parallel arrays: ID  ||  human label. (bash 3.2: no associative arrays.)
UBUNTU_GUI_DEFAULT_IDS=(
	com.vscodium.codium
	org.keepassxc.KeePassXC
	org.videolan.VLC
	org.localsend.localsend_app
	org.qbittorrent.qBittorrent
	org.libreoffice.LibreOffice
)
UBUNTU_GUI_DEFAULT_LABELS=(
	VSCodium
	KeePassXC
	VLC
	LocalSend
	qBittorrent
	LibreOffice
)

# GNOME-only helpers (default set, only when GNOME is present).
UBUNTU_GUI_GNOME_IDS=(
	com.github.tchx84.Flatseal
	com.mattjakeman.ExtensionManager
)
UBUNTU_GUI_GNOME_LABELS=(
	Flatseal
	"Extension Manager"
)

UBUNTU_GUI_CREATIVE_IDS=(
	com.obsproject.Studio
	org.gimp.GIMP
	org.kde.krita
	org.inkscape.Inkscape
	org.kde.kdenlive
	org.audacityteam.Audacity
)
UBUNTU_GUI_CREATIVE_LABELS=(
	"OBS Studio"
	GIMP
	Krita
	Inkscape
	Kdenlive
	Audacity
)

ubuntu_install_gui_apps() {
	if [ "${ENABLE_GUI_APPS:-true}" != "true" ]; then
		mark_skipped "GUI applications (disabled in packages.conf)"
		return 0
	fi
	if ! command_exists flatpak; then
		mark_skipped "GUI applications (flatpak unavailable)"
		return 1
	fi
	step "Graphical applications (Flatpak)"

	local i
	i=0
	while [ $i -lt ${#UBUNTU_GUI_DEFAULT_IDS[@]} ]; do
		flatpak_install_app "${UBUNTU_GUI_DEFAULT_IDS[$i]}" "${UBUNTU_GUI_DEFAULT_LABELS[$i]}" || true
		i=$((i + 1))
	done

	if is_gnome; then
		i=0
		while [ $i -lt ${#UBUNTU_GUI_GNOME_IDS[@]} ]; do
			flatpak_install_app "${UBUNTU_GUI_GNOME_IDS[$i]}" "${UBUNTU_GUI_GNOME_LABELS[$i]}" || true
			i=$((i + 1))
		done
	fi

	if [ "${ENABLE_CREATIVE_APPS:-false}" = "true" ]; then
		step "Creative applications (Flatpak)"
		i=0
		while [ $i -lt ${#UBUNTU_GUI_CREATIVE_IDS[@]} ]; do
			flatpak_install_app "${UBUNTU_GUI_CREATIVE_IDS[$i]}" "${UBUNTU_GUI_CREATIVE_LABELS[$i]}" || true
			i=$((i + 1))
		done
	else
		mark_skipped "creative applications (disabled in packages.conf)"
	fi
}
