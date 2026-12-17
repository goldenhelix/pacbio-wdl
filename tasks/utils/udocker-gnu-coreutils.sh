#!/bin/bash
# udocker front end for miniwdl (MINIWDL__UDOCKER__EXE) that makes images shipping the Rust
# coreutils (Ubuntu 25.10 and later, which the upstream v4.1.0 tool images are built on) usable
# under udocker's proot execution mode.
#
# The Rust coreutils multi-call binary identifies the tool to run from its own executable, which
# under proot resolves to proot's temporary loader, so every coreutils command (cat, mkdir, env,
# ...) fails with "coreutils: unknown program 'prooted-<pid>-<random>'". Those images also carry
# the GNU tools as /usr/bin/gnu<name>, which work. For "udocker run <image>" this script creates
# the container itself, points each /usr/bin/<name> that links to the Rust binary at
# /usr/bin/gnu<name>, and runs that container. Images without the Rust coreutils are untouched.
# Every other udocker command is passed through.
#
# Those images' glibc also sets permissions without following symlinks through the fchmodat2
# system call, which proot does not translate, so "tar --extract" of an archive holding a
# directory fails with "Cannot change mode to rwxr-xr-x: No such file or directory" (Sawfish call
# unpacking the discover output). proot presents the user as root, and tar only restores archived
# permissions exactly for root, so the container is run with TAR_OPTIONS=--no-same-permissions:
# tar then creates entries with the archived mode less the umask, as it does for any other user.
#
# udocker also always starts proot with "-k <host kernel release>". That switches on proot's
# kernel-compatibility layer, which hides the kernel's vDSO from the program. A binary that links
# an old glibc statically (Paraphase 4.1.0: glibc 2.17) then crashes with a segmentation fault as
# soon as it starts a thread. Emulating the host's own kernel release serves no purpose, so proot
# is started through a small shim that drops the option.
set -euo pipefail

UDOCKER=(udocker --allow-root)

# Writes the proot shim next to udocker's own proot and points udocker at it.
use_proot_without_kernel_emulation() {
  local bin_dir="${UDOCKER_DIR:-$HOME/.udocker}/bin" arch real="" candidate shim tmp
  [ -z "${UDOCKER_USE_PROOT_EXECUTABLE:-}" ] || return 0
  arch="$(uname -m)"; [ "$arch" = "aarch64" ] && arch="arm64"
  for candidate in "proot-$arch-4_8_0" "proot-$arch" "proot"; do
    if [ -x "$bin_dir/$candidate" ]; then real="$bin_dir/$candidate"; break; fi
  done
  if [ -z "$real" ]; then
    echo "udocker-gnu-coreutils: no proot executable in $bin_dir; udocker starts its own proot unchanged" >&2
    return 0
  fi
  shim="$bin_dir/proot-no-kernel-emulation"
  tmp="$(mktemp "$bin_dir/.proot-shim.XXXXXX")"
  cat > "$tmp" <<SHIM
#!/bin/bash
# Written by udocker-gnu-coreutils.sh: runs proot without "-k <kernel release>".
args=()
while [ \$# -gt 0 ]; do
  case "\$1" in
    -k) shift 2; continue ;;
    -r) break ;;
  esac
  args+=("\$1"); shift
done
exec "$real" "\${args[@]}" "\$@"
SHIM
  chmod 755 "$tmp"
  mv -f "$tmp" "$shim"
  export UDOCKER_USE_PROOT_EXECUTABLE="$shim"
}

if [ "${1:-}" != "run" ]; then
  exec "${UDOCKER[@]}" "$@"
fi

args=("$@")
# miniwdl ends the command line with: <image> /bin/sh -c <command>
last=$((${#args[@]} - 4))
if [ "$last" -lt 1 ] || [ "${args[$((last + 1))]}" != "/bin/sh" ]; then
  exec "${UDOCKER[@]}" "$@"
fi
image="${args[$last]}"

container_id=$("${UDOCKER[@]}" create "$image" | tail -n 1)
root="${UDOCKER_DIR:-$HOME/.udocker}/containers/${container_id}/ROOT"
if [ ! -d "$root" ]; then
  echo "udocker-gnu-coreutils: could not create a container from $image" >&2
  exit 1
fi

patched=0
for gnu_tool in "$root"/usr/bin/gnu*; do
  [ -e "$gnu_tool" ] || continue
  name="$(basename "$gnu_tool")"; name="${name#gnu}"
  link="$root/usr/bin/$name"
  if [ -L "$link" ] && [[ "$(readlink "$link")" == *cargo/bin/coreutils* ]]; then
    ln -sfn "gnu$name" "$link"
    patched=$((patched + 1))
  fi
done
[ "$patched" -gt 0 ] && echo "udocker-gnu-coreutils: $image: $patched coreutils commands pointed at the GNU tools" >&2

use_proot_without_kernel_emulation

args[$last]="$container_id"
exec "${UDOCKER[@]}" run --env=TAR_OPTIONS=--no-same-permissions "${args[@]:1}"
