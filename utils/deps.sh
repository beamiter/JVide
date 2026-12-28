#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

required=(vim git)
build=(cargo rustc cc c++)
optional=(rg jq python3 ruff shellcheck wl-copy xclip xsel)
lsp_servers=(rust-analyzer clangd pyright-langserver ruff gopls typescript-language-server bash-language-server lua-language-server yaml-language-server taplo zls)
failures=0
check_build=0

usage() {
  printf 'Usage: utils/deps.sh [--build]\n'
  printf '  --build  also require Cargo, Rust (>= 1.88) and C/C++ compilers for JVide\n'
  printf '\nRead-only diagnostics; no packages or plugins are installed.\n'
}

while (($#)); do
  case "$1" in
    --build) check_build=1 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'error: unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

version_ge() {
  local got_major="$1" got_minor="$2" req_major="$3" req_minor="$4"
  if ((got_major > req_major)); then
    return 0
  fi
  if ((got_major == req_major && got_minor >= req_minor)); then
    return 0
  fi
  return 1
}

check_group() {
  local title="$1"
  local required_group="$2"
  shift 2
  local tool

  printf '%s\n' "$title"
  for tool in "$@"; do
    if command -v "$tool" >/dev/null 2>&1; then
      printf '  [OK]   %-12s %s\n' "$tool" "$(command -v "$tool")"
    else
      printf '  [MISS] %s\n' "$tool"
      if ((required_group)); then
        failures=$((failures + 1))
      fi
    fi
  done
}

check_group "Required" 1 "${required[@]}"
check_group "JVide build" "$check_build" "${build[@]}"
check_group "Optional providers" 0 "${optional[@]}"

if command -v vim >/dev/null 2>&1; then
  # Capture once: repeated `vim --version | grep -q` can raise SIGPIPE under
  # pipefail and incorrectly report a feature that is actually present.
  version_output=""
  if ! version_output="$(vim --version 2>&1)"; then
    printf '\n  [MISS] vim --version failed\n'
    failures=$((failures + 1))
  fi
  printf '\n%s\n' "${version_output%%$'\n'*}"
  if vim -Nu NONE -U NONE --noplugin -n -i NONE -es \
      -c 'if v:version < 901 | cquit 1 | endif' \
      -c 'qall!' >/dev/null 2>&1; then
    printf '  [OK]   Vim 9.1+\n'
  else
    printf '  [MISS] Vim 9.1+\n'
    failures=$((failures + 1))
  fi
  version_tokens=" ${version_output//$'\n'/ } "
  version_tokens="${version_tokens//$'\t'/ }"
  for feature in +vim9script +job +channel +timers +popupwin +textprop +persistent_undo; do
    if [[ "$version_tokens" == *" $feature "* ]]; then
      printf '  [OK]   %s\n' "$feature"
    else
      printf '  [MISS] %s\n' "$feature"
      failures=$((failures + 1))
    fi
  done
fi

for tool in "${build[@]}"; do
  if command -v "$tool" >/dev/null 2>&1; then
    if tool_version="$("$tool" --version 2>&1)"; then
      first_line="${tool_version%%$'\n'*}"
      printf '\n%s\n' "$first_line"
      if [[ "$tool" == "rustc" ]]; then
        if [[ "$first_line" =~ ([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
          if version_ge "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" 1 88; then
            printf '  [OK]   Rust >= 1.88 (MSRV)\n'
          else
            printf '  [MISS] Rust >= 1.88 required (found %s.%s.%s)\n' \
              "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
            if ((check_build)); then
              failures=$((failures + 1))
            fi
          fi
        fi
      fi
    else
      printf '\n  [MISS] %s is installed but cannot run\n' "$tool"
      if ((check_build)); then
        failures=$((failures + 1))
      fi
    fi
  fi
done

if command -v python3 >/dev/null 2>&1; then
  if py_version="$(python3 --version 2>&1)"; then
    first_py="${py_version%%$'\n'*}"
    printf '\n%s\n' "$first_py"
    if [[ "$first_py" =~ ([0-9]+)\.([0-9]+) ]]; then
      if version_ge "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" 3 10; then
        printf '  [OK]   Python 3.10+ (for utils/jvide launcher)\n'
      else
        printf '  [WARN] Python 3.10+ recommended for utils/jvide (found %s.%s)\n' \
          "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
      fi
    fi
  fi
fi

found_lsp=()
for srv in "${lsp_servers[@]}"; do
  if command -v "$srv" >/dev/null 2>&1; then
    found_lsp+=("$srv")
  fi
done
printf '\nLanguage servers on PATH (%d/%d checked)\n' "${#found_lsp[@]}" "${#lsp_servers[@]}"
if ((${#found_lsp[@]} > 0)); then
  (IFS=' '; printf '  [OK]   %s\n' "${found_lsp[*]}")
else
  printf '  [INFO] none found on PATH (optional; use :SimpleCCInstall in Vim)\n'
fi

printf '\nThis script is read-only and never installs packages.\n'
if ((check_build == 0)); then
  printf 'Use --build to require the build toolchain for jvide-daemon.\n'
fi
printf 'Run ./utils/check.sh after the required dependencies are available.\n'

if ((failures)); then
  printf '\n%d required dependency checks failed.\n' "$failures" >&2
  exit 1
fi
