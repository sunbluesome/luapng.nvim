local M = {}

local IMAGE_PATTERN = "!%[(.-)%]%((.-%.[Pp][Nn][Gg])%s*%)"

--- Check if a path is a URL.
---@param path string
---@return boolean
local function is_url(path)
  return path:match("^https?://") ~= nil
end

--- Resolve a path relative to a base directory.
---@param path string The path from the markdown reference
---@param base_dir string The directory of the current buffer
---@return string Absolute path
local function resolve_path(path, base_dir)
  if path:sub(1, 1) == "/" then
    return path
  end
  return vim.fn.fnamemodify(base_dir .. "/" .. path, ":p")
end

--- Scan a single line for PNG image references.
---@param line string
---@param lnum integer 0-indexed line number
---@param base_dir string Directory of the current buffer
---@return table[] List of {lnum, col, alt, path, abs_path}
function M.parse_line(line, lnum, base_dir)
  local results = {}

  -- Skip images inside markdown table rows (lines starting with |).
  -- Rendering virt_lines inside tables breaks the table layout.
  if line:match("^%s*|") then
    return results
  end

  local search_start = 1

  while true do
    local match_start, match_end, alt, path = line:find(IMAGE_PATTERN, search_start)
    if not match_start then
      break
    end

    if not is_url(path) then
      local abs_path = resolve_path(path, base_dir)
      table.insert(results, {
        lnum = lnum,
        col = match_start - 1, -- 0-indexed
        alt = alt,
        path = path,
        abs_path = abs_path,
      })
    end

    search_start = match_end + 1
  end

  return results
end

--- Scan an entire buffer for PNG image references.
---@param bufnr integer Buffer number
---@return table[] images Sorted by line number ascending
function M.scan_buffer(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local buf_path = vim.api.nvim_buf_get_name(bufnr)
  local base_dir = vim.fn.fnamemodify(buf_path, ":h")

  local images = {}
  for i, line in ipairs(lines) do
    local found = M.parse_line(line, i - 1, base_dir)
    vim.list_extend(images, found)
  end

  return images
end

return M
