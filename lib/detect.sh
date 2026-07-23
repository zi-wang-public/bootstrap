#!/usr/bin/env bash
# =============================================================================
# lib/detect.sh
# -----------------------------------------------------------------------------
# Operating system, architecture, desktop, and GPU detection.
#
# The decision logic is factored into small PURE functions (classify_platform,
# arch_label, homebrew_prefix_for) that take their inputs as arguments so the
# test suite can exercise every branch without touching the real machine. The
# detect_* wrappers gather live values (via uname, /etc/os-release, lspci,
# system_profiler, ...) and set the exported globals used by bootstrap.sh.
# =============================================================================

if [ -n "${_WSB_DETECT_LOADED:-}" ]; then
	return 0
fi
_WSB_DETECT_LOADED=1

# Path to the os-release file; overridable in tests.
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"

# read_os_release KEY -> echoes the unquoted value for KEY (e.g. ID, VERSION_ID).
read_os_release() {
	local key="$1"
	[ -r "$OS_RELEASE_FILE" ] || return 0
	local line val
	line="$(grep -E "^${key}=" "$OS_RELEASE_FILE" 2>/dev/null | head -n 1)"
	val="${line#*=}"
	# Strip surrounding quotes if present.
	val="${val%\"}"
	val="${val#\"}"
	printf '%s' "$val"
}

# classify_platform UNAME_S ARCH OS_ID -> one canonical platform token.
# Pure function: all inputs are arguments. Recognised results:
#   macos-apple-silicon | macos-intel | ubuntu-x86_64 | ubuntu-arm64 | unsupported
classify_platform() {
	local uname_s="$1" arch="$2" os_id="$3"
	case "$uname_s" in
		Darwin)
			case "$arch" in
				arm64) printf 'macos-apple-silicon' ;;
				x86_64) printf 'macos-intel' ;;
				*) printf 'unsupported' ;;
			esac
			;;
		Linux)
			# Ubuntu (or an Ubuntu derivative that declares ubuntu in ID_LIKE)
			# is required; anything else is unsupported.
			if [ "$os_id" = "ubuntu" ]; then
				case "$arch" in
					x86_64 | amd64) printf 'ubuntu-x86_64' ;;
					aarch64 | arm64) printf 'ubuntu-arm64' ;;
					*) printf 'unsupported' ;;
				esac
			else
				printf 'unsupported'
			fi
			;;
		*)
			printf 'unsupported'
			;;
	esac
}

# arch_label ARCH -> human-friendly architecture label.
arch_label() {
	case "$1" in
		arm64 | aarch64) printf 'arm64' ;;
		x86_64 | amd64) printf 'x86_64' ;;
		*) printf '%s' "$1" ;;
	esac
}

# homebrew_prefix_for PLATFORM -> the canonical Homebrew prefix for a platform.
homebrew_prefix_for() {
	case "$1" in
		macos-apple-silicon) printf '/opt/homebrew' ;;
		macos-intel) printf '/usr/local' ;;
		ubuntu-*) printf '/home/linuxbrew/.linuxbrew' ;;
		*) printf '' ;;
	esac
}

# detect_platform: gather live values and set global detection variables.
# Sets: PLATFORM, ARCH, ARCH_LABEL, OS_PRETTY, OS_VERSION, HOMEBREW_PREFIX,
#       IS_MACOS, IS_UBUNTU. (ARCH is consumed by bootstrap.sh for state.)
detect_platform() {
	local uname_s uname_m os_id
	uname_s="$(uname -s 2>/dev/null || printf 'unknown')"
	uname_m="$(uname -m 2>/dev/null || printf 'unknown')"
	os_id=""
	if [ "$uname_s" = "Linux" ]; then
		os_id="$(read_os_release ID)"
	fi

	# shellcheck disable=SC2034 # ARCH is read in bootstrap.sh (record_state)
	ARCH="$uname_m"
	ARCH_LABEL="$(arch_label "$uname_m")"
	PLATFORM="$(classify_platform "$uname_s" "$uname_m" "$os_id")"
	HOMEBREW_PREFIX="$(homebrew_prefix_for "$PLATFORM")"

	IS_MACOS=0
	IS_UBUNTU=0
	case "$PLATFORM" in
		macos-*)
			IS_MACOS=1
			OS_VERSION="$(sw_vers -productVersion 2>/dev/null || printf '')"
			OS_PRETTY="macOS ${OS_VERSION}"
			;;
		ubuntu-*)
			IS_UBUNTU=1
			OS_VERSION="$(read_os_release VERSION_ID)"
			OS_PRETTY="$(read_os_release PRETTY_NAME)"
			[ -n "$OS_PRETTY" ] || OS_PRETTY="Ubuntu ${OS_VERSION}"
			;;
		*)
			OS_VERSION=""
			OS_PRETTY="$uname_s ($uname_m)"
			;;
	esac
}

# platform_supported: true for the platforms we can actually provision.
# Intel macOS is recognised but treated as best-effort (Apple Silicon is the
# officially supported macOS target); Ubuntu x86_64/arm64 and Apple Silicon
# are fully supported.
platform_supported() {
	case "$PLATFORM" in
		macos-apple-silicon | ubuntu-x86_64 | ubuntu-arm64) return 0 ;;
		macos-intel) return 0 ;;
		*) return 1 ;;
	esac
}

# detect_desktop: set DESKTOP (best effort; Linux only). Sets "GNOME", "KDE",
# a raw session name, or "none".
detect_desktop() {
	DESKTOP="none"
	[ "$IS_UBUNTU" = "1" ] || return 0
	local d="${XDG_CURRENT_DESKTOP:-}${DESKTOP_SESSION:-}"
	case "$d" in
		*GNOME* | *gnome* | *ubuntu*) DESKTOP="GNOME" ;;
		*KDE* | *plasma*) DESKTOP="KDE" ;;
		"" ) DESKTOP="none" ;;
		*) DESKTOP="$d" ;;
	esac
}

is_gnome() { [ "${DESKTOP:-}" = "GNOME" ]; }

# detect_gpu: set GPU_DESC (human string) and GPU_VENDOR_NVIDIA (0/1).
# On macOS, reports the Apple integrated GPU without running Linux tools.
detect_gpu() {
	GPU_DESC="unknown"
	GPU_VENDOR_NVIDIA=0
	if [ "$IS_MACOS" = "1" ]; then
		GPU_DESC="Apple integrated GPU"
		return 0
	fi
	if [ "$IS_UBUNTU" = "1" ]; then
		local lines
		if command_exists lspci; then
			# Collect display-class controllers.
			lines="$(lspci 2>/dev/null | grep -iE 'vga|3d|display' || true)"
			if printf '%s' "$lines" | grep -qi nvidia; then
				GPU_VENDOR_NVIDIA=1
				GPU_DESC="$(printf '%s\n' "$lines" | grep -i nvidia | head -n 1 \
					| sed -E 's/.*: //; s/ \(rev .*\)//')"
				[ -n "$GPU_DESC" ] || GPU_DESC="NVIDIA GPU"
			elif [ -n "$lines" ]; then
				GPU_DESC="$(printf '%s\n' "$lines" | head -n 1 | sed -E 's/.*: //; s/ \(rev .*\)//')"
			fi
		else
			GPU_DESC="unknown (lspci unavailable)"
		fi
	fi
}

# print_detection_summary: concise human-readable detection block.
print_detection_summary() {
	step "Detection"
	info "Operating system: ${OS_PRETTY}"
	if [ "$PLATFORM" = "macos-apple-silicon" ]; then
		info "Architecture:     Apple Silicon ${ARCH_LABEL}"
	else
		info "Architecture:     ${ARCH_LABEL}"
	fi
	if [ "$IS_UBUNTU" = "1" ]; then
		info "Desktop:          ${DESKTOP}"
		info "Package managers: APT, Homebrew, Flatpak"
	else
		info "Package manager:  Homebrew"
	fi
	info "Homebrew prefix:  ${HOMEBREW_PREFIX:-n/a}"
	info "GPU:              ${GPU_DESC}"
	if [ "$IS_UBUNTU" = "1" ]; then
		if [ "$GPU_VENDOR_NVIDIA" = "1" ]; then
			if nvidia_driver_working 2>/dev/null; then
				info "NVIDIA driver:    present and working"
				info "NVIDIA setup:     skipped (already configured)"
			else
				info "NVIDIA driver:    missing"
				info "NVIDIA setup:     required"
			fi
		else
			info "NVIDIA setup:     skipped (no NVIDIA GPU)"
		fi
	elif [ "$IS_MACOS" = "1" ]; then
		info "NVIDIA setup:     skipped (not applicable on macOS)"
	else
		info "NVIDIA setup:     skipped"
	fi
}
