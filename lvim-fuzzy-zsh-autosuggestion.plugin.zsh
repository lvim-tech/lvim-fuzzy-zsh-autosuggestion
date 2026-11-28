# lvim-fuzzy-zsh-autosuggestion: the grey rest of a command, from what you have run — and where, and whether it worked.
#
# Like zsh-autosuggestions (which it replaces: do not load both) it shows the suggestion after the cursor, accepts it with → / End (all of it) and
# Alt-→ (a word), and draws it again after every change of the line. Unlike it, the suggestion comes from atuin's history (which knows the directory
# and the exit status of every command):
#
#   next     what usually FOLLOWS the command you ran last (also on an empty line)
#   dir      what you ran in this directory (then the ones above it) — and only what worked
#   global   everything that worked, the often and the recent first
#   path     the one file or directory that the last word of the line leads to
#
#   zstyle ':lvim-fuzzy-zsh-autosuggestion:' strategy next dir global path     # the order (default as listed)
#   zstyle ':lvim-fuzzy-zsh-autosuggestion:' style 'fg=7'                      # how it is drawn (default: the theme's ANSI 7, a dim that reads)
#   zstyle ':lvim-fuzzy-zsh-autosuggestion:' ignore '*(password|token|secret)*'   # never suggested (default as written)
#   zstyle ':lvim-fuzzy-zsh-autosuggestion:' db ~/.local/share/atuin/history.db
#   zstyle ':lvim-fuzzy-zsh-autosuggestion:' limit 20000                       # how many commands are read
#   zstyle ':lvim-fuzzy-zsh-autosuggestion:' pick-key '^_'                     # the key of the lfz picker (default Ctrl-/, which a terminal sends as ^_)
#
# Keys: → End Ctrl-F accept all · Alt-→ Alt-F a word · Alt-↑ / Alt-↓ the next / previous suggestion · Ctrl-/ pick one in lfz (lvim-fuzzy-cli).

[[ -o interactive ]] || return 0
zmodload zsh/datetime zsh/zle 2>/dev/null
autoload -Uz add-zsh-hook

typeset -ga _lvsg_global _lvsg_strategy _lvsg_alts
typeset -gA _lvsg_dir _lvsg_next
typeset -g  _lvsg_style _lvsg_ignore _lvsg_cur _lvsg_seen=$'\0' _lvsg_prev _lvsg_cmd _lvsg_cmd_cwd
typeset -gi _lvsg_i=1

# (the settings of the former name, `autosugestion`, still count: nothing the user wrote is lost by the rename)
_lvsg_zs() { zstyle -s ':lvim-fuzzy-zsh-autosuggestion:' $1 REPLY || zstyle -s ':lvim-fuzzy-zsh-autosugestion:' $1 REPLY || REPLY=$2 }

# ---- the history: read once (atuin's) in the background, then kept up to date with what is run here --------------------------------------------

typeset -g _lvsg_tmp _lvsg_loaded=0 _lvsg_last
typeset -ga _lvsg_pool

# the files of the reading live in a directory of their own (0700, in the runtime directory when there is one): the history of the commands is private
_lvsg_cleanup() { [[ -n $_lvsg_tmp && -d $_lvsg_tmp ]] && command rm -rf -- $_lvsg_tmp }

# starts the reading: sqlite3 writes what is needed to files while the first prompt is drawn (nothing waits for it)
_lvsg_spawn() {
  local db limit
  _lvsg_zs db ${XDG_DATA_HOME:-$HOME/.local/share}/atuin/history.db; db=$REPLY
  _lvsg_zs limit 20000; limit=$REPLY
  if (( ! $+commands[sqlite3] )) || [[ ! -r $db ]]; then
    print -u2 "lvim-fuzzy-zsh-autosuggestion: needs sqlite3 and atuin's history ($db): not loaded"
    return 1
  fi
  _lvsg_tmp=$(umask 077; mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/lvsg.XXXXXXXX") || return 1
  # what an old run left in the shared temporary directory (the files of the former naming), the user's own only
  command rm -f -- ${TMPDIR:-/tmp}/lvim-fuzzy-zsh-autosugestion.<->.(g|d|n|p|done)(N.U) 2>/dev/null
  # a command that worked, one line, of a size that is a command
  local ok="deleted_at IS NULL AND exit = 0 AND length(command) BETWEEN 2 AND 400 AND instr(command, char(10)) = 0 AND command NOT LIKE ' %'"
  # often, and the more the later (a week halves it)
  local score="count(*) * 1.0 / (1.0 + (strftime('%s','now') - max(timestamp) / 1000000000) / 604800.0)"
  local t=$_lvsg_tmp esc=
  # sqlite3 before 3.50 does not escape what it prints; the newer ones do, unless told not to
  autoload -Uz is-at-least
  is-at-least 3.50 ${${(s: :)"$(sqlite3 -version 2>/dev/null)"}[1]:-0} && esc='-escape off'
  setopt localoptions no_monitor no_notify
  {
    umask 077
    # ONE sqlite3 for the four reads: the commands, per directory its commands (best first, joined by the record separator), what followed
    # what in the same session, and the last command
    print -r -- ".output $t/g
SELECT command FROM history WHERE $ok GROUP BY command ORDER BY $score DESC LIMIT $limit;
.separator \"\\n\"
.output $t/d
SELECT cwd, group_concat(command, char(30)) FROM (SELECT cwd, command FROM history WHERE $ok AND cwd <> '' GROUP BY cwd, command ORDER BY cwd, $score DESC) GROUP BY cwd;
.output $t/n
SELECT prev, group_concat(command, char(30)) FROM (SELECT prev, command FROM (SELECT command, exit, deleted_at, lag(command) OVER (PARTITION BY session ORDER BY timestamp) AS prev FROM history) WHERE prev IS NOT NULL AND prev <> '' AND exit = 0 AND deleted_at IS NULL AND length(command) BETWEEN 2 AND 400 AND instr(command, char(10)) = 0 AND instr(prev, char(10)) = 0 GROUP BY prev, command ORDER BY prev, count(*) DESC) GROUP BY prev;
.output $t/p
SELECT command FROM history WHERE deleted_at IS NULL AND instr(command, char(10)) = 0 ORDER BY timestamp DESC LIMIT 1;
.output stdout" | sqlite3 -readonly ${=esc} $db >/dev/null 2>$t/err
    : >| $t/done
  } &!
}

# the reading is done: take it. Tried at every redraw of the line until it is there.
_lvsg_take() {
  (( _lvsg_loaded )) && return
  [[ -e $_lvsg_tmp/done ]] || return
  _lvsg_loaded=1
  local t=$_lvsg_tmp
  # a failure of sqlite3 is said once, here (the reading ran in the background: nothing could say it then)
  [[ -s $t/err ]] && print -u2 "lvim-fuzzy-zsh-autosuggestion: sqlite3: $(<$t/err)"
  local -a kv
  _lvsg_global=( ${(f)"$(<$t/g)"} )
  # a key and its value, in pairs: an odd count (a broken read) leaves the map empty instead of crossed
  kv=( "${(@f)$(<$t/d)}" ); (( $#kv % 2 == 0 )) && _lvsg_dir=( "${kv[@]}" )
  kv=( "${(@f)$(<$t/n)}" ); (( $#kv % 2 == 0 )) && _lvsg_next=( "${kv[@]}" )
  # (what was run here since the start is already in them: the new ones go in front)
  [[ -z $_lvsg_prev ]] && _lvsg_prev=$(<$t/p)
  _lvsg_cleanup
}

# what is run now: only what worked is learned (the exit status is read first of all the prompt's functions)
_lvsg_preexec() { _lvsg_cmd=$1; _lvsg_cmd_cwd=$PWD }
_lvsg_precmd() {
  local rc=$?
  emulate -L zsh
  _lvsg_hook
  local c=$_lvsg_cmd
  _lvsg_cmd=
  [[ -n $c && $c != ' '* && $c != *$'\n'* && ${#c} -ge 2 && ${#c} -le 400 ]] || return $rc
  _lvsg_take
  local sep=$'\x1e'
  if (( rc == 0 )) && [[ $c != ${~_lvsg_ignore} ]]; then
    _lvsg_global=( $c ${_lvsg_global:#"$c"} )
    _lvsg_last=
    # the command goes in front, once (a command run a hundred times is one entry), at most 500 to a directory
    local -a l
    l=( ${(ps:\x1e:)_lvsg_dir[$_lvsg_cmd_cwd]} ); l=( $c ${l:#"$c"} ); _lvsg_dir[$_lvsg_cmd_cwd]=${(pj:\x1e:)${(@)l[1,500]}}
    if [[ -n $_lvsg_prev ]]; then
      l=( ${(ps:\x1e:)_lvsg_next[$_lvsg_prev]} ); l=( $c ${l:#"$c"} ); _lvsg_next[$_lvsg_prev]=${(pj:\x1e:)${(@)l[1,500]}}
    fi
  fi
  _lvsg_prev=$c
  return $rc
}

# ---- what to suggest -----------------------------------------------------------------------------------------------------------------------------

# the line completed with the one file or directory the last word leads to (REPLY; empty when there is none, or more than one)
_lvsg_path() {
  REPLY=
  local b=$BUFFER
  [[ -n $b && $b != *[[:space:]] ]] || return
  local last=${b##*[[:space:]]}
  [[ $last == */* || $last == '~'* || $last == .* ]] || return
  local exp=$last
  [[ $exp == '~/'* ]] && exp=$HOME/${exp#\~/}
  [[ $exp == '~' ]] && exp=$HOME
  local dir=${exp:h} base=${exp:t}
  [[ $exp == */ ]] && { dir=${exp%/}; base= }
  [[ -d ${dir:-/} ]] || return
  setopt localoptions nullglob
  # two matches are enough to know it is not exactly one (a huge directory is not listed whole)
  local -a m=( ${dir%/}/${base}*(N[1,2]) )
  (( $#m == 1 )) || return
  local rest=${m[1]:t}
  rest=${rest#$base}
  [[ -d ${m[1]} ]] && rest+=/
  [[ -n $rest ]] || return
  REPLY=$b${(q)rest}
}

# A command whose last word is a path that is not there from here (a `cd lvim-ls/lua/lvim-ls` that worked in another directory) is not suggested.
# Words that are not plainly a path (an option, a URL, a variable, a glob, quotes) are not judged.
_lvsg_valid() {
  local c=$1 last=${1##*[[:space:]]}
  case $last in
    '' | -* | *://* | *[=\*\$\`\"\'\;\&\|\<\>\(\)]*) return 0 ;;
  esac
  # judged only when it is plain that the word is a path (`cd x`, or it starts with / ./ ../ ~/): `feature/x` or `org/image` are not
  [[ ${c%% *} == (cd|pushd) || $last == (/|./|../|\~/)* ]] || return 0
  local p=${last//\\ / }
  [[ $p == '~/'* ]] && p=$HOME/${p#\~/}
  [[ $p == '~' ]] && p=$HOME
  [[ -e $p ]]
}

# the verdict of `_lvsg_valid` for a command here (what is there does not change at every key; a new directory forgets it)
typeset -gA _lvsg_ok
_lvsg_valid_cached() {
  local c=$1
  if (( ! $+_lvsg_ok[$c] )); then
    _lvsg_valid $c; _lvsg_ok[$c]=$?
  fi
  return $_lvsg_ok[$c]
}
_lvsg_chpwd() { _lvsg_ok=() }

# the suggestions for the line, the best first (reply): at most $1
_lvsg_collect() {
  local -i max=$1
  reply=()
  local b=$BUFFER
  [[ $b != *$'\n'* && ${#b} -le 300 ]] || return
  local s c d
  local -a hit l
  local -i g bad
  for s in $_lvsg_strategy; do
    hit=() bad=0
    case $s in
      next)
        [[ -n $_lvsg_prev ]] && { l=( ${(ps:\x1e:)_lvsg_next[$_lvsg_prev]} ); hit=( ${(M)l:#"$b"*} ) } ;;
      dir)
        [[ -n $b ]] && {
          d=$PWD g=0
          while (( g++ < 8 )) && [[ -n $d ]]; do
            (( $+_lvsg_dir[$d] )) && { l=( ${(ps:\x1e:)_lvsg_dir[$d]} ); hit+=( ${(M)l:#"$b"*} ) }
            [[ $d == / || $d == $HOME ]] && break
            d=${d:h}
          done
        } ;;
      global)
        # the history is best-first: the first part is looked at first, and the rest only when it gives fewer than are wanted (a line that
        # many commands start with is answered at once). A typed line that continues the last one narrows the last result.
        if [[ -n $b ]]; then
          if [[ -n $_lvsg_last && $b == "$_lvsg_last"* && $#_lvsg_pool -gt 0 ]]; then
            _lvsg_pool=( ${(M)_lvsg_pool:#"$b"*} )
            hit=( $_lvsg_pool )
          else
            hit=( ${(M)${(@)_lvsg_global[1,1500]}:#"$b"*} )
            if (( $#hit < max * 4 )); then
              _lvsg_pool=( ${(M)_lvsg_global:#"$b"*} ); hit=( $_lvsg_pool )
            else
              _lvsg_pool=()
            fi
          fi
          _lvsg_last=$b
        fi ;;
      path)
        _lvsg_path; [[ -n $REPLY ]] && hit=( $REPLY ) ;;
    esac
    for c in $hit; do
      [[ $c == $b || $c == ${~_lvsg_ignore} ]] && continue
      if [[ $s != path ]] && ! _lvsg_valid_cached $c; then
        # a strategy that keeps giving what is gone (a history of other places) is given up after a few: a key must not wait for it
        (( ++bad >= 40 )) && break
        continue
      fi
      (( ${reply[(Ie)$c]} )) && continue
      reply+=$c
      (( $#reply >= max )) && return
    done
  done
}

# ---- showing it ----------------------------------------------------------------------------------------------------------------------------------

typeset -gi _lvsg_in_pre=0 _lvsg_in_acc=0
_lvsg_clear() {
  region_highlight=( ${region_highlight:#*memo=lvim-fuzzy-suggest} )
  POSTDISPLAY=
}

_lvsg_show() {
  _lvsg_clear
  [[ -n $_lvsg_cur && ${#_lvsg_cur} -gt $#BUFFER && ${_lvsg_cur[1,$#BUFFER]} == "$BUFFER" ]] || return
  POSTDISPLAY=${_lvsg_cur[$(( $#BUFFER + 1 )),-1]}
  region_highlight+=("$#BUFFER $(( $#BUFFER + $#POSTDISPLAY )) ${_lvsg_style},memo=lvim-fuzzy-suggest")
}

# before every redraw of the line: the suggestion follows what is typed (so it never stays behind a change another widget made)
_lvsg_redraw() {
  _lvsg_take
  if (( CURSOR != $#BUFFER )); then
    _lvsg_clear
    _lvsg_seen=$'\0'
    return
  fi
  if [[ $BUFFER != $_lvsg_seen ]]; then
    _lvsg_seen=$BUFFER
    _lvsg_collect 8
    _lvsg_alts=( $reply )
    _lvsg_i=1
    _lvsg_cur=${_lvsg_alts[1]}
  fi
  _lvsg_show
}

# ---- taking it ------------------------------------------------------------------------------------------------------------------------------------

_lvsg_accept() {
  emulate -L zsh
  [[ -n $POSTDISPLAY ]] && (( CURSOR == $#BUFFER )) || return 1
  BUFFER+=$POSTDISPLAY
  CURSOR=$#BUFFER
  _lvsg_clear
  return 0
}

_lvsg_accept_word() {
  emulate -L zsh
  [[ -n $POSTDISPLAY ]] && (( CURSOR == $#BUFFER )) || return 1
  local rest=$POSTDISPLAY lead word
  lead=${rest%%[^[:space:]]*}
  rest=${rest#$lead}
  word=${rest%%[[:space:]]*}
  BUFFER+=$lead$word
  CURSOR=$#BUFFER
  # the suggestion goes on (the line is its beginning): the one that was chosen stays chosen
  _lvsg_seen=$BUFFER
  return 0
}

# a key that, with a suggestion shown, takes it; else does what it did (widgets of the same names, so every key bound to them follows)
# (a widget of the same name that somebody else made is kept and called: ours only comes first)
typeset -gi _lvsg_said_key=0
typeset -gA _lvsg_wrapped   # the widgets wrapped (once each: a second `bind` at the first prompt must not wrap ours again)
_lvsg_wrap() {
  local w=$1 fn=_lvsg_w_${1//-/_} then=.$1
  # ours already stands there: nothing to do; a widget somebody put over ours is wrapped again, with theirs kept
  [[ ${widgets[$w]} == user:$fn ]] && return
  _lvsg_wrapped[$w]=$then
  if [[ ${widgets[$w]} == user:* && ${widgets[$w]} != user:$fn ]]; then
    zle -A $w _lvsg_orig_$w
    then=_lvsg_orig_$w
    _lvsg_wrapped[$w]=$then
  fi
  # (a guard against re-entry: another plugin that wraps ours later calls it, and it must not come back here)
  eval "typeset -gi ${fn}_in=0
$fn() {
  if (( ${fn}_in )); then zle .$w; return; fi
  ${fn}_in=1
  _lvsg_$2 || zle $then
  ${fn}_in=0
}"
  zle -N $w $fn
}

_lvsg_step() {
  (( $#_lvsg_alts > 1 )) || return
  _lvsg_i=$(( (_lvsg_i - 1 + $1) % $#_lvsg_alts + 1 ))
  (( _lvsg_i < 1 )) && _lvsg_i=$#_lvsg_alts
  _lvsg_cur=${_lvsg_alts[_lvsg_i]}
  _lvsg_show
}
_lvsg_next_alt() { _lvsg_step 1 }
_lvsg_prev_alt() { _lvsg_step -1 }

# Ctrl-/: every suggestion in lfz; the chosen one is the line
_lvsg_pick() {
  local fz=${commands[lfz]:-$commands[lvim-fuzzy-cli]}
  [[ -n $fz ]] || { zle -M "lvim-fuzzy-zsh-autosuggestion: lfz (lvim-fuzzy-cli) is not installed"; return }
  local -a save=( $_lvsg_alts ) cs
  _lvsg_collect 300
  cs=( $reply )
  (( $#cs )) || { zle -M "no suggestion for this line"; return }
  local out
  echoti civis >/dev/tty 2>/dev/null
  print -n '\n' >/dev/tty
  # a row is the whole command, and the path it ends with is the target: lfz draws its icon and (Ctrl-P) its preview
  local -a rows; local c w t
  for c in $cs; do
    w=${${(z)c}[-1]}; w=${(Q)w}; t=${w/#\~/$HOME}
    [[ $t == /* ]] || t=$PWD/$t
    [[ $w == *[\$\`\(\&\|\;\<\>*?]* || $w == -* || $c != *\ * ]] && t=!
    rows+=( "$c"$'\t'"$t" )
  done
  out=$(print -rl -- $rows | $fz --minimal --height='~40%' --exit-cursor=hidden --preview-window=right --delimiter=$'\t' --with-nth=1 --accept-nth=1 --target='{2}' --no-multi 2>/dev/null) || true
  echoti cuu1 >/dev/tty 2>/dev/null
  echoti cnorm >/dev/tty 2>/dev/null
  # lfz gave the cursor back as the terminal's default: the shell's own shape (zsh-vi-mode's bar in insert mode) comes back
  (( $+functions[zvm_update_cursor] )) && zvm_update_cursor
  if [[ -n $out ]]; then
    BUFFER=$out
    CURSOR=$#BUFFER
  fi
  zle .redisplay
}

# ---- on ------------------------------------------------------------------------------------------------------------------------------------------

_lvsg_bind() {
  local w km pk
  _lvsg_zs pick-key '^_'; pk=$REPLY
  # the key of the picker is taken only when it is free (or undo, which Ctrl-/ is in zsh): another binding of the user's stays
  local cur=${$(bindkey -M main -- $pk 2>/dev/null)##* }
  if [[ -n $cur && $cur != (undefined-key|undo|_lvsg_pick) && $cur != '"'* ]]; then
    # (said once: `_lvsg_bind` runs again at the first prompt)
    (( _lvsg_said_key )) || {
    zle -M "lvim-fuzzy-zsh-autosuggestion: $pk is bound to $cur: the picker has no key (zstyle pick-key)" 2>/dev/null || print -u2 "lvim-fuzzy-zsh-autosuggestion: $pk is bound to $cur: the picker has no key (zstyle ':lvim-fuzzy-zsh-autosuggestion:' pick-key)"
      _lvsg_said_key=1
    }
    pk=
  fi
  for w in forward-char end-of-line vi-forward-char vi-end-of-line; do _lvsg_wrap $w accept; done
  for w in forward-word emacs-forward-word vi-forward-word vi-forward-word-end; do _lvsg_wrap $w accept_word; done
  zle -N _lvsg_next_alt
  zle -N _lvsg_prev_alt
  zle -N _lvsg_pick
  for km in emacs viins main; do
    bindkey -M $km '^[[1;3A' _lvsg_prev_alt 2>/dev/null
    bindkey -M $km '^[[1;3B' _lvsg_next_alt 2>/dev/null
    [[ -n $pk ]] && bindkey -M $km $pk _lvsg_pick 2>/dev/null
  done
}

# The line editor's own widgets, put over zle-line-pre-redraw and accept-line with the ones that were there called first — and again at every prompt: zsh-vi-mode (and
# others) set theirs at the first prompt, and a hook added before that is no longer called. (The widget table says whose a widget is: nothing is forked.)
# (a guard against re-entry: when another plugin wraps ours again, the chain would come back here)
_lvsg_pre_redraw() {
  if (( ! _lvsg_in_pre )); then
    _lvsg_in_pre=1
    (( $+widgets[_lvsg_orig_pre_redraw] )) && zle _lvsg_orig_pre_redraw "$@"
    _lvsg_in_pre=0
  fi
  _lvsg_redraw
}
_lvsg_accept_line() {
  _lvsg_clear
  if (( _lvsg_in_acc )); then zle .accept-line; return; fi
  _lvsg_in_acc=1
  if (( $+widgets[_lvsg_orig_accept_line] )); then zle _lvsg_orig_accept_line "$@"; else zle .accept-line; fi
  _lvsg_in_acc=0
}
# At every prompt: when the widget is not ours (a plugin that came after us, or replaced the one we wrapped), ours goes over it and theirs is kept
# to be called first. The guards of the two functions above stop a plugin that wraps ours and calls it from coming back here for ever.
_lvsg_hook() {
  if [[ ${widgets[zle-line-pre-redraw]} != user:_lvsg_pre_redraw ]]; then
    (( $+widgets[zle-line-pre-redraw] )) && zle -A zle-line-pre-redraw _lvsg_orig_pre_redraw
    zle -N zle-line-pre-redraw _lvsg_pre_redraw
  fi
  if [[ ${widgets[accept-line]} != user:_lvsg_accept_line ]]; then
    zle -A accept-line _lvsg_orig_accept_line
    zle -N accept-line _lvsg_accept_line
  fi
}

_lvsg_late() {
  add-zsh-hook -d precmd _lvsg_late
  _lvsg_bind
}

_lvsg_start() {
  _lvsg_zs style 'fg=7'; _lvsg_style=$REPLY
  _lvsg_zs ignore '*(password|passwd|token|secret|api_key|apikey)*'; _lvsg_ignore=$REPLY
  zstyle -a ':lvim-fuzzy-zsh-autosuggestion:' strategy _lvsg_strategy || zstyle -a ':lvim-fuzzy-zsh-autosugestion:' strategy _lvsg_strategy || _lvsg_strategy=(next dir global path)
  _lvsg_spawn || return 1
  add-zsh-hook zshexit _lvsg_cleanup
  add-zsh-hook chpwd _lvsg_chpwd
  _lvsg_bind
  _lvsg_hook
  add-zsh-hook preexec _lvsg_preexec
  # first of the prompt's functions: it reads the exit status of the command
  precmd_functions=( _lvsg_precmd ${precmd_functions:#_lvsg_precmd} )
  add-zsh-hook precmd _lvsg_late
}
_lvsg_start
