extends Node
## Reusable voice chat autoload for Godot 4 + GodotSteam.
##
## Priority pipeline:
## 1. **WebRTC NS + AGC + Opus 48 kHz** (via TwoVoIP v7.0.2 GDExtension) — Discord-style
##    noise suppression that removes stationary background hiss/fans BEFORE the gate and
##    Opus encoder. Works identically over both Steam (`SteamMultiplayerPeer`) and Local (`ENet`).
## 2. Automatic fallback to **Steam Voice (Opus)** or **Native Mic (PCM16)** if TwoVoIP
##    is unavailable.
##
## IMPORTANT: Always transmits voice with `"unreliable"` (NEVER `"unreliable_ordered"`,
## because SteamMultiplayerPeer converts `unreliable_ordered` into Reliable).

const CODEC_PCM16: int = 0
const CODEC_STEAM_VOICE: int = 1
const CODEC_OPUS: int = 2

const OPUS_SAMPLE_RATE: int = 48000
const OPUS_CHUNK_MS: int = 20
const OPUS_BITRATE: int = 32000
const OPUS_MAX_PACKET_BYTES: int = 1275
const PREROLL_FRAMES: int = 3 # 60 ms pre-roll so word attacks are never clipped
const WEBRTC_GATE_HANG_SEC: float = 0.45

const MAX_STEAM_PACKET_BYTES: int = 2048
const MAX_PCM_PACKET_BYTES: int = 960 # 20 ms @ 24 kHz mono s16
const LOCAL_TARGET_RATE: int = 24000
const MIC_BUS_NAME: StringName = &"MicCapture"

signal voice_state_changed()
signal speaker_level_changed(peer_id: int, level: float)

var voice_enabled: bool = false
var noise_suppression_enabled: bool = true
var echo_test: bool = false
var spatial_voice: bool = true
var sensitivity: float = 0.55
var local_level: float = 0.0
var is_transmitting: bool = false
var backend_label: String = "Idle"

var _gate: DGVoiceGate = DGVoiceGate.new()
var _speakers: Dictionary = {} # peer_id -> DGVoiceSpeaker

var _echo_player: AudioStreamPlayer = null
var _echo_playback: AudioStreamGeneratorPlayback = null
var _echo_rate: int = 24000
var _echo_leveler: DGVoiceLeveler = DGVoiceLeveler.new()

var _echo_opus_player: AudioStreamPlayer = null
var _echo_opus_stream: AudioStream = null
var _echo_opus_playback: Object = null
var _echo_opus_rate: int = 0
var _echo_opus_frame_size: int = 0

var _twovoip_available: bool = false
var _webrtc_cond: Object = null
var _opus_encoder: Object = null
var _webrtc_input_chunk: int = 0
var _webrtc_output_chunk: int = 0
var _input_ring := PackedVector2Array()
var _preroll_chunks: Array[PackedVector2Array] = []
var _webrtc_gate_open: bool = false
var _webrtc_open_until: float = -INF

var _steam_recording: bool = false
var _steam_sample_rate: int = 24000

var _mic_player: AudioStreamPlayer = null
var _mic_capture: AudioEffectCapture = null
var _mic_sample_rate: int = 44100
var _pcm_accum := PackedByteArray()
var _resample_pos: float = 0.0
var _hp_prev_in: float = 0.0
var _hp_prev_out: float = 0.0


func _ready() -> void:
	_twovoip_available = (
		ClassDB.class_exists("TwoVoipWebRTCConditioner")
		and ClassDB.class_exists("TwoVoipOpusEncoder")
		and ClassDB.class_exists("AudioStreamOpus")
	)
	_setup_echo_player()
	_refresh_backend_label()
	NetSession.session_changed.connect(_on_session_changed)
	NetSession.session_closed.connect(_on_session_closed)


func _exit_tree() -> void:
	_stop_steam_recording()
	_stop_native_mic()
	_release_twovoip()


func _process(delta: float) -> void:
	_gate.threshold_db = DGVoiceGate.threshold_for(sensitivity)
	_refresh_backend_label()

	if not voice_enabled:
		is_transmitting = false
		local_level = maxf(0.0, local_level - delta * 3.0)
		_stop_steam_recording()
		_stop_native_mic()
		_reset_webrtc_gate()
		return

	if _twovoip_available:
		_stop_steam_recording()
		_process_webrtc_opus(delta)
	elif _should_use_steam_voice():
		_stop_native_mic()
		_process_steam_voice(delta)
	else:
		_stop_steam_recording()
		_process_native_mic(delta)


func set_voice_enabled(enabled: bool) -> void:
	if voice_enabled == enabled:
		return
	voice_enabled = enabled
	if not voice_enabled:
		_gate.reset()
		_reset_webrtc_gate()
		is_transmitting = false
		_stop_steam_recording()
		_stop_native_mic()
	voice_state_changed.emit()


func toggle_voice() -> bool:
	set_voice_enabled(not voice_enabled)
	return voice_enabled


func set_noise_suppression(enabled: bool) -> void:
	if noise_suppression_enabled == enabled:
		return
	noise_suppression_enabled = enabled
	if _webrtc_cond != null:
		_webrtc_cond.set_denoising_level(4 if enabled else 0) # DENOISING_VERY_HIGH / DISABLED
	_refresh_backend_label()
	voice_state_changed.emit()


func set_echo_test(enabled: bool) -> void:
	echo_test = enabled
	voice_state_changed.emit()


func set_spatial_voice(enabled: bool) -> void:
	spatial_voice = enabled
	for speaker in _speakers.values():
		if is_instance_valid(speaker):
			speaker.set_spatial(enabled)
	voice_state_changed.emit()


func register_speaker(peer_id: int, speaker: DGVoiceSpeaker) -> void:
	_speakers[peer_id] = speaker
	speaker.set_spatial(spatial_voice)


func unregister_speaker(peer_id: int, speaker: DGVoiceSpeaker = null) -> void:
	if speaker == null or _speakers.get(peer_id) == speaker:
		_speakers.erase(peer_id)


func _should_use_steam_voice() -> bool:
	if not NetSession.steam_available:
		return false
	if NetSession.backend_mode == NetSession.BackendMode.LOCAL:
		return false
	return true


func _refresh_backend_label() -> void:
	var next_label: String
	if _twovoip_available:
		next_label = "WebRTC NS + Opus 48kHz" if noise_suppression_enabled else "Opus 48kHz (NS OFF)"
	elif _should_use_steam_voice():
		next_label = "Steam Voice (Opus)"
	else:
		next_label = "Local Mic (PCM16)"

	if next_label != backend_label:
		backend_label = next_label
		voice_state_changed.emit()


func _on_session_changed() -> void:
	_refresh_backend_label()


func _on_session_closed(_reason: String) -> void:
	_stop_steam_recording()
	_stop_native_mic()
	_reset_webrtc_gate()
	_refresh_backend_label()


# ------------------------------------------------------------------ WebRTC NS + Opus 48 kHz backend

func _ensure_twovoip_pipeline() -> bool:
	if _webrtc_cond != null and _opus_encoder != null:
		return true
	if not _twovoip_available:
		return false

	var input_rate: int = int(AudioServer.get_mix_rate())
	# WebRTC APM requires sample rate to be a multiple of 100.
	input_rate = maxi(8000, (input_rate / 100) * 100)

	var cond: Object = ClassDB.instantiate("TwoVoipWebRTCConditioner")
	if cond == null or cond.initialize(OPUS_CHUNK_MS, input_rate, OPUS_SAMPLE_RATE, 1) != OK:
		_twovoip_available = false
		_refresh_backend_label()
		return false

	cond.set_denoising_level(4 if noise_suppression_enabled else 0) # DENOISING_VERY_HIGH / DISABLED
	cond.set_agc_enabled(true)
	cond.set_echo_cancel_enabled(false)

	var out_chunk: int = int(cond.get_output_chunk_size())
	var enc: Object = ClassDB.instantiate("TwoVoipOpusEncoder")
	if enc == null or enc.initialize(OPUS_SAMPLE_RATE, 1, out_chunk) != OK:
		_twovoip_available = false
		_refresh_backend_label()
		return false

	enc.set_bitrate(OPUS_BITRATE)
	enc.set_complexity(5)
	enc.set_signal_type(1) # SIGNAL_VOICE

	_webrtc_cond = cond
	_opus_encoder = enc
	_webrtc_input_chunk = int(cond.get_input_chunk_size())
	_webrtc_output_chunk = out_chunk
	return true


func _release_twovoip() -> void:
	_webrtc_cond = null
	_opus_encoder = null
	_webrtc_input_chunk = 0
	_webrtc_output_chunk = 0
	_input_ring.clear()
	_preroll_chunks.clear()
	_reset_webrtc_gate()


func _reset_webrtc_gate() -> void:
	_webrtc_gate_open = false
	_webrtc_open_until = -INF
	_preroll_chunks.clear()


func _webrtc_threshold_db() -> float:
	# Tuned for WebRTC-denoised audio (default sensitivity 0.55 -> ~ -50 dB).
	return lerpf(-30.0, -68.0, clampf(sensitivity, 0.0, 1.0))


func _process_webrtc_opus(delta: float) -> void:
	if not _ensure_native_mic() or not _ensure_twovoip_pipeline():
		local_level = maxf(0.0, local_level - delta * 3.0)
		is_transmitting = false
		return

	var available: int = _mic_capture.get_frames_available()
	if available <= 0:
		local_level = maxf(0.0, local_level - delta * 2.5)
		return

	var incoming: PackedVector2Array = _mic_capture.get_buffer(available)
	_input_ring.append_array(incoming)

	var threshold_db: float = _webrtc_threshold_db()
	var sent_any: bool = false
	var now_sec: float = float(Time.get_ticks_msec()) * 0.001

	while _input_ring.size() >= _webrtc_input_chunk:
		var raw_chunk: PackedVector2Array = _input_ring.slice(0, _webrtc_input_chunk)
		_input_ring = _input_ring.slice(_webrtc_input_chunk)

		var clean: PackedVector2Array = _webrtc_cond.condition(raw_chunk, PackedVector2Array())
		if clean.size() != _webrtc_output_chunk:
			continue

		var rms: float = float(_webrtc_cond.get_rms())
		var db: float = maxf(-100.0, 20.0 * log(maxf(rms, 1e-5)) / log(10.0))
		local_level = maxf(DGVoiceGate.to_level(db), local_level - 0.04)

		var was_open: bool = _webrtc_gate_open
		if db >= threshold_db:
			_webrtc_open_until = now_sec + WEBRTC_GATE_HANG_SEC
		_webrtc_gate_open = now_sec < _webrtc_open_until

		if _webrtc_gate_open:
			if not was_open:
				# Flush pre-roll chunks with a soft fade-in on the very first chunk.
				for p_idx in range(_preroll_chunks.size()):
					var pre: PackedVector2Array = _preroll_chunks[p_idx]
					if p_idx == 0:
						pre = _apply_fade(pre, true)
					_send_opus_chunk(pre)
				_preroll_chunks.clear()

			_send_opus_chunk(clean)
			sent_any = true
		else:
			if was_open:
				# Soft fade-out on closing chunk to prevent click/radio cut.
				_send_opus_chunk(_apply_fade(clean, false))
				sent_any = true
			else:
				_preroll_chunks.append(clean)
				if _preroll_chunks.size() > PREROLL_FRAMES:
					_preroll_chunks.pop_front()

	is_transmitting = _webrtc_gate_open or sent_any


func _send_opus_chunk(frames: PackedVector2Array) -> void:
	if _opus_encoder == null:
		return
	var packet: PackedByteArray = _opus_encoder.encode_chunk(frames)
	if packet.is_empty():
		return
	if NetSession.is_online:
		_rpc_voice_packet.rpc(CODEC_OPUS, OPUS_SAMPLE_RATE, packet)
	if echo_test:
		_play_echo_opus(packet, OPUS_SAMPLE_RATE, _webrtc_output_chunk)


static func _apply_fade(frames: PackedVector2Array, fade_in: bool) -> PackedVector2Array:
	var n: int = frames.size()
	if n <= 0:
		return frames
	var out: PackedVector2Array = frames.duplicate()
	var denom: float = float(maxi(1, n - 1))
	for i in range(n):
		var g: float = float(i) / denom if fade_in else 1.0 - (float(i) / denom)
		out[i] = out[i] * g
	return out


# ------------------------------------------------------------------ Steam Voice backend (fallback)

func _process_steam_voice(delta: float) -> void:
	var steam: Object = NetSession.get_steam()
	if steam == null:
		return

	if not _steam_recording:
		_steam_sample_rate = clampi(int(steam.getVoiceOptimalSampleRate()), 11025, 48000)
		steam.startVoiceRecording()
		_steam_recording = true

	var sent_any: bool = false
	for _i in range(4):
		var avail: Dictionary = steam.getAvailableVoice()
		var avail_result: int = int(avail.get("result", 1))
		var avail_size: int = int(avail.get("size", 0))
		if avail_result != 0 or avail_size <= 0:
			break

		var got: Dictionary = steam.getVoice(mini(avail_size, MAX_STEAM_PACKET_BYTES))
		var got_result: int = int(got.get("result", 1))
		var payload: PackedByteArray = got.get("buffer", PackedByteArray())
		if got_result != 0 or payload.is_empty():
			break

		sent_any = true
		if NetSession.is_online:
			_rpc_voice_packet.rpc(CODEC_STEAM_VOICE, _steam_sample_rate, payload)

		if echo_test:
			var pcm: PackedByteArray = _decompress_steam_voice(payload, _steam_sample_rate)
			if pcm.size() > 0:
				local_level = maxf(local_level, DGVoiceGate.to_level(DGVoiceGate.level_db_from_pcm16(pcm)))
				_play_echo_pcm16(pcm, _steam_sample_rate)
		else:
			local_level = maxf(local_level, 0.45)

	is_transmitting = sent_any
	if not sent_any:
		local_level = maxf(0.0, local_level - delta * 2.5)


func _stop_steam_recording() -> void:
	if not _steam_recording:
		return
	_steam_recording = false
	var steam: Object = NetSession.get_steam()
	if steam != null:
		steam.stopVoiceRecording()


func _decompress_steam_voice(payload: PackedByteArray, sample_rate: int) -> PackedByteArray:
	var steam: Object = NetSession.get_steam()
	if steam == null:
		return PackedByteArray()
	if payload.size() <= 0 or payload.size() > MAX_STEAM_PACKET_BYTES:
		return PackedByteArray()

	var clamped_rate: int = clampi(sample_rate, 11025, 48000)
	var decomp: Dictionary = steam.decompressVoice(payload, clamped_rate, 24576)
	var result_code: int = int(decomp.get("result", 1))
	var written: int = int(decomp.get("size", 0))
	if result_code != 0 or written <= 0:
		return PackedByteArray()
	var buf: PackedByteArray = decomp.get("uncompressed", PackedByteArray())
	if buf.size() < written:
		return PackedByteArray()
	return buf.slice(0, written)


# ------------------------------------------------------------------ Native Godot Mic capture

func _ensure_native_mic() -> bool:
	if _mic_capture != null and _mic_player != null:
		if not _mic_player.playing:
			_mic_player.play()
		return true

	var bus_idx: int = AudioServer.get_bus_index(MIC_BUS_NAME)
	if bus_idx < 0:
		return false
	if AudioServer.get_bus_effect_count(bus_idx) <= 0:
		return false

	_mic_capture = AudioServer.get_bus_effect(bus_idx, 0) as AudioEffectCapture
	if _mic_capture == null:
		return false

	_mic_sample_rate = maxi(8000, int(AudioServer.get_mix_rate()))
	_mic_player = AudioStreamPlayer.new()
	_mic_player.name = "LocalMicInput"
	_mic_player.stream = AudioStreamMicrophone.new()
	_mic_player.bus = MIC_BUS_NAME
	add_child(_mic_player)
	_mic_player.play()
	return true


func _stop_native_mic() -> void:
	if _mic_player != null:
		_mic_player.stop()
		_mic_player.queue_free()
		_mic_player = null
	_mic_capture = null
	_pcm_accum.clear()
	_input_ring.clear()
	_preroll_chunks.clear()
	_hp_prev_in = 0.0
	_hp_prev_out = 0.0
	_resample_pos = 0.0


func _process_native_mic(delta: float) -> void:
	if not _ensure_native_mic():
		local_level = maxf(0.0, local_level - delta * 3.0)
		is_transmitting = false
		return

	var available: int = _mic_capture.get_frames_available()
	if available <= 0:
		local_level = maxf(0.0, local_level - delta * 2.5)
		return

	var frames: PackedVector2Array = _mic_capture.get_buffer(available)
	var db: float = DGVoiceGate.level_db_from_frames(frames)
	local_level = maxf(DGVoiceGate.to_level(db), local_level - delta * 2.0)

	var now_sec: float = float(Time.get_ticks_msec()) * 0.001
	var gate_open: bool = _gate.push(db, now_sec)
	is_transmitting = gate_open

	if not gate_open:
		_pcm_accum.clear()
		_hp_prev_in = 0.0
		_hp_prev_out = 0.0
		_resample_pos = 0.0
		return

	var step: float = float(_mic_sample_rate) / float(LOCAL_TARGET_RATE)
	var hp_r: float = clampf(1.0 - (2.0 * PI * 80.0 / float(LOCAL_TARGET_RATE)), 0.9, 0.995)
	var frame_count: int = frames.size()
	var pos: float = _resample_pos

	while pos < float(frame_count):
		var mono: float = 0.0
		if step > 1.0:
			var start_idx: int = clampi(int(floor(pos)), 0, frame_count - 1)
			var end_idx: int = clampi(int(ceil(pos + step)), start_idx + 1, frame_count)
			var sum: float = 0.0
			var cnt: int = 0
			for j in range(start_idx, end_idx):
				var fj: Vector2 = frames[j]
				sum += (fj.x + fj.y) * 0.5
				cnt += 1
			mono = sum / float(maxi(cnt, 1))
		else:
			var i0: int = clampi(int(floor(pos)), 0, frame_count - 1)
			var i1: int = clampi(i0 + 1, 0, frame_count - 1)
			var frac: float = pos - float(i0)
			mono = lerpf((frames[i0].x + frames[i0].y) * 0.5, (frames[i1].x + frames[i1].y) * 0.5, frac)

		var filtered: float = mono - _hp_prev_in + hp_r * _hp_prev_out
		_hp_prev_in = mono
		_hp_prev_out = filtered

		var s16: int = clampi(int(round(clampf(filtered, -1.0, 1.0) * 32767.0)), -32768, 32767)
		var cur_size: int = _pcm_accum.size()
		_pcm_accum.resize(cur_size + 2)
		_pcm_accum.encode_s16(cur_size, s16)
		pos += step
	_resample_pos = pos - float(frame_count)

	while _pcm_accum.size() >= MAX_PCM_PACKET_BYTES:
		var chunk: PackedByteArray = _pcm_accum.slice(0, MAX_PCM_PACKET_BYTES)
		_pcm_accum = _pcm_accum.slice(MAX_PCM_PACKET_BYTES)
		if NetSession.is_online:
			_rpc_voice_packet.rpc(CODEC_PCM16, LOCAL_TARGET_RATE, chunk)
		if echo_test:
			_play_echo_pcm16(chunk, LOCAL_TARGET_RATE)


# ------------------------------------------------------------------ Network transport & playback

@rpc("any_peer", "call_remote", "unreliable")
func _rpc_voice_packet(codec: int, sample_rate: int, payload: PackedByteArray) -> void:
	var sender_id: int = multiplayer.get_remote_sender_id()
	if sender_id <= 0 or payload.is_empty():
		return

	var speaker: DGVoiceSpeaker = _speakers.get(sender_id) as DGVoiceSpeaker
	if speaker == null or not is_instance_valid(speaker):
		return

	if codec == CODEC_OPUS:
		if payload.size() > OPUS_MAX_PACKET_BYTES:
			return
		var clamped_rate: int = clampi(sample_rate, 8000, 48000)
		var frame_size: int = clamped_rate * OPUS_CHUNK_MS / 1000
		var lvl: float = speaker.push_opus(payload, clamped_rate, frame_size)
		speaker_level_changed.emit(sender_id, lvl)
		return

	var pcm: PackedByteArray
	if codec == CODEC_STEAM_VOICE:
		pcm = _decompress_steam_voice(payload, sample_rate)
	elif codec == CODEC_PCM16:
		if payload.size() > MAX_PCM_PACKET_BYTES * 2:
			return
		pcm = payload
	else:
		return

	if pcm.size() >= 2:
		var lvl: float = speaker.push_pcm16(pcm, clampi(sample_rate, 8000, 48000))
		speaker_level_changed.emit(sender_id, lvl)


# ------------------------------------------------------------------ Local Echo Test players

func _setup_echo_player() -> void:
	_echo_player = AudioStreamPlayer.new()
	_echo_player.name = "VoiceEchoPlayer"
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = float(_echo_rate)
	gen.buffer_length = 0.2
	_echo_player.stream = gen
	add_child(_echo_player)
	_echo_player.play()
	_echo_playback = _echo_player.get_stream_playback() as AudioStreamGeneratorPlayback


func _play_echo_opus(packet: PackedByteArray, sample_rate: int, frame_size: int) -> void:
	if not _twovoip_available or packet.is_empty():
		return
	if _echo_opus_player == null:
		_echo_opus_player = AudioStreamPlayer.new()
		_echo_opus_player.name = "VoiceEchoOpusPlayer"
		add_child(_echo_opus_player)

	var needs_restart: bool = (
		_echo_opus_stream == null
		or not _echo_opus_player.playing
		or _echo_opus_playback == null
		or _echo_opus_rate != sample_rate
		or _echo_opus_frame_size != frame_size
	)
	if needs_restart:
		if _echo_opus_stream == null:
			_echo_opus_stream = ClassDB.instantiate("AudioStreamOpus") as AudioStream
		_echo_opus_player.stream = _echo_opus_stream
		_echo_opus_rate = sample_rate
		_echo_opus_frame_size = frame_size
		_echo_opus_player.play()
		_echo_opus_playback = _echo_opus_player.get_stream_playback()
		if _echo_opus_playback == null:
			return
		if _echo_opus_playback.initialize(sample_rate, 1, frame_size, 1.0, 2.0) != OK:
			_echo_opus_playback = null
			return
		_echo_opus_playback.push_silence(frame_size)

	var decoded: int = int(_echo_opus_playback.push_opus_packet(packet, 0, 0))
	if decoded < 0:
		_echo_opus_playback = null


func _play_echo_pcm16(pcm_bytes: PackedByteArray, sample_rate: int) -> void:
	if _echo_player == null:
		return
	if _echo_rate != sample_rate:
		_echo_rate = clampi(sample_rate, 8000, 48000)
		var gen := AudioStreamGenerator.new()
		gen.mix_rate = float(_echo_rate)
		gen.buffer_length = 0.2
		_echo_player.stream = gen
		_echo_player.play()
		_echo_playback = _echo_player.get_stream_playback() as AudioStreamGeneratorPlayback

	if _echo_playback == null:
		_echo_playback = _echo_player.get_stream_playback() as AudioStreamGeneratorPlayback
	if _echo_playback == null:
		return

	var res: Dictionary = _echo_leveler.process_pcm16_to_stereo_frames(pcm_bytes, _echo_rate, 1.0)
	var frames: PackedVector2Array = res["frames"]
	var avail: int = _echo_playback.get_frames_available()
	if avail <= 0:
		return
	if frames.size() > avail:
		frames = frames.slice(frames.size() - avail)
	_echo_playback.push_buffer(frames)
