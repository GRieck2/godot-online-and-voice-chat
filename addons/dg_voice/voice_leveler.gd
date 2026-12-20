class_name DGVoiceLeveler
extends RefCounted
## GDScript port of DeliverGames Unity `VoiceLeveler.cs`.
## Listener-side automatic voice leveling with a soft knee limiter.

const TARGET_DB: float = -18.0
const MAX_GAIN_DB: float = 14.0
const MIN_GAIN_DB: float = -6.0
const SPEECH_FLOOR_DB: float = -55.0
const INITIAL_SPEECH_DB: float = -30.0
const RISE_SECONDS: float = 0.3
const FALL_SECONDS: float = 4.0
const KNEE: float = 0.7

var _speech_db: float = INITIAL_SPEECH_DB
var _gain: float = _gain_for_db(INITIAL_SPEECH_DB)


func get_gain_db() -> float:
	return 20.0 * log(maxf(_gain, 1e-5)) / log(10.0)


func process_pcm16_to_stereo_frames(pcm_bytes: PackedByteArray, sample_rate: int, trim: float = 1.0) -> Dictionary:
	var count: int = pcm_bytes.size() >> 1
	var frames := PackedVector2Array()
	if count <= 0:
		return { "frames": frames, "level": 0.0 }

	var level_db: float = DGVoiceGate.level_db_from_pcm16(pcm_bytes)
	var rate: float = float(maxi(sample_rate, 8000))
	if level_db > SPEECH_FLOOR_DB:
		var tau: float = RISE_SECONDS if level_db > _speech_db else FALL_SECONDS
		_speech_db += (level_db - _speech_db) * (1.0 - exp(-float(count) / rate / tau))

	var from_gain: float = _gain
	var to_gain: float = _gain_for_db(_speech_db)
	var delta_gain: float = (to_gain - from_gain) / float(count)

	frames.resize(count)
	for i in range(count):
		var raw: float = float(pcm_bytes.decode_s16(i << 1)) / 32768.0
		var sample: float = _limit(raw * (from_gain + delta_gain * float(i + 1)) * trim)
		frames[i] = Vector2(sample, sample)

	_gain = to_gain
	var out_db: float = level_db + get_gain_db() + 20.0 * log(maxf(trim, 1e-5)) / log(10.0)
	return {
		"frames": frames,
		"level": DGVoiceGate.to_level(out_db),
	}


static func _gain_for_db(speech_db: float) -> float:
	var db_gain: float = clampf(TARGET_DB - speech_db, MIN_GAIN_DB, MAX_GAIN_DB)
	return pow(10.0, db_gain / 20.0)


static func _limit(x: float) -> float:
	var a: float = absf(x)
	if a <= KNEE:
		return x
	var sign_val: float = 1.0 if x >= 0.0 else -1.0
	return sign_val * (KNEE + (1.0 - KNEE) * tanh((a - KNEE) / (1.0 - KNEE)))
