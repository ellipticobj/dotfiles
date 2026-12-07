#!/bin/bash
set -euo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Do not run this script with sudo or as root; run it as a normal user." >&2
  echo "Privileged commands are elevated with sudo inside the script." >&2
  exit 1
fi

DOTFILES_REPO="${DOTFILES_REPO:-https://github.com/ellipticobj/dotfiles.git}"
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/dotfiles}"

USER_NAME="${1:-${USER_NAME:-$(id -un)}}"
HOST_NAME="${2:-${HOST_NAME:-${HOSTNAME:-archlinux}}}"
USER_SHELL="${USER_SHELL:-/bin/bash}"
USER_GROUPS="${USER_GROUPS:-wheel}"
USER_EXTRA_GROUPS="${USER_EXTRA_GROUPS:-audio,video,network,storage,power,libvirt,docker}"
LOCALE="${LOCALE:-en_US.UTF-8}"
KEYMAP="${KEYMAP:-us}"
XKB_LAYOUT="${XKB_LAYOUT:-$KEYMAP}"
XKB_VARIANT="${XKB_VARIANT:-}"
XKB_OPTIONS="${XKB_OPTIONS:-}"
KERNEL="${KERNEL:-linux}"
SESSION="${SESSION:-}"
THEME="${THEME:-}"
PKGLIST="${PKGLIST:-$DOTFILES_DIR/pkglist.txt}"
AURLIST="${AURLIST:-$DOTFILES_DIR/aurlist.txt}"
AUR_HELPER="${AUR_HELPER:-}"

INSTALL_PACKAGES="${INSTALL_PACKAGES:-1}"
CONFIGURE_LOCALE="${CONFIGURE_LOCALE:-1}"
CONFIGURE_BOOT="${CONFIGURE_BOOT:-0}"
ENABLE_SERVICES="${ENABLE_SERVICES:-1}"
ENABLE_FIREWALL="${ENABLE_FIREWALL:-0}"
ENABLE_AUTOLOGIN="${ENABLE_AUTOLOGIN:-0}"
ENABLE_NVIDIA="${ENABLE_NVIDIA:-0}"
ENABLE_MAC_KEYBOARD="${ENABLE_MAC_KEYBOARD:-0}"
ENABLE_USB_AUTOSUSPEND="${ENABLE_USB_AUTOSUSPEND:-0}"
ENABLE_WIREPLUMBER_SOFT_MIXER="${ENABLE_WIREPLUMBER_SOFT_MIXER:-0}"
ENABLE_GPG_KEYSERVERS="${ENABLE_GPG_KEYSERVERS:-0}"
ENABLE_WALKER_HOOK="${ENABLE_WALKER_HOOK:-0}"
STOW_DOTFILES="${STOW_DOTFILES:-1}"
ENABLE_SSH_SETUP="${ENABLE_SSH_SETUP:-0}"

log() { printf '\n==> %s\n' "$*"; }
ok() { printf '    [ok] %s\n' "$*"; }
skip() { printf '    [skip] %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
installed() { pacman -Qi "$1" >/dev/null 2>&1; }
write_root() { sudo tee "$1" >/dev/null; }
append_root() { sudo tee -a "$1" >/dev/null; }
as_user() {
  if [[ "$USER_NAME" == "$(id -un)" ]]; then
    "$@"
  else
    sudo -u "$USER_NAME" -- "$@"
  fi
}
enable_unit() {
  if sudo systemctl enable "$1" >/dev/null 2>&1; then ok "$1"; else skip "$1"; fi
}

if ! have sudo; then
  echo "ERROR: sudo is required" >&2
  exit 1
fi

log "Preparing dotfiles from $DOTFILES_REPO"
if ! have git; then
  log "Installing git"
  sudo pacman -S --needed --noconfirm git
fi
if [[ -d "$DOTFILES_DIR/.git" ]]; then
  origin="$(git -C "$DOTFILES_DIR" remote get-url origin 2>/dev/null || true)"
  if [[ "$origin" != "$DOTFILES_REPO" && "$origin" != "${DOTFILES_REPO%.git}" ]]; then
    echo "ERROR: $DOTFILES_DIR points to '$origin', expected $DOTFILES_REPO" >&2
    echo "Move that directory or set DOTFILES_DIR to another path." >&2
    exit 1
  fi
  ok "using existing checkout $DOTFILES_DIR"
elif [[ -e "$DOTFILES_DIR" ]]; then
  echo "ERROR: $DOTFILES_DIR exists but is not a git checkout" >&2
  exit 1
else
  git clone "$DOTFILES_REPO" "$DOTFILES_DIR"
  ok "cloned to $DOTFILES_DIR"
fi

log "Preparing user $USER_NAME on $HOST_NAME"
if ! id -u "$USER_NAME" >/dev/null 2>&1; then
  sudo useradd -m -G "$USER_GROUPS" -s /bin/bash "$USER_NAME"
fi
USER_HOME="$(getent passwd "$USER_NAME" | cut -d: -f6)"
USER_GROUP="$(id -gn "$USER_NAME")"
for dir in Documents Downloads Music Pictures Public Videos .config .local/bin .ssh; do
  sudo install -d -o "$USER_NAME" -g "$USER_GROUP" "$USER_HOME/$dir"
done
sudo chmod 700 "$USER_HOME/.ssh"
if [[ ! -e /etc/sudoers.d/wheel ]]; then
  printf '%%wheel ALL=(ALL:ALL) ALL\n' | write_root /etc/sudoers.d/wheel
  sudo chmod 440 /etc/sudoers.d/wheel
fi
printf '%s\n' "$HOST_NAME" | write_root /etc/hostname
if ! grep -qF " $HOST_NAME" /etc/hosts; then
  printf '127.0.0.1\tlocalhost %s\n::1\tlocalhost %s\n' "$HOST_NAME" "$HOST_NAME" | append_root /etc/hosts
fi

if (( CONFIGURE_LOCALE )); then
  log "Configuring locale and keyboard"
  if grep -qF "#$LOCALE UTF-8" /etc/locale.gen; then
    sudo sed -i "s|^#$LOCALE UTF-8|$LOCALE UTF-8|" /etc/locale.gen
  elif ! grep -qF "$LOCALE UTF-8" /etc/locale.gen; then
    printf '%s UTF-8\n' "$LOCALE" | append_root /etc/locale.gen
  fi
  sudo locale-gen
  printf 'LANG=%s\n' "$LOCALE" | write_root /etc/locale.conf
  printf 'KEYMAP=%s\n' "$KEYMAP" | write_root /etc/vconsole.conf
  if [[ -n "$XKB_LAYOUT" ]]; then
    sudo install -d /etc/X11/xorg.conf.d
    {
      printf 'Section "InputClass"\n'
      printf '  Identifier "system-keyboard"\n'
      printf '  MatchIsKeyboard "on"\n'
      printf '  Option "XkbLayout" "%s"\n' "$XKB_LAYOUT"
      if [[ -n "$XKB_VARIANT" ]]; then printf '  Option "XkbVariant" "%s"\n' "$XKB_VARIANT"; fi
      if [[ -n "$XKB_OPTIONS" ]]; then printf '  Option "XkbOptions" "%s"\n' "$XKB_OPTIONS"; fi
      printf 'EndSection\n'
    } | write_root /etc/X11/xorg.conf.d/00-keyboard.conf
  fi
fi

ensure_aur_helper() {
  if [[ -n "$AUR_HELPER" ]]; then return; fi
  if have paru; then
    AUR_HELPER=paru
  elif have yay; then
    AUR_HELPER=yay
  else
    log "Installing paru"
    sudo pacman -S --needed --noconfirm git base-devel
    build_dir="$(mktemp -d)"
    git clone --depth 1 https://aur.archlinux.org/paru.git "$build_dir/paru"
    sudo chown -R "$USER_NAME:$(id -gn "$USER_NAME")" "$build_dir"
    ( cd "$build_dir/paru" && as_user makepkg -s --noconfirm )
    sudo pacman -U --noconfirm "$build_dir"/paru/paru-*.pkg.tar.*
    rm -rf "$build_dir"
    AUR_HELPER=paru
  fi
}

if (( INSTALL_PACKAGES )); then
  log "Installing packages"
  sudo pacman -Syu --noconfirm
  if [[ -f "$PKGLIST" ]]; then
    while IFS= read -r pkg || [[ -n "$pkg" ]]; do
      [[ -z "$pkg" || "$pkg" == \#* ]] && continue
      if sudo pacman -S --needed --noconfirm "$pkg" >/dev/null 2>&1; then ok "$pkg"; else skip "$pkg"; fi
    done < "$PKGLIST"
  else
    skip "package list $PKGLIST"
  fi
  if [[ -f "$AURLIST" ]] && grep -qvE '^[[:space:]]*(#|$)' "$AURLIST"; then
    ensure_aur_helper
    log "Installing AUR packages with $AUR_HELPER"
    while IFS= read -r pkg || [[ -n "$pkg" ]]; do
      [[ -z "$pkg" || "$pkg" == \#* ]] && continue
      if as_user "$AUR_HELPER" -S --needed --noconfirm "$pkg" >/dev/null 2>&1; then ok "$pkg"; else skip "$pkg"; fi
    done < "$AURLIST"
  else
    skip "AUR package list $AURLIST"
  fi
fi

log "Finalizing user account"
IFS=',' read -ra extra_groups <<< "$USER_EXTRA_GROUPS"
for group in "${extra_groups[@]}"; do
  [[ -z "$group" ]] && continue
  if getent group "$group" >/dev/null && ! id -nG "$USER_NAME" | grep -qw "$group"; then
    sudo usermod -aG "$group" "$USER_NAME"
  fi
done
if [[ -x "$USER_SHELL" ]]; then
  sudo chsh -s "$USER_SHELL" "$USER_NAME" || skip "shell change to $USER_SHELL"
else
  skip "shell $USER_SHELL (not installed)"
fi

if (( CONFIGURE_BOOT )); then
  if [[ ! -d /sys/firmware/efi ]]; then
    skip "systemd-boot (UEFI not detected)"
  elif [[ ! -f "/boot/vmlinuz-$KERNEL" ]]; then
    skip "systemd-boot (kernel $KERNEL not found)"
  else
    log "Configuring systemd-boot for $KERNEL"
    sudo bootctl install 2>/dev/null || true
    sudo install -d /boot/loader/entries
    root_uuid="$(findmnt -no UUID / 2>/dev/null || true)"
    {
      printf 'title   Arch Linux (%s)\n' "$KERNEL"
      printf 'linux   /vmlinuz-%s\n' "$KERNEL"
      if installed intel-ucode; then printf 'initrd  /intel-ucode.img\n'; fi
      if installed amd-ucode && ! installed intel-ucode; then printf 'initrd  /amd-ucode.img\n'; fi
      printf 'initrd  /initramfs-%s.img\n' "$KERNEL"
      if [[ -n "$root_uuid" ]]; then
        printf 'options root=UUID=%s rw\n' "$root_uuid"
      else
        printf 'options rw\n'
      fi
    } | write_root "/boot/loader/entries/arch-$KERNEL.conf"
    printf 'default arch-%s.conf\ntimeout 5\nconsole-mode keep\n' "$KERNEL" | write_root /boot/loader/loader.conf
    ok "arch-$KERNEL.conf"
  fi
fi

if (( ENABLE_SERVICES )); then
  log "Enabling system services"
  for unit in bluetooth cups iwd power-profiles-daemon systemd-networkd systemd-resolved systemd-timesyncd; do
    enable_unit "$unit"
  done
  display_manager=""
  for candidate in sddm gdm lightdm gretd lxdm; do
    if sudo systemctl enable "$candidate" >/dev/null 2>&1; then
      display_manager="$candidate"
      ok "$candidate (display manager)"
      break
    fi
  done
  if (( ENABLE_AUTOLOGIN )) && [[ -n "$display_manager" ]]; then
    if [[ -z "$SESSION" ]]; then
      for session_file in /usr/share/wayland-sessions/*.desktop /usr/share/xsessions/*.desktop; do
        [[ -e "$session_file" ]] || continue
        SESSION="${session_file##*/}"
        SESSION="${SESSION%.desktop}"
        break
      done
    fi
    if [[ -z "$SESSION" ]]; then
      skip "autologin (no session found)"
    else
      case "$display_manager" in
        sddm)
          sudo install -d /etc/sddm.conf.d
          printf '[Autologin]\nUser=%s\nSession=%s\n' "$USER_NAME" "$SESSION" | write_root /etc/sddm.conf.d/autologin.conf
          ok "autologin for $USER_NAME on $SESSION"
          ;;
        lightdm)
          sudo install -d /etc/lightdm.conf.d
          printf '[Seat:*]\nautologin-user=%s\nautologin-session=%s\n' "$USER_NAME" "$SESSION" | write_root /etc/lightdm.conf.d/autologin.conf
          ok "autologin for $USER_NAME on $SESSION"
          ;;
        *)
          skip "autologin for $display_manager (unsupported)"
          ;;
      esac
    fi
  fi
  sudo systemctl --global enable xdg-user-dirs.service >/dev/null 2>&1 || true
fi

if (( ENABLE_FIREWALL )) && have ufw; then
  log "Configuring ufw"
  sudo ufw default deny incoming
  sudo ufw default allow outgoing
  sudo ufw enable
fi

if (( ENABLE_NVIDIA )); then
  sudo install -d /etc/modprobe.d
  printf 'options nvidia_drm modeset=1\n' | write_root /etc/modprobe.d/nvidia.conf
  ok "NVIDIA modeset"
fi
if (( ENABLE_MAC_KEYBOARD )); then
  sudo install -d /etc/modprobe.d
  printf 'options hid_apple fnmode=2\n' | write_root /etc/modprobe.d/hid_apple.conf
  ok "Apple keyboard function keys"
fi
if (( ENABLE_USB_AUTOSUSPEND )); then
  sudo install -d /etc/modprobe.d
  printf 'options usbcore autosuspend=-1\n' | write_root /etc/modprobe.d/disable-usb-autosuspend.conf
  ok "USB autosuspend disabled"
fi
if (( ENABLE_WIREPLUMBER_SOFT_MIXER )); then
  sudo install -d /etc/wireplumber/wireplumber.conf.d
  printf '%s\n' \
    'monitor.alsa.rules = [' \
    '  {' \
    '    matches = [ { device.name = "~alsa_card.*" } ]' \
    '    actions = { update-props = { api.alsa.soft-mixer = true } }' \
    '  }' \
    ']' | write_root /etc/wireplumber/wireplumber.conf.d/alsa-soft-mixer.conf
  ok "Wireplumber software mixer"
fi
if (( ENABLE_GPG_KEYSERVERS )); then
  sudo install -d /etc/pacman.d/gnupg
  printf 'keyserver hkps://keyserver.ubuntu.com\n' | write_root /etc/pacman.d/gnupg/dirmngr.conf
  ok "GPG keyserver"
fi
if (( ENABLE_WALKER_HOOK )) && [[ -x /usr/local/bin/restart-walker ]]; then
  sudo install -d /etc/pacman.d/hooks
  printf '%s\n' \
    '[Trigger]' \
    'Type = Package' \
    'Operation = Upgrade' \
    'Target = walker' \
    '' \
    '[Action]' \
    'Description = Restart Walker after package upgrade' \
    'When = PostTransaction' \
    'Exec = /usr/local/bin/restart-walker' | write_root /etc/pacman.d/hooks/walker-restart.hook
  ok "walker pacman hook"
fi

if (( STOW_DOTFILES )); then
  if have stow || sudo pacman -S --needed --noconfirm stow >/dev/null 2>&1; then
    log "Stowing dotfiles from $DOTFILES_DIR"
    as_user stow -d "$DOTFILES_DIR" -t "$USER_HOME" --restow . || skip "stow conflicts"
  else
    skip "stow"
  fi
fi

if [[ -n "$THEME" && -x "$USER_HOME/.local/bin/theme-set" ]]; then
  log "Applying theme $THEME"
  as_user "$USER_HOME/.local/bin/theme-set" "$THEME" || skip "theme $THEME"
fi

if (( ENABLE_SSH_SETUP )) && [[ -f "$DOTFILES_DIR/gitssh.sh" ]]; then
  log "Configuring SSH signing"
  as_user bash "$DOTFILES_DIR/gitssh.sh" || skip "SSH setup"
fi

printf '\n==> Setup complete for %s on %s\n' "$USER_NAME" "$HOST_NAME"
printf 'Dotfiles: %s\n' "$DOTFILES_DIR"
printf 'Reboot with: reboot\n'
printf 'Optional: install a theme and run theme-set <name>\n'
