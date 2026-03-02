local M = {}

local png = require("luapng.png")
local parser = require("luapng.parser")
local kitty = require("luapng.kitty")

--- Scan buffer, read PNGs, transmit to terminal, and create extmarks.
---@param bufnr integer
---@param state table Per-buffer state from init.lua
---@param config table Plugin config
function M.render(bufnr, state, config)
  if not state.enabled then
    return
  end

  M.clear_placements(bufnr, state)

  local images = parser.scan_buffer(bufnr)

  local winid = vim.fn.bufwinid(bufnr)
  local max_cols = config.max_width
  if max_cols == 0 and winid ~= -1 then
    max_cols = vim.api.nvim_win_get_width(winid) - 2
  elseif max_cols == 0 then
    max_cols = 80
  end

  -- Process bottom-to-top to avoid line number shifts from virtual lines
  table.sort(images, function(a, b)
    return a.lnum > b.lnum
  end)

  for _, img in ipairs(images) do
    local png_info, err = png.read_header(img.abs_path)
    if not png_info then
      vim.notify("[luapng] " .. err, vim.log.levels.WARN)
      goto continue
    end

    local display_cols = math.min(max_cols, math.ceil(png_info.width / 8))
    local display_rows = kitty.calc_display_rows(png_info.width, png_info.height, display_cols)

    if config.max_height > 0 and display_rows > config.max_height then
      display_rows = config.max_height
    end

    -- Create virtual lines to reserve display space
    local virt_lines = {}
    for _ = 1, display_rows do
      table.insert(virt_lines, { { "", "" } })
    end

    local extmark_id = vim.api.nvim_buf_set_extmark(bufnr, state.ns_id, img.lnum, 0, {
      virt_lines = virt_lines,
      virt_lines_above = false,
    })

    local image_entry = {
      lnum = img.lnum,
      extmark_id = extmark_id,
      display_cols = display_cols,
      display_rows = display_rows,
      abs_path = img.abs_path,
      image_id = kitty.next_id(),
    }

    kitty.transmit(image_entry.image_id, img.abs_path)

    state.images[#state.images + 1] = image_entry
    ::continue::
  end
end

--- Display visible images at their screen positions.
--- All operations (redraw + delete + place) are inside a synchronized update block
--- so the terminal applies everything atomically (no flicker).
---@param bufnr integer
---@param state table Per-buffer state
function M.place_visible(bufnr, state)
  if not state.enabled or #state.images == 0 then
    return
  end

  local winid = vim.fn.bufwinid(bufnr)
  if winid == -1 then
    return
  end

  -- Synchronized update: terminal buffers all output and applies atomically.
  -- TUI flush (redraw) + delete + place all happen inside the sync block.
  kitty.sync_start()

  -- Flush pending TUI text output so text is finalized before image placement
  vim.cmd("redraw")

  -- Clear visible placements (image data stays in terminal memory)
  kitty.delete_visible()

  local botline = vim.fn.line("w$", winid)

  for _, img in ipairs(state.images) do
    local lnum_1 = img.lnum + 1 -- 0-indexed -> 1-indexed

    -- Only place if reference line is within visible range
    if lnum_1 <= botline then
      local pos = vim.fn.screenpos(winid, lnum_1, 1)
      if pos.row > 0 then
        kitty.place(
          img.image_id,
          pos.row + 1,
          pos.col,
          img.display_cols,
          img.display_rows
        )
      end
    end
  end

  kitty.sync_end()
end

--- Clear all placements and extmarks for a buffer.
---@param bufnr integer
---@param state table Per-buffer state
function M.clear_placements(bufnr, state)
  for _, img in ipairs(state.images) do
    if img.image_id then
      kitty.delete(img.image_id)
    end
  end
  state.images = {}

  if state.ns_id and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, state.ns_id, 0, -1)
  end
end

--- Set up per-buffer autocommands for scroll, text change, and lifecycle.
---@param bufnr integer
---@param state table Per-buffer state
---@param config table Plugin config
function M.setup_autocmds(bufnr, state, config)
  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
  end

  local group = vim.api.nvim_create_augroup("luapng_buf_" .. bufnr, { clear = true })
  state.augroup = group

  -- Scroll: immediate re-place (no debounce).
  -- All rendering is inside a sync block, so no flicker.
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    buffer = bufnr,
    callback = function()
      if state.enabled then
        M.place_visible(bufnr, state)
      end
    end,
  })

  -- Cursor movement: debounced re-place (TUI may overwrite images on redraw)
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      M.debounced_place(bufnr, state)
    end,
  })

  -- Re-parse on text change
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      M.debounced_render(bufnr, state, config)
    end,
  })

  -- Clear images when leaving buffer
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    buffer = bufnr,
    callback = function()
      if state.enabled then
        kitty.delete_visible()
      end
    end,
  })

  -- Re-place on focus
  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    buffer = bufnr,
    callback = function()
      vim.schedule(function()
        if state.enabled and vim.api.nvim_buf_is_valid(bufnr) then
          M.place_visible(bufnr, state)
        end
      end)
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      M.debounced_render(bufnr, state, config)
    end,
  })

  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    buffer = bufnr,
    callback = function()
      M.clear_placements(bufnr, state)
      if state.timer and not state.timer:is_closing() then
        state.timer:stop()
        state.timer:close()
      end
      if state.place_timer and not state.place_timer:is_closing() then
        state.place_timer:stop()
        state.place_timer:close()
      end
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
end

--- Debounced image placement (for cursor move).
---@param bufnr integer
---@param state table
function M.debounced_place(bufnr, state)
  if not state.enabled then
    return
  end

  if state.place_timer and not state.place_timer:is_closing() then
    state.place_timer:stop()
  else
    state.place_timer = (vim.uv or vim.loop).new_timer()
  end

  state.place_timer:start(
    30,
    0,
    vim.schedule_wrap(function()
      if vim.api.nvim_buf_is_valid(bufnr) and state.enabled then
        M.place_visible(bufnr, state)
      end
    end)
  )
end

--- Debounced full re-render on text change.
---@param bufnr integer
---@param state table Per-buffer state
---@param config table Plugin config
function M.debounced_render(bufnr, state, config)
  if state.timer and not state.timer:is_closing() then
    state.timer:stop()
  else
    state.timer = (vim.uv or vim.loop).new_timer()
  end

  state.timer:start(
    config.debounce_ms,
    0,
    vim.schedule_wrap(function()
      if vim.api.nvim_buf_is_valid(bufnr) and state.enabled then
        M.render(bufnr, state, config)
        M.place_visible(bufnr, state)
      end
    end)
  )
end

return M
