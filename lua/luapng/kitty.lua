local M = {}

local uv = vim.uv or vim.loop
local CHUNK_SIZE = 4096

-- libuv TTY handle for stdout (fd 1), unbuffered.
-- Same approach as image.nvim: bypasses Neovim TUI, writes directly to terminal.
local stdout
do
  local ok, handle = pcall(uv.new_tty, 1, false)
  if ok and handle then
    stdout = handle
  end
end

---@param data string
local function tty_write(data)
  if not stdout or data == "" then
    return
  end
  stdout:write(data)
end

-- Detected protocol: "kitty" (all supported terminals use Kitty Graphics Protocol)
---@type string|nil
local protocol = nil

-- Detected terminal emulator name
---@type string|nil
local terminal = nil

--- Force-set the terminal type, bypassing environment detection.
--- Called from setup() when the user provides a `terminal` config option.
---@param name string "ghostty", "kitty", "wezterm", "iterm", or "cmux"
function M.set_terminal(name)
  local valid = { ghostty = true, kitty = true, wezterm = true, iterm = true, cmux = true }
  if valid[name] then
    protocol = "kitty"
    terminal = name
  end
end

--- Detect which image protocol the terminal supports.
---@return string|nil "kitty", or nil
function M.detect_protocol()
  if protocol then
    return protocol
  end

  local term_program = os.getenv("TERM_PROGRAM") or ""
  local term = os.getenv("TERM") or ""

  -- All these terminals support Kitty Graphics Protocol with t=f (file-based).
  -- Using Kitty protocol universally gives us proper delete/placement control.
  if term_program:find("iTerm") or os.getenv("ITERM_SESSION_ID") then
    protocol = "kitty"
    terminal = "iterm"
    return protocol
  end

  -- Ghostty
  if os.getenv("GHOSTTY_RESOURCES_DIR") or term_program:find("Ghostty") then
    protocol = "kitty"
    terminal = "ghostty"
    return protocol
  end

  -- Kitty
  if os.getenv("KITTY_PID") or term:find("xterm%-kitty") then
    protocol = "kitty"
    terminal = "kitty"
    return protocol
  end

  -- WezTerm
  if term_program:find("WezTerm") then
    protocol = "kitty"
    terminal = "wezterm"
    return protocol
  end

  -- cmux
  if term_program:find("cmux") then
    protocol = "kitty"
    terminal = "cmux"
    return protocol
  end

  return nil
end

--- Return the detected terminal emulator name.
---@return string|nil "iterm", "ghostty", "kitty", "wezterm", "cmux", or nil
function M.terminal()
  return terminal
end

--- Return whether the TTY stdout handle is available for writing.
--- Returns false if uv.new_tty(1) failed (e.g. fd=1 is not a real TTY).
---@return boolean
function M.is_tty_available()
  return stdout ~= nil
end

--- Begin synchronized update (prevents flicker during cursor move + render).
function M.sync_start()
  tty_write("\x1b[?2026h")
end

--- End synchronized update.
function M.sync_end()
  tty_write("\x1b[?2026l")
end

-- Image ID counter for Kitty protocol
local next_image_id = 1

--- Allocate a new unique image ID.
---@return integer
function M.next_id()
  local id = next_image_id
  next_image_id = next_image_id + 1
  return id
end

--- Transmit a PNG file to terminal memory (Kitty protocol, file-based).
--- The terminal reads the file directly via the path - no base64 image data transfer.
--- Does NOT work inside Docker (host terminal cannot access container paths).
---@param id integer Image ID
---@param abs_path string Absolute path to PNG file
function M.transmit(id, abs_path)
  local b64_path = vim.base64.encode(abs_path)
  local seq = string.format(
    "\x1b_Ga=t,f=100,t=f,i=%d,q=2;%s\x1b\\",
    id, b64_path
  )
  tty_write(seq)
  uv.sleep(1)
end

--- Transmit raw PNG data to terminal memory (Kitty protocol, direct mode).
--- Sends base64-encoded image data inline in chunks. Works inside Docker.
---@param id integer Image ID
---@param png_data string Raw PNG bytes
function M.transmit_direct(id, png_data)
  local b64 = vim.base64.encode(png_data)
  local offset = 1
  local total = #b64
  local first = true

  while offset <= total do
    local chunk_end = math.min(offset + CHUNK_SIZE - 1, total)
    local chunk = b64:sub(offset, chunk_end)
    local more = chunk_end < total and 1 or 0

    if first then
      tty_write(string.format(
        "\x1b_Ga=t,f=100,t=d,i=%d,m=%d,q=2;%s\x1b\\",
        id, more, chunk
      ))
      first = false
    else
      tty_write(string.format(
        "\x1b_Gm=%d,q=2;%s\x1b\\",
        more, chunk
      ))
    end

    offset = chunk_end + 1
    if offset <= total then
      uv.sleep(1)
    end
  end
  uv.sleep(1)
end

--- Place a transmitted image at a screen position (Kitty protocol).
--- Uses c= and r= for terminal-side resizing (no ImageMagick needed).
---@param id integer Image ID (previously transmitted)
---@param row integer 1-indexed screen row
---@param col integer 1-indexed screen column
---@param width_cells integer Display width in terminal columns
---@param height_cells integer Display height in terminal rows
function M.place(id, row, col, width_cells, height_cells)
  tty_write(string.format(
    "\x1b[s\x1b[%d;%dH\x1b_Ga=p,i=%d,c=%d,r=%d,C=1,q=2\x1b\\\x1b[u",
    row, col, id, width_cells, height_cells
  ))
end

--- Place a cropped region of a transmitted image at a screen position.
--- Uses Kitty source rectangle params (x,y,w,h) for zoom/pan without ImageMagick.
--- src_w=0, src_h=0 means "full image" (Kitty default).
---@param id integer Image ID (previously transmitted)
---@param row integer 1-indexed screen row
---@param col integer 1-indexed screen column
---@param src_x integer X offset in source image pixels
---@param src_y integer Y offset in source image pixels
---@param src_w integer Width in source pixels (0 = full)
---@param src_h integer Height in source pixels (0 = full)
---@param dest_cols integer Display width in terminal columns
---@param dest_rows integer Display height in terminal rows
function M.place_crop(id, row, col, src_x, src_y, src_w, src_h, dest_cols, dest_rows)
  tty_write(string.format(
    "\x1b[s\x1b[%d;%dH\x1b_Ga=p,i=%d,x=%d,y=%d,w=%d,h=%d,c=%d,r=%d,C=1,q=2\x1b\\\x1b[u",
    row, col, id, src_x, src_y, src_w, src_h, dest_cols, dest_rows
  ))
end

--- Delete all visible placements (keeps image data in terminal memory).
function M.delete_visible()
  tty_write("\x1b_Ga=d,d=a,q=2\x1b\\")
end

--- Delete all placements for a specific image (keeps image data in terminal memory).
---@param id integer Image ID
function M.delete_placements(id)
  tty_write(string.format("\x1b_Ga=d,d=i,i=%d,q=2\x1b\\", id))
end

--- Delete a specific image and all its placements from terminal memory.
---@param id integer Image ID
function M.delete(id)
  tty_write(string.format("\x1b_Ga=d,d=I,i=%d,q=2\x1b\\", id))
end

--- OSC 1337 inline image (iTerm2).
---@param png_data string Raw PNG bytes
---@param row integer 1-indexed screen row
---@param col integer 1-indexed screen column
---@param width_cells integer Display width in terminal columns
function M.display_iterm2(png_data, row, col, width_cells)
  local b64 = vim.base64.encode(png_data)
  local header = string.format(
    "\x1b]1337;File=inline=1;size=%d;width=%d;preserveAspectRatio=1:",
    #png_data, width_cells
  )

  tty_write(string.format("\x1b[s\x1b[%d;%dH", row, col))
  uv.sleep(1)
  tty_write(header)

  local offset = 1
  local total = #b64
  while offset <= total do
    local chunk_end = math.min(offset + CHUNK_SIZE - 1, total)
    tty_write(b64:sub(offset, chunk_end))
    offset = chunk_end + 1
    if offset <= total then
      uv.sleep(1)
    end
  end

  tty_write("\x07\x1b[u")
end

-- ---------------------------------------------------------------------------
-- Container detection / smart transmit
-- ---------------------------------------------------------------------------

--- Whether to use direct (inline) image transmission.
--- Cached after first call. Auto-detects Docker/Podman; can be overridden
--- with set_direct_transmit() or LUAPNG_DIRECT_TRANSMIT=1 env var.
---@type boolean|nil
local _direct_transmit = nil

--- Force-set the direct transmit mode. Call before any image operations.
---@param enabled boolean
function M.set_direct_transmit(enabled)
  _direct_transmit = enabled
end

--- Whether direct (inline) transmit should be used.
--- Auto-detects Docker (/.dockerenv) and Podman (/run/.containerenv).
---@return boolean
function M.should_direct_transmit()
  if _direct_transmit == nil then
    _direct_transmit = uv.fs_stat("/.dockerenv") ~= nil
        or uv.fs_stat("/run/.containerenv") ~= nil
        or os.getenv("LUAPNG_DIRECT_TRANSMIT") ~= nil
  end
  return _direct_transmit
end

--- Transmit image using the appropriate method (file-based or direct inline).
--- In containers, uses direct mode since host terminal cannot access container paths.
---@param id integer Image ID
---@param abs_path string Absolute path to PNG file
function M.smart_transmit(id, abs_path)
  if M.should_direct_transmit() then
    local f = io.open(abs_path, "rb")
    if f then
      local data = f:read("*a")
      f:close()
      M.transmit_direct(id, data)
    end
  else
    M.transmit(id, abs_path)
  end
end

--- Get the cell aspect ratio (cell_height / cell_width) from the terminal.
--- Uses TIOCGWINSZ ioctl to query actual pixel dimensions.
--- Falls back to 2.0 if detection fails.
---@return number
function M.cell_aspect()
  local ok, ffi = pcall(require, "ffi")
  if not ok then
    return 2.0
  end

  pcall(function()
    ffi.cdef([[
      struct luapng_winsize {
        unsigned short ws_row;
        unsigned short ws_col;
        unsigned short ws_xpixel;
        unsigned short ws_ypixel;
      };
      int ioctl(int fd, unsigned long request, ...);
    ]])
  end)

  local TIOCGWINSZ = jit and jit.os == "OSX" and 0x40087468 or 0x5413
  local ws = ffi.new("struct luapng_winsize")
  if ffi.C.ioctl(1, TIOCGWINSZ, ws) == 0 and ws.ws_xpixel > 0 and ws.ws_ypixel > 0 then
    local cell_w = ws.ws_xpixel / ws.ws_col
    local cell_h = ws.ws_ypixel / ws.ws_row
    local aspect = cell_h / cell_w
    -- Cache the result
    M.cell_aspect = function() return aspect end
    return aspect
  end

  M.cell_aspect = function() return 2.0 end
  return 2.0
end

--- Calculate display height in terminal rows from image dimensions and display width.
---@param img_w integer PNG width in pixels
---@param img_h integer PNG height in pixels
---@param display_cols integer Display width in columns
---@return integer rows
function M.calc_display_rows(img_w, img_h, display_cols)
  local rows = math.ceil((img_h / img_w) * display_cols / M.cell_aspect())
  return math.max(1, rows)
end

return M
