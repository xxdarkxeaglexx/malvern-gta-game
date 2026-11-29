extends Node
## Car radio — procedural chiptune stations (Godot 4.3, gl_compatibility).
##
## No audio files: one AudioStreamGenerator feeds a 16th-note step
## sequencer (64 steps = 4 bars, looping seamlessly — notes always end
## on a step boundary with a 1 ms release, so the loop has no click).
## Three stations, each a different tempo / mood / pattern:
##   0  98.5  PINEY WOODS ROCK        140 BPM driving rock (square lead,
##                                     8th-note bass, kick/snare/hat)
##   1  103.7 CENTRAL TALK & NEWS      72 BPM calm triangle bed + a fake
##                                     headline ticker (no voice — text only)
##   2  106.1 SOUTHERN BASS & HIP-HOP  92 BPM sub-bass boom-bap
## Routed to the "Music" bus (built by main._ensure_audio_buses), so the
## existing music volume slider scales it, master mute silences it, and
## SFX volume never touches it. Station choice persists in settings.cfg
## under the "radio_station" key (see settings_manager.gd).
##
## Cost: 0 draws (audio only). CPU is one _process push loop at
## 22050 Hz — a few thousand sin/triangle evaluations per frame, trivial
## next to the 3D scene; the --radio probe reports the measured push
## rate. Only Shane's ears can judge whether the stations sound good.

const MIX_RATE := 22050
const BUFFER_LENGTH := 0.5  # s of generator buffer
const MASTER_GAIN := 0.75
const LEAD_GAIN := 0.22
const BASS_GAIN := 0.30
const KICK_GAIN := 0.45
const SNARE_GAIN := 0.22
const HAT_GAIN := 0.10

## wave: 0 square, 1 triangle, 2 sine, 3 white noise.
## lead/bass bars: 4 bars x 16 steps, MIDI note or 0 = rest. A note
## rings for its station's hold (steps), then releases.
## kick/snare/hat: 4 x 16-bit masks, bit s = step s of the bar.
const STATIONS := [
	{
		"freq": "98.5", "name": "PINEY WOODS ROCK", "bpm": 140,
		"lead_wave": 0, "bass_wave": 1, "lead_hold": 1, "bass_hold": 1,
		"lead_bars": [
			[64, 0, 67, 0, 69, 0, 67, 64, 62, 0, 64, 0, 67, 69, 71, 0],
			[71, 0, 69, 0, 67, 0, 64, 0, 62, 0, 64, 0, 67, 0, 69, 0],
			[64, 0, 67, 0, 69, 0, 67, 64, 62, 0, 64, 0, 67, 69, 71, 0],
			[71, 0, 69, 0, 67, 0, 64, 0, 62, 0, 64, 0, 76, 0, 0, 0],
		],
		"bass_bars": [
			[40, 0, 40, 0, 40, 0, 40, 0, 40, 0, 40, 0, 40, 0, 40, 0],
			[40, 0, 40, 0, 40, 0, 40, 0, 40, 0, 40, 0, 40, 0, 40, 0],
			[45, 0, 45, 0, 45, 0, 45, 0, 45, 0, 45, 0, 45, 0, 45, 0],
			[47, 0, 47, 0, 47, 0, 47, 0, 47, 0, 47, 0, 47, 0, 47, 0],
		],
		"kick": [0x1111, 0x1111, 0x1111, 0x1111],
		"snare": [0x1010, 0x1010, 0x1010, 0x1010],
		"hat": [0x5555, 0x5555, 0x5555, 0x5555],
	},
	{
		"freq": "103.7", "name": "CENTRAL TALK & NEWS", "bpm": 72,
		"lead_wave": 1, "bass_wave": 1, "lead_hold": 4, "bass_hold": 16,
		"lead_bars": [
			[72, 0, 0, 0, 67, 0, 0, 0, 64, 0, 0, 0, 67, 0, 0, 0],
			[72, 0, 0, 0, 69, 0, 0, 0, 65, 0, 0, 0, 69, 0, 0, 0],
			[74, 0, 0, 0, 71, 0, 0, 0, 67, 0, 0, 0, 71, 0, 0, 0],
			[72, 0, 0, 0, 67, 0, 0, 0, 64, 0, 0, 0, 60, 0, 0, 0],
		],
		"bass_bars": [
			[36, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
			[41, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
			[43, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
			[36, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
		],
		"kick": [0, 0, 0, 0],
		"snare": [0, 0, 0, 0],
		"hat": [0, 0, 0, 0],
	},
	{
		"freq": "106.1", "name": "SOUTHERN BASS & HIP-HOP", "bpm": 92,
		"lead_wave": 0, "bass_wave": 2, "lead_hold": 2, "bass_hold": 6,
		"lead_bars": [
			[0, 0, 0, 0, 69, 0, 0, 0, 0, 0, 0, 0, 72, 0, 69, 0],
			[0, 0, 0, 0, 69, 0, 0, 0, 0, 0, 0, 0, 72, 0, 76, 0],
			[0, 0, 0, 0, 69, 0, 0, 0, 0, 0, 0, 0, 72, 0, 69, 0],
			[0, 0, 0, 0, 69, 0, 0, 0, 0, 0, 0, 0, 72, 0, 0, 0],
		],
		"bass_bars": [
			[33, 0, 0, 0, 0, 0, 0, 33, 0, 0, 33, 0, 0, 0, 0, 0],
			[33, 0, 0, 0, 0, 0, 0, 33, 0, 0, 33, 0, 0, 0, 0, 0],
			[29, 0, 0, 0, 0, 0, 0, 29, 0, 0, 29, 0, 0, 0, 0, 0],
			[31, 0, 0, 0, 0, 0, 0, 31, 0, 0, 31, 0, 0, 0, 0, 0],
		],
		"kick": [0x0481, 0x0481, 0x0481, 0x0481],
		"snare": [0x1010, 0x1010, 0x1010, 0x1010],
		"hat": [0x5555, 0x5555, 0x5555, 0xD555],
	},
]

## News ticker (talk station only): fake names only, never a real
## business or place name. 20 s cycle: headline shows 8 s, hidden 12 s.
const HEADLINES := [
	"Malvern Courthouse clock still 10 minutes fast. Nobody cares.",
	"Sick People Store: wash your hands, Malvern. Flu season is here.",
	"Hellfire Club bake sale raises $42 for a new hose.",
	"Rejects Bank: 'Your money is safe-ish,' says the manager.",
	"McDowell's unveils the McDowell Meal - now with 12% more meal.",
	"WaltsGreens: buy one, get one free on absolutely nothing.",
	"Papa Auto Parts: if it ain't broke, we'll still fix it.",
	"Dollar Jeneral: everything's a dollar, except the stuff that isn't.",
	"Malvern Get Railed Station: trains on time, passengers optional.",
	"Boys & Girls Hangout dodgeball tournament this Friday. Bring a helmet.",
	"Malvern Library fines a man for a book from 1987. He paid in nickels.",
	"United Atheists Church hosts a bake sale. The devil's food cake sold out.",
]

## Real business/place names that must NEVER appear in a headline
## (the --radio probe asserts this for every headline).
const REAL_NAMES := [
	"McDonald", "Walgreens", "Dollar General", "Tractor Supply", "NAPA",
	"Regions", "First Baptist", "Methodist", "Presbyterian", "Saint John",
	"Phillips 66", "Shell", "Valero", "Sunoco", "Murphy USA", "Circle K",
	"Baptist Health",
]


## One synth voice: phase + envelope, advanced per sample.
class Voice:
	var phase := 0.0
	var freq := 440.0
	var vel := 0.0
	var amp := 0.0
	var sustain := 0.0
	var state := 0  # 0 off, 1 attack, 2 ring, 3 release
	var age := 0
	var wave := 0  # 0 square, 1 triangle, 2 sine, 3 noise
	var kind := 0  # 0 melodic, 1 kick, 2 snare, 3 hat
	var hold_until := -1  # absolute step the note rings until


var _settings: RefCounted = null
var _station := 0
var _player: AudioStreamPlayer = null
var _playback: AudioStreamGeneratorPlayback = null
var _pos := 0  # samples since the loop start (station switch resets it)
var _abs_step := -1  # monotonic step counter (hold_until compares to this)
var _step_samples := 2362.0  # samples per 16th step (recomputed per station)
var _kick_mask := 0
var _snare_mask := 0
var _hat_mask := 0
var _fade := 0.0  # 0..1, ramps up over 12 ms after a station switch
var _frames_pushed := 0
var _peak := 0.0  # max |sample| since the last debug_peak() read
var _talk_time := 0.0  # seconds on the talk station (drives the ticker)
var _rng := 123456789  # XORShift32 state for white noise

var _lead := Voice.new()
var _bass := Voice.new()
var _kick := Voice.new()
var _snare := Voice.new()
var _hat := Voice.new()


func setup(p_settings: RefCounted) -> void:
	_settings = p_settings
	var idx := 0
	if _settings != null:
		idx = clampi(int(_settings.get_value("radio_station")), 0, 2)
	_station = idx
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = MIX_RATE
	gen.buffer_length = BUFFER_LENGTH
	_player = AudioStreamPlayer.new()
	_player.stream = gen
	_player.bus = "Music"
	add_child(_player)
	_apply_station()
	_player.play()
	_playback = _player.get_stream_playback()


func _process(delta: float) -> void:
	if _station == 1:
		_talk_time += delta
	if _playback == null:
		return
	var avail := _playback.get_frames_available()
	while avail > 0:
		_playback.push_frame(_next_frame())
		avail -= 1


## --- public API -------------------------------------------------------

func get_station() -> int:
	return _station


func station_label() -> String:
	var st: Dictionary = STATIONS[_station]
	return "RADIO %s - %s" % [String(st["freq"]), String(st["name"])]


func cycle_station() -> void:
	set_station((_station + 1) % STATIONS.size())


func set_station(i: int) -> void:
	var idx := clampi(i, 0, STATIONS.size() - 1)
	if idx == _station and _player != null:
		return
	_station = idx
	if _settings != null:
		_settings.set_value("radio_station", idx)
	_apply_station()


func is_playing() -> bool:
	return _player != null and _player.playing


func set_stream_paused(p: bool) -> void:
	if _player != null:
		_player.stream_paused = p


func frames_pushed() -> int:
	return _frames_pushed


## Max |sample| pushed since the last read (0 = silence). The probe
## reads this over a window to prove the generator is producing real,
## non-silent audio — not just that a label changed.
func debug_peak() -> float:
	var p := _peak
	_peak = 0.0
	return p


## Station identity for the probe: proves a switch changed the stream,
## not just the label.
func debug_pattern() -> String:
	var st: Dictionary = STATIONS[_station]
	return "%s bpm=%d lead_wave=%d bass_wave=%d" % [
		String(st["freq"]), int(st["bpm"]), int(st["lead_wave"]), int(st["bass_wave"])]


func debug_state() -> Dictionary:
	return {
		"station": _station, "label": station_label(),
		"playing": is_playing(), "frames": _frames_pushed,
		"step": _abs_step, "talk_time": _talk_time,
		"news": get_news_banner(),
	}


## Talk-station headline, "" when not on talk or in the hidden part
## of the 20 s cycle. HUD shows it as the news banner.
func get_news_banner() -> String:
	if _station != 1:
		return ""
	if fmod(_talk_time, 20.0) >= 8.0:
		return ""
	var idx := int(_talk_time / 20.0) % HEADLINES.size()
	return "NEWS: " + HEADLINES[idx]


## Probe helper: jump the ticker clock (deterministic banner checks).
func debug_set_talk_time(t: float) -> void:
	_talk_time = t


## Probe helper: every headline, for the real-name guard check.
func debug_headlines() -> Array:
	return HEADLINES.duplicate()


## --- internals --------------------------------------------------------

func _apply_station() -> void:
	var st: Dictionary = STATIONS[_station]
	_step_samples = MIX_RATE * 60.0 / float(int(st["bpm"])) / 4.0
	_kick_mask = 0
	_snare_mask = 0
	_hat_mask = 0
	for bar in 4:
		_kick_mask |= int((st["kick"] as Array)[bar]) << (bar * 16)
		_snare_mask |= int((st["snare"] as Array)[bar]) << (bar * 16)
		_hat_mask |= int((st["hat"] as Array)[bar]) << (bar * 16)
	_pos = 0
	_abs_step = -1
	_fade = 0.0
	_release_voice(_lead)
	_release_voice(_bass)
	_release_voice(_kick)
	_release_voice(_snare)
	_release_voice(_hat)


func _release_voice(v: Voice) -> void:
	if v.state != 0:
		v.state = 3


func _trigger(v: Voice, freq: float, vel: float, wave: int, sustain: float, hold_steps: int, kind: int) -> void:
	v.phase = 0.0
	v.freq = freq
	v.vel = vel
	v.amp = 0.0
	v.sustain = sustain
	v.wave = wave
	v.kind = kind
	v.age = 0
	v.state = 1
	v.hold_until = _abs_step + hold_steps


func _midi_freq(m: int) -> float:
	return 440.0 * pow(2.0, (float(m) - 69.0) / 12.0)


func _noise() -> float:
	_rng ^= _rng << 13
	_rng ^= _rng >> 17
	_rng ^= _rng << 5
	return float(_rng & 0xFFFF) / 32768.0 - 1.0


func _voice_tick(v: Voice) -> float:
	if v.state == 0:
		return 0.0
	v.age += 1
	match v.state:
		1:  # attack: 3 ms melodic, 1 ms drums
			var atk := 66.0 if v.kind == 0 else 22.0
			v.amp += v.vel / atk
			if v.amp >= v.vel:
				v.amp = v.vel
				v.state = 2
		2:  # ring: decay toward sustain (melodic) or exp decay (drums)
			if v.kind == 0:
				v.amp += (v.sustain - v.amp) * 0.0003
			else:
				var dm := 0.9992 if v.kind == 1 else (0.9988 if v.kind == 2 else 0.995)
				v.amp *= dm
				if v.amp < 0.002:
					v.amp = 0.0
					v.state = 0
					return 0.0
		3:  # release: ~1 ms to silence (kills step-boundary clicks)
			v.amp *= 0.82
			if v.amp < 0.002:
				v.amp = 0.0
				v.state = 0
				return 0.0
	var f := v.freq
	if v.kind == 1:  # kick: sine pitch drop 130 -> 45 Hz over 90 ms
		f = 45.0 + 85.0 * (1.0 - minf(float(v.age) / 1985.0, 1.0))
	v.phase += f / MIX_RATE
	if v.phase >= 1.0:
		v.phase -= 1.0
	match v.wave:
		0:
			return (1.0 if v.phase < 0.5 else -1.0) * v.amp
		1:
			return (4.0 * absf(v.phase - 0.5) - 1.0) * v.amp
		2:
			return sin(TAU * v.phase) * v.amp
		_:
			return _noise() * v.amp


func _on_step(abs_step: int, step: int) -> void:
	var st: Dictionary = STATIONS[_station]
	var bar := step / 16
	var s16 := step % 16
	var lead_note: int = int(((st["lead_bars"] as Array)[bar] as Array)[s16])
	var bass_note: int = int(((st["bass_bars"] as Array)[bar] as Array)[s16])
	if lead_note > 0:
		_trigger(_lead, _midi_freq(lead_note), 0.9, int(st["lead_wave"]), 0.45, int(st["lead_hold"]), 0)
	elif abs_step >= _lead.hold_until:
		_release_voice(_lead)
	if bass_note > 0:
		_trigger(_bass, _midi_freq(bass_note), 0.95, int(st["bass_wave"]), 0.55, int(st["bass_hold"]), 0)
	elif abs_step >= _bass.hold_until:
		_release_voice(_bass)
	if (_kick_mask >> step) & 1:
		_trigger(_kick, 130.0, 0.95, 2, 0.0, 0, 1)
	if (_snare_mask >> step) & 1:
		_trigger(_snare, 0.0, 0.5, 3, 0.0, 0, 2)
	if (_hat_mask >> step) & 1:
		_trigger(_hat, 0.0, 0.35, 3, 0.0, 0, 3)


func _next_frame() -> Vector2:
	var abs_step := int(float(_pos) / _step_samples)
	if abs_step != _abs_step:
		_abs_step = abs_step
		_on_step(abs_step, abs_step % 64)
	_pos += 1
	var s := 0.0
	s += _voice_tick(_lead) * LEAD_GAIN
	s += _voice_tick(_bass) * BASS_GAIN
	s += _voice_tick(_kick) * KICK_GAIN
	s += _voice_tick(_snare) * SNARE_GAIN
	s += _voice_tick(_hat) * HAT_GAIN
	if _fade < 1.0:
		_fade = minf(1.0, _fade + 1.0 / (0.012 * MIX_RATE))
	s *= _fade * MASTER_GAIN
	s = clampf(s, -1.0, 1.0)
	var a := absf(s)
	if a > _peak:
		_peak = a
	_frames_pushed += 1
	return Vector2(s, s)
