#!/usr/bin/env bash
# =============================================================================
# workstation-bootstrap :: bootstrap.sh
# -----------------------------------------------------------------------------
# One command to converge a fresh Ubuntu or macOS machine toward a consistent,
# Homebrew-first development environment.
#
#     ./bootstrap.sh
#
# The same command is used for the first run, after a reboot, after an
# interruption, or just to verify the machine still matches the desired state.
# It detects the platform and actual installed state, installs and configures
# only what is missing, and is safe to run repeatedly (idempotent).
#
# No subcommands and no required flags. Optional environment variables:
#   BOOTSTRAP_ASSUME_YES=1   auto-confirm privileged actions (non-interactive)
#   WSB_DEBUG=1              verbose debug output
#   NO_COLOR=1              disable coloured output
# =============================================================================

set -Eeuo pipefail

# --- Resolve repository root and load libraries ------------------------------
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="$REPO_DIR/lib"

# shellcheck source=lib/common.sh
. "$LIB_DIR/common.sh"
# shellcheck source=lib/detect.sh
. "$LIB_DIR/detect.sh"
# shellcheck source=lib/packages.sh
. "$LIB_DIR/packages.sh"
# shellcheck source=lib/config.sh
. "$LIB_DIR/config.sh"
# shellcheck source=lib/ubuntu.sh
. "$LIB_DIR/ubuntu.sh"
# shellcheck source=lib/macos.sh
. "$LIB_DIR/macos.sh"
# shellcheck source=lib/nvidia.sh
. "$LIB_DIR/nvidia.sh"

# --- Traps -------------------------------------------------------------------
on_err() {
	local ec=$?
	error "Unexpected error (exit ${ec}) at ${BASH_SOURCE[1]:-?}:${BASH_LINENO[0]:-?}"
	error "  while running: ${BASH_COMMAND:-?}"
	[ -n "${LOG_FILE:-}" ] && error "  see log: ${LOG_FILE}"
}
on_exit() {
	cleanup_temp_files
}
trap on_err ERR
trap on_exit EXIT

# --- Configuration defaults, then overlay config/packages.conf ---------------
load_config() {
	# Defaults (kept in sync with config/packages.conf documentation).
	ENABLE_GUI_APPS=true
	ENABLE_CREATIVE_APPS=false
	ENABLE_PODMAN=false
	ENABLE_UV_TOOLS=true
	PYTHON_PREFERRED_VERSION=3.14
	ENABLE_SET_DEFAULT_SHELL=true

	local conf="$REPO_DIR/config/packages.conf"
	if [ -f "$conf" ]; then
		# shellcheck source=/dev/null
		. "$conf"
	fi
}

# =============================================================================
# Planning
# =============================================================================
show_plan() {
	step "Plan"
	if brew_available; then
		if brew_bundle_satisfied "$REPO_DIR/Brewfile"; then
			info "Homebrew formulae: all present (Brewfile satisfied)"
		else
			info "Homebrew formulae: some missing -> will install only missing"
		fi
	else
		info "Homebrew: not installed -> will install"
	fi

	if [ "$IS_UBUNTU" = "1" ]; then
		local missing
		set -- "${UBUNTU_APT_CORE[@]}"
		is_gnome && set -- "$@" "${UBUNTU_APT_GNOME[@]}"
		missing="$(apt_missing_from_list "$@" | tr '\n' ' ' | sed -E 's/ +$//')"
		if [ -n "$missing" ]; then
			info "APT baseline: will install -> $missing"
		else
			info "APT baseline: all present"
		fi
		if [ "$GPU_VENDOR_NVIDIA" = "1" ]; then
			if nvidia_driver_working; then
				info "NVIDIA: driver working -> no action"
			else
				info "NVIDIA: GPU present, driver missing/broken -> will configure"
			fi
		else
			info "NVIDIA: no NVIDIA GPU -> skipped"
		fi
	fi

	if reboot_required; then
		info "A reboot is currently flagged as pending (reason: $(state_get reboot_reason))"
	fi
	info ""
	info "Only missing components will be installed. Privileged actions will ask first."
}

# =============================================================================
# Shared phases (both platforms)
# =============================================================================
phase_brew_bundle() {
	brew_shellenv_eval || true
	if ! brew_available; then
		die "Homebrew is required but is not available. This is a critical dependency; aborting."
	fi
	step "Homebrew formulae (Brewfile)"
	install_brew_bundle "$REPO_DIR/Brewfile" || true
}

phase_python() {
	step "Python (uv)"
	# uv is declared in the Brewfile; ensure it's present regardless.
	ensure_brew_formula uv || true
	brew_shellenv_eval || true
	if [ "${ENABLE_UV_TOOLS:-true}" != "true" ]; then
		mark_skipped "uv Python + tools (disabled in packages.conf)"
		return 0
	fi
	ensure_uv_python || true
	local t
	for t in ruff pytest pre-commit ipython; do
		ensure_uv_tool "$t" || true
	done
}

phase_podman() {
	if [ "${ENABLE_PODMAN:-false}" != "true" ]; then
		mark_skipped "Podman (disabled in packages.conf)"
		return 0
	fi
	step "Podman"
	if podman_present; then
		mark_present "podman"
	else
		ensure_brew_formula podman || true
	fi
	if [ "$IS_MACOS" = "1" ]; then
		info "On macOS, Podman needs a VM. Initialise it manually only if needed:"
		info "    podman machine init && podman machine start"
		info "(bootstrap does not create or recreate an existing Podman machine)."
	else
		info "On Ubuntu, prefer rootless Podman (no daemon, runs as your user)."
	fi
}

phase_configuration() {
	step "Shell & dotfiles configuration"
	configure_zsh_block || true
	configure_starship || true
	configure_tmux || true
	configure_git_include || true
	configure_default_shell || true
}

# =============================================================================
# Verification
# =============================================================================
verify_tools() {
	step "Verification"
	local line cmdname
	while IFS= read -r line; do
		[ -z "$line" ] && continue
		# shellcheck disable=SC2086 # deliberate splitting of a trusted command line
		set -- $line
		cmdname="$1"
		if command_exists "$cmdname"; then
			if "$@" >/dev/null 2>&1; then
				success "$cmdname"
			else
				mark_warning "$cmdname present but '$*' failed"
			fi
		else
			mark_warning "$cmdname not found (expected from Homebrew)"
		fi
	done <<'EOF'
brew --version
git --version
gh --version
starship --version
tmux -V
fzf --version
rg --version
fd --version
bat --version
eza --version
zoxide --version
direnv --version
delta --version
lazygit --version
btop --version
dust --version
duf --version
ncdu --version
shellcheck --version
just --version
hyperfine --version
http --version
parallel --version
ffmpeg -version
ffprobe -version
mediainfo --Version
yt-dlp --version
uv --version
EOF

	# Zsh is provided by the system (APT/macOS), not Homebrew; check separately.
	if command_exists zsh; then success "zsh"; else mark_warning "zsh not found"; fi

	# NVIDIA verification only when relevant.
	if [ "$IS_UBUNTU" = "1" ] && [ "$GPU_VENDOR_NVIDIA" = "1" ]; then
		if nvidia_driver_working; then
			success "nvidia-smi"
			nvidia_report_ffmpeg_caps || true
		elif reboot_required; then
			info "nvidia-smi not yet working; a reboot is pending to activate the driver."
		fi
	fi

	# macOS: report VideoToolbox availability in the Homebrew FFmpeg build.
	if [ "$IS_MACOS" = "1" ] && command_exists ffmpeg; then
		if ffmpeg -hide_banner -encoders 2>/dev/null | grep -q 'videotoolbox'; then
			success "FFmpeg includes VideoToolbox hardware encoders"
		fi
	fi
	return 0
}

# =============================================================================
# Final summary
# =============================================================================
print_run_summary() {
	local n_installed n_present n_configured n_skipped n_warn n_fail
	n_installed=$(_arr_count SUMMARY_INSTALLED)
	n_present=$(_arr_count SUMMARY_PRESENT)
	n_configured=$(_arr_count SUMMARY_CONFIGURED)
	n_skipped=$(_arr_count SUMMARY_SKIPPED)
	n_warn=$(_arr_count SUMMARY_WARNINGS)
	n_fail=$(_arr_count SUMMARY_FAILURES)

	step "Summary"
	info "Platform:         ${OS_PRETTY} (${ARCH_LABEL})"
	info "Homebrew prefix:  ${HOMEBREW_PREFIX:-n/a}"

	if [ "$n_installed" -eq 0 ] && [ "$n_configured" -eq 0 ] && [ "$n_fail" -eq 0 ]; then
		success "Workstation is already configured."
		info "No packages were installed."
		info "No configuration files were changed."
	else
		info "Installed:        ${n_installed} components"
		info "Already present:  ${n_present} components"
		info "Configured:       ${n_configured} items"
		info "Skipped:          ${n_skipped} components"
	fi
	info "Warnings:         ${n_warn}"
	if [ "$n_fail" -gt 0 ]; then
		error "Failures:         ${n_fail} (see log: ${LOG_FILE})"
	fi

	if reboot_required; then
		warn "Reboot required:  YES (reason: $(state_get reboot_reason))"
		warn "Next step:        reboot, then run ./bootstrap.sh again"
	else
		info "Reboot required:  no"
	fi
	info ""
	info "Full log: ${LOG_FILE}"
}

record_state() {
	state_set "platform" "$PLATFORM"
	state_set "arch" "$ARCH"
	state_set "homebrew_prefix" "${HOMEBREW_PREFIX:-}"
	state_set "config_version" "1"
	state_set "last_run" "$(date '+%Y-%m-%dT%H:%M:%S')"
	state_set "last_completed_phase" "done"
}

# =============================================================================
# Main
# =============================================================================
main() {
	require_not_root
	common_init
	load_config

	step "workstation-bootstrap"
	info "Repository: ${REPO_DIR}"
	info "Log file:   ${LOG_FILE}"

	# --- Detect ---
	detect_platform
	detect_desktop
	detect_gpu

	if ! platform_supported; then
		print_detection_summary
		error "Unsupported platform: ${OS_PRETTY} (${PLATFORM})."
		error "Supported: Ubuntu (x86_64/arm64) and macOS on Apple Silicon."
		error "No changes were made."
		exit 1
	fi

	print_detection_summary
	record_state

	# --- Plan ---
	show_plan

	# --- Provision (platform-specific system baseline first) ---
	if [ "$IS_UBUNTU" = "1" ]; then
		ubuntu_apt_baseline || true
		ubuntu_install_homebrew || true
	elif [ "$IS_MACOS" = "1" ]; then
		macos_ensure_clt || true
		macos_install_homebrew || true
	fi

	# --- Shared: Homebrew formulae, Python, containers ---
	phase_brew_bundle
	phase_python
	phase_podman

	# --- Graphical applications (platform-specific source) ---
	if [ "$IS_UBUNTU" = "1" ]; then
		ubuntu_flatpak_setup || true
		ubuntu_install_gui_apps || true
	elif [ "$IS_MACOS" = "1" ]; then
		macos_install_casks || true
		macos_permission_notes || true
	fi

	# --- NVIDIA (Ubuntu only; fully automatic) ---
	if [ "$IS_UBUNTU" = "1" ]; then
		nvidia_setup || true
	fi

	# --- Configuration (shell, prompt, tmux, git, default shell) ---
	phase_configuration

	# --- Verify & summarise ---
	verify_tools
	record_state
	print_run_summary

	# Exit success even if optional components failed; only a critical failure
	# (e.g. missing Homebrew) aborts earlier via die().
	return 0
}

main "$@"
