# Godot Online & WebRTC Voice Chat

A reusable **Godot 4.6+ / 4.7+** library for **Steam P2P multiplayer** (`SteamMultiplayerPeer` + Steam Lobbies) and **48 kHz 3D spatial voice chat** with Discord-style noise suppression (**Google WebRTC Audio Processing + Opus**).

Designed to drop cleanly into any new Godot project so you can spin up online MVPs in minutes — no custom engine builds and no royalties.

## What's Included

| Path | Description |
| --- | --- |
| `addons/dg_multiplayer/` | EditorPlugin + **`NetSession`** autoload & **`DGNetConfig`**: Steam Lobbies, friend invites (`+connect_lobby`), protocol version validation, SDR warm-up (`initRelayNetworkAccess`), and a Local/LAN (**ENet**) fallback for testing two instances on one PC. |
| `addons/dg_voice/` | EditorPlugin + **`VoiceManager`** autoload, **`DGVoiceSpeaker`**, **`DGVoiceGate`**, **`DGVoiceLeveler`**: Google **WebRTC Noise Suppression** + **AGC** + **Opus 48 kHz** (~80–90 bytes per 20 ms packet), 60 ms pre-roll, smooth gate fade-in/out, enhanced left/right 3D panning, and subtle behind-head attenuation. |
| `addons/godotsteam/` | **GodotSteam 4.24 GDExtension** (Steamworks SDK 1.65 + `SteamMultiplayerPeer`). |
| `addons/twovoip/` | **TwoVoIP v7.0.2 GDExtension** (`TwoVoipWebRTCConditioner`, `TwoVoipOpusEncoder`, `AudioStreamOpus`). |
| `default_bus_layout.tres` | Audio bus layout containing a muted `MicCapture` bus with `AudioEffectCapture`. |
| `steam_appid.txt` | Default App ID `480` (*Spacewar*) for local Steam testing. |
| `install.ps1` | One-command PowerShell installer for any target Godot project. |

## Supported Platforms
Only Steam desktop binaries are bundled (~47 MB total):
- **Windows** (`x86_64`, debug & release)
- **Linux / Steam Deck** (`x86_64`, debug & release)
- **macOS** (`universal`, debug & release)

## Installation

### Option A: PowerShell installer
```powershell
git clone https://github.com/GRieck2/godot-online-and-voice-chat.git
powershell -ExecutionPolicy Bypass -File .\godot-online-and-voice-chat\install.ps1 -TargetProject "C:\path\to\your-game"
```

### Option B: Manual copy
Copy `addons/`, `default_bus_layout.tres`, and `steam_appid.txt` into your Godot project root.

### Enable in Godot
1. Open your project in **Godot 4.6+ / 4.7+** (restart the editor if it was already open so GDExtensions load).
2. Go to **Project → Project Settings → Plugins** and enable:
   - **DG Steam Multiplayer** (registers the `NetSession` autoload)
   - **DG WebRTC Voice Chat** (registers the `VoiceManager` autoload and enables `audio/driver/enable_input`)
3. Under **Project → Project Settings → Audio → Buses**, confirm **Default Bus Layout** points to `res://default_bus_layout.tres`.
4. Before shipping on Steam, replace `steam_appid.txt` (`480`) with your real Steamworks App ID.

## Quick Start (GDScript)

### 1. Multiplayer (`NetSession`)
```gdscript
# Steam P2P + Lobbies
NetSession.host_steam("PlayerName", true)      # create a public lobby & host
NetSession.invite_steam_friends()              # open Steam invite overlay
NetSession.request_lobbies()                   # list friend & public lobbies
NetSession.join_steam_lobby(lobby_id, "Me")    # join a lobby by ID

# Local / LAN fallback (great for testing 2 instances on one PC)
NetSession.host_local("Host", 7777)
NetSession.join_local("127.0.0.1", 7777, "Client")

# Leave current session
NetSession.leave("")

# Useful signals
NetSession.player_joined.connect(func(peer_id, info): ...)
NetSession.player_left.connect(func(peer_id): ...)
NetSession.lobbies_updated.connect(func(lobbies): ...)
```

### 2. Voice Chat (`VoiceManager` + `DGVoiceSpeaker`)
```gdscript
# Local microphone controls
VoiceManager.toggle_voice()                    # toggle mic ON / OFF
VoiceManager.set_noise_suppression(true)       # toggle WebRTC Denoise live
VoiceManager.set_echo_test(true)               # hear yourself (real Opus loopback)
VoiceManager.set_spatial_voice(true)           # 3D positional vs flat

# On your player scene (Mouth node of type DGVoiceSpeaker / AudioStreamPlayer3D):
func _ready() -> void:
    if not is_local:
        VoiceManager.register_speaker(peer_id, $HeadPivot/Mouth)

func _exit_tree() -> void:
    if not is_local:
        VoiceManager.unregister_speaker(peer_id, $HeadPivot/Mouth)
```

> **Steam tip:** For low-latency data (voice or transform updates), always use `@rpc(..., "unreliable")`. Never use `"unreliable_ordered"` — `SteamMultiplayerPeer` maps it internally to `Reliable`.

## Licenses
This repository is released under the **MIT License** ([LICENSE](LICENSE)). All bundled native libraries (GodotSteam, TwoVoIP, libopus, WebRTC Audio Processing, SpeexDSP) are **free for commercial use** under MIT / BSD-3-Clause licenses. See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) for attribution details.
