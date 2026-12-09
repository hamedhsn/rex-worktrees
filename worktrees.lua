-- rex-worktrees: Git worktrees for Rex.
--   New Worktree…   branch off the focused pane's current branch, open it in a named tab
--   Close Pane (cmd+w)   ask to remove the worktree folder when closing a worktree tab's last pane
local M = {}

local function pane_cwd()
  local pwd = rex.block.call("com.superlogical.terminal", "pwd", {}).pwd
  local cwd = pwd and pwd:gsub("^file://[^/]*", "")
  if not cwd or cwd == "" then error("can't tell the pane's directory", 0) end
  return cwd
end

-- Run git in dir; returns trimmed stdout, or nil and the error text.
local function git_in(dir, ...)
  local r = rex.exec({ "git", "-C", dir, ... }, { timeout = 20 })
  if r == nil or not r.ok then
    return nil, ((r and r.stderr or "git failed"):gsub("%s+$", ""))
  end
  return (r.stdout:gsub("%s+$", ""))
end

-- The window (tab) holding block_id, and how many blocks it has.
local function current_window(block_id)
  local view, err = rex.session.view{}
  if view == nil then error(err or "can't read the session layout", 0) end
  for _, w in ipairs(view.windows or {}) do
    local n, found = 0, false
    for _, layer in ipairs(w.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        n = n + 1
        if b.block_id == block_id then found = true end
      end
    end
    if found then return w.window_id, n end
  end
end

local HOME = os.getenv("HOME")

-- Cut long text to its first n characters plus "...", so palette titles stay readable.
local function shorten(text, n)
  if #text <= n then return text end
  return text:sub(1, n) .. "..."
end

local function expand(p) return (p:gsub("^~", HOME):gsub("/+$", "")) end

-- Saved repos: one absolute repo path per line.
local function read_repos(file)
  local list, f = {}, io.open(file, "r")
  if f then
    for line in f:lines() do
      if line ~= "" then list[#list + 1] = line end
    end
    f:close()
  end
  return list
end

local function write_repos(file, list)
  local f, err = io.open(file, "w")
  if not f then error("can't write " .. file .. ": " .. tostring(err), 0) end
  f:write(table.concat(list, "\n"), #list > 0 and "\n" or "")
  f:close()
end

local function has(list, v)
  for _, x in ipairs(list) do if x == v then return true end end
  return false
end

local function basename(p) return p:match("([^/]+)/*$") or p end
local function parent_of(dir)
  if dir == "/" then return nil end
  local parent = dir:match("^(.*)/[^/]+/*$")
  return (parent == nil or parent == "") and "/" or parent
end
local function is_folder(p)
  local r = rex.exec({ "test", "-d", p })
  return r ~= nil and r.ok
end

-- Folder browser in the palette. Each page lists the folders inside one folder
-- (Git repos marked). Return on a repo picks it, on any other folder opens it;
-- ".." goes up, and typing a path jumps there. Returns the repo's top-level
-- folder, or nil when cancelled.
local UP, HERE = "__up__", "__here__"
local function browse_for_repo(start)
  local dir = start
  if dir == "" or not is_folder(dir) then dir = "/" end
  for _ = 1, 200 do -- a typed path can loop; cap it
    dir = dir:gsub("/+$", "")
    if dir == "" then dir = "/" end

    local here = git_in(dir, "rev-parse", "--show-toplevel")
    local rows = {}
    if here == dir then
      rows[#rows + 1] = { id = HERE, title = "Add " .. basename(dir), subtitle = dir, icon = "plus" }
    end
    if parent_of(dir) then
      rows[#rows + 1] = { id = UP, title = "..", subtitle = parent_of(dir), icon = "folder" }
    end

    -- Repos are the folders that hold a .git entry; -print0 keeps odd names safe.
    local repos = {}
    local g = rex.exec({ "find", dir, "-mindepth", "2", "-maxdepth", "2", "-name", ".git", "-print0" })
    if g and g.ok then
      for hit in g.stdout:gmatch("[^%z]+") do
        local p = hit:match("^(.*)/%.git$")
        if p then repos[p] = true end
      end
    end
    local kids = {}
    local r = rex.exec({ "find", dir, "-mindepth", "1", "-maxdepth", "1", "-type", "d",
      "-not", "-name", ".*", "-print0" })
    if r and r.ok then
      for p in r.stdout:gmatch("[^%z]+") do kids[#kids + 1] = p end
    end
    table.sort(kids, function(a, b) return basename(a):lower() < basename(b):lower() end)
    for _, p in ipairs(kids) do
      rows[#rows + 1] = { id = p, title = basename(p), icon = repos[p] and "branch" or "folder",
        subtitle = repos[p] and "git repo" or nil }
    end

    local picked = rex.ui.pick{
      title = "Add repo",
      placeholder = dir .. "/  (type a path to jump)",
      allow_other = true,
      items = rows,
    }
    if picked == nil then return nil end
    if type(picked) == "table" then
      local typed = expand(picked.text or "")
      if typed == "" then return nil end
      if not is_folder(typed) then error("not a folder: " .. typed, 0) end
      local top = git_in(typed, "rev-parse", "--show-toplevel")
      if top == typed then return top end
      dir = typed
    elseif picked == HERE then
      return dir
    elseif picked == UP then
      dir = parent_of(dir)
    elseif repos[picked] then
      return picked
    else
      dir = picked
    end
  end
end

-- Branch name problems. Git keeps branches as files under refs/heads, so "test"
-- can't exist beside "test/all-fixes". Returns a description of the problem, or
-- nil and whether the branch already exists.
local function branch_exists(dir, b)
  return git_in(dir, "show-ref", "--verify", "--quiet", "refs/heads/" .. b) ~= nil
end
local function branch_problem(dir, n)
  if git_in(dir, "check-ref-format", "--branch", n) == nil then
    return "'" .. n .. "' isn't a valid branch name"
  end
  if branch_exists(dir, n) then return nil, true end
  local nested = git_in(dir, "for-each-ref", "--count=1", "--format=%(refname:short)",
    "refs/heads/" .. n .. "/")
  if nested and nested ~= "" then
    return "'" .. n .. "' conflicts with branch '" .. nested .. "'"
  end
  local acc = ""
  for part in n:gmatch("[^/]+") do
    acc = acc == "" and part or (acc .. "/" .. part)
    if acc ~= n and branch_exists(dir, acc) then
      return "'" .. n .. "' conflicts with branch '" .. acc .. "'"
    end
  end
  return nil, false
end

-- The main checkout a worktree belongs to (git won't remove the worktree it's in).
local function main_repo(dir)
  local common = git_in(dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
  if common == nil then error("can't find the main repo", 0) end
  return (common:gsub("/%.git/?$", ""))
end

-- Remove a worktree folder; asks before forcing when it has changes.
-- Returns true when it's gone.
local function remove_worktree(path)
  local main = main_repo(path)
  local _, err = git_in(main, "worktree", "remove", path)
  if err then
    local force = rex.ui.pick{
      title = "Worktree has changes or untracked files",
      items = {
        { id = "force",  title = "Force remove (discards changes)", icon = "gear" },
        { id = "cancel", title = "Cancel, keep it",                 icon = "clock" },
      },
    }
    if force ~= "force" then return false end
    local _, err2 = git_in(main, "worktree", "remove", "--force", path)
    if err2 then error(err2, 0) end
  end
  return true
end

-- Worktree tags: one line per worktree, "<path>\t<tag>,<tag>". Lines for folders that
-- no longer exist are dropped when the file is read.
local function read_tags(file)
  local map, f = {}, io.open(file, "r")
  if f then
    for line in f:lines() do
      local path, list = line:match("^([^\t]+)\t(.*)$")
      if path and is_folder(path) then
        local tags = {}
        for t in list:gmatch("[^,]+") do tags[#tags + 1] = t end
        if #tags > 0 then map[path] = tags end
      end
    end
    f:close()
  end
  return map
end

local function write_tags(file, map)
  local paths = {}
  for p, tags in pairs(map) do if #tags > 0 then paths[#paths + 1] = p end end
  table.sort(paths)
  local f, err = io.open(file, "w")
  if not f then error("can't write " .. file .. ": " .. tostring(err), 0) end
  for _, p in ipairs(paths) do f:write(p, "\t", table.concat(map[p], ","), "\n") end
  f:close()
end

-- Sorted list of { tag, count } across all worktrees.
local function tag_counts(map)
  local counts, names = {}, {}
  for _, tags in pairs(map) do
    for _, t in ipairs(tags) do
      if not counts[t] then counts[t] = 0; names[#names + 1] = t end
      counts[t] = counts[t] + 1
    end
  end
  table.sort(names)
  local out = {}
  for _, t in ipairs(names) do out[#out + 1] = { tag = t, count = counts[t] } end
  return out
end

function M.setup(opts)
  opts = opts or {}
  local keys = {
    new       = "ctrl+cmd+n",
    explore   = "ctrl+cmd+e",
    tag       = "ctrl+cmd+t",
    close_pane = "cmd+w",
  }
  for k, v in pairs(opts.keys or {}) do keys[k] = v end -- false binds nothing

  local root = (opts.worktrees or os.getenv("REX_WORKTREES")
    or (os.getenv("HOME") .. "/.rex/worktrees")):gsub("^~", os.getenv("HOME")):gsub("/+$", "")
  local prefix = root .. "/"
  local tags_file = expand(opts.tags or os.getenv("REX_WORKTREE_TAGS")
    or (HOME .. "/.config/rex/worktree-tags.txt"))
  local repos_file = expand(opts.repos or os.getenv("REX_WORKTREE_REPOS")
    or (HOME .. "/.config/rex/worktree-repos.txt"))

  rex.action{
    name  = "new_worktree",
    category = "rex-worktrees",
    title = "rex-worktrees: New Worktree…",
    args  = { name = "string?", repo = "string?", tag = "string?" },
    run   = function(ctx, args)
      -- Which repo: one from the saved list (repos you've used, newest first), or add one.
      local repo_dir = args.repo and expand(args.repo)
      local saved = read_repos(repos_file)
      if not repo_dir then
        do
          local items = {}
          for _, p in ipairs(saved) do
            items[#items + 1] = { id = p, title = p:match("([^/]+)$"), subtitle = p, icon = "folder" }
          end
          items[#items + 1] = { id = "__add_repo__", title = "Add repo…", icon = "plus" }
          local picked = rex.ui.pick{ title = "Worktree for which repo?", items = items }
          if picked == nil then return end
          if picked == "__add_repo__" then
            local top = browse_for_repo(expand(opts.roots and opts.roots[1] or HOME))
            if top == nil then return end
            if not has(saved, top) then
              saved[#saved + 1] = top
              write_repos(repos_file, saved)
            end
            picked = top
          end
          repo_dir = picked
        end
      end

      local function git(...)
        local out, err = git_in(repo_dir, ...)
        if out == nil then error(err, 0) end
        return out
      end

      local top  = git("rev-parse", "--show-toplevel")
      -- New branches start from the latest default branch (origin/main or origin/master),
      -- whatever the repo currently has checked out.
      local base
      do
        local ref = git_in(repo_dir, "symbolic-ref", "--short", "refs/remotes/origin/HEAD")
        if ref then base = ref:gsub("^origin/", "") end
        for _, b in ipairs({ "main", "master" }) do
          if base == nil and git_in(repo_dir, "show-ref", "--verify", "--quiet", "refs/remotes/origin/" .. b) ~= nil then
            base = b
          end
        end
        if base == nil then error("can't find the default branch (no origin/main or origin/master)", 0) end
      end
      local repo = top:match("([^/]+)$")

      local function check(n) return branch_problem(repo_dir, n) end

      -- Which session gets the tab: Skip (the default) uses the current one, or pick another.
      local listed = rex.call("session.list", {})
      local items, current_label = {}, "current session"
      local labels = {} -- session id -> label, for the automatic session tag
      for _, s in ipairs(listed and listed.sessions or {}) do
        labels[s.session_id] = s.label
        if s.session_id == ctx.session_id then
          current_label = s.label or current_label
        end
        -- Every session is listed, the current one marked, so none seems to be missing.
        items[#items + 1] = { id = s.session_id, title = s.label or s.session_id, icon = "terminal",
          subtitle = s.session_id == ctx.session_id and "current" or nil }
      end
      if not args.name then
        table.insert(items, 1, { id = "__back__", title = "←", subtitle = "go back to change the worktree name" })
        table.insert(items, 1, { id = "__skip__", title = "Skip",
          subtitle = "open the tab in the current session (" .. current_label .. ")", icon = "clock" })
      end

      -- Ask for the name, then the session; ".." on the session prompt comes back to
      -- the name with it kept. A problem re-opens the name prompt with a warning.
      local name, reuse, problem, session_id
      local typed = ""
      while true do
        if args.name then
          name = args.name
          problem, reuse = check(name)
          if problem then error(problem, 0) end
        else
          while true do
            local why
            name, why = rex.ui.input{
              title       = problem and ("⚠ " .. problem .. ". Pick another name")
                                     or ("New worktree from latest " .. shorten(base, 10)),
              placeholder = "feature-name",
              value       = typed,
              confirm     = "Create worktree",
            }
            -- Esc is a quiet cancel; anything else (busy, no app…) is worth saying.
            if name == nil and why ~= nil and why ~= "cancelled" then
              error("name prompt failed: " .. why, 0)
            end
            if name == nil or name == "" then return end
            typed = name
            problem, reuse = check(name)
            if not problem and reuse then
              local choice = rex.ui.pick{
                title = "Branch '" .. name .. "' already exists",
                items = {
                  { id = "use",  title = "Open a worktree on the existing branch", icon = "branch" },
                  { id = "back", title = "Choose another name",                    icon = "clock" },
                },
              }
              if choice == nil then return end
              if choice == "use" then break end
              problem = "'" .. name .. "' already exists"
            elseif not problem then
              break
            end
          end
        end

        session_id = ctx.session_id
        if not args.name then
          session_id = rex.ui.pick{ title = "Open tab in which session?", items = items }
          if session_id == nil then return end
          if session_id == "__skip__" then session_id = ctx.session_id end
          if session_id ~= "__back__" then break end
          problem = nil
        else
          break
        end
      end

      -- Tags: the session's name is ticked by default; tick any others, or "New tag…".
      -- Esc cancels like the other prompts.
      local function valid_tag(t)
        if t:find("[^%w_.%-]") then error("tags can use letters, digits, - _ . only", 0) end
        return t:lower() -- tags are lowercase, so "Kong" and "kong" are one tag
      end
      local session_tag = ((labels[session_id] or ""):lower():gsub("[^%w_.%-]+", "-"):gsub("^%-+", ""):gsub("%-+$", ""))
      local chosen = {}
      if args.tag ~= nil or args.name then
        -- Scripted run (no prompts): the session tag plus the optional tag= argument.
        if session_tag ~= "" then chosen[#chosen + 1] = session_tag end
        if args.tag and args.tag ~= "" then chosen[#chosen + 1] = valid_tag(args.tag) end
      else
        -- Return on the first row creates the worktree with just the session tag;
        -- "Edit tags…" opens the multi-select below.
        local go = rex.ui.pick{
          title = "Create " .. name,
          items = {
            { id = "create", title = "Create worktree",
              subtitle = session_tag ~= "" and ("tag: " .. session_tag) or "no tags", icon = "plus" },
            { id = "edit", title = "Edit tags…", icon = "tag" },
          },
        }
        if go == nil then return end
        if go == "create" then
          if session_tag ~= "" then chosen[#chosen + 1] = session_tag end
        else
          local items = {}
          if session_tag ~= "" then
            items[#items + 1] = { id = session_tag, title = session_tag, icon = "tag",
              subtitle = "this session", selected = true }
          end
          for _, tc in ipairs(tag_counts(read_tags(tags_file))) do
            if tc.tag ~= session_tag then
              items[#items + 1] = { id = tc.tag, title = tc.tag, icon = "tag",
                subtitle = tc.count .. (tc.count == 1 and " worktree" or " worktrees") }
            end
          end
          items[#items + 1] = { id = "__new__", title = "New tag…", icon = "plus", subtitle = "tick to type a new tag" }
          local picked = rex.ui.pick{
            title = "Tags for " .. name, placeholder = "Filter tags",
            multiple = true, confirm = "Create worktree", items = items,
          }
          if picked == nil then return end
          for _, t in ipairs(picked) do
            if t == "__new__" then
              local typed = rex.ui.input{ title = "New tag", placeholder = "letters, digits, - _ .", confirm = "Add tag" }
              if typed == nil then return end
              if typed ~= "" then chosen[#chosen + 1] = valid_tag(typed) end
            else
              chosen[#chosen + 1] = t
            end
          end
        end
      end

      local path = prefix .. repo .. "/" .. name
      if reuse then
        git("worktree", "add", path, name)
      else
        local fetched = rex.exec({ "git", "-C", repo_dir, "fetch", "origin", base }, { timeout = 90 })
        if fetched == nil or not fetched.ok then
          -- Don't fail: warn, then branch from the origin/<base> we already have.
          local reason = ((fetched and fetched.stderr or "no response"):gsub("%s+$", ""))
          if git_in(repo_dir, "rev-parse", "--verify", "--quiet", "origin/" .. base) == nil then
            error("couldn't fetch origin/" .. base .. " and there's no local copy: " .. reason, 0)
          end
          local go = rex.ui.pick{
            title = "⚠ Couldn't fetch origin/" .. base .. " - it may be behind",
            items = {
              { id = "go",     title = "Create from the existing origin/" .. base, subtitle = reason:match("[^\n]+") or reason, icon = "branch" },
              { id = "cancel", title = "Cancel", icon = "clock" },
            },
          }
          if go ~= "go" then return end
        end
        -- --no-track: the new branch shouldn't push to or pull from main.
        git("worktree", "add", "--no-track", "-b", name, path, "origin/" .. base)
      end

      if #chosen > 0 then
        local map = read_tags(tags_file)
        map[path] = map[path] or {}
        for _, t in ipairs(chosen) do
          if not has(map[path], t) then map[path][#map[path] + 1] = t end
        end
        write_tags(tags_file, map)
      end

      -- Remember the repo, most recently used first.
      local ordered = { top }
      for _, p in ipairs(saved) do if p ~= top then ordered[#ordered + 1] = p end end
      write_repos(repos_file, ordered)

      rex.session.new_window{
        session_id   = session_id,
        window_label = name,
        layout = rex.layout.block{
          flavor  = "com.superlogical.terminal.shell",
          options = { cwd = path },
        },
      }
      return { path = path, branch = name, base = base }
    end,
  }

  -- If the focused pane is in one of our worktrees, ask whether to delete the
  -- folder. Returns true when it's OK to close, false to abort.
  local function confirm_worktree_close()
    local top = git_in(pane_cwd(), "rev-parse", "--show-toplevel")
    if top == nil or top:sub(1, #prefix) ~= prefix then return true end

    local choice = rex.ui.pick{
      title = "Close worktree: " .. top:sub(#prefix + 1),
      items = {
        { id = "remove", title = "Remove worktree folder and close", icon = "folder" },
        { id = "keep",   title = "Close, keep worktree folder",      icon = "tag" },
      },
    }
    if choice == nil then return false end
    if choice == "keep" then return true end

    return remove_worktree(top)
  end

  -- Edit one worktree's tags. Its own tags come first (select one to remove it), then the
  -- other existing tags (select to add) and "New tag…". The list reopens after each change;
  -- Esc finishes. `tags` is the loaded map, updated and saved. Returns "back" for ".." when
  -- with_back is set.
  local function tag_menu(path, tags, with_back)
    local name, repo = path:match("([^/]+)$"), path:match("([^/]+)/[^/]+$")
    while true do
      local current = tags[path] or {}
      local items = {}
      if with_back then items[1] = { id = "__back__", title = "..", subtitle = name, icon = "folder" } end
      for _, t in ipairs(current) do
        items[#items + 1] = { id = t, title = t, icon = "tag", detail = "on this worktree",
          subtitle = "select to remove" }
      end
      for _, tc in ipairs(tag_counts(tags)) do
        if not has(current, tc.tag) then
          items[#items + 1] = { id = tc.tag, title = tc.tag, icon = "tag",
            subtitle = "select to add  ·  " .. tc.count .. (tc.count == 1 and " worktree" or " worktrees") }
        end
      end
      items[#items + 1] = { id = "__new__", title = "New tag…", icon = "plus" }

      local title = #current > 0 and ("Tags: " .. table.concat(current, ", "))
                                  or ("No tags on " .. repo .. " / " .. name)
      local tag = rex.ui.pick{ title = title, placeholder = "Filter tags", items = items }
      if tag == nil then return end
      if tag == "__back__" then return "back" end
      if tag == "__new__" then
        tag = rex.ui.input{ title = "New tag for " .. name, placeholder = "letters, digits, - _ .", confirm = "Add tag" }
        if tag == nil or tag == "" then return end
        if tag:find("[^%w_.%-]") then error("tags can use letters, digits, - _ . only", 0) end
        tag = tag:lower() -- tags are lowercase, so "Kong" and "kong" are one tag
      end

      local list, kept = tags[path] or {}, {}
      if has(list, tag) then
        for _, t in ipairs(list) do if t ~= tag then kept[#kept + 1] = t end end
      else
        kept = list
        kept[#kept + 1] = tag
      end
      tags[path] = #kept > 0 and kept or nil
      write_tags(tags_file, tags)
    end
  end

  -- Tag the worktree the focused pane is in.
  rex.action{
    name  = "tag_worktree",
    category = "rex-worktrees",
    title = "rex-worktrees: Tag This Worktree…",
    run   = function(ctx, args)
      local top = git_in(pane_cwd(), "rev-parse", "--show-toplevel")
      if top == nil or top:sub(1, #prefix) ~= prefix or not top:sub(#prefix + 1):find("^[^/]+/[^/]+$") then
        error("this pane isn't in a worktree under " .. root, 0)
      end
      tag_menu(top, read_tags(tags_file), false)
    end,
  }

  rex.action{
    name  = "explore_worktrees",
    category = "rex-worktrees",
    title = "rex-worktrees: Explore Worktrees…",
    run   = function(ctx, args)
      -- Worktrees live at <root>/<repo>/<name>.
      local r = rex.exec({ "find", root, "-mindepth", "2", "-maxdepth", "2", "-type", "d", "-print0" })
      local paths = {}
      if r and r.ok then
        for p in r.stdout:gmatch("[^%z]+") do paths[#paths + 1] = p end
      end
      if #paths == 0 then error("no worktrees under " .. root, 0) end
      table.sort(paths)
      local tags = read_tags(tags_file)

      local function leaf(p) return p:match("([^/]+)$") end
      local function repo_of(p) return p:match("([^/]+)/[^/]+$") end

      -- The tab for a worktree in the current session (matched by label), if open.
      local function open_window(path)
        local view = rex.session.view{}
        for _, w in ipairs(view and view.windows or {}) do
          if w.label == leaf(path) then return w.window_id end
        end
      end

      -- Jump to the worktree's tab, or open one. Returns the window id.
      local function open_path(path, focus)
        local wid = open_window(path)
        if wid then
          if focus then rex.session.focus_window{ window_id = wid } end
          return wid
        end
        local w, err = rex.session.new_window{
          focus        = focus,
          window_label = leaf(path),
          layout = rex.layout.block{
            flavor  = "com.superlogical.terminal.shell",
            options = { cwd = path },
          },
        }
        if w == nil then error(err or "can't open a tab", 0) end
        return w.window_id
      end

      local function subtitle_of(p)
        local branch = git_in(p, "branch", "--show-current")
        local text = (branch ~= nil and branch ~= "" and branch or "detached") .. "  ·  " .. p
        if tags[p] then text = "[" .. table.concat(tags[p], ", ") .. "]  " .. text end
        return text
      end

      local function is_dirty(p) return (git_in(p, "status", "--porcelain") or "") ~= "" end

      -- Open, rename, tag or delete one worktree.
      local function worktree_menu(path)
        local name, repo = leaf(path), repo_of(path)
        local what = rex.ui.pick{
          title = repo .. " / " .. name,
          items = {
            { id = "__back__", title = "..", subtitle = repo, icon = "folder" },
            { id = "open",   title = "Open",    icon = "terminal" },
            { id = "rename", title = "Rename…", icon = "tag" },
            { id = "tag",    title = "Tag…",    icon = "tag" },
            { id = "delete", title = "Delete…", icon = "gear" },
          },
        }
        if what == nil then return end
        if what == "__back__" then return "back" end

        if what == "open" then
          open_path(path, true)

        elseif what == "tag" then
          return tag_menu(path, tags, true)

        elseif what == "rename" then
          local main = main_repo(path)
          local branch = git_in(path, "branch", "--show-current")
          local new, problem = nil, nil
          while true do
            new = rex.ui.input{
              title   = problem and ("⚠ " .. problem .. ". Pick another name") or ("Rename " .. name),
              value   = new or name,
              confirm = "Rename",
            }
            if new == nil or new == "" or new == name then return end
            problem = nil
            if is_folder(prefix .. repo .. "/" .. new) then
              problem = "'" .. new .. "' already exists in " .. repo
            elseif branch == name then
              -- The branch is renamed along with the folder, so its new name must be free.
              local bp, exists = branch_problem(main, new)
              problem = bp or (exists and ("branch '" .. new .. "' already exists") or nil)
            end
            if not problem then break end
          end
          local wid = open_window(path)
          local newpath = prefix .. repo .. "/" .. new
          if branch == name then
            local _, err = git_in(path, "branch", "-m", name, new)
            if err then error(err, 0) end
          end
          local _, err = git_in(main, "worktree", "move", path, newpath)
          if err then
            if branch == name then git_in(path, "branch", "-m", new, name) end -- undo
            error(err, 0)
          end
          if tags[path] then
            tags[newpath], tags[path] = tags[path], nil
            write_tags(tags_file, tags)
          end
          if wid then rex.session.set_window_label{ window_id = wid, label = new } end

        elseif what == "delete" then
          local branch = git_in(path, "branch", "--show-current")
          local items = {
            { id = "__back__", title = "..", subtitle = name, icon = "folder" },
            { id = "folder", title = "Remove worktree folder", icon = "folder" },
          }
          if branch and branch ~= "" then
            items[#items + 1] = { id = "both", title = "Remove folder and delete branch '" .. branch .. "'", icon = "branch" }
          end
          items[#items + 1] = { id = "cancel", title = "Cancel", icon = "clock" }
          local how = rex.ui.pick{ title = "Delete " .. repo .. " / " .. name, items = items }
          if how == nil or how == "cancel" then return end
          if how == "__back__" then return "back" end

          local main = main_repo(path)
          if not remove_worktree(path) then return end
          local wid = open_window(path)
          local warn
          if how == "both" then
            local _, err = git_in(main, "branch", "-d", branch)
            if err then warn = "folder removed, branch '" .. branch .. "' kept: " .. err end
          end
          if tags[path] then tags[path] = nil; write_tags(tags_file, tags) end
          if wid then rex.session.close_window{ window_id = wid } end
          if warn then error(warn, 0) end
        end
      end

      -- Level 1: by repo, or by tag (only offered once something is tagged). ".." on a
      -- list goes back one step; at the top of a mode it returns to this choice.
      local has_modes = next(tags) ~= nil
      while true do
        local mode = "repo"
        if has_modes then
          mode = rex.ui.pick{
            title = "Explore worktrees",
            items = {
              { id = "repo", title = "By repo", icon = "folder" },
              { id = "tag",  title = "By tag",  icon = "tag" },
            },
          }
          if mode == nil then return end
        end

        if mode == "repo" then
          local repos, order = {}, {}
          for _, p in ipairs(paths) do
            local repo = repo_of(p)
            if not repos[repo] then repos[repo] = {}; order[#order + 1] = repo end
            table.insert(repos[repo], p)
          end
          local up = false
          while not up do
            local repo_items = {}
            if has_modes then
              repo_items[#repo_items + 1] = { id = "__back__", title = "..", subtitle = "by repo / by tag", icon = "folder" }
            end
            for _, repo in ipairs(order) do
              local n = #repos[repo]
              repo_items[#repo_items + 1] = { id = repo, title = repo, icon = "folder",
                subtitle = n .. (n == 1 and " worktree" or " worktrees") }
            end
            local repo = rex.ui.pick{ title = "Worktrees: choose a repo", placeholder = "Filter repos", items = repo_items }
            if repo == nil then return end
            if repo == "__back__" then break end

            while true do
              local items = { { id = "__back__", title = "..", subtitle = "all repos", icon = "folder" } }
              for _, p in ipairs(repos[repo]) do
                items[#items + 1] = { id = p, title = leaf(p), subtitle = subtitle_of(p),
                  detail = is_dirty(p) and "changes" or nil, icon = "branch" }
              end
              local choice = rex.ui.pick{ title = repo .. ": choose a worktree", placeholder = "Filter worktrees", items = items }
              if choice == nil then return end
              if choice == "__back__" then break end
              local res = worktree_menu(choice)
              if res ~= "back" then return res end
            end
          end

        else
          -- By tag.
          local done = false
          while not done do
            local tag_items = { { id = "__back__", title = "..", subtitle = "by repo / by tag", icon = "folder" } }
            for _, tc in ipairs(tag_counts(tags)) do
              tag_items[#tag_items + 1] = { id = tc.tag, title = tc.tag, icon = "tag",
                subtitle = tc.count .. (tc.count == 1 and " worktree" or " worktrees") }
            end
            local tag = rex.ui.pick{ title = "Worktrees: choose a tag", placeholder = "Filter tags", items = tag_items }
            if tag == nil then return end
            if tag == "__back__" then break end

            while true do
              local members = {}
              for _, p in ipairs(paths) do
                if tags[p] and has(tags[p], tag) then members[#members + 1] = p end
              end
              local items = {
                { id = "__back__",   title = "..",                               subtitle = "all tags", icon = "folder" },
                { id = "__open__",   title = "Open all (" .. #members .. ")",    icon = "terminal" },
                { id = "__delete__", title = "Delete all… (" .. #members .. ")", icon = "gear" },
              }
              for _, p in ipairs(members) do
                items[#items + 1] = { id = p, title = repo_of(p) .. " / " .. leaf(p), subtitle = subtitle_of(p), icon = "branch" }
              end
              local choice = rex.ui.pick{ title = "Tag '" .. tag .. "'", placeholder = "Filter worktrees", items = items }
              if choice == nil then return end
              if choice == "__back__" then break end

              if choice == "__open__" then
                local first
                for _, p in ipairs(members) do
                  local wid = open_path(p, false)
                  first = first or wid
                end
                if first then rex.session.focus_window{ window_id = first } end
                return
              elseif choice == "__delete__" then
                -- Every member starts ticked; untick what to keep. Folders only, branches stay.
                local rows = {}
                for _, p in ipairs(members) do
                  rows[#rows + 1] = { id = p, title = repo_of(p) .. " / " .. leaf(p), subtitle = p,
                    detail = is_dirty(p) and "changes" or nil, icon = "branch", selected = true }
                end
                local chosen = rex.ui.pick{
                  title = "Delete '" .. tag .. "' worktrees (folders only, branches stay)",
                  multiple = true, confirm = "Delete selected", items = rows,
                }
                if chosen == nil or #chosen == 0 then return end
                local removed, kept = 0, 0
                for _, p in ipairs(chosen) do
                  if remove_worktree(p) then -- asks before forcing a dirty one
                    removed = removed + 1
                    local wid = open_window(p)
                    if wid then rex.session.close_window{ window_id = wid } end
                    tags[p] = nil
                  else
                    kept = kept + 1
                  end
                end
                write_tags(tags_file, tags)
                return { removed = removed, kept = kept }
              else
                local res = worktree_menu(choice)
                if res ~= "back" then return res end
              end
            end
          end
        end

        if not has_modes then return end -- ".." from the only mode: nowhere further back
      end
    end,
  }

  -- A worktree's last pane closes the tab, so ask then; otherwise close the pane.
  rex.action{
    name  = "close_pane",
    category = "rex-worktrees",
    title = "rex-worktrees: Close Pane (ask to remove worktree)",
    run   = function(ctx, args)
      local window_id, count = current_window(ctx.block_id)
      if window_id and count == 1 then
        if not confirm_worktree_close() then return end
        return rex.session.close_window{ window_id = window_id }
      end
      rex.client.queue("pane.close")
    end,
  }

  if keys.new        then rex.bind(keys.new,        "new_worktree") end
  if keys.explore    then rex.bind(keys.explore,    "explore_worktrees") end
  if keys.tag        then rex.bind(keys.tag,        "tag_worktree")      end
  if keys.close_pane then rex.bind(keys.close_pane, "close_pane")   end -- replaces built-in Close
end

return M
