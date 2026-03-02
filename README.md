# luapng

Render inline PNG images in Markdown files inside Neovim, using the
[Kitty Graphics Protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/).

| Inline Rendering | Zoom Viewer |
|:---:|:---:|
| ![Inline Rendering](assets/inline-rendering.png) | ![Zoom Viewer](assets/zoom-viewer.png) |

## Features

- Detects `![alt](path.png)` references in Markdown and renders them inline
- File-based Kitty protocol -- terminal reads PNGs directly, no base64 overhead
- Synchronized updates for flicker-free rendering on scroll and cursor move
- Interactive floating-window viewer with zoom, pan, and image navigation
- Auto-detects terminal cell aspect ratio via ioctl for correct proportions

## Requirements

- Neovim >= 0.10
- A terminal that supports the Kitty Graphics Protocol:
  - [Ghostty](https://ghostty.org/)
  - [Kitty](https://sw.kovidgoyal.net/kitty/)
  - [WezTerm](https://wezfurlong.org/wezterm/)
  - [iTerm2](https://iterm2.com/)
  - [cmux](https://github.com/nicr9/cmux)

## Installation

### lazy.nvim

```lua
{
  "sunbluesome/luapng",
  ft = { "markdown" },
  cmd = {
    "LuapngToggle",
    "LuapngEnable",
    "LuapngDisable",
    "LuapngView",
  },
  keys = {
    { "<leader>pi", "<cmd>LuapngToggle<cr>", ft = "markdown", desc = "Toggle inline PNG rendering" },
    { "<leader>pv", "<cmd>LuapngView<cr>",   ft = "markdown", desc = "Open floating image viewer" },
  },
  opts = {},
}
```

## Configuration

Default values:

```lua
require("luapng").setup({
  max_width = 80,             -- Max display width in terminal columns
  max_height = 40,            -- Max display height in terminal rows (0 = unlimited)
  auto_render = true,         -- Automatically enable on matching filetypes
  filetypes = { "markdown" },
  debounce_ms = 300,          -- Re-render debounce on text change
})
```

## Usage

### Inline rendering

Open a Markdown file containing PNG image references. Images are rendered
automatically below their reference lines.

```markdown
Here is a diagram:

![architecture](./images/architecture.png)
```

Toggle rendering with `:LuapngToggle` or `<leader>pi`.

### Image viewer

Run `:LuapngView` with the cursor near an image reference, or pass a path
directly: `:LuapngView path/to/image.png`.

| Key       | Action          |
|-----------|-----------------|
| `+` / `=` | Zoom in        |
| `-`       | Zoom out        |
| `h` `j` `k` `l` | Pan     |
| `H` / `L` | Previous / next image |
| `f` / `0` | Fit to window  |
| `q` / `Esc` | Close        |

## Commands

| Command          | Description                                |
|------------------|--------------------------------------------|
| `:LuapngToggle`  | Toggle inline PNG rendering globally       |
| `:LuapngEnable`  | Enable inline PNG rendering globally       |
| `:LuapngDisable` | Disable inline PNG rendering globally      |
| `:LuapngView [path]` | Open floating image viewer            |
| `:LuapngTest <path>`  | Diagnostic test for Kitty protocol   |

## How it works

```
Markdown buffer
  |
  v
parser.lua      Scan for ![alt](path.png) references
  |
  v
png.lua         Read PNG header (24 bytes) for dimensions
  |
  v
kitty.lua       Transmit file path to terminal (a=t, t=f)
  |
  v
renderer.lua    Reserve space with extmark virt_lines
                Place images at screen positions (a=p)
                Synchronized updates for flicker-free rendering
```

### Key design decisions

- **File-based protocol** (`t=f`): The terminal reads PNG files directly from
  the filesystem. No base64 encoding of image data is needed, keeping escape
  sequences small.

- **Synchronized updates**: All rendering happens inside `sync_start()` /
  `sync_end()` blocks. The terminal buffers output and applies everything
  atomically, preventing flicker.

- **Bottom-to-top processing**: Images are processed from the bottom of the
  buffer upward. This prevents line number shifts caused by inserting virtual
  lines.

- **Separate debounce timers**: Placement (30ms) and rendering (300ms) have
  independent debounce timers. Cursor movement gets fast re-placement while
  text edits get deferred re-rendering.

- **Cell aspect ratio detection**: Uses FFI + TIOCGWINSZ ioctl to query actual
  terminal cell pixel dimensions, ensuring correct aspect ratio across terminals.

## License

MIT
