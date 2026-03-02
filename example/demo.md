# luapng Demo

Open this file in Neovim with luapng enabled to see inline image rendering.

## Inline Image

The Mandelbrot set is a fractal defined in the complex plane. Points $c$
where the iteration $z_{n+1} = z_n^2 + c$ remains bounded belong to the set.

![Mandelbrot Set](mandelbrot.png)

The boundary of the set exhibits infinite complexity at every scale.

## Viewer

Place your cursor on the image reference above and run:

```
:LuapngView
```

Or press `<leader>pv` to open the interactive viewer.

**Viewer controls:**

| Key       | Action              |
|-----------|---------------------|
| `+` / `=` | Zoom in            |
| `-`       | Zoom out            |
| `h j k l` | Pan                |
| `H` / `L` | Previous/next image |
| `f` / `0` | Fit to window       |
| `q`       | Close               |

## Toggle Rendering

```
:LuapngToggle     " toggle inline rendering on/off
:LuapngEnable     " enable
:LuapngDisable    " disable
```
