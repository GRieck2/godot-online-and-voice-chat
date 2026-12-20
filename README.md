# Godot Steam Online + WebRTC Voice Chat

Librería reutilizable para **Godot 4.6+ / 4.7+** con multiplayer P2P sobre **Steam** (`SteamMultiplayerPeer` + Lobbies) y **voice chat espacial 48 kHz** con supresión de ruido estilo Discord (**Google WebRTC Audio Processing + Opus**).

Pensada para copiarla o instalarla en cualquier proyecto nuevo de Godot y arrancar MVPs online en minutos, sin compilar el motor ni pagar licencias.

## Qué incluye

| Carpeta | Contenido |
| --- | --- |
| `addons/dg_multiplayer/` | Plugin + autoload **`NetSession`** y **`DGNetConfig`**: Steam Lobbies, invitaciones (`+connect_lobby`), verificación de protocolo, calentamiento SDR (`initRelayNetworkAccess`), y fallback Local/LAN (**ENet**) para probar 2 instancias en una misma PC. |
| `addons/dg_voice/` | Plugin + autoload **`VoiceManager`**, **`DGVoiceSpeaker`**, **`DGVoiceGate`**, **`DGVoiceLeveler`**: supresión de ruido **WebRTC** + **AGC** + **Opus 48 kHz** (~80–90 bytes cada 20 ms), *pre-roll* de 60 ms, *fade* suave, audio espacial 3D izquierda/derecha y atenuación sutil por detrás. |
| `addons/godotsteam/` | **GodotSteam 4.24 GDExtension** (Steamworks 1.65 + `SteamMultiplayerPeer`). |
| `addons/twovoip/` | **TwoVoIP v7.0.2 GDExtension** (`TwoVoipWebRTCConditioner`, `TwoVoipOpusEncoder`, `AudioStreamOpus`). |
| `default_bus_layout.tres` | Layout de audio con bus `MicCapture` muteado y `AudioEffectCapture`. |
| `steam_appid.txt` | App ID `480` (*Spacewar*) listo para pruebas locales con Steam. |
| `install.ps1` | Script de instalación en un solo comando para cualquier proyecto Godot. |

## Plataformas soportadas
Solo incluye los binarios de escritorio necesarios para Steam (~47 MB en total):
- **Windows** (`x86_64` debug & release)
- **Linux / Steam Deck** (`x86_64` debug & release)
- **macOS** (`universal` debug & release)

## Instalación en cualquier proyecto Godot

### Opción A: Script automático (PowerShell)
```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -TargetProject "C:\ruta\a\tu-juego"
```

### Opción B: Copia manual
Copia `addons/`, `default_bus_layout.tres` y `steam_appid.txt` en la raíz de tu proyecto Godot.

### Activación en Godot
1. Abre tu proyecto en **Godot 4.6+ / 4.7+**.
2. Ve a **Proyecto → Ajustes del Proyecto → Plugins** y activa:
   - **DG Steam Multiplayer** (agrega el autoload `NetSession`)
   - **DG WebRTC Voice Chat** (agrega el autoload `VoiceManager` y habilita `audio/driver/enable_input`)
3. En **Ajustes del Proyecto → Audio → Buses**, confirma que **Default Bus Layout** sea `res://default_bus_layout.tres`.
4. Antes de publicar en Steam, cambia `steam_appid.txt` (`480`) por tu App ID real de Steamworks.

## Uso rápido (GDScript)

### 1. Multiplayer (`NetSession`)
```gdscript
# Steam P2P + Lobbies
NetSession.host_steam("MiNombre", true)        # crea lobby público y hostea
NetSession.invite_steam_friends()              # abre overlay de invitación
NetSession.request_lobbies()                   # lista amigos y lobbies públicos
NetSession.join_steam_lobby(lobby_id, "Yo")    # se une a un lobby por ID

# Fallback Local / LAN (útil para probar 2 ventanas en la misma PC)
NetSession.host_local("Host", 7777)
NetSession.join_local("127.0.0.1", 7777, "Cliente")

# Salir
NetSession.leave("")

# Señales útiles
NetSession.player_joined.connect(func(peer_id, info): ...)
NetSession.player_left.connect(func(peer_id): ...)
NetSession.lobbies_updated.connect(func(lobbies): ...)
```

### 2. Voice Chat (`VoiceManager` + `DGVoiceSpeaker`)
```gdscript
# Control del micrófono local
VoiceManager.toggle_voice()                    # ON / OFF
VoiceManager.set_noise_suppression(true)       # WebRTC Denoise ON / OFF en vivo
VoiceManager.set_echo_test(true)               # escucharte a ti mismo (Opus real)
VoiceManager.set_spatial_voice(true)           # 3D espacial vs plano

# En tu escena de jugador (nodo Mouth de tipo DGVoiceSpeaker / AudioStreamPlayer3D):
func _ready() -> void:
    if not is_local:
        VoiceManager.register_speaker(peer_id, $HeadPivot/Mouth)

func _exit_tree() -> void:
    if not is_local:
        VoiceManager.unregister_speaker(peer_id, $HeadPivot/Mouth)
```

> **Tip importante de Steam:** para datos de baja latencia (voz o posiciones), usa siempre `@rpc(..., "unreliable")`. Nunca uses `"unreliable_ordered"` porque `SteamMultiplayerPeer` lo convierte internamente en `Reliable`.

## Licencias
Este repositorio se publica bajo licencia **MIT** ([LICENSE](LICENSE)). Las librerías nativas incluidas (GodotSteam, TwoVoIP, libopus, WebRTC Audio Processing, SpeexDSP) son **gratuitas para uso comercial** bajo licencias MIT / BSD-3-Clause. Ver [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
