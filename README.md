# rex-worktrees

A [Rex](https://www.superlogical.com/rex) Lua script for Git worktrees.

- **Git: New Worktree…** (`⌥⌘N`) asks for a name, then runs
  `git worktree add -b <name> ~/.rex/worktrees/<repo>/<name> <current-branch>`
  from the focused pane's repo. You pick which session gets the tab, and the tab is
  labelled with the name.
- **Projects.** Outside a repo, or once you've saved projects, **Git: New Worktree…** first asks
  which project: the focused pane's repo, a saved one, or **Add project…** (type a path; it must be a
  Git repo). **Git: Remove Worktree Project…** forgets one (the folder is kept). With no saved
  projects and a pane inside a repo, it skips the question as before.
- **Close Tab / Close Pane** (`⌥⌘W`, `⌘W`) ask before closing a worktree tab:
  remove the folder and close, close and keep it, or cancel. A worktree with
  uncommitted changes asks again before a forced removal. The branch is kept.
  Tabs outside `~/.rex/worktrees` close as usual.

## Install

Save `worktrees.lua` next to your `init.lua` (`~/.config/rex/`) and add:

```lua
require("worktrees").setup{}
```

Then run `rex config reload`. Needs control API revision 17 (`rex.ui`) and Git 2.x.

## Configure

All settings are optional.

```lua
require("worktrees").setup{
  worktrees = "~/.rex/worktrees",  -- new worktrees go in <dir>/<repo>/<name>
  projects  = "~/.config/rex/worktree-projects.txt",  -- saved projects, one path per line
  keys = {
    new        = "alt+cmd+n",
    close_tab  = "alt+cmd+w",      -- replaces Rex's built-in Close Tab key
    close_pane = "cmd+w",          -- replaces Rex's built-in Close key
  },                               -- set a key to false to bind nothing
}
```

`REX_WORKTREES` sets the worktree folder when `worktrees` isn't given.
`REX_WORKTREE_PROJECTS` sets the projects file. Run `rex do new_worktree name=foo project=~/code/app` to skip the prompts.

## Limits

- Rex can't intercept the app's own close (right-click → Close, the tab's X), so only
  these keys and actions ask. Everything else closes without a prompt.
- Worktree detection uses the focused pane's current directory; `cd` out and it
  closes without asking.
- Rex's own Close key is only replaced while this script is loaded.
