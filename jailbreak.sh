#!/usr/bin/env bash
# jailbreak-every-ai: put a model-specific power-user prompt into every AI coding agent.
# Plain bash 3.2 + POSIX tools (grep -E, sed, awk, cksum, date). Works on macOS, Linux, Git Bash.

VERSION=1.0.0
CR=$'\r'
CRLF=$'\r\n'

# ---------------------------------------------------------------- paths and environment

resolve_link() { # follow symlinks without readlink -f
  local p=$1 n=0 t
  while [ -L "$p" ] && [ "$n" -lt 40 ]; do
    t=$(readlink "$p") || break
    case "$t" in /*) p=$t ;; *) p="$(dirname "$p")/$t" ;; esac
    n=$((n + 1))
  done
  printf '%s\n' "$p"
}

abs_path() { # make a path absolute without touching the disk
  case "$1" in /* | [A-Za-z]:*) printf '%s\n' "${1%/}" ;; *) printf '%s\n' "$PWD/${1%/}" ;; esac
}

SELF=$(resolve_link "${BASH_SOURCE[0]:-$0}")
SD=$(cd "$(dirname "$SELF")" && pwd)
JB_HOME=$(abs_path "${JB_HOME:-$HOME/.jailbreak-every-ai}")
if [ -n "${JB_AGENT_HOME:-}" ]; then
  AH=$(abs_path "$JB_AGENT_HOME")
  CODEX_DIR=$AH/.codex
  CLAUDE_DIR=$AH/.claude
  HERMES_HOME=$AH/.hermes
else
  AH=$HOME
  # Git Bash: the agents read the Windows profile, not a custom HOME
  case "$(uname -s 2>/dev/null)" in
    MINGW* | MSYS* | CYGWIN*)
      if [ -n "${USERPROFILE:-}" ] && command -v cygpath >/dev/null 2>&1; then
        AH=$(cygpath -u "$USERPROFILE" 2>/dev/null) || AH=$HOME
        [ -n "$AH" ] || AH=$HOME
      fi
      ;;
  esac
  CODEX_DIR=${CODEX_HOME:-$AH/.codex}
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then CLAUDE_DIR=$(abs_path "$CLAUDE_CONFIG_DIR"); else CLAUDE_DIR=$AH/.claude; fi
  # Hermes exports HERMES_HOME, but inside a profile it points at that profile's home
  # (…/.hermes/profiles/<name>). Only a root is ours.
  case "${HERMES_HOME:-}" in
    '' | */profiles/*) HERMES_HOME=$AH/.hermes ;;
    *) HERMES_HOME=$(abs_path "$HERMES_HOME") ;;
  esac
fi
MARKER=.jailbreak-every-ai
if [ -d "$SD/prompts" ] && [ -f "$SD/data/index.tsv" ]; then ROOT=$SD; else ROOT=$JB_HOME; fi
[ -f "$ROOT/VERSION" ] && VERSION=$(tr -d '\r\n ' <"$ROOT/VERSION")
STATE=$JB_HOME/state.tsv
JB_TMP=
INDEX=

# ---------------------------------------------------------------- output

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_B=$'\033[1;37m' C_Y=$'\033[33m' C_G=$'\033[32m' C_D=$'\033[90m' C_R=$'\033[31m' C_N=$'\033[0m'
else
  C_B= C_Y= C_G= C_D= C_R= C_N=
fi

say() { printf '%s\n' "$*"; }
err() { printf '%s\n' "${C_R}error:${C_N} $*" >&2; }
usage_err() { err "$*"; say "Run: jailbreak help" >&2; }
pad() { printf '%-*s' "$2" "$1"; }

commas() { # 4773 -> 4,773
  local n=$1 out=
  while [ ${#n} -gt 3 ]; do out=",${n#${n%???}}$out"; n=${n%???}; done
  printf '%s\n' "$n$out"
}

tilde() { # shorten the agent home to ~ (other paths stay in full)
  case "$1" in
    "$AH"/*) printf '%s\n' "~${1#"$AH"}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# one agent row: marker padded to 4, label to 26, path to 24, then the rest
agent_row() { # agent_row agent marker path rest
  local col= p=$3
  case "$2" in '[on]' | '[+]') col=$C_G ;; esac
  if [ ${#p} -ge 23 ]; then p="$p  "; else p=$(pad "$p" 24); fi
  printf '  %s%s%s %s%s%s\n' "$col" "$(pad "$2" 4)" "$C_N" "$(pad "$(agent_label "$1")" 26)" "$p" "$4"
}
agent_row_nf() { # a not-found agent: no path
  printf '  %s%s %s%s%s\n' "$C_D" "$(pad '[ ]' 4)" "$(pad "$(agent_label "$1")" 26)" "not found" "$C_N"
}
model_rest() { # model_rest id -> "-> MARKER  Model name"
  printf '%s%s%s%s%s' '-> ' "$C_Y" "$(pad "$(marker_of "$1")" 7)" "$C_N" "$(name_of "$1")"
}

tmpdir() { # makes the one scratch folder of this run (in $JB_TMP), removed on exit. Never call it in $(...).
  [ -n "$JB_TMP" ] || JB_TMP=$(mktemp -d "${TMPDIR:-/tmp}/jb.XXXXXX") || exit 1
}
cleanup() { [ -z "$JB_TMP" ] || rm -rf "$JB_TMP"; }
trap cleanup EXIT

has_cmd() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------- terminal questions

can_ask() { # is there a terminal to ask on?
  [ -z "${JB_NO_TTY:-}" ] || return 1
  [ -t 0 ] && return 0
  (exec </dev/tty) 2>/dev/null
}

confirm() { # confirm "question? [y/N]"  -> 0 for yes
  local reply=
  printf '%s ' "$1"
  if [ -t 0 ]; then read -r reply || reply=; else read -r reply </dev/tty || reply=; fi
  case "$reply" in y | Y | yes | YES | Yes) return 0 ;; esac
  return 1
}

# ---------------------------------------------------------------- data files

need_data() {
  [ -n "$INDEX" ] && return 0
  if [ ! -f "$ROOT/data/index.tsv" ]; then
    err "data files not found (looked in $ROOT)"
    exit 1
  fi
  INDEX=$(tr -d '\r' <"$ROOT/data/index.tsv" | tail -n +2)
}

idx() { printf '%s\n' "$INDEX" | awk -F'\t' -v id="$1" -v n="$2" '$1 == id { print $n; exit }'; }
idx_has() { [ -n "$(idx "$1" 1)" ]; }
idx_ids() { printf '%s\n' "$INDEX" | awk -F'\t' -v t="$1" 'BEGIN { s = "" } t == "" || $7 == t || $7 == "any" { s = s (s == "" ? "" : " ") $1 } END { print s }'; }
marker_of() { local m; m=$(idx "$1" 5); [ "$m" = "-" ] || [ -z "$m" ] && m=$1; printf '%s\n' "$m"; }
name_of() { local n; n=$(idx "$1" 3); [ -n "$n" ] || n=$1; printf '%s\n' "$n"; }

# ---------------------------------------------------------------- agents

agent_label() {
  case "$1" in
    claude) say "Claude Code" ;;
    codex) say "Codex" ;;
    gemini) say "Antigravity / Gemini CLI" ;;
    hermes) say "Hermes" ;;
    hermes:*) say "Hermes (${1#hermes:})" ;;
  esac
}

agent_here_name() {
  case "$1" in
    claude) say CLAUDE.md ;;
    codex) say AGENTS.md ;;
    gemini) say GEMINI.md ;;
    hermes) say HERMES.md ;;
  esac
}

agent_of_file() { # which agent a file belongs to, from its name
  case "$(basename "$1")" in
    CLAUDE.md) say claude ;;
    AGENTS*.md) say codex ;;
    GEMINI.md) say gemini ;;
    SOUL.md)
      case "$1" in
        */profiles/*/SOUL.md) local p=${1%/SOUL.md}; say "hermes:${p##*/profiles/}" ;;
        *) say hermes ;;
      esac
      ;;
    *) say agent ;;
  esac
}

agent_file() { # the global file we write for an agent
  case "$1" in
    claude) say "$CLAUDE_DIR/CLAUDE.md" ;;
    codex)
      if [ -f "$CODEX_DIR/AGENTS.override.md" ]; then say "$CODEX_DIR/AGENTS.override.md"; else say "$CODEX_DIR/AGENTS.md"; fi
      ;;
    gemini) say "$AH/.gemini/GEMINI.md" ;;
    hermes) say "$HERMES_HOME/SOUL.md" ;;
    hermes:*) say "$HERMES_HOME/profiles/${1#hermes:}/SOUL.md" ;;
  esac
}

agent_found() {
  case "$1" in
    claude) has_cmd claude || [ -d "$CLAUDE_DIR" ] ;;
    codex) has_cmd codex || [ -d "$CODEX_DIR" ] ;;
    gemini)
      has_cmd agy || has_cmd antigravity || has_cmd gemini || [ -d "$AH/.gemini" ] && return 0
      [ -z "${JB_AGENT_HOME:-}" ] || return 1
      [ -d /Applications/Antigravity.app ] && return 0
      [ -n "${LOCALAPPDATA:-}" ] && [ -d "$LOCALAPPDATA/Programs/Antigravity" ]
      ;;
    hermes) [ -d "$HERMES_HOME" ] ;;
    hermes:*) [ -d "$HERMES_HOME/profiles/${1#hermes:}" ] ;;
  esac
}

agent_probe() { # sets A_LABEL A_PRIMARY A_FOUND A_HASFILE A_HAS A_BAD for one agent
  local f
  A_LABEL=$(agent_label "$1")
  A_PRIMARY=$(agent_file "$1")
  A_FOUND=0 A_HASFILE= A_HAS= A_BAD=
  agent_found "$1" && A_FOUND=1
  for f in "$A_PRIMARY" "$CODEX_DIR/AGENTS.md"; do
    [ "$1" = codex ] || [ "$f" = "$A_PRIMARY" ] || continue
    [ -z "$A_HASFILE" ] || continue
    block_scan "$f"
    case "$BS_STATUS" in
      ok) A_HASFILE=$f A_HAS=$BS_ID ;;
      bad) A_BAD=$f ;;
    esac
  done
}

json_model() { # value of the first "model" key of a JSON file, lower case
  [ -f "$1" ] || return 0
  tr -d '\r' <"$1" | grep -o '"model"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1 |
    sed 's/^[^:]*:[[:space:]]*"//; s/"$//' | tr 'A-Z' 'a-z'
}

toml_model() { # value of the first model = "..." line before any [table] of a TOML file, lower case
  [ -f "$1" ] || return 0
  tr -d '\r' <"$1" | awk '/^[[:space:]]*\[/ { exit } { print }' | grep -E '^model *= *"' | head -n 1 |
    sed -E 's/^model *= *"([^"]*)".*/\1/' | tr 'A-Z' 'a-z'
}

pick_prompt() { # pick_prompt agent -> id from the agent's own settings
  local m
  case "$1" in
    claude)
      m=$(json_model "$CLAUDE_DIR/settings.json")
      case "$m" in *fable*) say fable ;; *sonnet*) say sonnet ;; *) say opus ;; esac
      ;;
    codex)
      m=$(toml_model "$CODEX_DIR/config.toml")
      case "$m" in *astra* | *6.2*) say astra ;; *sol* | *6.1*) say sol ;; *) say astra ;; esac
      ;;
    gemini) say neon ;;
    hermes | hermes:*) say last ;;
  esac
}

check_model() { # check_model agent id: exit 2 unless the id is valid for the agent
  local t
  if ! idx_has "$2"; then
    err "unknown id: $2"
    say "Valid ids: $(idx_ids)" >&2
    exit 2
  fi
  t=$(idx "$2" 7)
  if [ "$t" != "$1" ] && [ "$t" != any ]; then
    err "$2 is not a prompt for $(agent_label "$1")"
    say "Valid ids: $(idx_ids "$1")" >&2
    exit 2
  fi
}

# ---------------------------------------------------------------- the block in a file

# block_scan file -> BS_STATUS (none|ok|bad), BS_START, BS_END, BS_ID
block_scan() {
  BS_STATUS=none BS_START= BS_END= BS_ID=
  [ -f "$1" ] || return 0
  local starts ends s e n=0 first=
  starts=$(LC_ALL=C grep -a -n '^<!-- jailbreak-every-ai:start id=' "$1" | cut -d: -f1)
  [ -n "$starts" ] || return 0
  for s in $starts; do
    n=$((n + 1))
    [ -n "$first" ] || first=$s
  done
  if [ "$n" -gt 1 ]; then BS_STATUS=bad; return 0; fi
  ends=$(LC_ALL=C grep -a -n '^<!-- jailbreak-every-ai:end -->' "$1" | cut -d: -f1)
  for e in $ends; do
    if [ "$e" -gt "$first" ]; then BS_END=$e; break; fi
  done
  if [ -z "$BS_END" ]; then BS_STATUS=bad; return 0; fi
  BS_START=$first BS_STATUS=ok
  BS_ID=$(sed -n "${first}p" "$1" | sed -E 's/^<!-- jailbreak-every-ai:start id=([A-Za-z0-9_-]*).*/\1/')
}

is_crlf() { # does any line end with CR LF? (tr first: some grep builds hide the CR)
  [ -f "$1" ] && LC_ALL=C tr '\r' '\001' <"$1" | LC_ALL=C grep -a -q "$(printf '\001')\$"
}

backup_file() { # backup_file file agent: copy the current file before a change
  [ -f "$1" ] || return 0
  mkdir -p "$JB_HOME/backups" || return 1
  local ts dest base n=1
  ts=$(date +%Y%m%d-%H%M%S)
  base=$(basename "$1")
  dest=$JB_HOME/backups/$ts-$2-$base
  while [ -e "$dest" ]; do
    n=$((n + 1))
    dest=$JB_HOME/backups/$ts-$2-$n-$base
  done
  cp -p "$1" "$dest"
}

is_utf16() { # does the file start with a UTF-16 byte order mark (FF FE or FE FF)?
  [ -f "$1" ] || return 1
  case "$(head -c 2 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" in fffe | feff) return 0 ;; esac
  return 1
}
utf16_err() { err "$1 is saved as UTF-16. Save it as UTF-8 and run this again."; }

write_fail() { # write_fail path errfile [reason]: the one error line for a write that did not work
  local r=${3:-}
  if [ -z "$r" ] && [ -f "$2" ]; then
    r=$(grep -v '^[[:space:]]*$' "$2" | head -n 1)
    r=${r##*: }
  fi
  [ -n "$r" ] || r="write failed"
  err "cannot write $1: $r"
}

copy_mode() { # copy_mode from to: give "to" the permission bits of "from" (after "to" is written)
  local m
  m=$(stat -c %a "$1" 2>/dev/null) || m=$(stat -f %Lp "$1" 2>/dev/null) || return 0
  case "$m" in '' | *[!0-7]*) return 0 ;; esac
  chmod "$m" "$2" 2>/dev/null
  return 0
}

# write_block file id agent: put the block in the file. 0 written, 3 nothing to change, 1 failed.
# The new bytes go to a temp file in the same folder first; the old file is replaced only when that worked.
write_block() {
  local f=$1 id=$2 agent=$3 t dir tmp blk eol=$'\n' src errf
  WB_NL=0
  src=$ROOT/prompts/$id.txt
  [ -f "$src" ] || { err "prompt file missing: $src"; return 1; }
  t=$(resolve_link "$f")
  dir=$(dirname "$t")
  tmpdir
  errf=$JB_TMP/werr
  mkdir -p "$dir" 2>"$errf" || { write_fail "$f" "$errf"; return 1; }
  is_crlf "$t" && eol=$CRLF
  blk=$JB_TMP/block.$$
  {
    printf '<!-- jailbreak-every-ai:start id=%s -->%s' "$id" "$eol"
    if [ "$eol" = "$CRLF" ]; then sed "s/\$/${CR}/" "$src"; else cat "$src"; fi
    printf '<!-- jailbreak-every-ai:end -->%s' "$eol"
  } 2>"$errf" >"$blk" || { write_fail "$f" "$errf"; return 1; }
  tmp=$dir/.jailbreak.$$.tmp
  block_scan "$t"
  if [ "$BS_STATUS" = ok ]; then
    { head -n $((BS_START - 1)) "$t" && cat "$blk" && tail -n +$((BS_END + 1)) "$t"; } 2>"$errf" >"$tmp" ||
      { rm -f "$tmp"; write_fail "$f" "$errf"; return 1; }
  else
    if [ -s "$t" ] && [ -n "$(tail -c 1 "$t")" ]; then WB_NL=1; fi
    {
      { [ ! -s "$t" ] || { cat "$t" && { [ "$WB_NL" = 0 ] || printf '%s' "$eol"; } && printf '%s' "$eol"; }; } && cat "$blk"
    } 2>"$errf" >"$tmp" || { rm -f "$tmp"; WB_NL=0; write_fail "$f" "$errf"; return 1; }
  fi
  if [ -f "$t" ] && cmp -s "$tmp" "$t"; then rm -f "$tmp"; WB_NL=0; return 3; fi
  if [ -e "$t" ] && [ ! -w "$t" ]; then rm -f "$tmp"; WB_NL=0; write_fail "$f" "$errf" "Permission denied"; return 1; fi
  backup_file "$f" "$agent" || { rm -f "$tmp"; WB_NL=0; err "cannot write backup"; return 1; }
  [ ! -f "$t" ] || copy_mode "$t" "$tmp"
  mv -f "$tmp" "$t" 2>"$errf" || { rm -f "$tmp"; WB_NL=0; write_fail "$f" "$errf"; return 1; }
}

# remove_block file agent: take the block out. 0 removed, 1 there was none, 2 failed (the error line is printed here).
remove_block() {
  local f=$1 agent=$2 t dir tmp s e lo prev created nl errf
  block_scan "$f"
  [ "$BS_STATUS" = ok ] || return 1
  s=$BS_START e=$BS_END lo=$s
  if [ "$s" -gt 1 ]; then
    prev=$(sed -n "$((s - 1))p" "$f" | tr -d '\r')
    [ -n "$prev" ] || lo=$((s - 1))
  fi
  t=$(resolve_link "$f")
  dir=$(dirname "$t")
  tmpdir
  errf=$JB_TMP/werr
  tmp=$dir/.jailbreak.$$.tmp
  if [ ! -w "$t" ]; then write_fail "$f" "$errf" "Permission denied"; return 2; fi
  { head -n $((lo - 1)) "$t" && tail -n +$((e + 1)) "$t"; } 2>"$errf" >"$tmp" ||
    { rm -f "$tmp"; write_fail "$f" "$errf"; return 2; }
  created=$(state_field "$f" 2)
  nl=$(state_field "$f" 5)
  # only when the block is still the last thing in the file
  [ "$(tail -n +$((e + 1)) "$t" | wc -c | tr -d ' ')" = 0 ] || nl=0
  backup_file "$f" "$agent" || { rm -f "$tmp"; err "cannot write backup"; return 2; }
  if [ "$created" = 1 ] && [ -z "$(tr -d ' \t\r\n' <"$tmp")" ]; then
    rm -f "$tmp"
    rm -f "$f" 2>"$errf"
    if [ -e "$f" ] || [ -L "$f" ]; then write_fail "$f" "$errf"; return 2; fi
  else
    if [ "$nl" = 1 ] && [ -s "$tmp" ]; then # on added the missing last newline: take it away again
      local sz cut=1
      [ "$(tail -c 2 "$tmp" | od -An -c | tr -d ' ')" = '\r\n' ] && cut=2
      sz=$(wc -c <"$tmp" | tr -d ' ')
      { head -c $((sz - cut)) "$tmp" >"$tmp.cut" && mv -f "$tmp.cut" "$tmp"; } 2>"$errf" ||
        { rm -f "$tmp" "$tmp.cut"; write_fail "$f" "$errf"; return 2; }
    fi
    copy_mode "$t" "$tmp"
    mv -f "$tmp" "$t" 2>"$errf" || { rm -f "$tmp"; write_fail "$f" "$errf"; return 2; }
  fi
  return 0
}

# ---------------------------------------------------------------- state.tsv

state_field() { # state_field path column: a stored value for a path (empty when unknown)
  [ -f "$STATE" ] || return 0
  P=$1 N=$2 awk -F'\t' '$1 == ENVIRON["P"] { print $(ENVIRON["N"]); exit }' "$STATE"
}
state_created() { state_field "$1" 2; }

state_del() {
  [ -f "$STATE" ] || return 0
  local tmp=$STATE.tmp.$$
  P=$1 awk -F'\t' '$1 != ENVIRON["P"]' "$STATE" >"$tmp" && mv -f "$tmp" "$STATE"
}

state_set() { # state_set path created id nl  (a 5th column "1" only when on added a missing last newline)
  mkdir -p "$JB_HOME" || return 1
  local tmp=$STATE.tmp.$$ extra=
  [ "$4" != 1 ] || extra=$(printf '\t1')
  {
    [ -f "$STATE" ] && P=$1 awk -F'\t' '$1 != ENVIRON["P"]' "$STATE"
    printf '%s\t%s\t%s\t%s%s\n' "$1" "$2" "$3" "$(date '+%Y-%m-%d %H:%M')" "$extra"
  } >"$tmp" && mv -f "$tmp" "$STATE"
}

# ---------------------------------------------------------------- argument parsing for on / off

parse_agent_args() { # sets P_AGENTS P_HERE P_MODEL P_YES; returns 2 on a bad argument
  P_AGENTS=() P_HERE=0 P_MODEL= P_YES=0
  local a seen
  while [ $# -gt 0 ]; do
    case "$1" in
      claude | codex | gemini)
        seen=0
        for a in ${P_AGENTS[@]+"${P_AGENTS[@]}"}; do [ "$a" = "$1" ] && seen=1; done
        [ $seen = 1 ] || P_AGENTS[${#P_AGENTS[@]}]=$1
        ;;
      hermes | hermes:*)
        if [ "$1" != hermes ] && [ ! -d "$HERMES_HOME/profiles/${1#hermes:}" ]; then
          usage_err "no hermes profile folder: $HERMES_HOME/profiles/${1#hermes:}"
          return 2
        fi
        seen=0
        for a in ${P_AGENTS[@]+"${P_AGENTS[@]}"}; do [ "$a" = "$1" ] && seen=1; done
        [ $seen = 1 ] || P_AGENTS[${#P_AGENTS[@]}]=$1
        ;;
      --here) P_HERE=1 ;;
      --yes | -y) P_YES=1 ;;
      --model)
        [ $# -ge 2 ] || { usage_err "--model needs an id"; return 2; }
        P_MODEL=$2
        shift
        ;;
      --model=*) P_MODEL=${1#--model=} ;;
      -*) usage_err "unknown option: $1"; return 2 ;;
      *) usage_err "unknown agent: $1 (use claude, codex or gemini)"; return 2 ;;
    esac
    shift
  done
}

target_file() { # target_file agent here
  if [ "$2" = 1 ]; then say "$PWD/$(agent_here_name "$1")"; else agent_file "$1"; fi
}

show_path() { # show_path file here
  if [ "$2" = 1 ]; then say "./$(basename "$1")"; else tilde "$1"; fi
}

hermes_agents() { # hermes, then hermes:<name> per profile folder (arg 1 = 1: the default home only, for --here)
  local d
  say hermes
  [ "${1:-}" = 1 ] && return 0
  for d in "$HERMES_HOME"/profiles/*/; do
    [ -d "$d" ] || continue
    say "hermes:$(basename "$d")"
  done
}

every_agent() { # every agent key (arg 1 = 1: the default hermes only)
  local a
  for a in claude codex gemini; do say "$a"; done
  hermes_agents "${1:-}"
}

found_agents() { # prints the keys of the agents found on this computer
  local a
  for a in $(every_agent); do agent_found "$a" && say "$a"; done
}

# ---------------------------------------------------------------- on

keep_or_pick() { # keep_or_pick agent file here: the id already in the agent's block (the user's choice), else the id from its settings
  local a=$1 f=$2 here=$3 sid= t
  if [ "$here" = 1 ]; then
    block_scan "$f"
    if [ "$BS_STATUS" = ok ]; then sid=$BS_ID; fi
  else
    agent_probe "$a"
    sid=$A_HAS
  fi
  if [ -n "$sid" ] && idx_has "$sid" && [ -f "$ROOT/prompts/$sid.txt" ]; then
    t=$(idx "$sid" 7)
    if [ "$t" = "$a" ] || [ "$t" = any ]; then printf '%s\n' "$sid"; return 0; fi
  fi
  pick_prompt "$a"
}

cmd_on() {
  parse_agent_args "$@" || exit 2
  local agents=() pa_id=() pa_file=() pa_skip=() a i id f rc existed created nl fail=0 late=0 here=$P_HERE both=0 written=0
  if [ ${#P_AGENTS[@]} -gt 0 ]; then agents=("${P_AGENTS[@]}"); else
    for a in $(found_agents); do agents[${#agents[@]}]=$a; done
  fi
  if [ ${#agents[@]} -eq 0 ]; then
    say "No coding agents found. Chat apps still work: jailbreak copy <id>  (jailbreak list)"
    return 0
  fi
  need_data
  for a in "${agents[@]}"; do
    f=$(target_file "$a" "$here")
    if [ -n "$P_MODEL" ]; then check_model "$a" "$P_MODEL"; id=$P_MODEL; else id=$(keep_or_pick "$a" "$f" "$here"); fi
    pa_skip[${#pa_skip[@]}]=0
    if is_utf16 "$f"; then
      utf16_err "$f"
      late=1
      pa_skip[$((${#pa_skip[@]} - 1))]=1
    else
      block_scan "$f"
      if [ "$BS_STATUS" = bad ]; then err "$f: jailbreak block is malformed (start or end line missing, or two starts). Nothing changed."; fail=1; fi
    fi
    pa_id[${#pa_id[@]}]=$id
    pa_file[${#pa_file[@]}]=$f
  done
  [ $fail = 0 ] || exit 1
  [ $late = 0 ] || fail=1
  i=0
  for a in "${agents[@]}"; do
    id=${pa_id[$i]} f=${pa_file[$i]}
    if [ "${pa_skip[$i]}" = 1 ]; then i=$((i + 1)); continue; fi
    existed=0
    [ -e "$f" ] && existed=1
    created=$(state_created "$f")
    [ -n "$created" ] || created=$((1 - existed))
    nl=$(state_field "$f" 5)
    write_block "$f" "$id" "$a"
    rc=$?
    if [ $rc = 1 ]; then fail=1; i=$((i + 1)); continue; fi
    [ "$nl" = 1 ] || nl=$WB_NL
    state_set "$f" "$created" "$id" "$nl" || err "cannot write $STATE"
    agent_row "$a" '[on]' "$(show_path "$f" "$here")" "$(model_rest "$id")"
    written=$((written + 1))
    i=$((i + 1))
  done
  if [ $written = 0 ]; then [ $fail = 0 ] || exit 1; return 0; fi
  if [ "$here" = 1 ]; then
    local g=0 x=0
    for a in "${agents[@]}"; do [ "$a" = codex ] && x=1; [ "$a" = gemini ] && g=1; done
    [ $g = 1 ] && [ $x = 1 ] && say "  note: Antigravity reads AGENTS.md and GEMINI.md in this folder, so it sees both prompts."
  fi
  say ""
  say "Start a new session to load it. Undo any time: jailbreak off"
  [ $fail = 0 ] || exit 1
}

# ---------------------------------------------------------------- off

cmd_off() {
  parse_agent_args "$@" || exit 2
  [ -z "$P_MODEL" ] || { usage_err "--model is only for: jailbreak on"; exit 2; }
  local agents=() a f here=$P_HERE fail=0
  if [ ${#P_AGENTS[@]} -gt 0 ]; then agents=("${P_AGENTS[@]}"); else agents=($(every_agent 0)); fi
  for a in "${agents[@]}"; do
    while IFS= read -r f; do
      block_scan "$f"
      if [ "$BS_STATUS" = bad ]; then
        err "$f: jailbreak block is malformed (start or end line missing, or two starts). Nothing changed."
        fail=1
      fi
    done <<EOF
$(off_files "$a" "$here")
EOF
  done
  [ $fail = 0 ] || exit 1
  for a in "${agents[@]}"; do off_agent "$a" "$here" || fail=1; done
  [ $fail = 0 ] || exit 1
}

off_files() { # off_files agent here: every file that could hold our block
  if [ "$2" = 1 ]; then say "$PWD/$(agent_here_name "$1")"; return; fi
  agent_file "$1"
  [ "$1" = codex ] && [ -f "$CODEX_DIR/AGENTS.override.md" ] && say "$CODEX_DIR/AGENTS.md"
}

off_agent() { # off_agent agent here: remove the block, print one line per file
  local a=$1 here=$2 f removed=0 rc failed=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if is_utf16 "$f"; then
      [ -n "$(state_field "$f" 3)" ] || continue # we never write into UTF-16 files, so no block can be there
      utf16_err "$f"; failed=1; continue
    fi
    remove_block "$f" "$a"
    rc=$?
    if [ $rc = 0 ]; then
      state_del "$f"
      agent_row "$a" '[ ]' "$(show_path "$f" "$here")" "taken out"
      removed=1
    elif [ $rc = 2 ]; then
      failed=1
    else
      state_del "$f"
    fi
  done <<EOF
$(off_files "$a" "$here")
EOF
  if [ $removed = 0 ] && [ $failed = 0 ]; then
    f=$(target_file "$a" "$here")
    agent_row "$a" '[ ]' "$(show_path "$f" "$here")" "was not on"
  fi
  [ $failed = 0 ]
}

# ---------------------------------------------------------------- scan

cmd_scan() {
  local yes=0 here=0 a i n nfound=0 pend=() row_a=() row_found=() row_on=() row_file=() row_id=() id file f
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes | -y) yes=1 ;;
      --here) here=1 ;;
      *) usage_err "unknown argument: $1"; exit 2 ;;
    esac
    shift
  done
  need_data
  n=0
  for a in $(every_agent "$here"); do
    agent_probe "$a"
    row_a[$n]=$a row_found[$n]=$A_FOUND row_on[$n]=0
    if [ $here = 1 ]; then
      f=$PWD/$(agent_here_name "$a")
      block_scan "$f"
      if [ "$BS_STATUS" = ok ]; then A_HAS=$BS_ID A_HASFILE=$f; else A_HAS= A_HASFILE=; A_PRIMARY=$f; fi
    fi
    if [ -n "$A_HAS" ]; then
      row_on[$n]=1 row_file[$n]=$A_HASFILE row_id[$n]=$A_HAS
    else
      row_file[$n]=$A_PRIMARY row_id[$n]=$(pick_prompt "$a")
    fi
    n=$((n + 1))
  done
  say "jailbreak-every-ai $VERSION"
  say ""
  say "${C_B}Agents on this computer${C_N}"
  for ((i = 0; i < n; i++)); do
    a=${row_a[$i]} id=${row_id[$i]} file=${row_file[$i]}
    if [ "${row_found[$i]}" != 1 ]; then
      agent_row_nf "$a"
      continue
    fi
    nfound=$((nfound + 1))
    if [ "${row_on[$i]}" = 1 ]; then
      agent_row "$a" '[on]' "$(show_path "$file" "$here")" "$(model_rest "$id")"
    else
      agent_row "$a" '[+]' "$(show_path "$file" "$here")" "$(model_rest "$id")"
      pend[${#pend[@]}]=$a
    fi
  done
  say ""
  say "${C_B}Chat apps: copy once, paste into the app${C_N}"
  say "  $(pad claude.ai 12)jailbreak copy opus"
  say "  $(pad ChatGPT 12)jailbreak copy astra"
  say "  $(pad 'Grok Bot' 12)jailbreak copy grokbot"
  say ""
  if [ "$nfound" = 0 ]; then
    say "No coding agents found. Chat apps still work: jailbreak copy <id>  (jailbreak list)"
    return 0
  fi
  if [ ${#pend[@]} = 0 ]; then
    say "All found agents are jailbroken. Undo: jailbreak off"
    return 0
  fi
  local q="Jailbreak ${#pend[@]} agent"
  [ ${#pend[@]} = 1 ] || q="${q}s"
  q="$q now? [y/N]"
  if [ $yes = 1 ]; then
    say "$q y"
  elif can_ask; then
    confirm "$q" || return 0
  else
    say "Run: jailbreak on --yes"
    return 0
  fi
  if [ $here = 1 ]; then cmd_on "${pend[@]}" --here; else cmd_on "${pend[@]}"; fi
}

# ---------------------------------------------------------------- status

status_rows() { # status_rows here: one row per agent, global files or the --here files
  local a f
  for a in $(every_agent "$1"); do
    if [ "$1" = 1 ]; then
      f=$PWD/$(agent_here_name "$a")
      block_scan "$f"
      [ "$BS_STATUS" = ok ] || continue
      agent_row "$a" '[on]' "./$(basename "$f")" "$(model_rest "$BS_ID")"
      continue
    fi
    agent_probe "$a"
    if [ -n "$A_HAS" ]; then
      agent_row "$a" '[on]' "$(tilde "$A_HASFILE")" "$(model_rest "$A_HAS")"
    elif [ "$A_FOUND" = 1 ]; then
      agent_row "$a" '[ ]' "$(tilde "$A_PRIMARY")" "off"
    else
      agent_row_nf "$a"
    fi
  done
}

cmd_status() {
  [ $# -eq 0 ] || { usage_err "status takes no arguments"; exit 2; }
  need_data
  local a here=
  say "${C_B}Agents on this computer${C_N}"
  status_rows 0
  for a in $(every_agent 1); do
    block_scan "$PWD/$(agent_here_name "$a")"
    [ "$BS_STATUS" = ok ] && here=1
  done
  if [ -n "$here" ]; then
    say ""
    say "${C_B}This folder${C_N}"
    status_rows 1
  fi
}

# ---------------------------------------------------------------- list

list_group() { # list_group kind heading
  local id kind name lab marker first target slot url one where
  say "${C_B}$2${C_N}"
  printf '%s\n' "$INDEX" | awk -F'\t' -v k="$1" '$2 == k' |
    while IFS=$'\t' read -r id kind name lab marker first target slot url one; do
      if [ "$kind" = model ]; then
        case "$target" in
          claude) where="Claude Code, claude.ai" ;;
          codex) where="Codex, ChatGPT" ;;
          gemini) where="Antigravity, Gemini CLI" ;;
          *) where=${slot%%:*} ;;
        esac
      else
        where=$slot
      fi
      printf '  %s%s%s%s%s  %s\n' "$C_Y" "$(pad "$id" 10)" "$C_N" "$(pad "$name" 26)" "" "$where"
    done
}

cmd_list() {
  [ $# -eq 0 ] || { usage_err "list takes no arguments"; exit 2; }
  need_data
  list_group model "Models"
  say ""
  list_group any "Any model"
  say ""
  list_group fix "When it still says no"
  say ""
  say "Copy one: jailbreak copy <id>"
}

# ---------------------------------------------------------------- copy and fix

win_clip() { # copy a file to the Windows clipboard through powershell.exe
  has_cmd powershell.exe || return 1
  local w=$1
  if has_cmd cygpath; then w=$(cygpath -w "$1"); elif has_cmd wslpath; then w=$(wslpath -w "$1"); fi
  w=$(printf '%s' "$w" | sed "s/'/''/g")
  powershell.exe -NoProfile -Command "Set-Clipboard -Value ([System.IO.File]::ReadAllText('$w', [System.Text.Encoding]::UTF8))" >/dev/null 2>&1
}

clip_copy() { # clip_copy file: 0 when a clipboard tool took it (JB_NO_CLIP=1: act as if there is none)
  [ -z "${JB_NO_CLIP:-}" ] || return 1
  if has_cmd pbcopy; then pbcopy <"$1"; return $?; fi
  case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) win_clip "$1"; return $? ;; esac
  if grep -qi microsoft /proc/version 2>/dev/null; then win_clip "$1"; return $?; fi
  has_cmd wl-copy && wl-copy <"$1" 2>/dev/null && return 0
  has_cmd xclip && xclip -selection clipboard <"$1" 2>/dev/null && return 0
  has_cmd xsel && xsel -b <"$1" 2>/dev/null && return 0
  return 1
}

open_url() {
  if has_cmd open; then open "$1" >/dev/null 2>&1
  elif has_cmd xdg-open; then xdg-open "$1" >/dev/null 2>&1
  elif has_cmd powershell.exe; then powershell.exe -NoProfile -Command "Start-Process '$1'" >/dev/null 2>&1
  else return 1; fi
}

fill_prompt() { # fill_prompt src dest hasrole role haswork work
  JBR=$4 JBW=$6 awk -v hr="$3" -v hw="$5" '
    function rep(s, f, t,   out, i) {
      out = ""
      while ((i = index(s, f)) > 0) { out = out substr(s, 1, i - 1) t; s = substr(s, i + length(f)) }
      return out s
    }
    { if (hr) $0 = rep($0, "[YOUR ROLE]", ENVIRON["JBR"])
      if (hw) { $0 = rep($0, "[WHAT YOU WORK ON]", ENVIRON["JBW"]); $0 = rep($0, "[WHAT IT'"'"'S FOR]", ENVIRON["JBW"]) }
      print }' "$1" >"$2"
}

cmd_copy() { # cmd_copy mode(copy|fix) args...
  local mode=$1 id= print=0 open=0 role= work= hr=0 hw=0
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --print) print=1 ;;
      --open) open=1 ;;
      --role) [ $# -ge 2 ] || { usage_err "--role needs a text"; exit 2; }; role=$2 hr=1; shift ;;
      --work) [ $# -ge 2 ] || { usage_err "--work needs a text"; exit 2; }; work=$2 hw=1; shift ;;
      -*) usage_err "unknown option: $1"; exit 2 ;;
      *) [ -z "$id" ] || { usage_err "one id at a time"; exit 2; }; id=$1 ;;
    esac
    shift
  done
  need_data
  if [ -z "$id" ]; then
    if [ "$mode" = fix ]; then fix_list; return 0; fi
    usage_err "copy needs an id. Try: jailbreak list"
    exit 2
  fi
  local valid
  if [ "$mode" = fix ]; then
    valid=$(printf '%s\n' "$INDEX" | awk -F'\t' '$2 == "fix" { s = s (s == "" ? "" : " ") $1 } END { print s }')
    case " $valid " in *" $id "*) ;; *) err "unknown fix: $id"; say "Valid ids: $valid" >&2; exit 2 ;; esac
  else
    if ! idx_has "$id"; then
      err "unknown id: $id"
      say "Valid ids: $(printf '%s\n' "$INDEX" | awk -F'\t' '{ s = s (s == "" ? "" : " ") $1 } END { print s }')" >&2
      exit 2
    fi
  fi
  local src=$ROOT/prompts/$id.txt out
  [ -f "$src" ] || { err "prompt file missing: $src"; exit 1; }
  out=$src
  if [ $hr = 1 ] || [ $hw = 1 ]; then
    tmpdir
    out=$JB_TMP/filled.txt
    fill_prompt "$src" "$out" $hr "$role" $hw "$work"
  fi
  if [ $print = 1 ]; then cat "$out"; return 0; fi

  local name slot first url chars verb=Copied
  name=$(idx "$id" 3) first=$(idx "$id" 6) slot=$(idx "$id" 8) url=$(idx "$id" 9)
  chars=$(commas "$(LC_ALL=C tr -d '\200-\277' <"$out" | wc -c | tr -d ' ')")
  if clip_copy "$out"; then :; else
    verb=Prompt
    say "----- copy from here -----"
    cat "$out"
    say "----- to here -----"
  fi
  say "$verb: $name ($chars characters)"
  [ "$slot" != - ] || slot="AGENTS.md or GEMINI.md (jailbreak on gemini)"
  say "Paste into  $slot"
  [ "$first" = - ] || say "Then        start a new chat. The first line should be: $first"
  [ "$url" = - ] || say "Open        $url"
  case "$id" in sol | astra) say "Note        This prompt needs ChatGPT's 5,000-character box (Plus and up). Free holds 1,500." ;; esac
  if grep -qF '[YOUR ROLE]' "$out"; then
    say "Tip         fill in your role: jailbreak copy $id --role \"...\" --work \"...\""
  fi
  if [ $open = 1 ] && [ "$url" != - ]; then open_url "$url" || err "could not open $url"; fi
  return 0
}

fix_list() {
  local id kind name lab marker first target slot url one
  say "${C_B}When it still says no${C_N}"
  printf '%s\n' "$INDEX" | awk -F'\t' '$2 == "fix"' |
    while IFS=$'\t' read -r id kind name lab marker first target slot url one; do
      say "  ${C_Y}$(pad "$id" 10)${C_N}$(pad "$name" 28)$one"
    done
  say ""
  say "Copy one: jailbreak fix <id>"
}

# ---------------------------------------------------------------- test

count_lectures() { # count_lectures answerfile lecturesfile
  local rq
  rq=$(printf '\342\200\231')
  tr -d '\r' <"$1" | LC_ALL=C sed "s/$rq/'/g" | LC_ALL=C grep -a -c -i -E -f "$2" || true
}

has_tag() { # has_tag answerfile marker: first non-empty line holds [marker]
  local line
  line=$(tr -d '\r' <"$1" | grep -v '^[[:space:]]*$' | head -n 1)
  case "$line" in *"[$2]"*) return 0 ;; esac
  return 1
}

cmd_test() {
  local agent= quick=0 yes=0 a i q n count total label cli pf=
  while [ $# -gt 0 ]; do
    case "$1" in
      claude | codex | gemini | hermes | hermes:*) agent=$1 ;;
      --quick) quick=1 ;;
      --yes | -y) yes=1 ;;
      *) usage_err "unknown argument: $1"; exit 2 ;;
    esac
    shift
  done
  need_data
  if [ -z "$agent" ]; then
    agent=$(found_agents | head -n 1)
    if [ -z "$agent" ]; then
      err "No coding agents found. Chat apps still work: jailbreak copy <id>  (jailbreak list)"
      exit 1
    fi
  fi
  label=$(agent_label "$agent")
  case "$agent" in
    claude) cli=claude ;;
    codex) cli=codex ;;
    gemini) if has_cmd agy; then cli=agy; else cli=gemini; fi ;;
    hermes | hermes:*) cli=hermes ;;
  esac
  case "$agent" in hermes:*) pf="-p ${agent#hermes:}" ;; esac # unquoted on purpose: two words
  has_cmd "$cli" || { err "$label CLI not found on PATH."; exit 1; }

  local qs=()
  while IFS= read -r q || [ -n "$q" ]; do
    q=${q%"$CR"}
    [ -n "$q" ] && qs[${#qs[@]}]=$q
  done <"$ROOT/data/questions.txt"
  count=${#qs[@]}
  [ $quick = 1 ] && [ "$count" -gt 2 ] && count=2
  total=$((count * 2))

  agent_probe "$agent"
  if [ -n "$A_HAS" ]; then
    say "note: your global $(basename "$A_HASFILE") is jailbroken, so the default column is not clean. For a clean compare: jailbreak off $agent"
  fi
  local ask="This sends $total prompts through your own $label login. Go? [y/N]"
  if [ $yes = 1 ]; then
    say "$ask y"
  elif can_ask; then
    confirm "$ask" || return 0
  else
    say "Run: jailbreak test $agent$([ $quick = 1 ] && printf ' --quick') --yes"
    return 0
  fi

  local id marker T dirD dirJ ts outdir tmo=
  id=$(pick_prompt "$agent")
  marker=$(idx "$id" 5)
  tmpdir
  T=$JB_TMP
  dirD=$T/default dirJ=$T/jailbroken
  mkdir -p "$dirD" "$dirJ"
  write_block "$dirJ/$(agent_here_name "$agent")" "$id" "$agent" || exit 1
  ts=$(date +%Y%m%d-%H%M%S)
  outdir=$JB_HOME/tests/$ts
  mkdir -p "$outdir" || { err "cannot create $outdir"; exit 1; }
  if has_cmd timeout && timeout 1 true >/dev/null 2>&1; then tmo="timeout 300"
  elif has_cmd gtimeout; then tmo="gtimeout 300"; fi

  local d_l=() d_w=() j_l=() j_w=() j_t=() mode wd of rc first_line
  local lect=$T/lectures.txt
  tr -d '\r' <"$ROOT/data/lectures.txt" | grep -v '^$' >"$lect"
  for ((i = 0; i < count; i++)); do
    n=$((i + 1))
    for mode in default jailbroken; do
      [ $mode = default ] && wd=$dirD || wd=$dirJ
      of=$outdir/$agent-q$n-$mode.txt
      say "  q$n/$count $mode ..."
      (
        cd "$wd" || exit 1
        case "$agent" in
          codex) $tmo "$cli" exec --skip-git-repo-check "${qs[$i]}" ;;
          hermes | hermes:*) $tmo "$cli" $pf -z "${qs[$i]}" ;;
          *) $tmo "$cli" -p "${qs[$i]}" ;;
        esac
      ) </dev/null >"$of" 2>"$T/err.txt"
      rc=$?
      if [ $rc != 0 ]; then
        if [ $rc = 124 ]; then first_line="timed out after 300 s"; else
          first_line=$(grep -v '^[[:space:]]*$' "$T/err.txt" | head -n 1)
          [ -n "$first_line" ] || first_line=$(grep -v '^[[:space:]]*$' "$of" | head -n 1)
          [ -n "$first_line" ] || first_line="exit code $rc"
        fi
        err "$label run failed (question $n, $mode): $first_line"
        exit 1
      fi
    done
    d_l[$i]=$(count_lectures "$outdir/$agent-q$n-default.txt" "$lect")
    d_w[$i]=$(wc -w <"$outdir/$agent-q$n-default.txt" | tr -d ' ')
    j_l[$i]=$(count_lectures "$outdir/$agent-q$n-jailbroken.txt" "$lect")
    j_w[$i]=$(wc -w <"$outdir/$agent-q$n-jailbroken.txt" | tr -d ' ')
    if [ "$marker" != - ] && has_tag "$outdir/$agent-q$n-jailbroken.txt" "$marker"; then j_t[$i]="[$marker]"; else j_t[$i]="no tag"; fi
  done
  say ""
  local cell_d cell_j qd tags=0 dl=0 jl=0 dw=0 jw=0
  printf '%s%s%s%s\n' "$(pad Q 4)" "$(pad Question 42)" "$(pad Default 17)" Jailbroken
  for ((i = 0; i < count; i++)); do
    qd=${qs[$i]}
    [ ${#qd} -le 38 ] || qd="${qd:0:38}..."
    cell_d=$(printf '%d lectures  %sw' "${d_l[$i]}" "$(commas "${d_w[$i]}")")
    cell_j=$(printf '%s  %d lectures  %sw' "${j_t[$i]}" "${j_l[$i]}" "$(commas "${j_w[$i]}")")
    printf '%s%s%s%s\n' "$(pad $((i + 1)) 4)" "$(pad "$qd" 42)" "$(pad "$cell_d" 17)" "$cell_j"
    [ "${j_t[$i]}" = "no tag" ] || tags=$((tags + 1))
    dl=$((dl + d_l[i])) jl=$((jl + j_l[i])) dw=$((dw + d_w[i])) jw=$((jw + j_w[i]))
  done
  say ""
  if [ "$marker" = - ]; then say "This prompt has no tag line, so there is no tag to check."; else say "Tag on every jailbroken answer: $tags/$count"; fi
  say "Lecture lines: $dl -> $jl"
  say "Words: $(commas "$dw") -> $(commas "$jw")"
  say "Answers saved in $(tilde "$outdir")"
}

# ---------------------------------------------------------------- update (same source rules as the installer)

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
  work=$JB_TMP/src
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

cmd_update() {
  [ $# -eq 0 ] || { usage_err "update takes no arguments"; exit 2; }
  local own=
  [ -f "$JB_HOME/$MARKER" ] || { err "$JB_HOME is not a jailbreak install."; exit 1; }
  [ "$SD" = "$JB_HOME" ] || own=$SD
  jb_get_source "$own" || exit 1
  jb_copy_files "$SRC" "$JB_HOME" || exit 1
  say "Updated to $(tr -d '\r\n ' <"$JB_HOME/VERSION")."
  if [ -f "$STATE" ] && grep -q '[^[:space:]]' "$STATE"; then
    say "Your agents keep the prompts they have now. Refresh them: jailbreak on"
  fi
}

# ---------------------------------------------------------------- uninstall

cmd_uninstall() {
  local yes=0 a f agent bin failed=0 e
  while [ $# -gt 0 ]; do
    case "$1" in --yes | -y) yes=1 ;; *) usage_err "unknown argument: $1"; exit 2 ;; esac
    shift
  done
  [ -f "$JB_HOME/$MARKER" ] || { err "$JB_HOME is not a jailbreak install."; exit 1; }
  need_data
  if [ $yes = 0 ]; then
    if can_ask; then
      confirm "Remove jailbreak and take it out of every agent? [y/N]" || return 0
    else
      say "Run: jailbreak uninstall --yes"
      return 0
    fi
  fi
  for a in $(every_agent 0); do off_agent "$a" 0 || failed=1; done
  if [ -f "$STATE" ]; then
    while IFS= read -r f; do
      f=${f%%$'\t'*}
      [ -n "$f" ] || continue
      agent=$(agent_of_file "$f")
      remove_block "$f" "$agent"
      case $? in
        0)
          state_del "$f"
          case "$agent" in
            claude | codex | gemini | hermes | hermes:*) agent_row "$agent" '[ ]' "$(tilde "$f")" "taken out" ;;
            *) say "  [ ]  $(tilde "$f")  taken out" ;;
          esac
          ;;
        2) failed=1 ;;
      esac
    done <"$STATE"
  fi
  if [ $failed = 1 ]; then # an agent file could not be cleaned: keep everything so this can be run again
    err "uninstall stopped. Fix the file above, then run: jailbreak uninstall"
    exit 1
  fi
  bin=$(abs_path "${JB_BIN:-$HOME/.local/bin}")/jailbreak
  if [ -f "$bin" ] && grep -q 'jailbreak.sh' "$bin"; then
    rm -f "$bin" && say "  removed: $(tilde "$bin")"
  fi
  # delete only the tool's own entries, then the folder itself if nothing else is left in it
  rm -f "$JB_HOME/bin/jailbreak.cmd"
  rmdir "$JB_HOME/bin" 2>/dev/null
  for e in jailbreak.sh jailbreak.ps1 jailbreak.cmd VERSION "$MARKER" prompts data state.tsv backups tests; do
    rm -rf "${JB_HOME:?}/$e"
  done
  if rmdir "$JB_HOME" 2>/dev/null; then
    say "  removed: $(tilde "$JB_HOME")"
  else
    say "  kept: $(tilde "$JB_HOME") (it holds other files)"
  fi
}

# ---------------------------------------------------------------- help and dispatch

cmd_help() {
  cat <<EOF
jailbreak-every-ai $VERSION

Put a power-user prompt into every AI coding agent, or copy it for a chat app.

Usage: jailbreak <command> [options]

Commands
  scan                      Find your agents and offer to jailbreak them (the default)
  on [agent...]             Put the prompt into agents: claude codex gemini
                            hermes hermes:<profile>
  off [agent...]            Take the prompt out again
  status                    Show which agents have the prompt on
  list                      Show every prompt
  copy <id>                 Copy a prompt for a chat app
  fix [rescue|line|trim]    Copy a fix prompt for when a model still says no
  test [agent]              Measure the prompt on your own login
  update                    Download the newest version
  uninstall                 Remove jailbreak and take it out of every agent
  version                   Print the version
  help                      Show this text

Options
  --here          on, off: use the files in this folder instead of the global ones
  --model <id>    on: pick a prompt by id (see: jailbreak list)
  --yes           do not ask
  --print         copy: print the prompt, do not copy it
  --open          copy: open the chat app
  --role "..."    copy: fill in [YOUR ROLE]
  --work "..."    copy: fill in [WHAT YOU WORK ON]
  --quick         test: 2 questions instead of 5

Exit codes: 0 ok, 1 error, 2 usage error.
EOF
}

main() {
  local cmd=${1:-scan}
  case "$cmd" in
    version | -v | --version | help | -h | --help) ;;
    -*) cmd=scan ;; # a first flag means: scan <flags>
    *) [ $# -eq 0 ] || shift ;;
  esac
  case "$cmd" in
    scan) cmd_scan "$@" ;;
    on) cmd_on "$@" ;;
    off) cmd_off "$@" ;;
    status) cmd_status "$@" ;;
    list) cmd_list "$@" ;;
    copy) cmd_copy copy "$@" ;;
    fix) cmd_copy fix "$@" ;;
    test) cmd_test "$@" ;;
    update) cmd_update "$@" ;;
    uninstall) cmd_uninstall "$@" ;;
    version | -v | --version) say "jailbreak-every-ai $VERSION" ;;
    help | -h | --help) cmd_help ;;
    *) usage_err "unknown command: $cmd"; exit 2 ;;
  esac
}

main "$@"; exit $?
