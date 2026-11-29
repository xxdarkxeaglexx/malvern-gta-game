class_name MissionData
extends Resource
## One mission's DATA (no logic): the MissionManager reads it.
##
## Objectives are Dictionaries:
##   {"kind": "reach", "label": ..., "pos": Vector3, "radius": float}
##   {"kind": "reach", "label": ..., "pos": Vector3, "radius": float, "wanted_max": int}
##   {"kind": "wanted_below", "label": ..., "wanted_max": int}
##   {"kind": "enter_car", "label": ..., "pos": Vector3, "radius": float}
##   {"kind": "deliver_car", "label": ..., "pos": Vector3, "radius": float}
## kinds:
##   reach        — the player (on foot or in a car) gets within radius of pos.
##                  If "wanted_max" is present, the reach only counts while
##                  wanted <= wanted_max (the drop-off stays "too hot" until
##                  the heat is lost).
##   wanted_below — wanted <= wanted_max. No position: the waypoint beam
##                  hides for this objective (there is nowhere to point).
##   enter_car    — the player entered the mission target car (Repo).
##                  "pos" is the target car's spawn, for the beam/compass.
##   deliver_car  — the player is IN the target car within radius of pos.

@export var id: String = ""
@export var title: String = ""
@export var blurb: String = ""
@export var payout: int = 0
@export var time_limit: float = 0.0  # 0 = no timer
@export var timer_starts_on_first_objective: bool = false  # true: the clock
	# starts when the first objective completes (Food Run: the pickup).
	# false: the clock starts on accept (Repo).
@export var crash_penalty: bool = false  # true: a hard hit costs 10 s
	# (Food Run: a wall hit at speed is a wrecked delivery, not a fail).
@export var objectives: Array = []


## Short label for the compass marker + HUD status line.
func short_label() -> String:
	match id:
		"food_run":
			return "FOOD RUN"
		"contraband":
			return "CONTRABAND"
		"repo":
			return "REPO"
	return title.to_upper()


## Timer text for the mission list ("4:00", "5:00", "—" for no timer).
func timer_text() -> String:
	if time_limit <= 0.0:
		return "no timer"
	var total := int(ceil(time_limit))
	return "%d:%02d" % [total / 60, total % 60]
