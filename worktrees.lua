-- rex-worktrees: Git worktrees for Rex.
--   New Worktree…   branch off the focused pane's current branch, open it in a named tab
--   Close Tab / Close Pane   ask to remove the worktree folder before closing its tab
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

local function expand(p) return (p:gsub("^~", HOME):gsub("/+$", "")) end

-- Saved projects: one absolute repo path per line.
local function read_projects(file)
  local list, f = {}, io.open(file, "r")
  if f then
    for line in f:lines() do
      if line ~= "" then list[#list + 1] = line end
    end
    f:close()
  end
  return list
end

local function write_projects(file, list)
  local f, err = io.open(file, "w")
  if not f then error("can't write " .. file .. ": " .. tostring(err), 0) end
  f:write(table.concat(list, "\n"), #list > 0 and "\n" or "")
  f:close()
end

local function has(list, v)
  for _, x in ipairs(list) do if x == v then return true end end
  return false
end

function M.setup(opts)
  opts = opts or {}
  local keys = {
    new       = "alt+cmd+n",
    close_tab = "alt+cmd+w",
    close_pane = "cmd+w",
  }
  for k, v in pairs(opts.keys or {}) do keys[k] = v end -- false binds nothing

  local root = (opts.worktrees or os.getenv("REX_WORKTREES")
    or (os.getenv("HOME") .. "/.rex/worktrees")):gsub("^~", os.getenv("HOME")):gsub("/+$", "")
  local prefix = root .. "/"
  local projects_file = expand(opts.projects or os.getenv("REX_WORKTREE_PROJECTS")
    or (HOME .. "/.config/rex/worktree-projects.txt"))

  rex.action{
    name  = "new_worktree",
    title = "Git: New Worktree…",
    args  = { name = "string?", project = "string?" },
    run   = function(ctx, args)
      -- Which repo: the focused pane's, or one from the saved project list.
      local project = args.project and expand(args.project)
      local saved = read_projects(projects_file)
      if not project then
        local ok, pane = pcall(pane_cwd)
        local current = ok and git_in(pane, "rev-parse", "--show-toplevel") or nil
        if #saved == 0 and current then
          project = current
        else
          local items = {}
          if current then
            items[#items + 1] = { id = current, title = current:match("([^/]+)$"),
              subtitle = "current pane", icon = "branch" }
          end
          for _, p in ipairs(saved) do
            if p ~= current then
              items[#items + 1] = { id = p, title = p:match("([^/]+)$"), subtitle = p, icon = "folder" }
            end
          end
          items[#items + 1] = { id = "__add_project__", title = "Add project…", icon = "plus" }
          local picked = rex.ui.pick{ title = "Worktree for which project?", items = items }
          if picked == nil then return end
          if picked == "__add_project__" then
            local typed = rex.ui.input{ title = "Project path", placeholder = "~/code/my-repo",
              confirm = "Add project" }
            if typed == nil or typed == "" then return end
            local top, err = git_in(expand(typed), "rev-parse", "--show-toplevel")
            if top == nil then error("not a git repo: " .. err, 0) end
            if not has(saved, top) then
              saved[#saved + 1] = top
              write_projects(projects_file, saved)
            end
            picked = top
          end
          project = picked
        end
      end

      local function git(...)
        local out, err = git_in(project, ...)
        if out == nil then error(err, 0) end
        return out
      end

      local top  = git("rev-parse", "--show-toplevel")
      local base = git("branch", "--show-current")
      if base == "" then error("detached HEAD: check out a branch first", 0) end
      local repo = top:match("([^/]+)$")

      local name = args.name or rex.ui.input{
        title       = "New worktree from " .. base,
        placeholder = "feature-name",
        confirm     = "Create worktree",
      }
      if name == nil or name == "" then return end

      -- Which session gets the tab; the current one is listed first.
      local listed = rex.call("session.list", {})
      local items = {}
      for _, s in ipairs(listed and listed.sessions or {}) do
        local item = { id = s.session_id, title = s.label or s.session_id, icon = "folder" }
        if s.session_id == ctx.session_id then
          item.subtitle = "current"
          table.insert(items, 1, item)
        else
          items[#items + 1] = item
        end
      end
      local session_id = ctx.session_id
      if #items > 1 then
        session_id = rex.ui.pick{ title = "Open tab in which session?", items = items }
        if session_id == nil then return end
      end

      local path = prefix .. repo .. "/" .. name
      git("worktree", "add", "-b", name, path, base)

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

    -- Run from the main checkout: git won't remove the worktree it's standing in.
    local common = git_in(top, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if common == nil then error("can't find the main repo", 0) end
    local main = common:gsub("/%.git/?$", "")

    local _, err = git_in(main, "worktree", "remove", top)
    if err then
      local force = rex.ui.pick{
        title = "Worktree has changes or untracked files",
        items = {
          { id = "force",  title = "Force remove (discards changes)", icon = "gear" },
          { id = "cancel", title = "Cancel, keep it open",            icon = "clock" },
        },
      }
      if force ~= "force" then return false end
      local _, err2 = git_in(main, "worktree", "remove", "--force", top)
      if err2 then error(err2, 0) end
    end
    return true
  end

  rex.action{
    name  = "close_tab",
    title = "Close Tab (ask to remove worktree)",
    run   = function(ctx, args)
      local window_id = current_window(ctx.block_id)
      if not window_id then error("can't find this tab", 0) end
      if not confirm_worktree_close() then return end
      rex.session.close_window{ window_id = window_id }
    end,
  }

  -- A worktree's last pane closes the tab, so ask then; otherwise close the pane.
  rex.action{
    name  = "close_pane",
    title = "Close Pane (ask to remove worktree)",
    run   = function(ctx, args)
      local window_id, count = current_window(ctx.block_id)
      if window_id and count == 1 then
        if not confirm_worktree_close() then return end
        return rex.session.close_window{ window_id = window_id }
      end
      rex.client.queue("pane.close")
    end,
  }

  rex.action{
    name  = "remove_worktree_project",
    title = "Git: Remove Worktree Project…",
    run   = function(ctx, args)
      local saved = read_projects(projects_file)
      if #saved == 0 then error("no saved projects", 0) end
      local items = {}
      for _, p in ipairs(saved) do
        items[#items + 1] = { id = p, title = p:match("([^/]+)$"), subtitle = p, icon = "folder" }
      end
      local picked = rex.ui.pick{ title = "Forget which project? (folder is kept)", items = items }
      if picked == nil then return end
      local kept = {}
      for _, p in ipairs(saved) do if p ~= picked then kept[#kept + 1] = p end end
      write_projects(projects_file, kept)
    end,
  }

  if keys.new        then rex.bind(keys.new,        "new_worktree") end
  if keys.close_tab  then rex.bind(keys.close_tab,  "close_tab")    end -- replaces built-in Close Tab
  if keys.close_pane then rex.bind(keys.close_pane, "close_pane")   end -- replaces built-in Close
end

return M
