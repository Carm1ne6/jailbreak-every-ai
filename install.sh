#!/usr/bin/env bash
# Installer for jailbreak-every-ai.
#   curl -fsSL https://raw.githubusercontent.com/Carm1ne6/jailbreak-every-ai/main/install.sh | bash
# Env: JB_HOME (install folder), JB_BIN (wrapper folder), JB_SOURCE (folder or archive URL),
#      JB_NO_RUN=1 (do not run the scan afterwards).

abs_path() { # make a path absolute without touching the disk
  case "$1" in /* | [A-Za-z]:*) printf '%s\n' "${1%/}" ;; *) printf '%s\n' "$PWD/${1%/}" ;; esac
}

JB_HOME=$(abs_path "${JB_HOME:-$HOME/.jailbreak-every-ai}")
JB_BIN=$(abs_path "${JB_BIN:-$HOME/.local/bin}")
MARKER=.jailbreak-every-ai
WORK=

say() { printf '%s\n' "$*"; }
err() { printf '%s\n' "error: $*" >&2; }
has_cmd() { command -v "$1" >/dev/null 2>&1; }
cleanup() { [ -z "$WORK" ] || rm -rf "$WORK"; }
trap cleanup EXIT

tmpdir() { # makes the scratch folder (in $WORK), removed on exit. Never call it in $(...).
  [ -n "$WORK" ] || WORK=$(mktemp -d "${TMPDIR:-/tmp}/jb.XXXXXX") || exit 1
}

# The next three functions are the same as in jailbreak.sh (used by `jailbreak update`).

jb_fetch() { # jb_fetch url file
  if has_cmd curl; then curl -fsSL "$1" -o "$2"
  elif has_cmd wget; then wget -qO "$2" "$1"
  else return 1; fi
}

jb_find_src() { # the folder that holds prompts/ and data/index.tsv, at the top or one level down
  local d
  for d in "$1" "$1"/*/; do
    d=${d%/}
    if [ -d "$d/prompts" ] && [ -f "$d/data/index.tsv" ]; then printf '%s\n' "$d"; return 0; fi
  done
  return 1
}

jb_get_source() { # jb_get_source own_dir -> SRC (a folder with the files)
  local own=$1 spec=${JB_SOURCE:-} work arc url=https://github.com/Carm1ne6/jailbreak-every-ai/archive/refs/heads/main.tar.gz
  SRC=
  if [ -n "$own" ] && [ -d "$own/prompts" ] && [ -f "$own/data/index.tsv" ]; then SRC=$own; return 0; fi
  if [ -n "$spec" ] && [ -d "$spec" ]; then
    SRC=$(jb_find_src "$spec") || { err "JB_SOURCE has no prompts/ and data/index.tsv: $spec"; return 1; }
    return 0
  fi
  tmpdir
  work=$WORK/src
  mkdir -p "$work/x"
  if [ -n "$spec" ] && [ -f "$spec" ]; then arc=$spec; else
    [ -z "$spec" ] || url=$spec
    arc=$work/archive
    jb_fetch "$url" "$arc" || { err "download failed: $url"; return 1; }
  fi
  case "$url$spec" in
    *.zip) unzip -q "$arc" -d "$work/x" || { err "cannot unpack the archive"; return 1; } ;;
    *) tar -xzf "$arc" -C "$work/x" || { err "cannot unpack the archive"; return 1; } ;;
  esac
  SRC=$(jb_find_src "$work/x") || { err "the archive has no prompts/ and data/index.tsv"; return 1; }
}

jb_copy_files() { # jb_copy_files src dest
  local src=$1 dest=$2 f
  [ -f "$src/jailbreak.sh" ] || { err "jailbreak.sh missing in $src"; return 1; }
  mkdir -p "$dest" || return 1
  if [ "$(cd "$src" && pwd)" = "$(cd "$dest" && pwd)" ]; then return 0; fi
  for f in jailbreak.sh jailbreak.ps1 jailbreak.cmd; do
    [ -f "$src/$f" ] || continue
    cp "$src/$f" "$dest/$f.new" && mv -f "$dest/$f.new" "$dest/$f" || return 1
  done
  rm -rf "$dest/prompts" "$dest/data"
  cp -R "$src/prompts" "$src/data" "$dest/" || return 1
  if [ -f "$src/VERSION" ]; then cp "$src/VERSION" "$dest/VERSION"; else printf '1.0.0\n' >"$dest/VERSION"; fi
  chmod +x "$dest/jailbreak.sh"
}

write_wrapper() {
  mkdir -p "$JB_BIN" || return 1
  printf '#!/usr/bin/env bash\nexec bash "%s/jailbreak.sh" "$@"\n' "$JB_HOME" >"$JB_BIN/jailbreak" || return 1
  chmod +x "$JB_BIN/jailbreak"
}

path_hint() { # tell the user how to put the wrapper folder on PATH
  local rc= sh=${SHELL:-}
  case ":$PATH:" in *":$JB_BIN:"*) return 0 ;; esac
  sh=${sh##*/}
  sh=${sh%.exe} # Git Bash on Windows: /usr/bin/bash.exe
  [ "${SCANNED:-}" != 1 ] || say ""
  case "$sh" in
    zsh) rc='~/.zshrc' ;;
    bash) if [ "$(uname -s 2>/dev/null)" = Darwin ]; then rc='~/.bash_profile'; else rc='~/.bashrc'; fi ;;
  esac
  say "jailbreak is in $JB_BIN, which is not on your PATH yet. Run this once, then open a new terminal:"
  case "$sh" in
    fish) say "  fish_add_path $JB_BIN" ;;
    zsh | bash) say "  echo 'export PATH=\"$JB_BIN:\$PATH\"' >> $rc" ;;
    *) say "  export PATH=\"$JB_BIN:\$PATH\"" ;;
  esac
  say "Until then, run it as: $JB_BIN/jailbreak"
}

# A folder that holds nothing, or only what running jailbreak.sh from a clone leaves (state.tsv with backups/ and
# tests/), is safe to install into. Anything else belongs to someone else.
only_run_files() {
  local e has_state=
  for e in $(ls -A "$1" 2>/dev/null); do
    case "$e" in
      state.tsv) has_state=1 ;;
      backups | tests) ;;
      *) return 1 ;;
    esac
  done
  [ -z "$(ls -A "$1" 2>/dev/null)" ] || [ -n "$has_state" ]
}

main() {
  local own= src_self
  src_self=${BASH_SOURCE[0]:-}
  if [ -n "$src_self" ] && [ -f "$src_self" ]; then own=$(cd "$(dirname "$src_self")" && pwd); fi
  if [ -e "$JB_HOME" ] && [ ! -f "$JB_HOME/$MARKER" ]; then
    if [ ! -d "$JB_HOME" ] || ! only_run_files "$JB_HOME"; then
      err "$JB_HOME already holds other files. Set JB_HOME to a new folder."
      exit 1
    fi
  fi
  jb_get_source "$own" || exit 1
  jb_copy_files "$SRC" "$JB_HOME" || exit 1
  : >"$JB_HOME/$MARKER" || { err "cannot write $JB_HOME/$MARKER"; exit 1; }
  write_wrapper || { err "cannot write $JB_BIN/jailbreak"; exit 1; }
  say "Installed jailbreak $(tr -d '\r\n ' <"$JB_HOME/VERSION") in $JB_HOME"
  if [ "${JB_NO_RUN:-}" != 1 ]; then
    say ""
    bash "$JB_HOME/jailbreak.sh" scan
    SCANNED=1
  fi
  path_hint
}

main "$@"; exit $?
