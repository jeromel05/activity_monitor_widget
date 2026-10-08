# SysWidget

A tiny native macOS widget for Apple Silicon Macs that continuously shows CPU and GPU usage.

- **Floating panel** with live CPU (green) and GPU (orange) graphs of the last 60 seconds. Always on top, on every desktop. Drag to move, drag an edge to resize; position and size are remembered. Hover and click the red ✕ to close it.
- **Menu bar readout** with mini graphs and percentages. Click it to show or hide the panel; right-click for options (Keep on Top, Quit).

No sudo, no Dock icon, roughly 0.1–0.5% CPU. CPU is the overall load across all cores; GPU is the "Device Utilization %" reported by the graphics driver.

## Build

Needs the Xcode command line tools (`xcode-select --install`).

```bash
bash build.sh
open SysWidget.app
```

To start it at login, move `SysWidget.app` to `/Applications` and add it under System Settings → General → Login Items.

Refresh rate, panel size and colours are constants at the top of `main.swift`.
