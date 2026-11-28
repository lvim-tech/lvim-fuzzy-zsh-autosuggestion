# lvim-fuzzy-zsh-autosuggestion

The grey rest of a command in zsh, suggested from what you have already run: where you ran it, whether it worked, and what usually came next.
It replaces [zsh-autosuggestions](https://github.com/zsh-users/zsh-autosuggestions) (do not load both) and reads [atuin](https://github.com/atuinsh/atuin)'s history.

## Suggestions

Tried in this order (`strategy`):

- `next`: what usually follows the command you ran last (also on an empty line)
- `dir`: what you ran in this directory, then in the directories above it. Only commands that succeeded
- `global`: every command that worked, the often and the recent first
- `path`: the one file or directory the last word of the line leads to

A suggestion whose last word is a path that does not exist from here (a `cd` that worked in another directory) is dropped.
A command that fails is not learned. A command that matches `ignore` (passwords, tokens) is never suggested.
The history is read once in the background, so the first prompt does not wait.

## Keys

The keys are the ones your terminal sends for these widgets; the plugin wraps the widgets, so every key bound to them follows (a widget of the
same name that another plugin made is kept and called when there is nothing to take).

| Widgets (default keys) | Action |
| --- | --- |
| `forward-char`, `end-of-line` (`→` `End` `Ctrl-F`; and the vi ones) | accept all of it |
| `forward-word` (`Alt-→` `Alt-F`; and the vi ones) | accept one word |
| `Alt-↑` `Alt-↓` | the previous / next suggestion |
| `Ctrl-/` (`^_`, zstyle `pick-key`) | pick from all suggestions in [lfz](https://github.com/lvim-tech/lvim-fuzzy-cli) |

`Ctrl-/` is zsh's `undo` by default: the picker takes the key only when it is free or `undo`; when something else of yours is bound there, the plugin
says so once and leaves the key alone (set `pick-key` to another).

In the picker every row shows the icon (and, with `Ctrl-P`, the preview) of the path its command ends with. A path that is missing shows a red
folder with an error, a command that is not a path shows the icon of a shell script.

## Install

```zsh
source /path/to/lvim-fuzzy-zsh-autosuggestion/lvim-fuzzy-zsh-autosuggestion.plugin.zsh
```

Load it after `compinit` and before zsh-syntax-highlighting. It needs zsh 5.9 (the `memo=` of `region_highlight`), `sqlite3` (≥ 3.38 for the window functions) and atuin's database; the picker needs `lfz`.
The settings written for the former name (`zstyle ':lvim-fuzzy-zsh-autosugestion:' …`) still count; the new name wins when both are set.
The repository was named `lvim-fuzzy-zsh-autosugestion` (a typo) until 2026-11-28; GitHub redirects the old URL, but a `source` line must use the new path.

## Settings

```zsh
zstyle ':lvim-fuzzy-zsh-autosuggestion:' strategy next dir global path
zstyle ':lvim-fuzzy-zsh-autosuggestion:' style 'fg=7'          # default: the theme's ANSI 7
zstyle ':lvim-fuzzy-zsh-autosuggestion:' ignore '*(password|passwd|token|secret|api_key|apikey)*'
zstyle ':lvim-fuzzy-zsh-autosuggestion:' db ~/.local/share/atuin/history.db
zstyle ':lvim-fuzzy-zsh-autosuggestion:' limit 20000           # how many commands are read
zstyle ':lvim-fuzzy-zsh-autosuggestion:' pick-key '^_'         # Ctrl-/
```

## License

BSD 3-Clause
