class_name DGVoiceSpeaker
extends AudioStreamPlayer3D
## Plays streamed remote voice audio with strong 3D spatialization.
## Supports native `AudioStreamOpus` (from TwoVoIP) for 48 kHz WebRTC+Opus voice,
## and falls back to `AudioStreamGenerator` for Steam Voice / PCM16 packets.

@export var spatial_enabled: bool = true
@export var voice_volume: float = 1.0
@export var range_meters: float = 18.0
@export var spatial_panning: float = 2.0
@export var spatial_unit_size: float = 2.5
@export var behind_muffle_strength: float = 0.65

var leveler: DGVoiceLeveler = DGVoiceLeveler.new()
var talk_level: float = 0.0

var _current_rate: int = 24000
var _generator: AudioStreamGenerator = null
var _playback: AudioStreamGeneratorPlayback = null

var _opus_stream: AudioStream = null
var _opus_playback: Object = null
var _opus_rate: int = 0
var _opus_frame_size: int = 0

var _lp_state: float = 0.0
var _behind_factor: float = 0.0


func _ready() -> void:
	set_spatial(spatial_enabled)
	_configure_stream(_current_rate)


func _process(delta: float) -> void:
	talk_level = maxf(0.0, talk_level - delta * 2.5)
	_update_behind_factor(delta)
	_apply_behind_audio_cues()


func _update_behind_factor(delta: float) -> void:
	var target: float = 0.0
	if spatial_enabled and behind_muffle_strength > 0.0:
		var cam: Camera3D = get_viewport().get_camera_3d() if get_viewport() != null else null
		if cam != null:
			var to_speaker: Vector3 = global_position - cam.global_position
			var forward: Vector3 = -cam.global_transform.basis.z
			to_speaker.y = 0.0
			forward.y = 0.0
			if to_speaker.length_squared() > 1e-4 and forward.length_squared() > 1e-4:
				var dot_val: float = to_speaker.normalized().dot(forward.normalized())
				target = clampf(-dot_val, 0.0, 1.0) * clampf(behind_muffle_strength, 0.0, 1.0)
	_behind_factor = move_toward(_behind_factor, target, delta / 0.15)


func _apply_behind_audio_cues() -> void:
	var base_db: float = linear_to_db(maxf(voice_volume, 0.001))
	if spatial_enabled and _behind_factor > 0.01:
		volume_db = base_db + lerpf(0.0, -2.5, _behind_factor)
		attenuation_filter_cutoff_hz = lerpf(16000.0, 2600.0, _behind_factor)
	else:
		volume_db = base_db
		attenuation_filter_cutoff_hz = 16000.0


func set_spatial(enabled: bool) -> void:
	spatial_enabled = enabled
	if enabled:
		attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
		unit_size = spatial_unit_size
		max_distance = range_meters
		panning_strength = spatial_panning
		attenuation_filter_db = -18.0
	else:
		attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED
		panning_strength = 0.0
		unit_size = 100.0
		max_distance = 0.0


func _configure_stream(sample_rate: int) -> void:
	_opus_stream = null
	_opus_playback = null
	_opus_rate = 0
	_opus_frame_size = 0
	_current_rate = clampi(sample_rate, 8000, 48000)
	_generator = AudioStreamGenerator.new()
	_generator.mix_rate = float(_current_rate)
	_generator.buffer_length = 0.2
	stream = _generator
	play()
	_playback = get_stream_playback() as AudioStreamGeneratorPlayback


func _ensure_opus_playback(sample_rate: int, frame_size: int) -> bool:
	if not ClassDB.class_exists("AudioStreamOpus"):
		return false

	var needs_restart: bool = (
		_opus_stream == null
		or stream != _opus_stream
		or not playing
		or _opus_playback == null
		or _opus_rate != sample_rate
		or _opus_frame_size != frame_size
	)
	if needs_restart:
		_generator = null
		_playback = null
		if _opus_stream == null:
			_opus_stream = ClassDB.instantiate("AudioStreamOpus") as AudioStream
		stream = _opus_stream
		_opus_rate = sample_rate
		_opus_frame_size = frame_size
		play()
		_opus_playback = get_stream_playback()
		if _opus_playback == null:
			return false
		var err: Error = _opus_playback.initialize(sample_rate, 1, frame_size, 1.0, 2.0)
		if err != OK:
			_opus_playback = null
			return false
		_opus_playback.push_silence(frame_size) # 20 ms jitter cushion
	return true


func push_opus(packet: PackedByteArray, sample_rate: int, frame_size: int) -> float:
	if packet.is_empty():
		return talk_level
	if not _ensure_opus_playback(sample_rate, frame_size):
		return talk_level

	var decoded: int = int(_opus_playback.push_opus_packet(packet, 0, 0))
	if decoded < 0:
		# Stale timeout recovery: restart episode cleanly and retry.
		_opus_playback = null
		if not _ensure_opus_playback(sample_rate, frame_size):
			return talk_level
		decoded = int(_opus_playback.push_opus_packet(packet, 0, 0))

	if decoded > 0:
		var peak: float = float(_opus_playback.get_tail_max(frame_size))
		var db: float = maxf(-100.0, 20.0 * log(maxf(peak, 1e-5)) / log(10.0))
		talk_level = maxf(talk_level, DGVoiceGate.to_level(db))
	else:
		talk_level = maxf(talk_level, 0.25)

	return talk_level


func push_pcm16(pcm_bytes: PackedByteArray, sample_rate: int) -> float:
	if pcm_bytes.size() < 2:
		return talk_level

	if _generator == null or stream != _generator or _current_rate != sample_rate:
		_configure_stream(sample_rate)

	var result: Dictionary = leveler.process_pcm16_to_stereo_frames(pcm_bytes, _current_rate, voice_volume)
	var frames: PackedVector2Array = result["frames"]
	var level: float = float(result["level"])
	talk_level = maxf(talk_level, level)

	if _behind_factor > 0.01 and frames.size() > 0:
		# Subtle 1-pole low-pass rolloff when speaker is behind the listener.
		var alpha: float = lerpf(1.0, 0.28, _behind_factor)
		var gain_trim: float = lerpf(1.0, 0.78, _behind_factor)
		for i in range(frames.size()):
			var s: float = frames[i].x
			_lp_state += (s - _lp_state) * alpha
			var filtered: float = _lp_state * gain_trim
			frames[i] = Vector2(filtered, filtered)
	elif frames.size() > 0:
		_lp_state = frames[frames.size() - 1].x

	if _playback == null:
		_playback = get_stream_playback() as AudioStreamGeneratorPlayback
	if _playback == null:
		return talk_level

	var available: int = _playback.get_frames_available()
	if available <= 0:
		return talk_level

	if frames.size() > available:
		# Keep the newest samples to prevent latency drift.
		var offset: int = frames.size() - available
		frames = frames.slice(offset)

	_playback.push_buffer(frames)
	return talk_level
