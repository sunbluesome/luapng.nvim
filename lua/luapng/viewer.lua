local M = {}

local kitty = require("luapng.kitty")
local png = require("luapng.png")
local parser = require("luapng.parser")

local ZOOM_STEP = 1.5
local MIN_ZOOM = 1.0
local MAX_ZOOM = 16.0
local STATUS_HL = "Comment"
local STATUS_NS = vim.api.nvim_create_namespace("luapng_viewer_status")

---@class LuapngViewerState
---@field winid integer
---@field bufnr integer
---@field image_id integer
---@field abs_path string
---@field img_w integer
---@field img_h integer
---@field win_cols integer
---@field win_rows integer
---@field zoom number
---@field pan_x number
---@field pan_y number
---@field src_bufnr integer|nil Source buffer for image navigation
---@field label string|nil Custom label for status bar (replaces filename)

---@type LuapngViewerState|nil
local state = nil

--- Calculate floating window geometry (80% of editor, centered).
---@return integer width, integer height, integer row, integer col
local function calc_window_geometry(opts)
  local editor_w = vim.o.columns
  local editor_h = vim.o.lines - 2
  local win_w = (opts and opts.width) or math.floor(editor_w * 0.8)
  local win_h = (opts and opts.height) or math.floor(editor_h * 0.8)
  win_w = math.max(10, math.min(win_w, editor_w - 2))
  win_h = math.max(5, math.min(win_h, editor_h - 2))
  local win_row = math.floor((editor_h - win_h) / 2)
  local win_col = math.floor((editor_w - win_w) / 2)
  return win_w, win_h, win_row, win_col
end

--- Calculate viewport (source rect + display size) for the current zoom/pan state.
--- At zoom=1.0 the image fits in the window (contain). As zoom increases,
--- the display area expands toward filling the entire window, and the source
--- crop adjusts to match the window's aspect ratio.
---@param s LuapngViewerState
---@return integer src_x, integer src_y, integer src_w, integer src_h
---@return integer dest_cols, integer dest_rows, integer offset_col, integer offset_row
local function calc_viewport(s)
  local cell_aspect = kitty.cell_aspect()
  local img_ratio = s.img_w / s.img_h

  -- Base "contain" display size at zoom=1.0
  -- Calculate rows first (coarser granularity), then derive cols for best aspect ratio
  local base_rows = math.floor(s.win_cols / img_ratio / cell_aspect + 0.5)
  if base_rows > s.win_rows then
    base_rows = s.win_rows
  end
  local base_cols = math.min(math.floor(base_rows * img_ratio * cell_aspect + 0.5), s.win_cols)
  base_cols = math.max(1, math.min(base_cols, s.win_cols))
  base_rows = math.max(1, math.min(base_rows, s.win_rows))

  -- Scale display by zoom, cap at window bounds
  local dest_cols = math.max(1, math.min(math.floor(base_cols * s.zoom), s.win_cols))
  local dest_rows = math.max(1, math.min(math.floor(base_rows * s.zoom), s.win_rows))

  -- Fraction of source image visible in each dimension
  local frac_x = dest_cols / (base_cols * s.zoom)
  local frac_y = dest_rows / (base_rows * s.zoom)

  local src_w = math.max(1, math.min(math.floor(s.img_w * frac_x), s.img_w))
  local src_h = math.max(1, math.min(math.floor(s.img_h * frac_y), s.img_h))

  -- Pan clamping
  local max_x = s.img_w - src_w
  local max_y = s.img_h - src_h
  local src_x = math.max(0, math.min(math.floor(s.pan_x), max_x))
  local src_y = math.max(0, math.min(math.floor(s.pan_y), max_y))
  s.pan_x = src_x
  s.pan_y = src_y

  -- Center display in window
  local offset_col = math.floor((s.win_cols - dest_cols) / 2)
  local offset_row = math.floor((s.win_rows - dest_rows) / 2)

  return src_x, src_y, src_w, src_h, dest_cols, dest_rows, offset_col, offset_row
end

--- Render the image in the floating window.
---@param s LuapngViewerState
local function render_viewer(s)
  if not s or not vim.api.nvim_win_is_valid(s.winid) then
    return
  end

  local src_x, src_y, src_w, src_h, dest_cols, dest_rows, offset_col, offset_row = calc_viewport(s)

  local win_pos = vim.api.nvim_win_get_position(s.winid)
  local screen_row = win_pos[1] + 2 + offset_row
  local screen_col = win_pos[2] + 2 + offset_col

  -- Redraw outside the sync block to avoid TUI output interfering with
  -- Kitty Graphics escape sequences (especially via PTY forwarding in containers).
  vim.cmd("redraw")
  kitty.sync_start()
  kitty.delete_placements(s.image_id)
  -- Use simple place() when showing the full image (no crop).
  -- place_crop() uses source rectangle params (x,y,w,h) which some
  -- terminals (e.g. Ghostty) may not support.
  if src_x == 0 and src_y == 0 and src_w >= s.img_w and src_h >= s.img_h then
    kitty.place(s.image_id, screen_row, screen_col, dest_cols, dest_rows)
  else
    kitty.place_crop(
      s.image_id,
      screen_row, screen_col,
      src_x, src_y, src_w, src_h,
      dest_cols, dest_rows
    )
  end
  kitty.sync_end()
end

--- Update status text overlay.
---@param s LuapngViewerState
local function update_status(s)
  vim.api.nvim_buf_clear_namespace(s.bufnr, STATUS_NS, 0, -1)

  local zoom_pct = math.floor(s.zoom * 100)
  local index_str = ""
  if s.src_bufnr and vim.api.nvim_buf_is_valid(s.src_bufnr) then
    local images = parser.scan_buffer(s.src_bufnr)
    for i, img in ipairs(images) do
      if img.abs_path == s.abs_path then
        index_str = string.format(" [%d/%d]", i, #images)
        break
      end
    end
  end
  local display_name = s.label or vim.fn.fnamemodify(s.abs_path, ":t")
  local text = string.format(
    " %s | %dx%d | %d%%%s | +/-:zoom hjkl:pan HL:prev/next 0:fit q:close",
    display_name,
    s.img_w, s.img_h, zoom_pct, index_str
  )

  local last_line = vim.api.nvim_buf_line_count(s.bufnr) - 1
  vim.api.nvim_buf_set_extmark(s.bufnr, STATUS_NS, last_line, 0, {
    virt_text = { { text, STATUS_HL } },
    virt_text_pos = "overlay",
  })
end

--- Set up keymaps for the viewer buffer.
---@param bufnr integer
local function setup_keymaps(bufnr)
  local opts = { buffer = bufnr, nowait = true, silent = true }

  vim.keymap.set("n", "q", function() M.close() end, opts)
  vim.keymap.set("n", "<Esc>", function() M.close() end, opts)

  vim.keymap.set("n", "+", function() M.zoom_in() end, opts)
  vim.keymap.set("n", "=", function() M.zoom_in() end, opts)
  vim.keymap.set("n", "-", function() M.zoom_out() end, opts)

  -- iTerm2 inverts vertical pan direction relative to other terminals
  local dy = kitty.terminal() == "iterm" and -1 or 1

  vim.keymap.set("n", "h", function() M.pan(-1, 0) end, opts)
  vim.keymap.set("n", "l", function() M.pan(1, 0) end, opts)
  vim.keymap.set("n", "j", function() M.pan(0, dy) end, opts)
  vim.keymap.set("n", "k", function() M.pan(0, -dy) end, opts)

  vim.keymap.set("n", "H", function() M.prev_image() end, opts)
  vim.keymap.set("n", "L", function() M.next_image() end, opts)

  vim.keymap.set("n", "0", function() M.fit() end, opts)
  vim.keymap.set("n", "f", function() M.fit() end, opts)
end

--- Set up autocmds for the viewer.
---@param bufnr integer
local function setup_autocmds(bufnr)
  local group = vim.api.nvim_create_augroup("luapng_viewer", { clear = true })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function()
      M.close()
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      if state and vim.api.nvim_win_is_valid(state.winid) then
        local win_w, win_h, win_row, win_col = calc_window_geometry()
        vim.api.nvim_win_set_config(state.winid, {
          relative = "editor",
          width = win_w,
          height = win_h,
          row = win_row,
          col = win_col,
        })
        state.win_cols = win_w
        state.win_rows = win_h
        render_viewer(state)
      end
    end,
  })
end

--- Detect a PNG image reference at or near the cursor.
---@return string|nil abs_path, integer|nil bufnr
function M.detect_image_at_cursor()
  local bufnr = vim.api.nvim_get_current_buf()
  local cursor_lnum = vim.api.nvim_win_get_cursor(0)[1] - 1
  local base_dir = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ":h")

  local start_lnum = math.max(0, cursor_lnum - 50)
  local lines = vim.api.nvim_buf_get_lines(bufnr, start_lnum, cursor_lnum + 1, false)

  for i = #lines, 1, -1 do
    local line = lines[i]
    local lnum = start_lnum + i - 1
    local found = parser.parse_line(line, lnum, base_dir)
    if #found > 0 then
      return found[1].abs_path, bufnr
    end
  end

  return nil, nil
end

--- Open the floating image viewer.
---@param abs_path string Absolute path to PNG file
---@param opts? integer|table  Source bufnr (integer) or options table { width?, height?, src_bufnr? }
function M.open(abs_path, opts)
  if state then
    M.close()
  end

  local png_info, err = png.read_header(abs_path)
  if not png_info then
    vim.notify("[luapng] " .. err, vim.log.levels.ERROR)
    return
  end

  -- Normalise opts: accept integer (legacy src_bufnr) or table.
  local src_bufnr
  local win_opts
  if type(opts) == "number" then
    src_bufnr = opts
    win_opts = nil
  elseif type(opts) == "table" then
    src_bufnr = opts.src_bufnr
    win_opts = opts
  end

  local win_w, win_h, win_row, win_col = calc_window_geometry(win_opts)

  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].buftype = "nofile"

  local empty_lines = {}
  for _ = 1, win_h do
    empty_lines[#empty_lines + 1] = ""
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, empty_lines)

  local title = nil
  if win_opts and win_opts.title ~= nil then
    title = win_opts.title  -- false to hide, string to override
  end
  if title == nil then
    title = " " .. vim.fn.fnamemodify(abs_path, ":t") .. " "
  end

  local win_config = {
    relative = "editor",
    width = win_w,
    height = win_h,
    row = win_row,
    col = win_col,
    style = "minimal",
    border = "rounded",
    zindex = 50,
  }
  if title and title ~= false then
    win_config.title = title
    win_config.title_pos = "center"
  end

  local winid = vim.api.nvim_open_win(bufnr, true, win_config)

  local image_id = kitty.next_id()
  kitty.smart_transmit(image_id, abs_path)

  state = {
    winid = winid,
    bufnr = bufnr,
    image_id = image_id,
    abs_path = abs_path,
    img_w = png_info.width,
    img_h = png_info.height,
    win_cols = win_w,
    win_rows = win_h,
    zoom = 1.0,
    pan_x = 0,
    pan_y = 0,
    src_bufnr = src_bufnr,
    label = win_opts and win_opts.label or nil,
  }

  setup_keymaps(bufnr)
  setup_autocmds(bufnr)
  update_status(state)

  vim.schedule(function()
    render_viewer(state)
  end)
end

--- Close the viewer and clean up.
function M.close()
  if not state then
    return
  end

  local s = state
  state = nil

  if s.image_id then
    kitty.delete(s.image_id)
  end

  if vim.api.nvim_win_is_valid(s.winid) then
    vim.api.nvim_win_close(s.winid, true)
  end

  pcall(vim.api.nvim_del_augroup_by_name, "luapng_viewer")

  vim.schedule(function()
    vim.cmd("doautocmd CursorMoved")
  end)
end

--- Zoom by the given factor (toward/from viewport center).
---@param factor number >1 to zoom in, <1 to zoom out
function M.zoom(factor)
  if not state then return end
  local s = state

  local old_vw = s.img_w / s.zoom
  local old_vh = s.img_h / s.zoom

  s.zoom = math.max(MIN_ZOOM, math.min(s.zoom * factor, MAX_ZOOM))

  local new_vw = s.img_w / s.zoom
  local new_vh = s.img_h / s.zoom

  s.pan_x = s.pan_x + (old_vw - new_vw) / 2
  s.pan_y = s.pan_y + (old_vh - new_vh) / 2

  update_status(s)
  render_viewer(s)
end

--- Zoom in (toward viewport center).
function M.zoom_in() M.zoom(ZOOM_STEP) end

--- Zoom out (from viewport center).
function M.zoom_out() M.zoom(1 / ZOOM_STEP) end

--- Pan the viewport.
---@param dx integer -1 (left), 0, or 1 (right)
---@param dy integer -1 (up), 0, or 1 (down)
function M.pan(dx, dy)
  if not state then return end
  local s = state

  local vw = s.img_w / s.zoom
  local vh = s.img_h / s.zoom
  s.pan_x = s.pan_x + dx * vw * 0.25
  s.pan_y = s.pan_y + dy * vh * 0.25

  update_status(s)
  render_viewer(s)
end

--- Switch to a different image in the same floating window.
---@param abs_path string
---@param lnum? integer 0-indexed line number in source buffer
local function switch_image(abs_path, lnum)
  local s = state
  if not s then return end

  local png_info, err = png.read_header(abs_path)
  if not png_info then
    vim.notify("[luapng] " .. err, vim.log.levels.ERROR)
    return
  end

  -- Delete old image from terminal memory
  if s.image_id then
    kitty.delete(s.image_id)
  end

  -- Transmit new image
  local image_id = kitty.next_id()
  kitty.smart_transmit(image_id, abs_path)

  s.image_id = image_id
  s.abs_path = abs_path
  s.img_w = png_info.width
  s.img_h = png_info.height
  s.zoom = 1.0
  s.pan_x = 0
  s.pan_y = 0

  -- Update window title
  local win_cfg = vim.api.nvim_win_get_config(s.winid)
  win_cfg.title = " " .. vim.fn.fnamemodify(abs_path, ":t") .. " "
  vim.api.nvim_win_set_config(s.winid, win_cfg)

  -- Jump source buffer cursor to the image line
  if lnum and s.src_bufnr then
    local src_winid = vim.fn.bufwinid(s.src_bufnr)
    if src_winid ~= -1 then
      vim.api.nvim_win_set_cursor(src_winid, { lnum + 1, 0 })
    end
  end

  update_status(s)
  render_viewer(s)

  -- Cursor jump triggers debounced inline placement (~30ms);
  -- re-render after it settles to clear stale inline images.
  if lnum then
    vim.defer_fn(function()
      if state then render_viewer(state) end
    end, 50)
  end
end

--- Navigate to the next image in the source buffer.
function M.next_image()
  if not state or not state.src_bufnr then return end
  if not vim.api.nvim_buf_is_valid(state.src_bufnr) then return end

  local images = parser.scan_buffer(state.src_bufnr)
  if #images <= 1 then return end

  local cur_idx = 0
  for i, img in ipairs(images) do
    if img.abs_path == state.abs_path then
      cur_idx = i
      break
    end
  end

  local next_idx = cur_idx < #images and cur_idx + 1 or 1
  local img = images[next_idx]
  switch_image(img.abs_path, img.lnum)
end

--- Navigate to the previous image in the source buffer.
function M.prev_image()
  if not state or not state.src_bufnr then return end
  if not vim.api.nvim_buf_is_valid(state.src_bufnr) then return end

  local images = parser.scan_buffer(state.src_bufnr)
  if #images <= 1 then return end

  local cur_idx = 0
  for i, img in ipairs(images) do
    if img.abs_path == state.abs_path then
      cur_idx = i
      break
    end
  end

  local prev_idx = cur_idx > 1 and cur_idx - 1 or #images
  local img = images[prev_idx]
  switch_image(img.abs_path, img.lnum)
end

--- Reset to fit-to-window view.
function M.fit()
  if not state then return end
  state.zoom = 1.0
  state.pan_x = 0
  state.pan_y = 0

  update_status(state)
  render_viewer(state)
end

return M
