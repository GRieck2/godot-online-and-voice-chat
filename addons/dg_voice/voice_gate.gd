class_name DGVoiceGate
extends RefCounted
## GDScript port of DeliverGames Unity `VoiceGate.cs`.
## Voice activation gate with hang time so word ends are not clipped.

const HANG_TIME: float = 0.4
const DEFAULT_THRESHOLD_DB: float = -45.0

var threshold_db: float = DEFAULT_THRESHOLD_DB
var _open_until: float = -INF


func is_open(now_sec: float) -> bool:
	return now_sec < _open_until


## Maps sensitivity 0..1 to threshold dB (-25 dB strict .. -65 dB very sensitive).
static func threshold_for(sensitivity: float) -> float:
	return lerpf(-25.0, -65.0, clampf(sensitivity, 0.0, 1.0))


func push(level_db: float, now_sec: float) -> bool:
	if level_db >= threshold_db:
		_open_until = now_sec + HANG_TIME
	return is_open(now_sec)


func reset() -> void:
	_open_until = -INF


static func level_db_from_frames(frames: PackedVector2Array) -> float:
	var count: int = frames.size()
	if count <= 0:
		return -100.0
	var sum: float = 0.0
	for i in range(count):
		var mono: float = (frames[i].x + frames[i].y) * 0.5
		sum += mono * mono
	return maxf(-100.0, 20.0 * log(sqrt(sum / float(count)) + 1e-5) / log(10.0))


static func level_db_from_pcm16(pcm_bytes: PackedByteArray) -> float:
	var sample_count: int = pcm_bytes.size() >> 1
	if sample_count <= 0:
		return -100.0
	var sum: float = 0.0
	for i in range(sample_count):
		var s: float = float(pcm_bytes.decode_s16(i << 1)) / 32768.0
		sum += s * s
	return maxf(-100.0, 20.0 * log(sqrt(sum / float(sample_count)) + 1e-5) / log(10.0))


## Maps dB to normalized 0..1 level for meters and talking indicators.
static func to_level(db: float) -> float:
	return clampf((db + 75.0) / 55.0, 0.0, 1.0)
