# Nemo Controller (`nemo_controls`) — App Summary & Available Options

**Nemo Controller** is a full-screen, landscape-only Flutter drone controller app designed to stream live video from a Raspberry Pi over Wi-Fi/Mobile Data (WebRTC) while controlling the drone and reading telemetry over Classic Bluetooth (HC-05 / HC-06 serial).

---

## 1. How the Complete App Works

The app works using **two separate connections** that run independently of each other:

1. **Video Stream (Wi-Fi / Mobile Data + WebRTC)**
   - When the app opens, it first tries to resolve the Tailscale hostname (`nemo-pi.tailnet-name.ts.net`) to an IP address.
   - It checks the phone's current network connection:
     - **On Mobile Data:** It skips the local network and directly pings the remote Tailscale server (`http://100.77.124.52:8080/ping` or the resolved Tailscale IP).
     - **On Wi-Fi / Ethernet:** It first pings the local Raspberry Pi address (default `http://192.168.0.101:8080/ping`). If that fails, it automatically falls back to the remote Tailscale URL.
   - Once the server responds, the app starts a **receive-only WebRTC connection**, requests an **H264** video stream via `/offer` and `/candidate`, and displays the live camera feed full-screen in the background.
   - If no video is connected, the screen shows a black background with **"Waiting for Video..."**.

2. **Drone Controls & Telemetry (Classic Bluetooth — HC-05 / HC-06)**
   - On startup (Android), the app requests **Bluetooth Scan**, **Bluetooth Connect**, and **Location** permissions, and asks the user to turn on Bluetooth if it is off.
   - Once permissions and Bluetooth are ready, it scans the phone's **already-paired (bonded)** Bluetooth devices for any device whose name contains `HC-05`, `HC-06`, `HC05`, or `HC06`, and connects via Bluetooth Serial.
   - **All joysticks, camera buttons, and flight buttons only work when Bluetooth is connected.** Video connection is not required to enable the controls.
   - Commands are sent from the app to the drone as newline-separated JSON messages.
   - Telemetry sent back from the drone/Arduino as JSON (`type: "telemetry"`) updates the **Speed** (`km/h`) and **Battery** (`%`) gauges in real time.

3. **Automatic Reconnection**
   - A background check runs every **15 seconds**. If either the Wi-Fi/WebRTC video link or the Bluetooth control link is disconnected, the app automatically attempts to reconnect it. If WebRTC ICE fails, it triggers a reconnect as well.

---

## 2. All Options & Controls Available in the App

### Top HUD Bar

- **App Title (`NEMO CONTROLLER`)** — Displayed in the top-left corner.
- **Wi-Fi Status Indicator** (Top-Left):
  - `Wi-Fi LOCAL` (green) — Connected to the local Raspberry Pi IP.
  - `Wi-Fi REMOTE` (blue) — Connected via Tailscale / remote network.
  - `Wi-Fi OFF` (red) — Not connected to the video server.
- **Bluetooth Status Indicator (`BLE ON` / `BLE OFF`)** (Top-Left):
  - Color shows status: **Cyan** when connected, **Yellow** while connecting, **Red** when disconnected.
  - **Tap** (when disconnected): Checks permissions, asks to enable Bluetooth if off, or attempts to connect to the HC-05 device.
  - **Long Press**: Opens the **Select Bluetooth Device** dialog, which gives options to:
    - Pick any paired Bluetooth device from the list to connect to (HC-05 / HC-06 devices are highlighted as recommended).
    - **Refresh** the paired devices list.
    - **Pair Device** (opens Android Bluetooth settings if no paired devices exist).
    - **Grant Permissions** (opens App Settings if permissions are missing).
    - **Cancel**.
- **Speed Gauge** (Top-Center Left):
  - Radial dial from `0` to `100 km/h` showing live drone speed from Bluetooth telemetry.
- **Battery Gauge** (Top-Center Right):
  - Radial dial from `0` to `100 %` showing live battery level from Bluetooth telemetry.
- **Settings Icon (Gear)** (Top-Right):
  - **Tap** to open the **Set Raspberry Pi IP** dialog:
    - Text field to edit the local Raspberry Pi server URL (default `http://192.168.0.101:8080`).
    - **Cancel** button to close without changes.
    - **Save** button to update the IP and immediately retry the Wi-Fi/WebRTC video connection.

---

### Flight & Camera Controls (Enabled Only When Bluetooth Is Connected)

- **Left Floating Joystick (`THROTTLE` / `YAW`)** (Bottom-Left):
  - 360° analog stick sending `x` and `y` coordinates every 50 ms as `{"command": "joystick", "type": "THROTTLE_YAW", "x": ..., "y": ...}`.
- **Right Floating Joystick (`PITCH` / `ROLL`)** (Bottom-Right):
  - 360° analog stick sending `x` and `y` coordinates every 50 ms as `{"command": "joystick", "type": "PITCH_ROLL", "x": ..., "y": ...}`.
- **Camera Direction Arrows** (Bottom-Center, above the action buttons):
  - Four directional buttons: **Up**, **Left**, **Right**, **Down**.
  - Each tap sends `{"command": "camera", "dir": "up" | "left" | "right" | "down"}`.
- **Bottom Action & Mode Bar** (Bottom-Center):
  - **STANDBY** — Status indicator button highlighted in cyan when connected and not flying.
  - **FLYING** — Status indicator button highlighted in cyan when connected and in flight.
  - **TAKE OFF / LAND** — Toggles flight state:
    - Shows **TAKE OFF** when landed; tapping switches state to flying and sends `{"command": "takeoff"}`.
    - Shows **LAND** when flying; tapping switches state to standby and sends `{"command": "land"}`.
  - **360°** — Action button that sends `{"command": "camera360"}`.

---

### Helper Popups & Guided Prompts

- **Permissions Required Dialog**: Appears if Bluetooth Scan, Bluetooth Connect, or Location permission is denied, with **Later** and **Grant Permissions** (opens system App Settings).
- **Bluetooth Disabled Dialog**: Appears if Bluetooth is turned off, with **Cancel** and **Enable Bluetooth**.
- **HC-05 Not Found Dialog**: Appears if no HC-05 / HC-06 device is found among paired devices, showing pairing steps (PIN `1234` or `0000`) and **Cancel** / **Open Bluetooth Settings** buttons.
