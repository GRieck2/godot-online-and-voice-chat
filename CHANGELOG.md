# Changelog

## v1.0.0 (2026-12-20)
- Initial reusable library release for **Godot 4.6+ / 4.7+**.
- Bundled **GodotSteam 4.24 GDExtension** (Steamworks 1.65 + `SteamMultiplayerPeer`) for Steam desktop platforms (Windows x64, Linux x64, macOS Universal).
- Bundled **TwoVoIP v7.0.2 GDExtension** (`TwoVoipWebRTCConditioner`, `TwoVoipOpusEncoder`, `AudioStreamOpus`) for Steam desktop platforms.
- Added **`addons/dg_multiplayer`** EditorPlugin + `NetSession` autoload: Steam Lobbies, SDR warm-up (`initRelayNetworkAccess`), protocol checks, `+connect_lobby` invites, and Local/LAN ENet fallback.
- Added **`addons/dg_voice`** EditorPlugin + `VoiceManager` autoload: Google WebRTC Noise Suppression + AGC + Opus 48 kHz voice chat, pre-roll & fade smoothing, 3D spatial `DGVoiceSpeaker` with behind-head attenuation, and live `Denoise` / `Echo Test` support.
- Added `install.ps1` one-command installer, `default_bus_layout.tres`, and `steam_appid.txt`.
