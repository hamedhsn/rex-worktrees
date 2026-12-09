# rex-worktrees

A [Rex](https://www.superlogical.com/rex) Lua script for Git worktrees.

- **rex-worktrees: New Worktree…** (`⌃⌘N`) asks for a name, then runs
  `git worktree add -b <name> ~/.rex/worktrees/<repo>/<name> origin/<default-branch>`
  after fetching it, so a new branch always starts from the latest `main` (or `master`) whatever the repo has checked out. The new branch has no upstream. If the fetch fails (offline), it warns and offers to create from the `origin/<default-branch>` you already have. You pick which session gets the tab (**Skip**, the default, uses the current one; every session is listed), then **Create worktree** (Return; tagged with the session's name) or **Edit tags…**, a multi-select where the session's name is ticked by default and you can tick others or **New tag…**, and the tab is labelled with the name.
- **Repos.** **rex-worktrees: New Worktree…** first asks
  which repo: one you've used before (newest first), or **Add repo…**, a folder browser: Return on a Git repo adds it, on any other folder opens it, `..` goes up, and typing a path jumps there. To forget a repo, delete its line from `~/.config/rex/worktree-repos.txt`.
- **rex-worktrees: Explore Worktrees…** (`⌃⌘E`) lists the repos that have worktrees under `~/.rex/worktrees`; pick a repo to see its worktrees
  (branch, path, and a "changes" marker when dirty; `..` goes back). Once any worktree is tagged, a first level offers **By repo** or **By tag**. Pick a worktree, then **Open** (jump to its tab, or open a new one), **Tag…** (add or remove a tag; tags live in `~/.config/rex/worktree-tags.txt`), **Rename…** (renames the folder and its branch, and relabels an open tab) or **Delete…** (removes the folder, optionally the branch, and closes its tab). Dirty worktrees ask before a forced removal; the branch delete is `git branch -d`, so unmerged branches are kept.
- **Tags.** By tag, pick a tag to see its worktrees, then **Open all** (a tab per worktree) or
  **Delete all…** (every member starts ticked; untick what to keep; folders only, branches stay;
  dirty ones ask before a forced removal). Rename keeps tags, delete drops them.
- **rex-worktrees: Tag This Worktree…** (`⌃⌘T`) tags the worktree the focused pane is in: its own tags are listed first (select one to remove it), then the other existing tags (select to add) and **New tag…**. The list reopens after each change; Esc finishes. Errors in a pane outside `~/.rex/worktrees`.
- **rex-worktrees: Close Pane** (`⌘W`) closes the focused pane. When it's the last pane of a
  worktree tab (so the tab would close), it asks first: remove the folder and close, close and
  keep it, or cancel. A worktree with uncommitted changes asks again before a forced removal. The
  branch is kept. Tabs outside `~/.rex/worktrees`, and tabs with more panes, close as usual.

Esc closes a prompt and cancels the whole action. To step back instead, pick the `..` row at the top
of a list: it's in Explore's repo, tag and worktree lists, in each worktree's menu, tag and delete
choices, and in New Worktree's session prompt (back to the name).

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
  roots     = { "~/code" },     -- where the Add repo browser starts (default: home)
  tags      = "~/.config/rex/worktree-tags.txt",
  repos     = "~/.config/rex/worktree-repos.txt",  -- saved repos, one path per line
  keys = {
    new        = "ctrl+cmd+n",
    explore    = "ctrl+cmd+e",
    tag        = "ctrl+cmd+t",
    close_pane = "cmd+w",          -- replaces Rex's built-in Close key
  },                               -- set a key to false to bind nothing
}
```

`REX_WORKTREES` sets the worktree folder when `worktrees` isn't given.
`REX_WORKTREE_REPOS` sets the repos file and `REX_WORKTREE_TAGS` the tags file (`tags = …` in `setup{}`). Run `rex do new_worktree name=foo repo=~/code/app tag=review` to skip the prompts.

## Limits

- Rex can't intercept the app's own close (right-click → Close, the tab's X), so only
  these keys and actions ask. Everything else closes without a prompt.
- Worktree detection uses the focused pane's current directory; `cd` out and it
  closes without asking.
- Rex's own Close key is only replaced while this script is loaded.
