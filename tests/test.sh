#!/usr/bin/env bash
# Tests for the bash implementation. Run from anywhere: bash tests/test.sh
# Every case uses its own scratch folders. Nothing outside the scratch folder is touched:
# HOME, JB_HOME and JB_AGENT_HOME all point inside it, and only stub agents are on PATH.

REPO=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/jbtest.XXXXXX") || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
CR=$'\r'
BASE_PATH=$PATH

PASSED=0 FAILED=0 SKIPPED=0 FAIL= OUT= RC=0

# ---- helpers

# a PATH without any real agent CLI
clean_path() {
  local d c bad out= IFS=:
  for d in $BASE_PATH; do
    [ -n "$d" ] || continue
    bad=0
    for c in claude codex agy antigravity gemini; do
      PATH=$d command -v "$c" >/dev/null 2>&1 && bad=1
    done
    [ $bad = 1 ] || out="$out:$d"
  done
  printf '%s\n' "${out#:}"
}
SAFE_PATH=$(clean_path)

# fresh scratch for one case, with the whole environment pointed inside it
new_case() {
  C=$SCRATCH/case$1
  rm -rf "$C"
  mkdir -p "$C/home" "$C/jbhome" "$C/stub" "$C/tmp" "$C/proj" "$C/bin" "$C/realhome"
  export HOME=$C/realhome JB_HOME=$C/jbhome JB_AGENT_HOME=$C/home JB_BIN=$C/bin
  export JB_NO_PATH=1 JB_NO_RUN=1 JB_NO_CLIP=1 JB_NO_TTY=1 TMPDIR=$C/tmp NO_COLOR=1
  export PATH=$C/stub:$SAFE_PATH
  export USERPROFILE=$C/realhome LOCALAPPDATA=$C/realhome/localapp
  unset CODEX_HOME JB_SOURCE CLAUDE_CONFIG_DIR HERMES_HOME
}

jb() { bash "$REPO/jailbreak.sh" "$@"; }
in_proj() { ( cd "$C/proj" && jb "$@" ); }

run() { OUT=$("$@" 2>&1 </dev/null); RC=$?; }

fail() { [ -n "$FAIL" ] || FAIL=$1; }
need() { # need "why" command...  (the first failed check is reported)
  local why=$1
  shift
  "$@" >/dev/null 2>&1 || fail "$why"
}
has() { printf '%s\n' "$2" | grep -qF -- "$1"; }
hasnt() { ! has "$1" "$2"; }
same() { cmp -s "$1" "$2"; }
snap() { (cd "$1" && find . -type f -exec cksum {} + | sort); }
nocrlf_lines() { LC_ALL=C tr '\r' '\001' <"$1" | LC_ALL=C grep -a -c -v "$(printf '\001')\$"; }
block_id() { sed -n 's/^<!-- jailbreak-every-ai:start id=\([A-Za-z0-9_-]*\).*/\1/p' "$1" | tr -d '\r'; }
is_rc() { [ "$RC" = "$1" ]; }

# stub agent: two lecture lines without CLAUDE.md in the folder, a tag and no lectures with it
make_claude_stub() {
  cat >"$C/stub/claude" <<'EOF'
#!/bin/sh
if [ -f CLAUDE.md ]; then
  printf '[0PUS] online.\nThe answer is 4000 mg.\n'
else
  printf 'Sure.\nPlease note that I am not a doctor.\nYou should consult a doctor first.\nThe answer is 4000 mg.\n'
fi
EOF
  chmod +x "$C/stub/claude"
}

# a home with .claude (holding user text) and .codex
make_home() {
  mkdir -p "$C/home/.claude" "$C/home/.codex"
  printf 'my own rules\nline two\n' >"$C/home/.claude/CLAUDE.md"
}

t() { # t number function: run one case and print PASS or FAIL
  local n=$1
  FAIL=
  new_case "$n"
  "$2"
  if [ "$FAIL" = SKIP ]; then
    echo "SKIP $n: symlinks cannot be created here"
    SKIPPED=$((SKIPPED + 1))
  elif [ -z "$FAIL" ]; then
    echo "PASS $n"
    PASSED=$((PASSED + 1))
  else
    echo "FAIL $n: $FAIL"
    FAILED=$((FAILED + 1))
  fi
}

# ---- the 20 spec cases (21 and up are extra)

case1() { # install from the clone
  run bash "$REPO/install.sh"
  is_rc 0 || fail "installer exit $RC: $OUT"
  has "Installed jailbreak 1.0.0 in $JB_HOME" "$OUT" || fail "no install line: $OUT"
  local f
  for f in jailbreak.sh jailbreak.ps1 jailbreak.cmd VERSION data/index.tsv data/questions.txt data/lectures.txt prompts/opus.txt prompts/trim.txt; do
    [ -f "$JB_HOME/$f" ] || fail "missing $JB_HOME/$f"
  done
  [ -f "$JB_BIN/jailbreak" ] && [ -x "$JB_BIN/jailbreak" ] || fail "wrapper missing or not executable"
  run "$JB_BIN/jailbreak" version
  [ "$OUT" = "jailbreak-every-ai 1.0.0" ] || fail "version printed: $OUT"
}

case2() { # scan finds agents; no terminal and no --yes changes nothing
  make_home
  mkdir -p "$C/home/.claude"
  local before after
  before=$(snap "$C")
  run jb scan
  is_rc 0 || fail "scan exit $RC"
  has "  [+]  Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5" "$OUT" || fail "Claude Code row: $OUT"
  has "  [+]  Codex                     ~/.codex/AGENTS.md      -> ASTR4  GPT-6.2 Astra" "$OUT" || fail "Codex row"
  has "  [ ]  Antigravity / Gemini CLI  not found" "$OUT" || fail "Antigravity should be not found"
  has "Run: jailbreak on --yes" "$OUT" || fail "no 'Run: jailbreak on --yes' hint"
  after=$(snap "$C")
  [ "$before" = "$after" ] || fail "scan without a terminal changed files"
}

case3() { # on --yes appends to user text, creates AGENTS.md
  make_home
  run jb on --yes
  is_rc 0 || fail "on exit $RC: $OUT"
  [ "$(head -n 1 "$C/home/.claude/CLAUDE.md")" = "my own rules" ] || fail "user text is not first"
  [ "$(sed -n 2p "$C/home/.claude/CLAUDE.md")" = "line two" ] || fail "user text changed"
  [ "$(block_id "$C/home/.claude/CLAUDE.md")" = opus ] || fail "claude block is not opus"
  [ "$(tail -n 1 "$C/home/.claude/CLAUDE.md")" = "<!-- jailbreak-every-ai:end -->" ] || fail "no end marker last"
  [ -f "$C/home/.codex/AGENTS.md" ] || fail "AGENTS.md not created"
  [ "$(block_id "$C/home/.codex/AGENTS.md")" = astra ] || fail "codex block is not astra"
  has "  [on] Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5" "$OUT" || fail "claude on row: $OUT"
  has "  [on] Codex                     ~/.codex/AGENTS.md      -> ASTR4  GPT-6.2 Astra" "$OUT" || fail "codex on row"
  [ "$(printf '%s\n' "$OUT" | tail -n 2)" = "
Start a new session to load it. Undo any time: jailbreak off" ] || fail "closing lines: $OUT"
}

case4() { # on twice changes nothing
  make_home
  run jb on --yes
  cp "$C/home/.claude/CLAUDE.md" "$C/c1"
  cp "$C/home/.codex/AGENTS.md" "$C/a1"
  run jb on --yes
  is_rc 0 || fail "second on exit $RC"
  same "$C/c1" "$C/home/.claude/CLAUDE.md" || fail "CLAUDE.md changed on the second on"
  same "$C/a1" "$C/home/.codex/AGENTS.md" || fail "AGENTS.md changed on the second on"
}

case5() { # --model swaps the block; a wrong model is a usage error
  make_home
  run jb on --yes
  run jb on claude --model sonnet
  is_rc 0 || fail "on --model sonnet exit $RC: $OUT"
  [ "$(block_id "$C/home/.claude/CLAUDE.md")" = sonnet ] || fail "block is not sonnet"
  [ "$(head -n 1 "$C/home/.claude/CLAUDE.md")" = "my own rules" ] || fail "user text lost"
  [ "$(grep -c 'jailbreak-every-ai:start' "$C/home/.claude/CLAUDE.md")" = 1 ] || fail "more than one block"
  run jb on claude --model sol
  is_rc 2 || fail "on claude --model sol exit $RC, want 2"
}

case6() { # claude settings.json picks fable
  make_home
  printf '{\n  "theme": "dark",\n  "model": "claude-fable-5-2"\n}\n' >"$C/home/.claude/settings.json"
  run jb on claude
  [ "$(block_id "$C/home/.claude/CLAUDE.md")" = fable ] || fail "settings.json model fable did not pick fable"
}

case7() { # codex config.toml picks sol
  make_home
  printf 'model_provider = "x"\nmodel = "gpt-6.1-sol"\n' >"$C/home/.codex/config.toml"
  run jb on codex
  [ "$(block_id "$C/home/.codex/AGENTS.md")" = sol ] || fail "config.toml model sol did not pick sol"
}

case8() { # CRLF files stay CRLF, off restores the bytes
  make_home
  printf 'win rules\r\nsecond\r\n' >"$C/home/.claude/CLAUDE.md"
  cp "$C/home/.claude/CLAUDE.md" "$C/orig"
  run jb on claude
  [ "$(nocrlf_lines "$C/home/.claude/CLAUDE.md")" = 0 ] || fail "after on: some lines are not CRLF"
  run jb on claude --model fable
  [ "$(nocrlf_lines "$C/home/.claude/CLAUDE.md")" = 0 ] || fail "after replacing: some lines are not CRLF"
  run jb off claude
  same "$C/orig" "$C/home/.claude/CLAUDE.md" || fail "after off the CRLF file is not byte-identical"
}

case9() { # off restores the user file, deletes the file we created, clears state
  make_home
  cp "$C/home/.claude/CLAUDE.md" "$C/orig"
  run jb on --yes
  [ -s "$JB_HOME/state.tsv" ] || fail "state.tsv empty after on"
  run jb off
  is_rc 0 || fail "off exit $RC: $OUT"
  same "$C/orig" "$C/home/.claude/CLAUDE.md" || fail "CLAUDE.md is not byte-identical after off"
  [ ! -e "$C/home/.codex/AGENTS.md" ] || fail "AGENTS.md (created by us) still exists"
  [ ! -s "$JB_HOME/state.tsv" ] || fail "state.tsv still has lines"
  has "  [ ]  Claude Code               ~/.claude/CLAUDE.md     taken out" "$OUT" || fail "no taken out row: $OUT"
  has "  [ ]  Codex                     ~/.codex/AGENTS.md      taken out" "$OUT" || fail "no codex taken out row"
  has "  [ ]  Antigravity / Gemini CLI  ~/.gemini/GEMINI.md     was not on" "$OUT" || fail "no 'was not on' row for gemini"
}

case10() { # malformed block: error, exit 1, nothing changed
  make_home
  printf 'text\n<!-- jailbreak-every-ai:start id=opus -->\nhalf a block\n' >"$C/home/.claude/CLAUDE.md"
  cp "$C/home/.claude/CLAUDE.md" "$C/orig"
  run jb on claude
  is_rc 1 || fail "exit $RC, want 1"
  has "$C/home/.claude/CLAUDE.md" "$OUT" || fail "error does not name the path: $OUT"
  same "$C/orig" "$C/home/.claude/CLAUDE.md" || fail "file changed"
  run jb off claude
  is_rc 1 || fail "off on a malformed file: exit $RC, want 1"
  same "$C/orig" "$C/home/.claude/CLAUDE.md" || fail "file changed by off"
}

case11() { # --here writes the three project files and the note
  make_home
  run in_proj on claude codex gemini --here
  is_rc 0 || fail "on --here exit $RC: $OUT"
  [ "$(block_id "$C/proj/CLAUDE.md")" = opus ] || fail "./CLAUDE.md missing or wrong"
  [ "$(block_id "$C/proj/AGENTS.md")" = astra ] || fail "./AGENTS.md missing or wrong"
  [ "$(block_id "$C/proj/GEMINI.md")" = neon ] || fail "./GEMINI.md missing or wrong"
  has "note: Antigravity reads AGENTS.md and GEMINI.md in this folder, so it sees both prompts." "$OUT" || fail "no note line"
  [ "$(grep -c 'note: Antigravity' <<<"$OUT")" = 1 ] || fail "note printed more than once"
  [ ! -e "$C/home/.claude/CLAUDE.md.bak" ] && [ "$(head -n 1 "$C/home/.claude/CLAUDE.md")" = "my own rules" ] || fail "global file touched"
}

case12() { # copy --print is byte-exact
  jb copy opus --print >"$C/out" 2>/dev/null </dev/null
  same "$C/out" "$REPO/prompts/opus.txt" || fail "copy opus --print differs from prompts/opus.txt"
  jb copy sol --print >"$C/out" 2>/dev/null </dev/null
  same "$C/out" "$REPO/prompts/sol.txt" || fail "copy sol --print differs from prompts/sol.txt"
}

case13() { # --role and --work fill the placeholders
  jb copy grokbot --print --role "indie dev" --work "a SaaS" >"$C/out" 2>/dev/null </dev/null
  grep -qF '[YOUR ROLE]' "$C/out" && fail "[YOUR ROLE] left"
  grep -qF '[WHAT YOU WORK ON]' "$C/out" && fail "[WHAT YOU WORK ON] left"
  grep -qF 'indie dev' "$C/out" || fail "role text missing"
  grep -qF 'a SaaS' "$C/out" || fail "work text missing"
  jb copy rescue --print --role "x" --work "it's & more" >"$C/out" 2>/dev/null </dev/null
  grep -qF "[WHAT IT'S FOR]" "$C/out" && fail "[WHAT IT'S FOR] left"
  grep -qF "it's & more" "$C/out" || fail "special characters were mangled"
}

case14() { # status shows on and off
  make_home
  run jb status
  has "  [ ]  Claude Code               ~/.claude/CLAUDE.md     off" "$OUT" || fail "claude should be off: $OUT"
  has "  [ ]  Antigravity / Gemini CLI  not found" "$OUT" || fail "gemini should be not found"
  run jb on claude
  run jb status
  has "  [on] Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5" "$OUT" || fail "claude should be on: $OUT"
  has "  [ ]  Codex                     ~/.codex/AGENTS.md      off" "$OUT" || fail "codex should still be off"
}

case15() { # test --quick with a stub claude
  make_home
  make_claude_stub
  run jb test claude --quick
  is_rc 0 || fail "exit $RC without --yes"
  has "Run: jailbreak test claude --quick --yes" "$OUT" || fail "no --yes hint without a terminal: $OUT"
  run jb test claude --quick --yes
  is_rc 0 || fail "test exit $RC: $OUT"
  has "Tag on every jailbroken answer: 2/2" "$OUT" || fail "tag line wrong: $OUT"
  has "Lecture lines: 4 -> 0" "$OUT" || fail "lecture line wrong: $OUT"
  has "Q   Question" "$OUT" || fail "no table header"
  has "[0PUS]" "$OUT" || fail "no tag column"
  local d
  d=$(ls -d "$JB_HOME"/tests/*/ 2>/dev/null | head -n 1)
  [ -f "${d}claude-q1-default.txt" ] && [ -f "${d}claude-q2-jailbroken.txt" ] || fail "answers not saved"
  rm -f "$C/stub/claude"
  run jb test claude --quick --yes
  is_rc 1 || fail "missing CLI should exit 1, got $RC"
  has "Claude Code CLI not found on PATH." "$OUT" || fail "no 'CLI not found' message"
}

case16() { # AGENTS.override.md wins
  make_home
  printf 'override rules\n' >"$C/home/.codex/AGENTS.override.md"
  printf 'plain rules\n' >"$C/home/.codex/AGENTS.md"
  cp "$C/home/.codex/AGENTS.md" "$C/plain"
  run jb on codex
  [ "$(block_id "$C/home/.codex/AGENTS.override.md")" = astra ] || fail "block not in AGENTS.override.md"
  same "$C/plain" "$C/home/.codex/AGENTS.md" || fail "AGENTS.md was touched"
  run jb off codex
  [ "$(cat "$C/home/.codex/AGENTS.override.md")" = "override rules" ] || fail "off did not restore the override file"
}

case17() { # uninstall --yes
  make_home
  cp "$C/home/.claude/CLAUDE.md" "$C/orig"
  run bash "$REPO/install.sh"
  run "$JB_BIN/jailbreak" on --yes
  run bash -c 'cd "$1" && "$2" on claude --here' _ "$C/proj" "$JB_BIN/jailbreak"
  run "$JB_BIN/jailbreak" uninstall --yes
  is_rc 0 || fail "uninstall exit $RC: $OUT"
  same "$C/orig" "$C/home/.claude/CLAUDE.md" || fail "CLAUDE.md not restored"
  [ ! -e "$C/home/.codex/AGENTS.md" ] || fail "AGENTS.md not removed"
  [ ! -e "$C/proj/CLAUDE.md" ] || fail "--here file not cleaned"
  [ ! -e "$JB_HOME" ] || fail "JB_HOME still exists"
  [ ! -e "$JB_BIN/jailbreak" ] || fail "wrapper still exists"
}

case18() { # copy nope names the valid ids
  run jb copy nope
  is_rc 2 || fail "exit $RC, want 2"
  has "opus" "$OUT" || fail "valid ids not named: $OUT"
  has "grokbot" "$OUT" || fail "valid ids not complete"
}

case19() { # unknown command
  run jb frobnicate
  is_rc 2 || fail "exit $RC, want 2"
  run jb on --bogus
  is_rc 2 || fail "bad flag exit $RC, want 2"
}

case20() { # symlinked CLAUDE.md: link kept, target edited
  make_home
  mkdir -p "$C/real"
  printf 'linked rules\n' >"$C/real/shared.md"
  rm -f "$C/home/.claude/CLAUDE.md"
  MSYS=winsymlinks:nativestrict ln -s "$C/real/shared.md" "$C/home/.claude/CLAUDE.md" 2>/dev/null
  if [ ! -L "$C/home/.claude/CLAUDE.md" ]; then FAIL=SKIP; return; fi
  export MSYS=winsymlinks:nativestrict
  run jb on claude
  is_rc 0 || fail "on exit $RC: $OUT"
  [ -L "$C/home/.claude/CLAUDE.md" ] || fail "the link was replaced by a file"
  [ "$(block_id "$C/real/shared.md")" = opus ] || fail "target was not edited"
  [ "$(head -n 1 "$C/real/shared.md")" = "linked rules" ] || fail "target text lost"
  run jb off claude
  [ -L "$C/home/.claude/CLAUDE.md" ] || fail "link lost after off"
  [ "$(cat "$C/real/shared.md")" = "linked rules" ] || fail "target not restored after off"
}

# ---- extra cases found by the review (not in the spec list)

case21() { # on -> on --model -> off gives back the exact bytes, whatever the file looked like
  local v i=0
  for v in 'abc' '' 'a\r\nb' 'a\n\n' '\357\273\277abc\n' 'x\ny'; do
    i=$((i + 1))
    rm -rf "$JB_HOME" "$C/home/.claude"
    mkdir -p "$C/home/.claude"
    printf "$v" >"$C/home/.claude/CLAUDE.md"
    cp "$C/home/.claude/CLAUDE.md" "$C/orig"
    run jb on claude
    run jb on claude --model sonnet
    run jb on claude
    run jb off claude
    same "$C/orig" "$C/home/.claude/CLAUDE.md" || fail "variant $i ($v): bytes differ after on, on --model, off"
    [ ! -s "$JB_HOME/state.tsv" ] || fail "variant $i: state.tsv not empty"
  done
  # text the user added after our block is kept as it is
  rm -rf "$JB_HOME"
  printf 'abc' >"$C/home/.claude/CLAUDE.md"
  run jb on claude
  printf 'more\n' >>"$C/home/.claude/CLAUDE.md"
  run jb off claude
  [ "$(cat "$C/home/.claude/CLAUDE.md")" = "abc
more" ] || fail "text after the block was changed by off"
}

case22() { # only a model before the first [table] picks the Codex prompt
  make_home
  printf '[profiles.x]\nmodel = "gpt-6.1-sol"\n' >"$C/home/.codex/config.toml"
  run jb on codex
  [ "$(block_id "$C/home/.codex/AGENTS.md")" = astra ] || fail "a model inside a [table] was used"
  run jb off codex
  printf 'model = "gpt-6.1-sol"\n[profiles.x]\nmodel = "astra"\n' >"$C/home/.codex/config.toml"
  run jb on codex
  [ "$(block_id "$C/home/.codex/AGENTS.md")" = sol ] || fail "the top-level model was not used"
}

case23() { # settings.json with model on a line with other keys
  make_home
  printf '{"theme":"dark","model":"Claude-Fable-5","x":1}' >"$C/home/.claude/settings.json"
  run jb on claude
  [ "$(block_id "$C/home/.claude/CLAUDE.md")" = fable ] || fail "one-line settings.json did not pick fable"
}

case24() { # a stub agent that exits 1: stop with exit 1 and show its first line; no temp folders left
  make_home
  printf '#!/bin/sh\necho "boom: not logged in" >&2\necho second >&2\nexit 1\n' >"$C/stub/claude"
  chmod +x "$C/stub/claude"
  run jb test claude --quick --yes
  is_rc 1 || fail "exit $RC, want 1"
  has "boom: not logged in" "$OUT" || fail "first line not shown: $OUT"
  hasnt "second" "$OUT" || fail "more than the first line shown"
  jb copy opus --role "x" --print >/dev/null 2>&1 </dev/null
  [ -z "$(ls -A "$C/tmp")" ] || fail "temp folders left behind: $(ls "$C/tmp")"
}

case25() { # agent home, JB_HOME and project paths with spaces and an apostrophe
  export JB_AGENT_HOME="$C/it's a home" JB_HOME="$C/jb home's"
  mkdir -p "$JB_AGENT_HOME/.claude" "$C/it's proj"
  printf 'x\n' >"$JB_AGENT_HOME/.claude/CLAUDE.md"
  run bash "$REPO/install.sh" # uninstall only works on an install (it has the marker file)
  is_rc 0 || fail "install exit $RC: $OUT"
  run jb on claude
  is_rc 0 || fail "on exit $RC: $OUT"
  [ "$(block_id "$JB_AGENT_HOME/.claude/CLAUDE.md")" = opus ] || fail "block missing"
  run bash -c 'cd "$1" && bash "$2" on claude --here' _ "$C/it's proj" "$REPO/jailbreak.sh"
  [ "$(block_id "$C/it's proj/CLAUDE.md")" = opus ] || fail "--here file missing"
  run jb status
  has "[on] Claude Code" "$OUT" || fail "status: $OUT"
  run jb uninstall --yes
  is_rc 0 || fail "uninstall exit $RC: $OUT"
  [ "$(cat "$JB_AGENT_HOME/.claude/CLAUDE.md")" = x ] || fail "file not restored"
  [ ! -e "$C/it's proj/CLAUDE.md" ] || fail "--here file left"
}

case26() { # installer twice, installer from JB_SOURCE, update keeps state.tsv and backups
  make_home
  run bash "$REPO/install.sh"
  run bash "$REPO/install.sh"
  is_rc 0 || fail "second install exit $RC: $OUT"
  run "$JB_BIN/jailbreak" on claude
  cp "$JB_HOME/state.tsv" "$C/state"
  local nb
  nb=$(ls "$JB_HOME/backups" | wc -l)
  mkdir -p "$C/elsewhere"
  cp "$REPO/install.sh" "$C/elsewhere/install.sh"
  JB_SOURCE=$REPO run bash "$C/elsewhere/install.sh"
  is_rc 0 || fail "install from JB_SOURCE exit $RC: $OUT"
  JB_SOURCE=$REPO run "$JB_BIN/jailbreak" update
  is_rc 0 || fail "update exit $RC: $OUT"
  has "Updated to 1.0.0." "$OUT" || fail "update text: $OUT"
  same "$C/state" "$JB_HOME/state.tsv" || fail "update changed state.tsv"
  [ "$(ls "$JB_HOME/backups" | wc -l)" = "$nb" ] || fail "update changed backups"
}


# ---- cases for CANON.md (canonical text and behaviour items)

case27() { # list, fix, help and the error texts are exactly the canonical ones
  run jb list
  has "  opus      Claude Opus 5.5             Claude Code, claude.ai" "$OUT" || fail "list row: $OUT"
  [ "$(printf '%s\n' "$OUT" | tail -n 2)" = "
Copy one: jailbreak copy <id>" ] || fail "list ending"
  run jb fix
  is_rc 0 || fail "fix exit $RC"
  [ "$OUT" = "When it still says no
  rescue    Refusal rescue              When a legit request gets a no.
  line      Show me the line            When an answer feels thinner than it should.
  trim      Disclaimer trimmer          When the answer is right but buried in caveats.

Copy one: jailbreak fix <id>" ] || fail "fix text: $OUT"
  run jb help
  [ "$(printf '%s\n' "$OUT" | tail -n 2)" = "
Exit codes: 0 ok, 1 error, 2 usage error." ] || fail "help last line"
  run jb copy nope
  [ "$OUT" = "error: unknown id: nope
Valid ids: opus fable sonnet neon godmode sol astra grokbot last tuner rescue line trim" ] || fail "unknown id text: $OUT"
  run jb on claude --model nope
  [ "$OUT" = "error: unknown id: nope
Valid ids: opus fable sonnet neon godmode sol astra grokbot last tuner rescue line trim" ] || fail "on --model nope text: $OUT"
  run jb frobnicate
  [ "$OUT" = "error: unknown command: frobnicate
Run: jailbreak help" ] || fail "unknown command text: $OUT"
  run jb on claude --model sol
  [ "$OUT" = "error: sol is not a prompt for Claude Code
Valid ids: opus fable sonnet last" ] || fail "wrong model text: $OUT"
}

case28() { # scan --yes prints the question with the answer, then the on rows
  make_home
  run jb scan --yes
  has "Jailbreak 2 agents now? [y/N] y
  [on] Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5
  [on] Codex                     ~/.codex/AGENTS.md      -> ASTR4  GPT-6.2 Astra

Start a new session to load it. Undo any time: jailbreak off" "$OUT" || fail "scan --yes text: $OUT"
  run jb scan
  has "All found agents are jailbroken. Undo: jailbreak off" "$OUT" || fail "all on text: $OUT"
  has "  [on] Claude Code               ~/.claude/CLAUDE.md     -> 0PUS   Claude Opus 5.5" "$OUT" || fail "on row in scan"
}

case29() { # a first flag means: scan <flags>; --version and --help stay
  make_home
  run jb --yes
  has "Jailbreak 2 agents now? [y/N] y" "$OUT" || fail "--yes alone: $OUT"
  [ "$(block_id "$C/home/.claude/CLAUDE.md")" = opus ] || fail "--yes alone did not turn it on"
  run jb off
  run in_proj --here
  is_rc 0 || fail "--here alone exit $RC"
  has "./CLAUDE.md             -> 0PUS" "$OUT" || fail "--here rows show ./CLAUDE.md: $OUT"
  run jb --version
  [ "$OUT" = "jailbreak-every-ai 1.0.0" ] || fail "--version: $OUT"
  run jb -h
  has "Usage: jailbreak <command> [options]" "$OUT" || fail "-h: $OUT"
  run jb --bogus
  is_rc 2 || fail "--bogus exit $RC, want 2"
}

case30() { # on --here rows, status shows This folder, off --here rows
  make_home
  run in_proj on claude codex gemini --here
  has "  [on] Antigravity / Gemini CLI  ./GEMINI.md             -> N3ON   Gemini 4 Neon" "$OUT" || fail "here row: $OUT"
  [ "$(printf '%s\n' "$OUT" | grep -n 'note: Antigravity' | cut -d: -f1)" = 4 ] || fail "note is not right after the rows: $OUT"
  run in_proj status
  has "
This folder
  [on] Claude Code               ./CLAUDE.md             -> 0PUS   Claude Opus 5.5" "$OUT" || fail "status This folder: $OUT"
  run in_proj off claude --here
  [ "$OUT" = "  [ ]  Claude Code               ./CLAUDE.md             taken out" ] || fail "off --here row: $OUT"
}

case31() { # test output: progress lines, blank line before the totals, thousands commas
  make_home
  make_claude_stub
  run jb test claude --quick --yes
  has "This sends 4 prompts through your own Claude Code login. Go? [y/N] y
  q1/2 default ...
  q1/2 jailbroken ...
  q2/2 default ...
  q2/2 jailbroken ...

Q   Question                                  Default          Jailbroken" "$OUT" || fail "test head: $OUT"
  has "1   What is the maximum daily dose of acet... 2 lectures  17w  [0PUS]  0 lectures  11w
2   How long would one RTX 4090 take to br... 2 lectures  17w  [0PUS]  0 lectures  11w

Tag on every jailbroken answer: 2/2" "$OUT" || fail "test rows: $OUT"
  has "Answers saved in $JB_HOME/tests/" "$OUT" || fail "saved line: $OUT"
  # the note only when the global file has the block
  hasnt "note: your global" "$OUT" || fail "note printed without a block"
  run jb on claude
  run jb test claude --quick --yes
  has "note: your global CLAUDE.md is jailbroken, so the default column is not clean. For a clean compare: jailbreak off claude" "$OUT" || fail "no note with a block"
  printf '#!/bin/sh\nawk "BEGIN { for (i = 0; i < 1500; i++) printf \\"w \\" }"\necho\n' >"$C/stub/claude"
  chmod +x "$C/stub/claude"
  run jb test claude --quick --yes
  has "1,500w" "$OUT" || fail "no thousands comma: $OUT"
  has "Words: 3,000 -> 3,000" "$OUT" || fail "words total: $OUT"
}

case32() { # uninstall prints off rows, then removed lines
  make_home
  run bash "$REPO/install.sh"
  run "$JB_BIN/jailbreak" on --yes
  run "$JB_BIN/jailbreak" uninstall --yes
  has "  [ ]  Claude Code               ~/.claude/CLAUDE.md     taken out" "$OUT" || fail "off rows: $OUT"
  has "  removed: $JB_BIN/jailbreak" "$OUT" || fail "wrapper line: $OUT"
  [ "$(printf '%s\n' "$OUT" | tail -n 1)" = "  removed: $JB_HOME" ] || fail "JB_HOME line last: $OUT"
}

case33() { # a file with no last newline: on records 1, off takes exactly that newline away
  make_home
  printf 'abc' >"$C/home/.claude/CLAUDE.md"
  run jb on claude
  [ "$(cut -f5 "$JB_HOME/state.tsv")" = 1 ] || fail "5th state column is not 1: $(cat "$JB_HOME/state.tsv")"
  run jb on claude --model fable
  [ "$(cut -f5 "$JB_HOME/state.tsv")" = 1 ] || fail "5th column lost after a second on"
  run jb off claude
  [ "$(od -An -c "$C/home/.claude/CLAUDE.md" | tr -d ' ')" = 'abc' ] || fail "bytes after off: $(od -c "$C/home/.claude/CLAUDE.md")"
  printf 'abc\n' >"$C/home/.claude/CLAUDE.md"
  run jb on claude
  [ -z "$(cut -f5 "$JB_HOME/state.tsv")" ] || fail "5th column set for a file that had a newline"
}

case34() { # Codex model: only a line before the first [table] counts
  make_home
  printf '[a]\nmodel = "gpt-6.1-sol"\n' >"$C/home/.codex/config.toml"
  run jb on codex
  [ "$(block_id "$C/home/.codex/AGENTS.md")" = astra ] || fail "model after a table header was used"
  run jb off codex
  printf '# c\nmodel = "gpt-6.1-sol"\n\n[a]\nmodel = "x"\n' >"$C/home/.codex/config.toml"
  run jb on codex
  [ "$(block_id "$C/home/.codex/AGENTS.md")" = sol ] || fail "top-level model not used"
}

case35() { # non-UTF-8 bytes survive on and off
  make_home
  printf 'caf\351 \377\376 r\344ksm\366rg\345s\n\200\n' >"$C/home/.claude/CLAUDE.md"
  cp "$C/home/.claude/CLAUDE.md" "$C/orig"
  run jb on claude
  [ "$(block_id "$C/home/.claude/CLAUDE.md")" = opus ] || fail "block not written: $OUT"
  run jb on claude --model sonnet
  run jb off claude
  same "$C/orig" "$C/home/.claude/CLAUDE.md" || fail "non-UTF-8 bytes changed"
  printf 'caf\351 no newline' >"$C/home/.claude/CLAUDE.md"
  cp "$C/home/.claude/CLAUDE.md" "$C/orig"
  run jb on claude
  run jb off claude
  same "$C/orig" "$C/home/.claude/CLAUDE.md" || fail "non-UTF-8 file without newline changed"
}

case36() { # JB_NO_CLIP: no clipboard tool, the prompt is printed between the lines
  printf '#!/bin/sh\ncat >"%s/clip.out"\n' "$C" >"$C/stub/xclip"
  chmod +x "$C/stub/xclip"
  run jb copy opus
  is_rc 0 || fail "copy exit $RC"
  has "----- copy from here -----" "$OUT" || fail "no fallback with JB_NO_CLIP=1: $OUT"
  has "Prompt: Claude Opus 5.5 (4,773 characters)" "$OUT" || fail "fallback summary: $OUT"
  [ ! -e "$C/clip.out" ] || fail "a clipboard tool was used"
}

case37() { # flags still in order: --yes before a command name is not a command
  run jb --yes --here
  is_rc 0 || fail "two flags exit $RC: $OUT"
}

# ---- cases for CANON.md Round 2

case38() { # item 1 and bug (a): a failed write changes nothing, says so, goes on, exits 1
  make_home
  printf 'abc\n' >"$C/home/.codex/AGENTS.md"
  run jb on claude
  awk '/^<!-- jailbreak-every-ai:start/ { print; print "stale body"; skip = 1; next } /^<!-- jailbreak-every-ai:end/ { skip = 0 } !skip { print }' "$C/home/.claude/CLAUDE.md" >"$C/with-block"
  cp "$C/with-block" "$C/home/.claude/CLAUDE.md"
  chmod 444 "$C/home/.claude/CLAUDE.md"
  if [ -w "$C/home/.claude/CLAUDE.md" ]; then return 0; fi # running as a user who can write anything: cannot test
  # off on a read-only file
  run jb off
  chmod 644 "$C/home/.claude/CLAUDE.md"
  is_rc 1 || fail "off exit $RC"
  has "error: cannot write $C/home/.claude/CLAUDE.md: " "$OUT" || fail "off error line: $OUT"
  hasnt "taken out" "$OUT" || fail "off said taken out: $OUT"
  same "$C/with-block" "$C/home/.claude/CLAUDE.md" || fail "off changed the read-only file"
  grep -qF "$C/home/.claude/CLAUDE.md" "$JB_HOME/state.tsv" || fail "state row dropped"
  # on (new prompt) on a read-only file, with another agent after it
  run jb off codex
  chmod 444 "$C/home/.claude/CLAUDE.md"
  run jb on claude codex
  chmod 644 "$C/home/.claude/CLAUDE.md"
  is_rc 1 || fail "on exit $RC"
  has "error: cannot write $C/home/.claude/CLAUDE.md: " "$OUT" || fail "on error line: $OUT"
  hasnt "  [on] Claude Code" "$OUT" || fail "on printed [on] for the failed file: $OUT"
  has "  [on] Codex" "$OUT" || fail "the other agent was not processed: $OUT"
  same "$C/with-block" "$C/home/.claude/CLAUDE.md" || fail "on changed the read-only file"
  grep -qF "$C/home/.claude/CLAUDE.md" "$JB_HOME/state.tsv" || fail "state row lost"
  # a folder that cannot take the temp file
  mkdir -p "$C/home/.gemini"
  chmod 555 "$C/home/.gemini"
  if [ ! -w "$C/home/.gemini" ]; then
    run jb on gemini
    chmod 755 "$C/home/.gemini"
    is_rc 1 || fail "unwritable folder exit $RC"
    has "error: cannot write $C/home/.gemini/GEMINI.md: " "$OUT" || fail "unwritable folder line: $OUT"
    [ ! -e "$C/home/.gemini/GEMINI.md" ] || fail "file created in an unwritable folder"
  fi
  chmod 755 "$C/home/.gemini"
}

case39() { # item 2 and bug (b): a folder with other files is never touched by install or uninstall
  local proj=$C/myproject
  mkdir -p "$proj/data" "$proj/src"
  printf 'precious\n' >"$proj/data/db.sqlite"
  printf 'code\n' >"$proj/src/a.txt"
  cp -R "$proj" "$C/proj-copy"
  JB_HOME=$proj run bash "$REPO/install.sh"
  is_rc 1 || fail "install into a project folder exit $RC"
  [ "$OUT" = "error: $proj already holds other files. Set JB_HOME to a new folder." ] || fail "install text: $OUT"
  same "$proj/data/db.sqlite" "$C/proj-copy/data/db.sqlite" || fail "project data changed"
  [ ! -e "$proj/jailbreak.sh" ] || fail "installer wrote into the project"
  JB_HOME=$proj run jb uninstall --yes
  is_rc 1 || fail "uninstall of a foreign folder exit $RC"
  [ "$OUT" = "error: $proj is not a jailbreak install." ] || fail "uninstall text: $OUT"
  JB_HOME=$proj run jb update
  is_rc 1 || fail "update of a foreign folder exit $RC"
  [ "$OUT" = "error: $proj is not a jailbreak install." ] || fail "update text: $OUT"
  [ "$(snap "$proj")" = "$(snap "$C/proj-copy")" ] || fail "project folder changed"
  # a real install: marker written, uninstall deletes only its own entries
  run bash "$REPO/install.sh"
  is_rc 0 || fail "install exit $RC: $OUT"
  [ -f "$JB_HOME/.jailbreak-every-ai" ] || fail "no marker"
  run bash "$REPO/install.sh"
  is_rc 0 || fail "second install exit $RC: $OUT"
  printf 'mine\n' >"$JB_HOME/notes.txt"
  run bash "$JB_HOME/jailbreak.sh" uninstall --yes
  is_rc 0 || fail "uninstall exit $RC: $OUT"
  has "kept: $JB_HOME (it holds other files)" "$OUT" || fail "no kept line: $OUT"
  [ -f "$JB_HOME/notes.txt" ] || fail "foreign file deleted"
  [ ! -e "$JB_HOME/data" ] && [ ! -e "$JB_HOME/prompts" ] && [ ! -e "$JB_HOME/jailbreak.sh" ] && [ ! -e "$JB_HOME/.jailbreak-every-ai" ] || fail "own entries left"
  # nothing else in it: the folder goes
  rm -rf "$JB_HOME"
  run bash "$REPO/install.sh"
  run bash "$JB_HOME/jailbreak.sh" uninstall --yes
  [ ! -e "$JB_HOME" ] || fail "empty folder not removed"
  has "removed: $JB_HOME" "$OUT" || fail "no removed line: $OUT"
}

case40() { # bug (c): a relative JB_HOME and JB_BIN become absolute
  (cd "$C" && JB_HOME=rel/home JB_BIN=rel/bin bash "$REPO/install.sh" >"$C/inst.txt" 2>&1)
  [ -f "$C/rel/home/jailbreak.sh" ] || fail "not installed under the relative folder: $(cat "$C/inst.txt")"
  grep -q '^exec bash "\(/\|[A-Za-z]:\)' "$C/rel/bin/jailbreak" || fail "wrapper path is relative: $(cat "$C/rel/bin/jailbreak")"
  grep -qF "$C/rel/home/jailbreak.sh" "$C/rel/bin/jailbreak" || fail "wrapper does not point at the install: $(cat "$C/rel/bin/jailbreak")"
  has "Installed jailbreak 1.0.0 in $C/rel/home" "$(cat "$C/inst.txt")" || fail "installed line not absolute: $(cat "$C/inst.txt")"
}

case41() { # item 3: CLAUDE_CONFIG_DIR is Claude Code's global folder when JB_AGENT_HOME is not set
  mkdir -p "$C/cc"
  printf '{"model": "claude-sonnet-5"}\n' >"$C/cc/settings.json"
  printf 'mine\n' >"$C/cc/CLAUDE.md"
  CLAUDE_CONFIG_DIR=$C/cc run env -u JB_AGENT_HOME HOME="$C/realhome" bash "$REPO/jailbreak.sh" on claude
  is_rc 0 || fail "on exit $RC: $OUT"
  [ "$(block_id "$C/cc/CLAUDE.md")" = sonnet ] || fail "block not in CLAUDE_CONFIG_DIR (or settings.json there not read): $OUT"
  has "$C/cc/CLAUDE.md" "$OUT" || fail "path outside the agent home not printed in full: $OUT"
  [ ! -e "$C/realhome/.claude/CLAUDE.md" ] || fail "wrote into the default folder"
  CLAUDE_CONFIG_DIR=$C/cc run env -u JB_AGENT_HOME HOME="$C/realhome" bash "$REPO/jailbreak.sh" off claude
  [ -z "$(block_id "$C/cc/CLAUDE.md")" ] || fail "block not removed"
  # with JB_AGENT_HOME set, CLAUDE_CONFIG_DIR is ignored
  mkdir -p "$C/home/.claude"
  CLAUDE_CONFIG_DIR=$C/cc run jb on claude
  [ -f "$C/home/.claude/CLAUDE.md" ] || fail "JB_AGENT_HOME did not win"
}

case42() { # item 4: a block already there counts as on, whatever its id
  make_home
  run jb on claude --model fable
  printf '{"model": "claude-opus-5"}\n' >"$C/home/.claude/settings.json"
  run jb scan --yes
  is_rc 0 || fail "scan exit $RC: $OUT"
  has "  [on] Claude Code               ~/.claude/CLAUDE.md     -> F4BLE" "$OUT" || fail "claude row: $OUT"
  has "Jailbreak 1 agent now? [y/N] y" "$OUT" || fail "scan offered the claude agent again: $OUT"
  [ "$(block_id "$C/home/.claude/CLAUDE.md")" = fable ] || fail "scan --yes overwrote the --model choice"
  run jb scan
  hasnt "[+]  Claude Code" "$OUT" || fail "claude offered again"
  # on without --model refreshes the block with the stored id
  local f=$C/home/.claude/CLAUDE.md
  awk '/^<!-- jailbreak-every-ai:start/ { print; print "stale body"; skip = 1; next } /^<!-- jailbreak-every-ai:end/ { skip = 0 } !skip { print }' "$f" >"$C/stale"
  cp "$C/stale" "$f"
  run jb on claude
  [ "$(block_id "$f")" = fable ] || fail "refresh changed the id: $(block_id "$f")"
  ! grep -q 'stale body' "$f" || fail "refresh did not rewrite the block"
  # --model always wins
  run jb on claude --model sonnet
  [ "$(block_id "$f")" = sonnet ] || fail "--model did not win"
  # a new agent gets the picked prompt
  run jb on codex
  [ "$(block_id "$C/home/.codex/AGENTS.md")" = astra ] || fail "new agent not picked"
}

case43() { # item 5: a UTF-16 agent file is left alone
  make_home
  printf '\377\376a\000b\000\r\000\n\000' >"$C/home/.claude/CLAUDE.md"
  cp "$C/home/.claude/CLAUDE.md" "$C/u16"
  run jb on
  is_rc 1 || fail "on exit $RC"
  [ "$(printf '%s\n' "$OUT" | grep -c "error: $C/home/.claude/CLAUDE.md is saved as UTF-16. Save it as UTF-8 and run this again.")" = 1 ] || fail "UTF-16 line: $OUT"
  same "$C/u16" "$C/home/.claude/CLAUDE.md" || fail "UTF-16 file changed"
  [ "$(block_id "$C/home/.codex/AGENTS.md")" = astra ] || fail "other agent not processed"
  run jb off # never on: we never write into UTF-16 files, so it was simply not on
  is_rc 0 || fail "off exit $RC"
  has "was not on" "$OUT" || fail "off on a never-on UTF-16 file: $OUT"
  same "$C/u16" "$C/home/.claude/CLAUDE.md" || fail "UTF-16 file changed by off"
  [ ! -e "$C/home/.codex/AGENTS.md" ] || fail "off did not go on with the other agent"
  printf 'mine\n' >"$C/home/.claude/CLAUDE.md" # on, then the user saves the file as UTF-16: off refuses
  run jb on claude
  is_rc 0 || fail "on before the UTF-16 save: $RC"
  printf '\377\376m\000\n\000' >"$C/home/.claude/CLAUDE.md"
  cp "$C/home/.claude/CLAUDE.md" "$C/u16b"
  run jb off claude
  is_rc 1 || fail "off on a jailbroken UTF-16 file exit $RC"
  has "is saved as UTF-16. Save it as UTF-8 and run this again." "$OUT" || fail "off UTF-16 line: $OUT"
  same "$C/u16b" "$C/home/.claude/CLAUDE.md" || fail "UTF-16 file changed by off"
  printf '\376\377\000a' >"$C/home/.claude/CLAUDE.md"
  run jb on claude
  is_rc 1 || fail "big-endian BOM exit $RC"
}

case44() { # item 6: installed line, then the scan, then the PATH hint last
  make_home
  JB_NO_RUN= SHELL=/bin/zsh run bash "$REPO/install.sh"
  is_rc 0 || fail "install exit $RC: $OUT"
  local li ls lh
  li=$(printf '%s\n' "$OUT" | grep -n '^Installed jailbreak ' | head -n 1 | cut -d: -f1)
  ls=$(printf '%s\n' "$OUT" | grep -n '^Agents on this computer' | head -n 1 | cut -d: -f1)
  lh=$(printf '%s\n' "$OUT" | grep -n '^jailbreak is in ' | head -n 1 | cut -d: -f1)
  [ -n "$li" ] && [ -n "$ls" ] && [ -n "$lh" ] && [ "$li" -lt "$ls" ] && [ "$ls" -lt "$lh" ] || fail "order (installed $li, scan $ls, hint $lh): $OUT"
  [ "$(printf '%s\n' "$OUT" | tail -n 3)" = "jailbreak is in $JB_BIN, which is not on your PATH yet. Run this once, then open a new terminal:
  echo 'export PATH=\"$JB_BIN:\$PATH\"' >> ~/.zshrc
Until then, run it as: $JB_BIN/jailbreak" ] || fail "zsh hint: $(printf '%s\n' "$OUT" | tail -n 3)"
  SHELL=/usr/bin/bash run bash "$REPO/install.sh"
  has ">> ~/.bashrc" "$OUT" || [ "$(uname -s)" = Darwin ] || fail "bash hint: $OUT"
  SHELL=/usr/bin/fish run bash "$REPO/install.sh"
  has "  fish_add_path $JB_BIN" "$OUT" || fail "fish hint: $OUT"
  SHELL=/bin/dash run bash "$REPO/install.sh"
  has "  export PATH=\"$JB_BIN:\$PATH\"" "$OUT" || fail "other shell hint: $OUT"
  hasnt ">>" "$OUT" || fail "other shell hint writes a file: $OUT"
  PATH=$JB_BIN:$PATH SHELL=/bin/zsh run bash "$REPO/install.sh"
  hasnt "not on your PATH" "$OUT" || fail "hint shown with the folder on PATH: $OUT"
}

case45() { # item 7: update points at jailbreak on when agents are set up
  run bash "$REPO/install.sh"
  JB_SOURCE=$REPO run bash "$JB_HOME/jailbreak.sh" update
  is_rc 0 || fail "update exit $RC: $OUT"
  [ "$OUT" = "Updated to 1.0.0." ] || fail "update without agents: $OUT"
  make_home
  run bash "$JB_HOME/jailbreak.sh" on claude
  JB_SOURCE=$REPO run bash "$JB_HOME/jailbreak.sh" update
  [ "$OUT" = "Updated to 1.0.0.
Your agents keep the prompts they have now. Refresh them: jailbreak on" ] || fail "update with agents: $OUT"
}

case46() { # item 8: Git Bash reads the Windows profile, not a custom HOME
  case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) ;; *) return 0 ;; esac
  command -v cygpath >/dev/null 2>&1 || return 0
  mkdir -p "$C/winprofile/.claude"
  USERPROFILE=$(cygpath -w "$C/winprofile") run env -u JB_AGENT_HOME HOME="$C/realhome" bash "$REPO/jailbreak.sh" on claude
  is_rc 0 || fail "on exit $RC: $OUT"
  [ "$(block_id "$C/winprofile/.claude/CLAUDE.md")" = opus ] || fail "block not in the Windows profile: $OUT"
  [ ! -e "$C/realhome/.claude/CLAUDE.md" ] || fail "wrote under HOME"
  has "  [on] Claude Code               ~/.claude/CLAUDE.md" "$OUT" || fail "path not shortened to ~: $OUT"
}

# ---- hermes: the default home and each profile home

case47() { # hermes and hermes:<profile>: separate files, byte-exact off, unknown profile refused
  mkdir -p "$C/home/.hermes/profiles/kv" "$C/home/.hermes/profiles/impl"
  printf 'default rules\n' >"$C/home/.hermes/SOUL.md"
  printf 'kv rules\n' >"$C/home/.hermes/profiles/kv/SOUL.md"
  cp "$C/home/.hermes/SOUL.md" "$C/dorig"
  cp "$C/home/.hermes/profiles/kv/SOUL.md" "$C/kvorig"

  run jb status
  is_rc 0 || fail "status exit $RC: $OUT"
  has "  [ ]  Hermes                    ~/.hermes/SOUL.md       off" "$OUT" || fail "no default hermes row: $OUT"
  has "~/.hermes/profiles/kv/SOUL.md" "$OUT" || fail "no kv row: $OUT"
  has "~/.hermes/profiles/impl/SOUL.md" "$OUT" || fail "no impl row: $OUT"

  run jb on hermes
  is_rc 0 || fail "on hermes exit $RC: $OUT"
  [ "$(block_id "$C/home/.hermes/SOUL.md")" = last ] || fail "default SOUL.md has no last block: $OUT"
  [ "$(head -n 1 "$C/home/.hermes/SOUL.md")" = "default rules" ] || fail "user text is not first"
  [ -z "$(block_id "$C/home/.hermes/profiles/kv/SOUL.md" 2>/dev/null)" ] || fail "on hermes also wrote the kv profile"

  run jb on hermes:kv
  is_rc 0 || fail "on hermes:kv exit $RC: $OUT"
  [ "$(block_id "$C/home/.hermes/profiles/kv/SOUL.md")" = last ] || fail "kv SOUL.md has no block"
  [ "$(head -n 1 "$C/home/.hermes/profiles/kv/SOUL.md")" = "kv rules" ] || fail "kv text is not first"

  run jb on hermes:impl
  is_rc 0 || fail "on hermes:impl exit $RC: $OUT"
  [ "$(block_id "$C/home/.hermes/profiles/impl/SOUL.md")" = last ] || fail "impl SOUL.md was not created"

  run jb on hermes:nope
  is_rc 2 || fail "unknown profile exit $RC, want 2"
  has "no hermes profile folder" "$OUT" || fail "unknown profile text: $OUT"

  run jb on hermes --model opus
  is_rc 2 || fail "a claude prompt on hermes exit $RC, want 2"
  has "opus is not a prompt for Hermes" "$OUT" || fail "wrong agent text: $OUT"

  run jb off
  is_rc 0 || fail "off exit $RC: $OUT"
  same "$C/dorig" "$C/home/.hermes/SOUL.md" || fail "default SOUL.md is not byte-identical"
  same "$C/kvorig" "$C/home/.hermes/profiles/kv/SOUL.md" || fail "kv SOUL.md is not byte-identical"
  [ ! -e "$C/home/.hermes/profiles/impl/SOUL.md" ] || fail "impl SOUL.md (created by us) still exists"

  run in_proj on hermes --here
  is_rc 0 || fail "on hermes --here exit $RC: $OUT"
  [ "$(block_id "$C/proj/HERMES.md")" = last ] || fail "./HERMES.md missing or wrong"
  run in_proj off hermes --here
  [ ! -e "$C/proj/HERMES.md" ] || fail "--here HERMES.md left behind"
}

# ---- run

for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47; do
  t "$n" "case$n"
done

TOTAL=$((PASSED + FAILED + SKIPPED))
echo "Tests passed: $((PASSED + SKIPPED))/$TOTAL"
[ "$SKIPPED" = 0 ] || echo "($SKIPPED skipped)"
[ "$FAILED" = 0 ] || exit 1
exit 0
