# Third-Party Licenses

This repository bundles precompiled binaries from the following open-source projects for Steam desktop platforms (Windows x64, Linux x64, macOS Universal):

| Library | Version | License | Source |
| --- | --- | --- | --- |
| **GodotSteam (GDExtension)** | 4.24 | MIT | https://codeberg.org/godotsteam/godotsteam |
| **Steamworks SDK** | 1.65 | Valve Steamworks SDK License | https://partner.steamgames.com |
| **TwoVoIP** | 7.0.2 | MIT | https://github.com/goatchurchprime/two-voip-godot-4 |
| **libopus** (via TwoVoIP) | 1.5.2 | BSD-3-Clause | https://github.com/xiph/opus |
| **WebRTC Audio Processing** (via TwoVoIP) | pinned by TwoVoIP 7.0.2 | BSD-3-Clause | https://webrtc.googlesource.com/src |
| **SpeexDSP** (via TwoVoIP) | 1.2.1 | BSD-3-Clause | https://github.com/xiph/speexdsp |

See `addons/godotsteam/license.md` for GodotSteam's full MIT license text.
When shipping a commercial game, include the appropriate attribution notices in your game's credits or licenses file.
