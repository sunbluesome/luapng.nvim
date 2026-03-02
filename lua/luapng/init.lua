local M = {}

local renderer = require("luapng.renderer")
local kitty = require("luapng.kitty")

local config = {
  max_width = 80,
  max_height = 40,
  auto_render = true,
  filetypes = { "markdown" },
  debounce_ms = 300,
}

-- Per-buffer state: bufnr -> { enabled, images, ns_id, augroup, timer }
local buf_states = {}

local global_enabled = false

--- Get or initialize per-buffer state.
---@param bufnr integer
---@return table
local function get_state(bufnr)
  if not buf_states[bufnr] then
    buf_states[bufnr] = {
      enabled = true,
      images = {},
      ns_id = vim.api.nvim_create_namespace("luapng_" .. bufnr),
      augroup = nil,
      timer = nil,
    }
  end
  return buf_states[bufnr]
end

--- Enable rendering for a specific buffer.
---@param bufnr? integer Defaults to current buffer
function M.enable_buffer(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = get_state(bufnr)
  state.enabled = true

  renderer.setup_autocmds(bufnr, state, config)

  -- Defer initial render+place to avoid TTY escape sequence corruption.
  -- During buffer load, Neovim's TUI thread writes heavily to stdout;
  -- kitty.transmit() escape sequences can get interleaved and corrupted.
  vim.defer_fn(function()
    if vim.api.nvim_buf_is_valid(bufnr) and state.enabled then
      renderer.render(bufnr, state, config)
      renderer.place_visible(bufnr, state)
    end
  end, 200)
end

--- Disable rendering for a specific buffer.
---@param bufnr? integer Defaults to current buffer
function M.disable_buffer(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = buf_states[bufnr]
  if not state then
    return
  end

  renderer.clear_placements(bufnr, state)

  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
    state.augroup = nil
  end

  if state.timer and not state.timer:is_closing() then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end

  state.enabled = false
end

--- Set up global autocommands for automatic activation on filetype.
local function setup_global_autocmds()
  local group = vim.api.nvim_create_augroup("luapng_global", { clear = true })

  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = config.filetypes,
    callback = function(args)
      if global_enabled then
        M.enable_buffer(args.buf)
      end
    end,
  })
end

--- Enable the plugin globally.
function M.enable()
  global_enabled = true
  setup_global_autocmds()

  -- Activate on already-open matching buffers
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) then
      local ft = vim.bo[bufnr].filetype
      if vim.tbl_contains(config.filetypes, ft) then
        M.enable_buffer(bufnr)
      end
    end
  end
end

--- Disable the plugin globally.
function M.disable()
  global_enabled = false

  for bufnr, _ in pairs(buf_states) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      M.disable_buffer(bufnr)
    end
  end
  buf_states = {}

  pcall(vim.api.nvim_del_augroup_by_name, "luapng_global")
end

--- Toggle the plugin globally.
function M.toggle()
  if global_enabled then
    M.disable()
    vim.notify("[luapng] Disabled", vim.log.levels.INFO)
  else
    M.enable()
    vim.notify("[luapng] Enabled", vim.log.levels.INFO)
  end
end

--- Initialize the plugin with user options.
---@param opts? table User configuration overrides
function M.setup(opts)
  config = vim.tbl_deep_extend("force", config, opts or {})

  -- Allow explicit terminal override (e.g. inside Docker where env vars are unavailable).
  if config.terminal then
    kitty.set_terminal(config.terminal)
  end

  if not kitty.detect_protocol() then
    vim.notify("[luapng] No supported image protocol detected. Plugin disabled.", vim.log.levels.WARN)
    return
  end

  if config.auto_render then
    M.enable()
  end
end

return M
