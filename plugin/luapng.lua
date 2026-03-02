if vim.g.loaded_luapng then
  return
end
vim.g.loaded_luapng = true

vim.api.nvim_create_user_command("LuapngToggle", function()
  require("luapng").toggle()
end, { desc = "Toggle inline PNG rendering" })

vim.api.nvim_create_user_command("LuapngEnable", function()
  require("luapng").enable()
end, { desc = "Enable inline PNG rendering" })

vim.api.nvim_create_user_command("LuapngDisable", function()
  require("luapng").disable()
end, { desc = "Disable inline PNG rendering" })

vim.api.nvim_create_user_command("LuapngView", function(opts)
  local kitty = require("luapng.kitty")
  if not kitty.detect_protocol() then
    vim.notify("[luapng] No supported image protocol detected.", vim.log.levels.ERROR)
    return
  end

  local viewer = require("luapng.viewer")
  local src_bufnr = vim.api.nvim_get_current_buf()
  if opts.args ~= "" then
    local path = vim.fn.fnamemodify(vim.fn.expand(opts.args), ":p")
    viewer.open(path, src_bufnr)
  else
    local path, detected_bufnr = viewer.detect_image_at_cursor()
    if path then
      viewer.open(path, detected_bufnr)
    else
      vim.notify("[luapng] No PNG image found near cursor. Usage: :LuapngView [path]", vim.log.levels.WARN)
    end
  end
end, { nargs = "?", complete = "file", desc = "Open floating image viewer with zoom/pan" })

-- Diagnostic: test Kitty Graphics Protocol file-based transmission.
vim.api.nvim_create_user_command("LuapngTest", function(opts)
  local kitty = require("luapng.kitty")
  local png_mod = require("luapng.png")

  local proto = kitty.detect_protocol()
  if not proto then
    vim.notify("[luapng] No supported image protocol detected.", vim.log.levels.ERROR)
    return
  end
  vim.notify("[luapng] Detected protocol: " .. proto, vim.log.levels.INFO)

  -- Use argument as PNG path, or prompt
  local path = opts.args ~= "" and opts.args or nil
  if not path then
    vim.notify("[luapng] Usage: :LuapngTest <path-to-png>", vim.log.levels.WARN)
    return
  end

  path = vim.fn.expand(path)
  local info, err = png_mod.read_header(path)
  if not info then
    vim.notify("[luapng] " .. err, vim.log.levels.ERROR)
    return
  end

  vim.notify(
    string.format("[luapng] PNG: %dx%d - transmitting via %s...", info.width, info.height, proto),
    vim.log.levels.INFO
  )

  vim.cmd("redraw")

  local id = kitty.next_id()
  kitty.transmit(id, vim.fn.fnamemodify(path, ":p"))
  kitty.sync_start()
  kitty.place(id, 3, 1, 40, 20)
  kitty.sync_end()

  vim.notify("[luapng] Test complete.", vim.log.levels.INFO)
end, { nargs = "?", complete = "file", desc = "Test image rendering with a PNG file" })
