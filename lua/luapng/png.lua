local M = {}

local PNG_SIGNATURE = "\x89PNG\r\n\x1a\n"
local MAX_FILE_SIZE = 5 * 1024 * 1024 -- 5MB

--- Read a PNG file and extract dimensions from the IHDR chunk.
---@param filepath string Absolute path to PNG file
---@return table|nil result {width=integer, height=integer, data=string}
---@return string|nil error
function M.read(filepath)
  local f = io.open(filepath, "rb")
  if not f then
    return nil, "Cannot open file: " .. filepath
  end

  local size = f:seek("end")
  f:seek("set")

  if size < 24 then
    f:close()
    return nil, "File too small to be a PNG: " .. filepath
  end

  if size > MAX_FILE_SIZE then
    f:close()
    return nil, string.format("File too large (%.1fMB > %.1fMB): %s", size / 1024 / 1024, MAX_FILE_SIZE / 1024 / 1024, filepath)
  end

  local data = f:read("*a")
  f:close()

  if not data then
    return nil, "Failed to read file: " .. filepath
  end

  if data:sub(1, 8) ~= PNG_SIGNATURE then
    return nil, "Not a valid PNG file: " .. filepath
  end

  -- IHDR chunk layout (after 8-byte signature):
  --   bytes 9-12:  chunk data length (4 bytes, big-endian)
  --   bytes 13-16: chunk type "IHDR"
  --   bytes 17-20: width  (4 bytes, big-endian uint32)
  --   bytes 21-24: height (4 bytes, big-endian uint32)
  -- Note: LuaJIT (Lua 5.1) has no string.unpack; use string.byte instead
  local b1, b2, b3, b4 = data:byte(17, 20)
  local width = b1 * 0x1000000 + b2 * 0x10000 + b3 * 0x100 + b4
  b1, b2, b3, b4 = data:byte(21, 24)
  local height = b1 * 0x1000000 + b2 * 0x10000 + b3 * 0x100 + b4

  if width == 0 or height == 0 then
    return nil, "Invalid PNG dimensions (0x0): " .. filepath
  end

  return { width = width, height = height, data = data }
end

--- Read only the PNG header to extract dimensions (no full file read).
--- Useful when the terminal reads the file directly (Kitty t=f).
---@param filepath string Absolute path to PNG file
---@return table|nil result {width=integer, height=integer}
---@return string|nil error
function M.read_header(filepath)
  local f = io.open(filepath, "rb")
  if not f then
    return nil, "Cannot open file: " .. filepath
  end

  local header = f:read(24)
  f:close()

  if not header or #header < 24 then
    return nil, "File too small to be a PNG: " .. filepath
  end

  if header:sub(1, 8) ~= PNG_SIGNATURE then
    return nil, "Not a valid PNG file: " .. filepath
  end

  local b1, b2, b3, b4 = header:byte(17, 20)
  local width = b1 * 0x1000000 + b2 * 0x10000 + b3 * 0x100 + b4
  b1, b2, b3, b4 = header:byte(21, 24)
  local height = b1 * 0x1000000 + b2 * 0x10000 + b3 * 0x100 + b4

  if width == 0 or height == 0 then
    return nil, "Invalid PNG dimensions (0x0): " .. filepath
  end

  return { width = width, height = height }
end

return M
