#!/usr/bin/env bash
# =============================================================================
# lib/nvidia.sh
# -----------------------------------------------------------------------------
# NVIDIA GPU detection and driver handling. Entirely automatic and Linux-only.
#
# Uses only Ubuntu-supported mechanisms (lspci, nvidia-smi, ubuntu-drivers,
# APT). Never downloads or runs NVIDIA .run installers, never installs the full
# CUDA toolkit by default, and never touches macOS.
# =============================================================================

if [ -n "${_WSB_NVIDIA_LOADED:-}" ]; then
	return 0
fi
_WSB_NVIDIA_LOADED=1

# nvidia_gpu_present: true if an NVIDIA display/3D controller is on the PCI bus.
# Mockable in tests via a fake `lspci` on PATH.
nvidia_gpu_present() {
	command_exists lspci || return 1
	lspci 2>/dev/null | grep -iE 'vga|3d|display' | grep -qi nvidia
}

# nvidia_driver_working: true if nvidia-smi exists and runs successfully (i.e.
# the kernel module is loaded and the driver is talking to the GPU).
nvidia_driver_working() {
	command_exists nvidia-smi || return 1
	nvidia-smi >/dev/null 2>&1
}

# nvidia_driver_package_installed: true if any nvidia-driver-* package is
# installed via APT (driver staged but possibly not yet active pre-reboot).
nvidia_driver_package_installed() {
	command_exists dpkg-query || return 1
	dpkg-query -W -f='${Package} ${Status}\n' 'nvidia-driver-*' 2>/dev/null \
		| grep -q 'install ok installed'
}

# secure_boot_enabled: best-effort check (mokutil). Used only to explain why a
# freshly installed module may fail to load.
secure_boot_enabled() {
	command_exists mokutil || return 1
	mokutil --sb-state 2>/dev/null | grep -qi 'SecureBoot enabled'
}

# nvidia_setup: the full Ubuntu decision tree. Reports status and, when a driver
# is installed/staged, marks that a reboot is required.
nvidia_setup() {
	# Guard: Linux/Ubuntu only.
	if [ "${IS_UBUNTU:-0}" != "1" ]; then
		mark_skipped "NVIDIA (not applicable on this platform)"
		return 0
	fi

	step "NVIDIA GPU"

	if ! nvidia_gpu_present; then
		mark_skipped "NVIDIA (no NVIDIA GPU detected)"
		return 0
	fi

	# GPU is present. Is a working driver already in place?
	if nvidia_driver_working; then
		mark_present "NVIDIA driver (nvidia-smi OK)"
		# If a reboot was pending specifically for NVIDIA and the driver now
		# works, that pending state is satisfied — clear it.
		if [ "$(state_get reboot_reason)" = "nvidia-driver" ]; then
			clear_reboot_required
			info "NVIDIA driver active after reboot; cleared pending-reboot state."
		fi
		return 0
	fi

	# ARM caveat: the standard ubuntu-drivers desktop workflow does not apply to
	# most ARM64 NVIDIA setups (e.g. Tegra/Jetson use a different stack).
	if [ "${PLATFORM:-}" = "ubuntu-arm64" ]; then
		mark_unsupported "NVIDIA automatic driver install on ARM64 (configure manually)"
		return 0
	fi

	# Driver missing or broken. If the package is already installed but not
	# working, the most likely cause is a pending reboot (or Secure Boot).
	if nvidia_driver_package_installed; then
		mark_warning "NVIDIA driver package is installed but nvidia-smi is not working yet."
		if secure_boot_enabled; then
			warn "Secure Boot is ENABLED. A freshly built NVIDIA kernel module must be"
			warn "signed/enrolled (MOK) or it will not load. If nvidia-smi keeps failing"
			warn "after reboot, enroll the MOK key or disable Secure Boot in firmware."
		else
			info "This usually means a reboot is required to load the new kernel module."
		fi
		mark_reboot_required "nvidia-driver"
		return 0
	fi

	# GPU present, no driver at all -> install via Ubuntu's recommended path.
	if ! command_exists ubuntu-drivers; then
		info "Installing ubuntu-drivers-common (driver detection helper)"
		if ! confirm "Install NVIDIA driver-detection tooling via apt (requires sudo)?" "y"; then
			mark_skipped "NVIDIA driver setup (declined)"
			return 0
		fi
		# shellcheck disable=SC2068
		apt_install_if_missing ${UBUNTU_APT_NVIDIA[@]} || true
	fi

	if ! command_exists ubuntu-drivers; then
		mark_failed "ubuntu-drivers unavailable; cannot auto-select NVIDIA driver"
		return 1
	fi

	info "Selecting the recommended NVIDIA driver via ubuntu-drivers"
	if ! confirm "Install the recommended NVIDIA driver via 'ubuntu-drivers autoinstall' (requires sudo, reboot afterwards)?" "y"; then
		mark_skipped "NVIDIA driver install (declined)"
		return 0
	fi
	if run_cmd as_root ubuntu-drivers autoinstall; then
		mark_installed "NVIDIA driver (via ubuntu-drivers)"
		mark_reboot_required "nvidia-driver"
		state_set "nvidia_driver_installed" "1"
		return 0
	fi
	mark_failed "NVIDIA driver install"
	return 1
}

# nvidia_report_ffmpeg_caps: on a working NVIDIA machine, inspect the Homebrew
# FFmpeg build for NVENC/hwaccel support and report (never assume it's present).
nvidia_report_ffmpeg_caps() {
	[ "${IS_UBUNTU:-0}" = "1" ] || return 0
	nvidia_driver_working || return 0
	command_exists ffmpeg || return 0
	local encoders hwaccels
	encoders="$(ffmpeg -hide_banner -encoders 2>/dev/null || true)"
	hwaccels="$(ffmpeg -hide_banner -hwaccels 2>/dev/null || true)"
	if printf '%s' "$encoders" | grep -q 'h264_nvenc'; then
		success "FFmpeg build includes NVENC (h264_nvenc) hardware encoding"
	else
		mark_warning "Homebrew FFmpeg build lacks NVENC (h264_nvenc). Software encoding will be used; this is a known limitation of the standard formula on Linux."
	fi
	if printf '%s' "$hwaccels" | grep -qiE 'cuda|nvdec'; then
		info "FFmpeg reports CUDA/NVDEC hardware acceleration available"
	fi
}
