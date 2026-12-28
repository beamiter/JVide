#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd -- "$root"

if (($# == 0)); then
  # Keep the default no-arg launch path deterministic even when CARGO_TARGET_DIR is set.
  exec cargo build --release --locked --bin jvide-daemon --target-dir "$root/target"
fi

profile_flags=(--release)
extra_flags=()

usage() {
  cat <<'EOF'
Usage: utils/build.sh [--debug] [--offline] [--jobs N]

Build the shared jvide-daemon binary into target/.
  --debug     build debug profile instead of release
  --offline   build without network access (Cargo --offline)
  --jobs N    pass -j N to Cargo
  -h, --help  show this help
EOF
}

while (($# > 0)); do
  case "$1" in
    --debug)
      profile_flags=()
      shift
      ;;
    --offline)
      extra_flags+=(--offline)
      shift
      ;;
    --jobs)
      if (($# < 2)) || ! [[ "$2" =~ ^[1-9][0-9]*$ ]]; then
        printf 'error: --jobs expects a positive integer\n' >&2
        exit 2
      fi
      extra_flags+=(-j "$2")
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'error: unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

exec cargo build "${profile_flags[@]}" --locked "${extra_flags[@]}" --bin jvide-daemon --target-dir "$root/target"
