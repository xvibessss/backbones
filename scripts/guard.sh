# shellcheck shell=bash
#
# guard.sh — the push guard for Claude Code, sourced by backbones.sh.
#
#   backbones guard on|off|status   install/remove the hook in this project
#   backbones hook                  what Claude Code runs before each shell command
#
# The hook refuses `git push` and production deploys until the owner has said yes
# to exactly this code. It guards against forgetting, not against malice: an agent
# with a full shell can still edit the settings file or push from a script.

US=$'\037'

# --- decisions --------------------------------------------------------------
# The worst verdict over all the commands in one line wins: deny > ask > nothing.
HOOK_VERDICT=""; HOOK_REASON=""
hook_deny() { [ "$HOOK_VERDICT" = deny ] || { HOOK_VERDICT=deny; HOOK_REASON="$1"; }; }
hook_ask()  { [ -n "$HOOK_VERDICT" ] || { HOOK_VERDICT=ask; HOOK_REASON="$1"; }; }
hook_emit() {
  [ -n "$HOOK_VERDICT" ] || return 0
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"%s","permissionDecisionReason":%s}}\n' \
    "$HOOK_VERDICT" "$(json_str "backbones: $HOOK_REASON")"
}

# Why the code may not go live yet, on stdout; nothing when it may.
# live_block commit <commit-ish> | live_block worktree    (cwd = the project)
live_block() (
  BONES_DIR="$(find_bones)" || {
    printf 'nothing has been checked or approved here yet. Start with: backbones quick -c "<check command>" "<what you are changing>"'; return; }
  bootstrap
  local cur ship out files code
  cur="$(state_get stage)"; ship="$(ship_stage)"
  if is_killed; then printf '%s stopped this work (killed). Start a new task with: backbones quick "<goal>"' "$OWNER"; return; fi
  if [ "$cur" -lt "$ship" ] || { [ "$cur" -eq "$ship" ] && ! gate_satisfied "$ship"; }; then
    printf '%s has not said yes yet. Now at stage %s/%s (%s). Run `backbones status` for the next step.' \
      "$OWNER" "$cur" "$NSTAGES" "${STAGE_TITLES[$((cur-1))]}"
    return
  fi
  if ! out="$( ( cmd_verify --strict ) 2>&1 )"; then
    printf 'the audit chain does not verify: %s' "$(printf '%s\n' "$out" | grep '✗' | head -1)"; return
  fi
  code="$(checked_code)"
  if [ "$code" = none ] && ! git rev-parse --git-dir >/dev/null 2>&1; then return; fi
  case "$code" in ''|none) printf 'the last check kept no snapshot of the code. Check it again (backbones build, or a new backbones quick).'; return ;; esac
  if ! files="$(code_changes "$@")"; then printf 'could not compare the code with what was checked: %s' "$files"; return; fi
  [ -n "$files" ] || return 0
  if [ "$1" = commit ] && [ -z "$(code_changes worktree)" ]; then
    printf 'the commit being pushed is not the code that was checked: %s. Commit the checked files, then run git push as a separate command. If one of them should not be committed, ignore it and check again.' "$(name_files "$files")"
  elif [ "$cur" -gt "$NSTAGES" ]; then
    printf 'the code changed since it was checked and approved: %s. Start a new task: backbones quick "<goal>"' "$(name_files "$files")"
  else
    printf 'the code changed since it was checked: %s. Go back to the check stage and run `backbones build` again.' "$(name_files "$files")"
  fi
)

# Is <branch> covered by the push_free patterns (config: push_free=staging preview/*)?
push_is_free() {
  local b="$1" pat rc=1
  [ -n "$b" ] || return 1
  set -f
  for pat in $PUSH_FREE; do
    # shellcheck disable=SC2254   # the pattern is meant to glob
    case "$b" in $pat) rc=0; break ;; esac
  done
  set +f
  return "$rc"
}

# --- one command ------------------------------------------------------------
# HOOK_BASE: the directory the command runs in, following `cd x &&` and `git -C x`.
hook_cd() { HOOK_BASE="$( cd "$HOOK_BASE" 2>/dev/null && cd "$1" 2>/dev/null && pwd )" || HOOK_BASE=""; }

# Is HOOK_BASE part of the guarded project? A push from an unrelated repo is not ours,
# unless that repo uses backbones too.
hook_ours() {
  [ -n "$HOOK_BASE" ] || return 0               # unreadable cd: stay on the safe side
  local a b
  ( cd "$HOOK_BASE" 2>/dev/null && find_bones >/dev/null ) && return 0
  a="$( cd "$HOOK_ROOT" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P )"
  b="$( cd "$HOOK_BASE" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P )"
  [ -z "$a" ] || [ "$a" = "$b" ]
}

hook_live() { # hook_live <what> commit <c> | worktree
  local what="$1" why; shift
  hook_ours || return 0
  why="$( cd "${HOOK_BASE:-$HOOK_ROOT}" 2>/dev/null && live_block "$@" )" || why="${why:-could not run the check}"
  [ -z "$why" ] || hook_deny "$what refused: $why"
}

# The commit being pushed must hold the checked code. That can't be judged when the
# same line first makes or switches commits: the hook runs before all of it.
HOOK_MOVED=""
hook_code_push() { # hook_code_push <source ref>
  if [ -n "$HOOK_MOVED" ]; then
    hook_ours && hook_deny "run git push as a separate command, after git $HOOK_MOVED: what it pushes has to be compared with the code that was checked."
    return 0
  fi
  # A name the shell has yet to fill in ("$BRANCH", $(git branch …)): in practice, HEAD.
  case "$1" in *'$'*|*'`'*) set -- HEAD ;; esac
  hook_live "git push" commit "$1"
}

hook_push() { # hook_push <args after "push">
  local pos=() a skip=0 whole="" del=0 dst src ref b
  for a in "$@"; do
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    case "$a" in
      -n|--dry-run|-h|--help) return 0 ;;
      -o|--push-option|--receive-pack|--exec|--repo) skip=1 ;;
      --all|--branches|--mirror|--tags) whole="$a" ;;
      -d|--delete) del=1 ;;
      *'>'|*'<') skip=1 ;;                      # a redirection, its target comes next
      -*|*'>'*|*'<'*) ;;
      *) pos+=("$a") ;;
    esac
  done
  hook_ours || return 0
  b="${HOOK_BASE:-$HOOK_ROOT}"
  if [ -n "$whole" ]; then hook_ask "git push $whole sends more than the checked code. Allow it?"; return; fi
  if [ "$del" -eq 1 ]; then hook_ask "this deletes a remote branch. Allow it?"; return; fi
  if [ "${#pos[@]}" -le 1 ]; then
    dst="$(git -C "$b" rev-parse --abbrev-ref '@{push}' 2>/dev/null)" && dst="${dst#*/}" \
      || dst="$(git -C "$b" symbolic-ref --short HEAD 2>/dev/null)"
    push_is_free "$dst" || hook_code_push HEAD
    return
  fi
  for ref in "${pos[@]:1}"; do
    ref="${ref#+}"; src="${ref%%:*}"; dst="${ref#*:}"
    [ -n "$src" ] || { hook_ask "this deletes a remote branch. Allow it?"; continue; }
    [ "$dst" = HEAD ] && dst="$(git -C "$b" symbolic-ref --short HEAD 2>/dev/null)"
    push_is_free "${dst#refs/heads/}" || hook_code_push "$src"
  done
  return 0
}

hook_owner() { hook_ask "$1 Is that right?"; }

hook_command() { # hook_command <word>...
  local name all="$*"
  # Skip what may stand in front of the real command.
  while [ $# -gt 0 ]; do
    case "$1" in
      sudo|env|command|time|exec|nohup|builtin|npx|bunx|then|do|else|if|while|until|'!'|'{')
        shift; while [ $# -gt 0 ]; do case "$1" in -*) shift ;; *) break ;; esac; done ;;
      [A-Za-z_]*=*) shift ;;
      *) break ;;
    esac
  done
  [ $# -gt 0 ] || return 0
  name="${1//\\//}"; name="${name##*/}"; name="${name%.exe}"; shift
  case "$name" in
    bash|sh|zsh|dash)
      # `bash …/backbones.sh approve` is the tool itself, not a hidden command.
      case "${1:-}" in *bones.sh) name="${1##*/}"; shift ;; esac ;;
  esac
  case "$name" in
    cd|pushd|Set-Location) [ $# -gt 0 ] && hook_cd "$1" ;;
    git)
      local saved="$HOOK_BASE"
      while [ $# -gt 0 ]; do
        case "$1" in
          -C) hook_cd "${2:-.}"; shift; [ $# -gt 0 ] && shift ;;
          -c|--git-dir|--work-tree|--namespace|--exec-path) shift; [ $# -gt 0 ] && shift ;;
          -*) shift ;;
          *) break ;;
        esac
      done
      case "${1:-}" in
        push) shift; hook_push "$@" ;;
        commit|merge|pull|rebase|cherry-pick|revert|reset|checkout|switch|am|stash) HOOK_MOVED="$1" ;;
      esac
      HOOK_BASE="$saved" ;;
    gh) while [ $# -gt 1 ]; do case "$1" in -R|--repo) shift 2 ;; -*) shift ;; *) break ;; esac; done
      [ "${1:-} ${2:-}" = "pr merge" ] && hook_live "gh pr merge" commit HEAD ;;
    vercel|vercel@*|netlify|netlify-cli|ntl)
      case " $* " in *" --prod "*|*" --production "*|*" --prod="*|*" --target production "*|*" --target=production "*|*" -p "*|" promote "*) hook_live "$name deploy" worktree ;; esac ;;
    npm|pnpm|yarn|bun)
      case " $* " in *" --dry-run "*) ;; *" publish "*) hook_live "$name publish" worktree ;; *) hook_scan "$@" ;; esac ;;
    backbones|bones|backbones.sh|bones.sh)
      case "${1:-}" in
        approve) case " $* " in *" -q"*) hook_owner "Claude is about to record your yes, with these words: $*." ;; esac ;;
        kill)    hook_owner "Claude is about to stop this work in your name: $*." ;;
        reset)   hook_owner "this deletes the audit trail (.bones/)." ;;
        guard)   [ "${2:-}" = off ] && hook_owner "this turns off the push guard." ;;
      esac ;;
    bash|sh|zsh|dash|eval|xargs|ssh|pwsh|powershell|cmd)
      case "$all" in
        *git*push*|*gh*merge*|*vercel*prod*|*netlify*prod*|*publish*|*bones*approve*|*bones*kill*)
          hook_ask "this hides a push, a deploy or an approval inside another command. Allow it? $all" ;;
      esac ;;
    echo|printf|cat|grep|rg|man|which|type|ls|less|head|tail|sed|awk) ;;
    *) hook_scan "$@" ;;                        # timeout 60 git push, sudo -u me git push, …
  esac
  return 0
}
# An unknown command may run the one we look for: judge what follows its name.
hook_scan() {
  local n
  while [ $# -gt 0 ]; do
    n="${1//\\//}"; n="${n##*/}"
    case "${n%.exe}" in git|gh|vercel|netlify|ntl|backbones|bones|backbones.sh|bones.sh) hook_command "$@"; return ;; esac
    shift
  done
}

cmd_hook() {
  local input kind rest parsed mode="" words
  input="$(cat)"
  # Fast path: almost every command leaves here, before anything is forked.
  case "$input" in
    *push*|*merge*|*vercel*|*netlify*|*ntl*|*publish*|*approve*|*kill*|*reset*|*guard*) ;;
    *) return 0 ;;
  esac
  HOOK_ROOT="${CLAUDE_PROJECT_DIR:-$PWD}"; HOOK_BASE=""
  # Fail closed: past this point an error must not read as "go ahead".
  if ! parsed="$(printf '%s' "$input" | LC_ALL=C awk -f "$SCRIPT_DIR/hook.awk")"; then
    printf 'backbones: the push guard could not read this command; refusing it.\n' >&2; exit 2
  fi
  # shellcheck disable=SC2034   # load_config reads .bones/config through it
  BONES_DIR="$( cd "$HOOK_ROOT" 2>/dev/null && find_bones )" || BONES_DIR=""
  load_config
  while IFS=$'\t' read -r kind rest; do
    case "$kind" in
      MODE) mode="$rest" ;;
      CWD)  HOOK_BASE="$( cd "${rest:-$HOOK_ROOT}" 2>/dev/null && pwd )" || HOOK_BASE="" ;;
      WRAP) hook_ask "this may hide a push, a deploy or an approval. Allow it? $rest" ;;
      CMD)
        words=(); IFS="$US" read -r -a words <<< "$rest"
        [ "${#words[@]}" -gt 0 ] && hook_command "${words[@]}" ;;
    esac
  done <<< "$parsed"
  # Nobody is asked in these modes, so a question has to be a no.
  if [ "$HOOK_VERDICT" = ask ]; then
    case "$mode" in bypassPermissions|dontAsk)
      HOOK_VERDICT=deny; HOOK_REASON="$HOOK_REASON — this needs $OWNER, and permission prompts are off in this session. They can run it in their own terminal." ;;
    esac
  fi
  hook_emit
}

# --- install ----------------------------------------------------------------
guard_root() { local d; if d="$(find_bones)"; then printf '%s' "${d%/*}"; else git rev-parse --show-toplevel 2>/dev/null || pwd; fi; }
guard_settings() { # the hook entry, as settings JSON
  local cmd; cmd="$(json_str "bash \"$SCRIPT_DIR/backbones.sh\" hook")"
  printf '{\n  "hooks": {\n    "PreToolUse": [\n      {\n        "matcher": "Bash|PowerShell",\n        "hooks": [\n          { "type": "command", "command": %s, "timeout": 600 }\n        ]\n      }\n    ]\n  }\n}\n' "$cmd"
}
guard_installed() { [ -f "$1" ] && grep -qE 'bones\.sh\\?" hook"' "$1"; }

# Rewrite an existing settings file: drop our entry, then add it back for "on".
guard_merge() { # guard_merge <file> on|off -> new JSON on stdout
  local add='null'
  [ "$2" = on ] && add="$(guard_settings)"
  if command -v jq >/dev/null 2>&1; then
    jq --argjson add "$add" '
      .hooks.PreToolUse = ([(.hooks.PreToolUse // [])[]
        | .hooks = [(.hooks // [])[] | select((.command // "") | test("bones\\.sh\" hook$") | not)]
        | select(.hooks | length > 0)] + (if $add then $add.hooks.PreToolUse else [] end))
      | if .hooks.PreToolUse == [] then del(.hooks.PreToolUse) else . end
      | if .hooks == {} then del(.hooks) else . end' "$1"
  elif command -v node >/dev/null 2>&1; then
    node -e '
      const s = JSON.parse(require("fs").readFileSync(0, "utf8")), add = JSON.parse(process.argv[1]);
      s.hooks = s.hooks || {};
      const kept = (s.hooks.PreToolUse || [])
        .map(e => ({ ...e, hooks: (e.hooks || []).filter(h => !/bones\.sh" hook$/.test(h.command || "")) }))
        .filter(e => e.hooks.length);
      s.hooks.PreToolUse = kept.concat(add ? add.hooks.PreToolUse : []);
      if (!s.hooks.PreToolUse.length) delete s.hooks.PreToolUse;
      if (!Object.keys(s.hooks).length) delete s.hooks;
      console.log(JSON.stringify(s, null, 2));' "$add" < "$1"
  else return 3; fi
}

cmd_guard() {
  local root f rel=".claude/settings.local.json" new ex
  root="$(cd "$(guard_root)" && pwd)"; f="$root/$rel"
  case "${1:-status}" in
    status)
      if guard_installed "$f"; then printf 'backbones: push guard is ON for %s\n' "$root"
      else printf 'backbones: push guard is OFF for %s — turn it on with `backbones guard on`\n' "$root"; fi
      return 0 ;;
    on|off) ;;
    *) die "guard takes on, off or status" ;;
  esac
  if [ "$1" = off ] && ! guard_installed "$f"; then printf 'backbones: push guard is already off.\n'; return 0; fi
  if [ ! -s "$f" ]; then
    mkdir -p "$root/.claude" && guard_settings | atomic_write "$f" || die "could not write $f"
  elif [ "$1" = off ] && [ "$(cat "$f")" = "$(guard_settings)" ]; then
    rm -f "$f"
  elif new="$(guard_merge "$f" "$1")" && [ -n "$new" ]; then
    printf '%s\n' "$new" | atomic_write "$f" || die "could not write $f"
  else
    printf 'backbones: could not edit %s by itself (it needs jq or node, and valid JSON).\n' "$f" >&2
    [ "$1" = on ] && { printf 'Add this to it by hand:\n\n' >&2; guard_settings >&2; }
    [ "$1" = off ] && printf 'Remove the entry whose command ends in: backbones.sh" hook\n' >&2
    exit 1
  fi
  if [ "$1" = off ]; then printf 'backbones: push guard is OFF for %s\n' "$root"; return 0; fi
  # The hook holds a path of this machine: keep it out of commits.
  if git -C "$root" rev-parse --git-dir >/dev/null 2>&1 && ! git -C "$root" check-ignore -q "$rel"; then
    ex="$(cd "$root" && git rev-parse --git-path info/exclude)"
    case "$ex" in /*|[A-Za-z]:*) ;; *) ex="$root/$ex" ;; esac
    mkdir -p "${ex%/*}" && printf '%s\n' "$rel" >> "$ex"
  fi
  printf 'backbones: push guard is ON for %s\n' "$root"
  printf '       In Claude Code, git push and production deploys now wait for a green check and\n'
  printf '       %s'\''s yes on exactly that code. Restart Claude Code if a session is already open.\n' "$OWNER"
}
