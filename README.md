# SysWidget

A tiny native macOS widget for Apple Silicon Macs that continuously shows CPU usage, GPU usage and memory pressure.

<p align="center">
  <img src="docs/widget.png" width="640" alt="The floating panel with CPU, GPU and memory graphs, and the same three readings in the menu bar above it">
  <br>
  <em>The menu bar readout and the floating panel, shown with sample data.</em>
</p>

- **Floating panel** with live CPU (green), GPU (orange) and memory pressure (teal) graphs of the last 60 seconds. Always on top, on every desktop. Drag to move, drag an edge to resize; position and size are remembered. Hover and click the red ✕ to close it; opening the app again brings it back.
- **Menu bar readout** with mini graphs and percentages. Click it to see the recent peaks, show or hide the panel, toggle Keep on Top, or quit.
- **Recent peaks:** the top 5 processes by peak CPU and by peak GPU over the last 5 minutes, with how long ago each peak happened, so a spike can still be traced after it's gone. Processes with the same name are added together.

No sudo, no Dock icon, about 1.5% of one core. CPU is the overall load across all cores; GPU is the "Device Utilization %" reported by the graphics driver; RAM is memory pressure, 100 minus the kernel's free-memory percentage (`kern.memorystatus_level`), not the share of RAM in use. Per-process figures use the same scale as the graphs, so 50% CPU means half of the whole CPU, not half of one core.

Per-process CPU comes from `ps` and per-process GPU from the driver's `accumulatedGPUTime` counters, both sampled every second. `kernel_task` isn't listed because `ps` doesn't report it, and a process that exits between two samples loses its final second.

## Build

Needs the Xcode command line tools (`xcode-select --install`).

```bash
bash build.sh
open SysWidget.app
```

To start it at login, move `SysWidget.app` to `/Applications` and add it under System Settings → General → Login Items.

Refresh rate, panel size and colours are constants at the top of `main.swift`.

## License

[MIT](LICENSE)
