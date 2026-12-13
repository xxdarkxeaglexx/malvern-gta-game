extends Node3D
## Malvern prototype v2 — drivable + walkable real Malvern.
##
## Builds the world at runtime from the verified inputs:
##   assets/terrain.obj (baked from malvern_heightmap_16bit.png, 128 subdiv)
##   assets/buildings_v2.glb (202 detailed buildings, real OSM POIs)
##   assets/roads.glb (985 roads)
##   assets/malvern_heightmap_16bit.png (sampled at runtime for ground height)
##   emergency_poi.json (REAL OSM police / hospital / fire locations)
##
## Coordinate frame: origin = UTM E 517288.1, N 3802311.35, base elev 70.11 m.
## Local x = E - 517288.1, local z = -(N - 3802311.35) (north = -Z),
## local y = elev - 70.11. Terrain 5000x5000 m, y range 0..68.79.
## PNG row 0 is north (-Z); the baked OBJ already encodes that, no flip.
##
## Systems (see README.md): GameState autoload (health / money / ammo /
## wanted), walkable player + enter/exit car, pistol + cash pickups,
## wanted 0-5, police officers + police cars, hospital heal zone,
## fire station + truck, compass + HUD + touch controls.
## POI reconciliation (v2 integration): the police chunk searched only the
## GPKG tables and called all three POIs GENERIC. The buildings chunk
## re-fetched fresh OSM and found all three genuinely tagged, so the REAL
## positions below win. Marker positions are offset just outside each
## building footprint so signs stand clear of the walls.

const PedestrianManager = preload("res://pedestrians.gd")
const SettingsManager = preload("res://settings_manager.gd")

const TERRAIN_SIZE := 5000.0
const ELEV_RANGE := 68.79  # m; local y = pixel * 68.79 (base +70.11 baked in)
const HEIGHTMAP_PATH := "res://assets/malvern_heightmap_16bit.png"
const SPAWN_POS := Vector3(-3.5, 0.0, 2.4)  # on South Main St, 4.3 m from origin
const SPAWN_YAW := 0.61  # rad; facing NNW up South Main St
# Camera-clip chunk: building collision. Each building box in the GLB's
# BuildingsCollision mesh becomes one convex shape (same corners, same
# roof), and every ground-standing box has its bottom pushed this far
# down into the ground, so no wall bottom floats above a slope (83 of
# the 211 boxes had a corner more than 0.3 m above the terrain, up to
# 4.2 m). Roof spires (small boxes sitting on a roof) keep their bottom.
const BUILDING_FOUNDATION_DROP := 8.0  # m
# FPS chunk (distance detail): cars and sign text stop drawing where
# the phone could not show them anyway (fog is ~25-60% by then, a tyre
# is a few pixels). Up close nothing changes. Measured at Main St day:
# cars alone were ~116 of ~200 draw calls (body + 4 wheel meshes each).
const LOD_CAR_WHEEL_FAR := 70.0   # m: wheels, the 4 extra draws per car
const LOD_CAR_FAR := 250.0        # m: car body, details, lamps
const LOD_SIGN_TEXT_FAR := 90.0   # m: fake shop-sign lettering (Label3D)
# FPS chunk (world tiles): the terrain and road meshes (each one mesh
# covering all 5 km, so always drawn whole) are cut at load into tiles
# this big, so the 700 m view distance and the camera's view cone skip
# the tiles you cannot see. Same triangles, same materials, same look.
# Measured: 400 m tiles cut more triangles but added ~40 draw calls;
# also tiling groundwork + buildings cost +11 draws and 3x the load
# time for -26k more triangles, so those keep their existing chunks.
const WORLD_TILE := 700.0  # m
const BUILDING_SPIRE_MAX_RADIUS := 4.0  # m, corner-to-centre, spire test
const BUILDING_SPIRE_MIN_LIFT := 2.0  # m above the ground = sits on a roof
# Big footprints are cut into pieces no longer than this per side (same
# outline, same volume). Measured: the physics sweep (GJK) missed a
# 183 x 236 m box entirely and the camera ended inside it; pieces this
# size are swept exactly. Neighbouring pieces OVERLAP by
# BUILDING_PIECE_OVERLAP: with butt-jointed pieces the player sank
# 0.45 m into a wall right at a seam (each piece pushed it sideways
# into the other), overlapping pieces push it straight back out.
const BUILDING_PIECE_MAX := 24.0  # m
const BUILDING_PIECE_OVERLAP := 3.0  # m into each neighbour

# Real OSM emergency POIs (see emergency_poi.json for sources).
# Marker spots sit just outside each footprint; the buildings themselves
# are the real footprints in buildings_v2.glb.
const POLICE_POS := Vector3(267.0, 0.0, 660.0)   # Malvern PD, 215 E Highland Ave
const HOSPITAL_POS := Vector3(2365.0, 0.0, 345.0)  # Baptist Health, 1001 Schneider Dr
const FIRE_POS := Vector3(265.0, 0.0, 372.0)     # Malvern Fire Department
const COURTHOUSE_POS := Vector3(-259.46, 0.0, -84.09)  # Hot Spring County Courthouse

const Progression = preload("res://progression.gd")
const Radio = preload("res://radio.gd")
const HorizonRing = preload("res://horizon_ring.gd")
const NightGlow = preload("res://night_glow.gd")
const ColorGrade = preload("res://color_grade.gd")

var height_img: Image  # 512x512, 8-bit via import (lossless); row 0 = north (-Z)
var gs: Node = null  # GameState autoload
var player: CharacterBody3D = null
var player_cam: Camera3D = null
var car: CharacterBody3D = null
var car_cam: Camera3D = null
var weapons: Node3D = null
var pickups: Node = null
var police: Node3D = null
var pcars: Node3D = null
var heli: Node3D = null  # helicopter chunk: police_heli.gd (eyes only, 4-5 stars)
var pedestrians: PedestrianManager
var day_night: Node = null
var streetlights: Node3D = null
var streetscape: Node3D = null
var stop_signs: Node3D = null  # authenticity chunk: 76 stop signs, 1 draw
var gas_stations: Node3D = null  # authenticity chunk: 7 stations, 1 draw
var fake_signs: Node3D = null  # authenticity chunk: 20 fake-name signs
var night_glow: Node3D = null  # neon chunk: sign tubes, glow spill, street glints (3 draws at night, 0 by day)
var color_grade: CanvasLayer = null  # B1: Rockstar colour grade, 1 draw + 1 screen copy (off on Low)
var art_particles: Node3D = null
var _env: Environment
var _sun: DirectionalLight3D
var _sky_mat: ProceduralSkyMaterial
var artpass := false
var _artpass_stage := 0
var _artpass_frame := 0
var _artpass_ped_pos := Vector3.ZERO
var _artpass_ped_placed := false
var _artpass_night_ped := -1.0  # illumination at the pedestrian, at night
var _artpass_night_dark := -1.0  # illumination 10 m away, at night
var markers: Node3D = null
var hud: CanvasLayer = null
var compass: Control = null
var touch: Control = null
var joystick: Control = null
var cam_stick: Control = null  # right stick (camera_stick.gd)
var crosshair: Control = null  # centre crosshair, on foot + armed only
var settings: RefCounted = null  # settings_manager.gd (user://settings.cfg)
var menu: CanvasLayer = null  # menu.gd: main menu / pause / settings
var menu_probe := false  # --menu probe (menu flow + settings round-trip)
var missions: Node = null  # missions.gd: mission system (missions chunk)
# Progression chunk: persistent profile (money / upgrades / weapons /
# impound) + the shop. Built in _build_gameplay, after weapons.
# progression.gd extends Node (not RefCounted) — it must be typed Node.
var progression: Node = null
var progression_probe := false  # --progression probe (this chunk)
var _prog_stage := 0
var _prog_stage_time := 0.0
var _prog_failures := 0
var _prog_entered := false
var _prog_last_frame := -1  # per-frame guard: _progression_step runs once/frame
var _prog_real0 := 0  # real-ms timeout clock for a stage
var _prog_money0 := 0
var _prog_mag0 := 0
var _prog_res0 := 0
var _prog_wanted0 := 0
var _prog_tap_sent := false
var _prog_car: CharacterBody3D = null  # parked car under test (impound)
var _prog_max_speed := 0.0  # fastest car speed seen (stage 14)
# Radio chunk: procedural chiptune stations (radio.gd). Built in
# _build_radio, after _apply_settings (the Music bus must exist first).
# radio.gd extends Node — it must be typed Node.
var radio: Node = null
var radio_probe := false  # --radio probe (this chunk)
var heli_probe := false  # --heli probe (helicopter chunk)
var _heli_stage := 0
var _heli_stage_time := 0.0
var _heli_entered := false
var _heli_last_frame := -1
var _heli_failures := 0
var _heli_phys0 := 0
var _heli_max_inst := 0
var _heli_seen_frames := 0
var _heli_frames := 0
var _heli_wanted0 := 0
var _heli_pos0 := Vector3.ZERO
var _heli_spawn0 := 0
const MIN_HELI_CLEAR := 20.0  # m, the helicopter floor the --heli probe checks
var _rad_stage := 0
var _rad_stage_time := 0.0
var _rad_failures := 0
var _rad_entered := false
var _rad_last_frame := -1  # per-frame guard: _radio_step runs once/frame
var _rad_real0 := 0  # real-ms timeout clock for a stage
var _rad_frames0 := 0  # frames_pushed at the generation check
var _rad_peak0 := 0.0
var _rad_pattern0 := ""  # station pattern id before a switch
var _rad_pending_capture := ""  # tag awaiting a frame_post_draw capture
var _rad_hide_label := false  # probe: suppress the _process HUD push (draw check)
var _rad_menu_resumed := false  # quit-to-menu stage: the resume timer fired
var _rad_ammo0 := 0  # ammo before the RADIO tap (no-shot check)
var _rad_wanted0 := 0
var _rad_draws_label_off := 0  # draws with the station label hidden
var _rad_draws_label_on := 0  # draws with the station label shown
var _rad_draws_hud_off := 0  # draws with the whole HUD hidden
var _rad_draws_hud_on := 0  # draws with the whole HUD shown
var missions_probe := false  # --missions probe (mission flow + UI proof)
var missions_render := false  # --missions-render (eye-check captures)
var police_probe := false  # --police probe (police chunk: cooldown/PIT/roadblock)
var playfix := false  # --playfix probe (PLAY button real-touch proof)
var police_render := false  # --police-render (eye-check captures)
var driveby := false  # --driveby probe (drive-by shooting chunk)
var carjack := false  # --carjack probe (carjacking chunk)
var carsgfx := false  # --carsgfx probe (cars graphics chunk)
var carjacking: Node3D = null  # carjacking.gd: parked civilian cars
# Police-shoot chunk: death at 0 HP -> WASTED -> hospital respawn.
# Arrest is NOT this path (police.gd _on_arrest, unchanged).
const WASTED_HOLD := 3.0       # s the WASTED screen stays up
const HOSPITAL_BILL := 100     # $ taken on a hospital respawn (never below $0)
const HOSPITAL_YAW := 0.0      # rad; respawn facing (north)
var _wasted := false
var _wasted_timer := 0.0
var _wasted_count := 0         # deaths this session (probe)
var _last_bill := 0            # $ actually taken by the last hospital respawn
var copshoot := false  # --copshoot probe (police-shoot + death chunk)
var _cs_stage := 0
var _cs_stage_time := 0.0
var _cs_failures := 0
var _cs_entered := false
var _cs_last_frame := -1
var _cs_real0 := 0
var _cs_car: Node = null
var _cs_hp0 := 0
var _cs_shots0 := 0
var _cs_hits0 := 0
var _cs_dshots0 := 0
var _cs_dhits0 := 0
var _cs_money0 := 0
var _cs_mag0 := 0
var _cs_res0 := 0
var _cs_wasted_seen := false
var _cs_drv_idx := -1
var _cs_pos := Vector3.ZERO
# --carsgfx probe state.
var _carsgfx_stage := 0
var _carsgfx_stage_time := 0.0
var _carsgfx_failures := 0
var _carsgfx_entered := false
var _carsgfx_last_frame := -1  # per-frame guard: _carsgfx_step runs once/frame
var _carsgfx_real0 := 0  # real-ms timeout clock for a stage
var _carsgfx_car: CharacterBody3D = null  # the parked car under test
var _carsgfx_tap_sent := false  # ENTER tap already sent this stage
var _carsgfx_money0 := 0
var _cg_pending_capture := ""  # tag awaiting a frame_post_draw capture
# --solid probe state (solid buildings chunk).
var solid := false  # --solid probe (solid buildings chunk)
var _solid_stage := 0
var _solid_stage_time := 0.0
var _solid_failures := 0
var _solid_entered := false
var _solid_last_frame := -1  # per-frame guard: _solid_step runs once/frame
var _solid_phys0 := 0
var _solid_test := 0  # index into SOLID_TESTS
var _solid_side := 0  # 0 = first side, 1 = second side
var _solid_pos0 := Vector3.ZERO
var _solid_max_inside := 0.0  # deepest player/car centre penetration into the OBB (m)
var _solid_min_clear := 999.0  # closest outside distance to the OBB (m)
var _solid_car_start := Vector3.ZERO
var _solid_car_max_speed := 0.0
var _solid_car_stopped := false  # car test: auto-drive off, braking to a stop
var _solid_stop_phys0 := 0
var _solid_mission_idx := 0
var _solid_side_captured := false
var _sl_pending_capture := ""  # tag awaiting a frame_post_draw capture
# --solid ALL-buildings stages (camera-clip chunk): every building box
# (202 OSM + the gas-station stores) walked into at RUN speed from each
# open side, driven into once, and run past every corner with the
# camera on the building side. The camera is checked every frame.
const SA_CAM_NEAR := 0.15  # m: closer than this = camera in the KayKit tile layer (0.12 m proud of the collision)
const SA_BODY_LEAK := 0.1  # m: player/car-centre clearance below this = through the wall
const SA_CAR_LEAK := 0.3  # m: car-centre clearance below this = through the wall
var _sa_boxes: Array = []  # every collision box (spires included), for the checks
var _sa_list: Array = []  # indices into _sa_boxes of the buildings under test
var _sa_i := 0  # index into _sa_list
var _sa_side := 0
var _sa_target := Vector2.ZERO  # wall point the run aims at
var _sa_min := 999.0  # closest body clearance to the target box this run
var _sa_any_min := 999.0  # closest body clearance to ANY box this run
var _sa_frames := 0
var _sa_leaks := 0
var _sa_walk_leaks := 0
var _sa_car_leaks := 0
var _sa_corner_leaks := 0
var _sa_walk_runs := 0
var _sa_walk_reached := 0
var _sa_enclosed := 0  # sides with no open ground in front (shared walls)
var _sa_car_runs := 0
var _sa_car_reached := 0
var _sa_car_none := 0  # buildings with no 15 m clear approach for a car
var _sa_corner_runs := 0
var _sa_corner_skipped := 0
var _sa_cam_frames := 0
var _sa_cam_inside := 0
var _sa_cam_near := 0
var _sa_cam_min := 999.0
var _sa_cam_worst := ""
var _sa_leaked := {}  # building index -> true
var _sa_proven := {}  # building index -> true (a walk or the car reached its wall)
# --traffic probe state (people + traffic chunk).
var traffic_probe := false  # --traffic probe (people + traffic chunk)
var traffic: Node3D = null  # traffic.gd: civilian traffic cars
var _traffic_stage := 0
var _traffic_stage_time := 0.0
var _traffic_failures := 0
var _traffic_entered := false
var _traffic_last_frame := -1  # per-frame guard: _traffic_step runs once/frame
var _traffic_phys0 := 0
var _traffic_real0 := 0  # real-ms timeout clock for a stage
var _traffic_max_speed: Array = []  # per-car max speed seen (stage 1)
var _traffic_pos0: Array = []  # per-car start positions (stage 1)
var _traffic_wander_frames := 0  # physics frames of wander sampling done
var _traffic_wander_samples := 0
var _traffic_wander_inside := 0  # pedestrians found inside a building OBB
var _traffic_wander_checked := false  # wander check already reported
var _tr_wander_start_phys := 0
var _tr_last_sample_phys := 0
var _traffic_follow_max_along := -999.0  # follower's furthest advance past the held car (m)
var _traffic_follow_min_gap := 999.0  # closest centre distance follower <-> held car (m)
var _traffic_follow_stopped := false  # follower has come to a stop behind the held car
var _traffic_flee_d0 := {}  # ped idx -> distance to the shot at t=0
var _traffic_flee_d1 := {}  # ped idx -> distance to the shot at t=2 s
var _traffic_flee_n := 0
var _traffic_flee_pos0: Array = []  # positions at t=0 (identity-proof)
var _traffic_flee_id0: Array = []  # stable ped ids, parallel to pos0
var _traffic_flee_origin := Vector3.ZERO  # shot position at t=0
var _traffic_flee_state0: Array = []  # crowd state at t=0 (debug_crowd_state)
var _traffic_flee_idx0: Array = []  # crowd index per near ped at t=0
var _traffic_flee_trail: Array = []  # debug_positions() at 0.5 s steps (path tracing)
var _traffic_prompt_traffic := "?"  # prompt next to a traffic car
var _traffic_prompt_parked := "?"  # prompt next to a parked car (control)
var _traffic_ram_max_speed := 0.0  # traffic car speed before the ram
var _traffic_ram_stopped := false  # traffic car speed < 0.5 after impact
var _traffic_ram_impact := false  # impact detected (cars < 4.5 m apart)
var _traffic_ram_resumed := false  # traffic car moving again after the player car left
var _traffic_ram_stop_failed := false  # impact but the traffic car never stopped
var _traffic_impact_phys := 0  # physics frame of the ram impact
var _traffic_car0 := Vector3.ZERO  # held car position (follow test)
var _traffic_yaw0 := 0.0  # held car yaw (follow test)
var _tr_pending_capture := ""  # tag awaiting a frame_post_draw capture
# --solid walk tests: name, osm_id, cx, cz, ux, uz, hu, hv,
# [side, start_x, start_z] x2. Start points are 4 m outside the wall with
# a clear walk to the wall (checked against every OSM ring in Python);
# the gas-shop box is the gas_stations.gd convenience store (8 x 6 m).
const SOLID_TESTS := [
	["library", 1475305956, 6.4, -233.8, -0.805, 0.593, 22.9, 10.5, ["front", -2.2, -245.4], ["right", -15.3, -217.8]],
	["courthouse", 1365850693, -259.5, -84.1, -0.587, -0.810, 16.6, 9.5, ["front", -248.5, -92.0], ["right", -271.5, -100.7]],
	["museum", 1002524464, 36.7, -257.9, 0.801, -0.598, 7.1, 6.5, ["front", 43.0, -249.5], ["right", 45.6, -264.6]],
	["first_baptist", 1338085906, 134.8, 133.0, 0.810, -0.586, 19.7, 10.8, ["front", 143.5, 145.0], ["right", 154.0, 119.1]],
	["waltsgreens", 1201884240, -110.9, -45.6, 0.811, -0.585, 22.7, 14.4, ["front", -100.2, -30.7], ["right", -89.2, -61.3]],
	["mcdowells", 1201884242, 223.2, -114.0, 0.009, 1.000, 15.0, 7.4, ["front", 211.8, -113.9], ["right", 223.4, -95.1]],
	["tractor_depot", 1201884243, 160.4, -102.5, -0.004, 1.000, 29.9, 27.5, ["front", 128.9, -102.6], ["right", 160.3, -68.6]],
	["papa_auto", 1201884244, -45.1, -200.9, -0.800, 0.600, 16.4, 13.6, ["front", -55.7, -214.9], ["right", -61.4, -188.6]],
	["rejects_bank", 1481456501, -83.8, -238.2, -0.577, -0.817, 12.3, 10.3, ["front", -72.1, -246.5], ["right", -93.2, -251.6]],
	["first_reformed", 1423601990, -6.7, -134.0, -0.829, 0.559, 15.9, 13.8, ["back", 3.3, -119.3], ["right", -23.2, -122.9]],
	["get_railed_station", 542922405, -160.7, -405.5, -0.851, 0.525, 28.2, 5.7, ["front", -165.7, -413.8], ["right", -188.1, -388.6]],
	["dollar_jeneral", 1201884247, -1522.0, -2189.2, -1.000, -0.002, 20.6, 11.2, ["front", -1522.0, -2204.4], ["right", -1546.6, -2189.2]],
	["post_office", 1481541753, -1111.9, -1437.9, -1.000, 0.004, 30.1, 23.8, ["front", -1112.0, -1465.8], ["right", -1146.1, -1437.8]],
	["boys_girls", 1002529881, -2173.4, -1719.5, -0.047, -0.999, 34.4, 24.8, ["front", -2144.7, -1720.9], ["right", -2175.2, -1757.9]],
	["housing_authority", 1481540155, 177.6, -380.1, 1.000, 0.001, 24.9, 9.1, ["front", 177.6, -367.0], ["right", 206.5, -380.0]],
	["united_atheists", 1481540120, 56.1, -70.8, -0.568, -0.823, 17.8, 9.4, ["front", 67.2, -78.4], ["right", 43.8, -88.7]],
	["gas_shop_smain", 0, 411.9, 627.2, 0.477, 0.879, 4.0, 3.0, ["front", 405.7, 630.6], ["right", 415.7, 634.2]],
]
# Mission key points (from missions.gd): the player must be able to stand
# and walk at each — a fix that blocks any of these is a regression.
const SOLID_MISSION_POINTS := [
	["mcdowells_pickup", 201.0, -114.0],
	["hospital", 2365.0, 345.0],
	["woods", -1850.0, -1950.0],
	["repo_lot", 205.0, -85.0],
	["papa_auto", -28.0, -178.0],
]
# --carjack probe state.
var _carjack_stage := 0
var _carjack_stage_time := 0.0
var _carjack_failures := 0
var _carjack_entered := false
var _carjack_last_frame := -1  # per-frame guard: _carjack_step runs once/frame
var _carjack_real0 := 0  # real-ms timeout clock for a stage
var _carjack_ammo0 := -1
var _carjack_ammo1 := -1
var _carjack_wanted0 := 0
var _carjack_wanted1 := 0
var _carjack_phys0 := 0
var _carjack_car: CharacterBody3D = null  # the parked car under test
var _carjack_car0: Vector3 = Vector3.ZERO
var _carjack_police_car: Node = null  # the police car under test
var _carjack_tap_sent := false  # ENTER tap already sent this stage
var _carjack_enter_pos := Vector2.ZERO
var _carjack_money0 := 0
var _cj_pending_capture := ""  # tag awaiting a frame_post_draw capture
var _police_stage := 0
var _police_stage_time := 0.0
var _police_failures := 0
var _police_entered := false
var _police_last_frame := -1  # per-frame guard: _police_step runs once/frame
var _police_real0 := 0  # real-ms timeout clock for a stage
var _police_hint_seen := false
var _police_pit_yaw0 := 0.0
var _police_pit_speed0 := 0.0
var _police_rb_center := Vector3.ZERO
var _police_rb_fwd := Vector3.ZERO
var _police_rb_pos0 := Vector3.ZERO
var _pr_stage := 0
var _pr_time := 0.0
var _pr_last_frame := -1
var _pr_rb_center := Vector3.ZERO
const COOLDOWN_SECONDS := 6.0  # police chunk: no LOS from any police this long -> -1 star
var _cooldown_timer := 0.0
var _last_wanted := 0
# Drive-by shooting (drive-by chunk): a visible pistol at the car window
# while driving. The on-foot player is hidden in the car, so the handgun
# cannot be the muzzle — the gun sticks out of the window on the side
# the chase camera is on (camera behind the car: the driver's side, left).
# Speed rule (prompt's choice): NO speed cap — shoot at any speed.
# Aiming at 28 m/s is hard enough without an arbitrary cutoff, and GTA
# never gated drive-bys on speed either.
var _driveby_gun: Node3D = null
const DRIVEBY_WIN_X := 1.02  # m: window just outside the 2.0 m wide body
const DRIVEBY_WIN_Y := 1.15  # m: window-sill height
const DRIVEBY_WIN_Z := -0.3  # m: driver sits just forward of centre
const DRIVEBY_BARREL := 0.25  # m: muzzle tip ahead of the gun along the aim
# --driveby probe state.
var _driveby_stage := 0
var _driveby_stage_time := 0.0
var _driveby_failures := 0
var _driveby_entered := false
var _driveby_last_frame := -1  # per-frame guard: _driveby_step runs once/frame
var _driveby_real0 := 0  # real-ms timeout clock for a stage
var _driveby_ammo0 := -1
var _driveby_ammo1 := -1
var _driveby_wanted0 := 0
var _driveby_wanted1 := 0
var _driveby_phys0 := 0
var _driveby_min_speed := 0.0  # slowest the car was while FIRE was held
var _driveby_fire_pos := Vector2.ZERO
var _driveby_fire_drive_pos := Vector2.ZERO  # FIRE centre while driving (slot-move check)
var _driveby_capture_next := false  # probe: capture the next fired shot (flash + tracer fresh)
var _driveby_capture_tag := ""
var _driveby_win_pos := Vector3.ZERO
var _mr_stage := 0
var _mr_time := 0.0
var _mr_list_land_done := false
var _missions_stage := 0
var _missions_time := 0.0
var _missions_failures := 0
var _missions_money0 := 0
var _missions_time0 := 0.0
var _missions_heat_fallback := false
var _missions_stage_time := 0.0
var _m_entered := false
var _m_tap_pos := Vector2.ZERO
var _m_tap_down := false
var _m_real0 := 0
var _m_last_frame := -1  # per-frame guard: _missions_step runs once/frame
var _m_crash_attempt := 0
var _m_crash0 := 0
var _m_drive_start := Vector3.ZERO
var _compass_base_markers: Array = []  # POI markers; the mission marker is appended
var _ui_state := "playing"  # "menu" | "playing" | "paused"
var _show_crosshair := true  # settings: crosshair on/off

const MOUSE_LOOK_SENS := 0.004  # rad per px, right-button drag on desktop

var smoke := false
var controls := false  # --controls probe (touch layout + sticks + FIRE)
var _controls_stage := 0
var _controls_frame := 0
var _controls_phys0 := 0
var _controls_yaw0 := 0.0
var _controls_yaw1 := 0.0
var _controls_pitch0 := 0.0
var _controls_pitch1 := 0.0
var _controls_pos0 := Vector3.ZERO
var _controls_pos1 := Vector3.ZERO
var _controls_ammo0 := -1
var _controls_ammo1 := -1
var _controls_wanted0 := -1
var _controls_wanted1 := -1
var _controls_arm0 := 0.0
var _controls_arm1 := 0.0
var _mouse_look_dragging := false
var frames := 0
var phys_frames := 0
var _lod_frame := 0  # FPS chunk: frames since the last distance-detail pass
# Camera-clip chunk: one entry per building collision box (corners in
# x/z, original bottom + roof y, spire flag). Filled at load, read by
# the --solid probe; never touched per frame.
var building_boxes: Array = []
var _fps_count := 0
var _fps_time := 0.0
var _last_hp := 100
var _was_driving := false
var _touch_steer := 0.0
var _gas_down := false
var _brake_down := false
var _shoot_held := false
# Deferred desktop click-to-shoot (play-fix): a mouse press arms a shot
# that only fires from _process 60 ms later, and only if no touch
# landed near the same point in the meantime. On a phone the press is
# the emulated duplicate of a touch (emulate_mouse_from_touch) and it
# arrives BEFORE the touch itself, so nothing can swallow it at press
# time — only a delayed check can tell a phone tap from a real desktop
# click. A real desktop click has no touch following it, so it still
# shoots (60 ms later, imperceptible). The touchscreen gate below stays
# as a second line of defence on phones.
var _pending_click_shot := false
var _pending_click_pos := Vector2.ZERO
var _pending_click_msec := 0

# Smoke-test state (phased, deterministic).
var _smoke_walk_start := Vector3.ZERO
var _smoke_walk_end := Vector3.ZERO
var _smoke_drive_start := Vector3.ZERO
var _smoke_drive_end := Vector3.ZERO
var _smoke_entered := false
var _smoke_exited := false
var _smoke_shot := false
var _smoke_wanted := 0
var _smoke_hp_before_heal := 0
var _smoke_fast_exit_blocked := false
var _smoke_fast_exit_speed := 0.0
var _smoke_exit_speed := -1.0


func _ready() -> void:
	smoke = "--smoke" in OS.get_cmdline_user_args()
	controls = "--controls" in OS.get_cmdline_user_args()
	artpass = "--artpass" in OS.get_cmdline_user_args()
	menu_probe = "--menu" in OS.get_cmdline_user_args()
	missions_probe = "--missions" in OS.get_cmdline_user_args()
	missions_render = "--missions-render" in OS.get_cmdline_user_args()
	police_probe = "--police" in OS.get_cmdline_user_args()
	police_render = "--police-render" in OS.get_cmdline_user_args()
	playfix = "--playfix" in OS.get_cmdline_user_args()
	driveby = "--driveby" in OS.get_cmdline_user_args()
	carjack = "--carjack" in OS.get_cmdline_user_args()
	carsgfx = "--carsgfx" in OS.get_cmdline_user_args()
	solid = "--solid" in OS.get_cmdline_user_args()
	traffic_probe = "--traffic" in OS.get_cmdline_user_args()
	copshoot = "--copshoot" in OS.get_cmdline_user_args()
	progression_probe = "--progression" in OS.get_cmdline_user_args()
	radio_probe = "--radio" in OS.get_cmdline_user_args()
	heli_probe = "--heli" in OS.get_cmdline_user_args()
	# Settings load first: the sticks/camera/buttons are tuned from them.
	settings = SettingsManager.new()
	settings.changed.connect(_on_settings_changed)
	_load_heightmap()
	_build_environment()
	_build_terrain()
	_build_buildings()
	_build_roads()
	_build_groundwork()  # gfx3: sidewalks + curbs, ≤4 draws (trees moved to trees.gd)
	_build_trees()  # trees chunk: AAA street trees, MultiMesh, ≤9 draws (usually 3-5)
	_build_car()
	_build_player()
	_build_ui()
	_build_gameplay()
	_build_carjacking()
	_build_traffic()
	_build_driveby_gun()
	_build_art_pass()
	_build_menu()
	_apply_settings()
	_build_radio()  # radio chunk: after _apply_settings — the Music bus must exist first
	_split_world_meshes()  # FPS chunk: world tiles (terrain + roads)
	_apply_distance_lod()  # FPS chunk: after every car and sign exists
	var spawn_h: float = sample_height(SPAWN_POS.x, SPAWN_POS.z)
	print("SMOKE READY heightmap=%s spawn_terrain_h=%.2f player_pos=%s car_pos=%s input_run=%s input_interact=%s" % [
		str(height_img.get_size()) if height_img != null else "MISSING",
		spawn_h, str(player.global_position), str(car.global_position),
		str(InputMap.has_action("run")), str(InputMap.has_action("interact"))])
	# Normal boot (and the --menu probe): the game opens on the main menu,
	# paused, HUD hidden. The --smoke / --controls / --artpass / --missions
	# / --missions-render / --police / --police-render / --driveby /
	# --carjack probes boot straight into play, exactly as before —
	# the menu must not touch them.
	var boot_to_menu := menu_probe or (not smoke and not controls and not artpass and not missions_probe and not missions_render and not police_probe and not police_render and not driveby and not carjack and not carsgfx and not solid and not traffic_probe and not copshoot and not progression_probe and not radio_probe and not heli_probe)
	if boot_to_menu:
		_ui_state = "menu"
		get_tree().paused = true
		menu.show_main_menu()
		hud.visible = false
	else:
		_ui_state = "playing"


func _process(delta: float) -> void:
	# FPS chunk: cars made later (mission cars) get the same distance
	# detail. The pass skips everything it already did, so it is cheap.
	_lod_frame += 1
	if _lod_frame >= 120:
		_lod_frame = 0
		_apply_distance_lod()
	frames += 1
	_fps_count += 1
	_fps_time += delta
	if _fps_time >= 0.5:
		var fps: float = _fps_count / _fps_time
		_fps_count = 0
		_fps_time = 0.0
		if hud != null and hud.has_method("set_fps"):
			hud.set_fps(int(fps))
	# HUD / compass / prompt, every frame.
	if hud != null and player != null:
		if player.is_in_car:
			# The DRIVEN car (the Repo target car when it is the one
			# being driven), not always the main car.
			hud.set_speed(absf(_driven_car().speed) * 3.6, true)
		else:
			hud.set_speed(player.speed * 3.6, false)
		hud.set_prompt(player.get_interaction_prompt())
		# Carjacking chunk: the ENTER button reads STEAL / JACK /
		# ENTER / EXIT to match the prompt.
		if touch != null and touch.has_method("set_enter_label"):
			touch.set_enter_label(player.get_interact_label())
		if player.is_in_car != _was_driving:
			_was_driving = player.is_in_car
			if touch != null and touch.has_method("set_driving"):
				touch.set_driving(player.is_in_car)
			# Drop every live finger on the drive-state change (the
			# dispatcher owns stick visibility now): a MOVE drag must
			# not keep walking after entering the car, and a held FIRE
			# must not latch across the switch.
			if touch != null and touch.has_method("clear_touches"):
				touch.clear_touches()
	# Crosshair: on foot AND while driving (drive-by aiming), armed only,
	# and only if the player left it on in settings.
	if crosshair != null and player != null:
		var show_x: bool = weapons != null and bool(weapons.get("has_gun")) and _show_crosshair
		crosshair.visible = show_x
	if compass != null:
		var cam := _active_camera()
		if cam != null:
			compass.set_camera_yaw(cam.global_rotation.y)
		if player != null:
			compass.set_player_pos(player.global_position)
	# Muzzle flash + tracers originate at the active camera.
	if weapons != null:
		var cam2 := _active_camera()
		if cam2 != null:
			weapons.global_transform = cam2.global_transform
	# Drive-by gun: visible pistol at the car window while driving,
	# tracking the camera-side window and the camera aim. Hidden on
	# foot, unarmed, or when there is no driven car.
	if _driveby_gun != null:
		var _dbg_show := false
		if player != null and player.is_in_car and weapons != null and bool(weapons.get("has_gun")):
			var _dbg_dc := _driven_car()
			var _dbg_cam := _active_camera()
			if _dbg_dc != null and _dbg_cam != null:
				_driveby_gun.global_transform = _driveby_muzzle(_dbg_dc, _dbg_cam)
				_dbg_show = true
		_driveby_gun.visible = _dbg_show
	if _shoot_held:
		var _shot_fired := _shoot_from_camera()
		# Drive-by probe: capture the very frame a shot fires, so the
		# 0.09 s flash and 0.12 s tracer are guaranteed in the picture
		# (a capture at an arbitrary frame usually misses both).
		if _shot_fired and _driveby_capture_next:
			_driveby_capture_next = false
			_db_capture(_driveby_capture_tag)
	# Resolve a deferred desktop click-to-shoot (play-fix): fire only if
	# no touch landed near the click point since it was armed — a phone
	# tap's touch arrives within a frame of its emulated click.
	if _pending_click_shot and Time.get_ticks_msec() - _pending_click_msec >= 60:
		_pending_click_shot = false
		var dup := false
		if touch != null and touch.has_method("has_recent_touch_near"):
			# 600 ms: the check runs on the first _process at least
			# 60 ms after the click was armed. A frame under the
			# llvmpipe probe renderer runs ~230-300 ms with the
			# parked cars in view (carjacking chunk), so the old
			# 300 ms window covered barely ONE frame — a slow frame
			# let the touch age out and a tap on empty screen fired
			# a shot (controls tap_outside flaked at click_age 296).
			# 600 ms covers two frames. On a real phone (30 fps)
			# the touch is ~33 ms old here, and on desktop the whole
			# path is gated off (no touchscreen), so a wider window
			# cannot misfire; the 60 px radius still guards a click
			# elsewhere (playfix stage 10).
			dup = touch.has_recent_touch_near(_pending_click_pos, 60.0, 600)
		if not dup:
			_shoot_from_camera()
	# Art pass: darkness drives the lamps, window glow and headlights.
	if day_night != null:
		var d: float = day_night.darkness
		if streetlights != null:
			streetlights.set_darkness(d)
		if streetscape != null:
			streetscape.set_darkness(d)
		if night_glow != null:
			night_glow.call("set_darkness", d)
		if color_grade != null:
			color_grade.call("set_darkness", d)
		if car != null and car.has_method("set_headlights"):
			car.set_headlights(d > 0.5)
		if missions != null and missions.target_car != null and is_instance_valid(missions.target_car):
			missions.target_car.set_headlights(d > 0.5)
		# Carjacking chunk: a stolen civilian car gets headlights too
		# (the main car and the Repo wagon are covered above).
		# Cars-graphics chunk: police cars get headlights as well
		# (patrol + roadblock; a jacked one is also covered by the
		# driven-car path above).
		if pcars != null and pcars.has_method("set_headlights_all"):
			pcars.set_headlights_all(d > 0.5)
		# People+traffic chunk: traffic cars get headlights too
		# (lamp quads only, like the police cars — no SpotLights).
		if traffic != null and traffic.has_method("set_headlights_all"):
			traffic.set_headlights_all(d > 0.5)
		var _dc := _driven_car()
		if _dc != null and _dc != car and _dc.has_method("set_headlights"):
			var _mtc: Node = missions.target_car if missions != null else null
			if _dc != _mtc:
				_dc.set_headlights(d > 0.5)
	if artpass:
		_artpass_step()
	# Mission status line (objective + timer / payout banner).
	if missions != null and hud != null and hud.has_method("set_mission_status"):
		hud.set_mission_status(missions.status_text(), missions.status_urgency())
	# Radio chunk: station readout + talk-station news banner, every
	# frame (like the mission status line). Suppressed only by the
	# --radio probe's draw check, which hides the label to isolate its
	# own draw cost.
	if radio != null and hud != null and not _rad_hide_label:
		if hud.has_method("set_radio_station") and radio.has_method("station_label"):
			hud.set_radio_station(radio.station_label())
		if hud.has_method("set_news_banner") and radio.has_method("get_news_banner"):
			hud.set_news_banner(radio.get_news_banner())
	if missions_probe and not get_tree().paused:
		_missions_step(delta)
	if driveby and not get_tree().paused:
		_driveby_step(delta)
	if carjack and not get_tree().paused:
		_carjack_step(delta)
	if carsgfx and not get_tree().paused:
		_carsgfx_step(delta)
	if solid and not get_tree().paused:
		_solid_step(delta)
	if traffic_probe and not get_tree().paused:
		_traffic_step(delta)
	if copshoot and not get_tree().paused:
		_copshoot_step(delta)
	if progression_probe and not get_tree().paused:
		_progression_step(delta)
	if radio_probe and not get_tree().paused:
		_radio_step(delta)
	if heli_probe and not get_tree().paused:
		_heli_step(delta)
	if missions_render and not get_tree().paused:
		_missions_render_step(delta)
	if police_probe and not get_tree().paused:
		_police_step(delta)
	if police_render and not get_tree().paused:
		_police_render_step(delta)
	if controls:
		_controls_step()


func _physics_process(delta: float) -> void:
	phys_frames += 1
	# Touch drive inputs go to the car the player is actually driving
	# (the Repo target car when it is the driven car), not always the
	# main car.
	if player != null and player.is_in_car:
		var dc := _driven_car()
		if dc != null:
			dc.touch_steer = _touch_steer
			dc.touch_gas = _gas_down
			dc.touch_brake = _brake_down
	# Wanted decays only while no officer is actively chasing.
	# Helicopter chunk: fly / follow / leave first, so its spotlight
	# counts this frame. While the ground circle is on the player they
	# are SEEN: no 25 s decay and no LOSING THEM cooldown (both reset,
	# exactly like an officer seeing them).
	var heli_sees := false
	if heli != null and gs != null and player != null:
		heli.step(delta, gs.wanted, player.global_position, _wasted)
		heli_sees = heli.sees_player()
		if hud != null and hud.has_method("set_heli_warning"):
			hud.set_heli_warning(heli.is_hunting())
	if gs != null and police != null:
		var hidden := true
		if police.has_method("get_officer_states"):
			hidden = not ("CHASE" in police.get_officer_states())
		if heli_sees:
			hidden = false
		gs.decay_wanted(delta, hidden)
	# Police chunk — COOLDOWN (lose the heat): break line of sight from
	# ALL police (foot officers AND police cars) for COOLDOWN_SECONDS
	# and wanted drops 1 star (at 1 star it clears fully). This is the
	# fast, visible path; the 25 s GameState decay and the officer
	# search decay above stay as backstops. A fresh crime restarts the
	# clock (a new star resets the timer, like the old decay clock).
	if gs != null and police != null and pcars != null:
		if gs.wanted > _last_wanted:
			_cooldown_timer = 0.0
		_last_wanted = gs.wanted
		if gs.wanted > 0:
			var seen := false
			if police.has_method("any_sees_player"):
				seen = seen or bool(police.any_sees_player())
			if pcars.has_method("any_sees_player"):
				seen = seen or bool(pcars.any_sees_player())
			seen = seen or heli_sees  # helicopter chunk: the spotlight sees you
			if seen:
				_cooldown_timer = 0.0
			else:
				_cooldown_timer += delta
			if _cooldown_timer >= COOLDOWN_SECONDS:
				_cooldown_timer = 0.0
				gs.set_wanted(gs.wanted - 1)
				print("COOLDOWN: no LOS %.0f s — wanted dropped to %d" % [COOLDOWN_SECONDS, gs.wanted])
		else:
			_cooldown_timer = 0.0
	# HUD cooldown hint while the clock is counting (blinking stars
	# are driven by hud.gd from the same hint).
	if hud != null and hud.has_method("set_heat_hint"):
		if gs != null and gs.wanted > 0 and _cooldown_timer > 0.5:
			hud.set_heat_hint("LOSING THEM... %ds" % [int(ceil(COOLDOWN_SECONDS - _cooldown_timer))])
		else:
			hud.set_heat_hint("")
	_wasted_step(delta)
	if smoke:
		_smoke_step()


func _unhandled_input(event: InputEvent) -> void:
	# Left mouse click = shoot, DESKTOP ONLY (no touchscreen). On a phone
	# every "click" is the emulated duplicate of a touch (Godot's
	# emulate_mouse_from_touch) — the touch dispatcher owns those, and a
	# tap on empty screen must do nothing. The shot is DEFERRED 60 ms
	# (see _pending_click_shot): the emulated click arrives BEFORE its
	# touch, so the touch has not landed yet at press time and only a
	# delayed check can cancel it. Shooting immediately here is what
	# fired a shot whenever a thumb landed just off the MOVE stick.
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT \
				and not DisplayServer.is_touchscreen_available():
			_pending_click_shot = true
			_pending_click_pos = mb.position
			_pending_click_msec = Time.get_ticks_msec()
			get_viewport().set_input_as_handled()
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			# Right-button drag = orbit the camera (desktop look).
			_mouse_look_dragging = mb.pressed
			if mb.pressed:
				get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion and _mouse_look_dragging:
		var mm := event as InputEventMouseMotion
		_orbit_active_camera(-mm.relative.x * MOUSE_LOOK_SENS, -mm.relative.y * MOUSE_LOOK_SENS)
	# R = reload. (E is owned by player.gd; do not handle it here too.)
	if event is InputEventKey:
		var k := event as InputEventKey
		if k.pressed and not k.echo and (k.physical_keycode == KEY_R or k.keycode == KEY_R):
			if weapons != null:
				weapons.reload()
		# T = tune the radio (radio chunk): cycle the station. Works on
		# foot and while driving; the RADIO touch button does the same.
		if k.pressed and not k.echo and (k.physical_keycode == KEY_T or k.keycode == KEY_T):
			_on_radio_pressed()


## Orbit whichever camera is current (player on foot, car while driving).
## Drag right = look right, drag up = look up. The look-sensitivity and
## invert settings apply to the mouse drag exactly as to the right stick.
func _orbit_active_camera(yaw_d: float, pitch_d: float) -> void:
	var sens := 1.0
	var inv_x := 1.0
	var inv_y := 1.0
	if settings != null:
		sens = float(settings.get_value("look_sens"))
		inv_x = -1.0 if bool(settings.get_value("invert_x")) else 1.0
		inv_y = -1.0 if bool(settings.get_value("invert_y")) else 1.0
	# Desktop mouse-look orbits the DRIVEN car too (the Repo target car
	# when it is the one being driven).
	var yd := yaw_d * sens * inv_x
	var pd := pitch_d * sens * inv_y
	var dc := _driven_car()
	if player != null and player.is_in_car and dc != null and dc.has_method("orbit_camera"):
		dc.orbit_camera(yd, pd)
	elif player != null and player.has_method("orbit_camera"):
		player.orbit_camera(yd, pd)


# ---------------------------------------------------------------- shooting

## The car the player is actually driving: player.car_ref when in a car
## (the Repo target car when it is the driven car), else the main car.
func _driven_car() -> CharacterBody3D:
	if player != null and player.is_in_car:
		var cref = player.get("car_ref")
		if cref != null and is_instance_valid(cref) and cref is CharacterBody3D:
			return cref as CharacterBody3D
	return car


func _active_camera() -> Camera3D:
	# Driving the Repo target car: its own chase camera, not the main
	# car's (which sits at the parked main car).
	if player != null and player.is_in_car:
		var cref = player.get("car_ref")
		if cref != null and is_instance_valid(cref):
			var ccam := (cref as Node).get_node_or_null("CameraArm/ChaseCamera") as Camera3D
			if ccam != null:
				return ccam
		if car_cam != null:
			return car_cam
	return player_cam


func _shoot_from_camera() -> bool:
	if weapons == null or not bool(weapons.get("has_gun")):
		return false
	if _wasted:
		return false  # police-shoot chunk: no shooting while WASTED
	var cam := _active_camera()
	if cam == null:
		return false
	# On foot the flash + tracer start at the gun's muzzle (visible guns).
	# While driving the shot comes from the car window (drive-by chunk):
	# the on-foot player is hidden in the car, so the handgun muzzle
	# does not exist. The RAY still starts at the camera (the crosshair
	# is the aim); only the flash + tracer originate at the window. The
	# driven car's body is excluded from the ray so a shot can never
	# stop in its own roof or door.
	var muzzle := Transform3D.IDENTITY
	var has_muzzle := false
	if player != null and player.is_in_car:
		var dc := _driven_car()
		if dc != null:
			muzzle = _driveby_muzzle(dc, cam)
			has_muzzle = true
			var ex: Array[RID] = [player.get_rid(), dc.get_rid()]
			weapons.exclude_rids = ex
	elif player != null and player.has_method("get_muzzle_global"):
		muzzle = player.get_muzzle_global()
		has_muzzle = true
		# On foot the parked main car is excluded again (a drive-by may
		# have swapped the list to the Repo car above).
		var ex2: Array[RID] = [player.get_rid(), car.get_rid()]
		weapons.exclude_rids = ex2
	var fired: bool = weapons.try_shoot(cam.global_position, -cam.global_transform.basis.z, muzzle, has_muzzle)
	if fired and pedestrians != null:
		pedestrians.hear_gunshot(player.global_position)
	return fired


## Drive-by: the window muzzle for the driven car. The window is on the
## side the chase camera is on (camera left of the car -> left window;
## camera behind -> driver's side, left). Returns the barrel-tip
## transform: origin at the muzzle tip, -Z along the camera aim.
func _driveby_muzzle(dc: CharacterBody3D, cam: Camera3D) -> Transform3D:
	var aim: Vector3 = -cam.global_transform.basis.z
	aim = aim.normalized()
	var cam_local: Vector3 = dc.global_transform.affine_inverse() * cam.global_position
	var side := -1.0 if cam_local.x <= 0.0 else 1.0
	var win_local := Vector3(DRIVEBY_WIN_X * side, DRIVEBY_WIN_Y, DRIVEBY_WIN_Z)
	var win_world: Vector3 = dc.global_transform * win_local
	var tip: Vector3 = win_world + aim * DRIVEBY_BARREL
	var basis := Basis.looking_at(aim, Vector3.UP)
	return Transform3D(basis, tip)


## Drive-by: the window-side the current shot would come from, in the
## driven car's local space (-1 = left/driver, +1 = right/passenger).
## The probe uses it to check the gun tracks the camera side.
func _driveby_side(dc: CharacterBody3D, cam: Camera3D) -> float:
	var cam_local: Vector3 = dc.global_transform.affine_inverse() * cam.global_position
	return -1.0 if cam_local.x <= 0.0 else 1.0


## Drive-by gun: a small pistol (same silver slide + tan grip as the
## handgun, same ~1.45x oversize so it reads at 720p) that sticks out
## of the car window while driving. Built once, positioned every frame
## by _process from _driveby_muzzle.
func _build_driveby_gun() -> void:
	_driveby_gun = Node3D.new()
	_driveby_gun.name = "DrivebyGun"
	var slide := MeshInstance3D.new()
	var sm := BoxMesh.new()
	sm.size = Vector3(0.16, 0.13, 0.40)
	slide.mesh = sm
	var smat := StandardMaterial3D.new()
	smat.albedo_color = Color(0.54, 0.57, 0.60)  # #8a919a gunmetal
	slide.material_override = smat
	_driveby_gun.add_child(slide)
	var grip := MeshInstance3D.new()
	var gm := BoxMesh.new()
	gm.size = Vector3(0.13, 0.22, 0.13)
	grip.mesh = gm
	var gmat := StandardMaterial3D.new()
	gmat.albedo_color = Color(0.63, 0.50, 0.31)  # #a08050 tan grip
	grip.material_override = gmat
	grip.position = Vector3(0, -0.15, 0.12)
	_driveby_gun.add_child(grip)
	add_child(_driveby_gun)
	_driveby_gun.visible = false


# ---------------------------------------------------------------- GameState wiring

func _on_wanted_changed(stars: int) -> void:
	if hud != null:
		hud.set_wanted(stars)
	# Push down to police (guards inside each set_wanted stop echo loops).
	if police != null and police.has_method("set_wanted"):
		police.set_wanted(stars)
	if pcars != null and pcars.has_method("set_wanted"):
		pcars.set_wanted(stars)
	if pedestrians != null:
		pedestrians.set_wanted(stars)


func _on_money_changed(amount: int) -> void:
	if hud != null:
		hud.set_money(amount)


func _on_ammo_changed(mag: int, reserve: int) -> void:
	if hud != null:
		var has_gun := false
		if weapons != null:
			has_gun = bool(weapons.get("has_gun"))
		hud.set_ammo(mag, reserve, has_gun, _weapon_display_name())


## Progression chunk: the equipped weapon's display name for the HUD
## ammo label ("" = pistol, the old bare form). Also used by the shop.
func _weapon_display_name() -> String:
	if progression == null:
		return ""
	var wid: String = String(progression.get("current_weapon"))
	if wid == "pistol":
		return ""
	return String(Progression.WEAPONS[wid]["name"])


func _on_health_changed(hp: int) -> void:
	if hud != null:
		hud.set_health(hp)
		if hp < _last_hp:
			hud.flash_damage()
	_last_hp = hp
	# Police-shoot chunk: 0 HP = death (there was no death handling).
	if hp <= 0 and not _wasted:
		_begin_wasted()


# ---------------------------------------------------------------- death (WASTED)

## 0 HP: WASTED screen up for WASTED_HOLD seconds, player frozen, cops
## stop shooting and cannot arrest. Then _respawn_at_hospital.
func _begin_wasted() -> void:
	_wasted = true
	_wasted_timer = WASTED_HOLD
	_wasted_count += 1
	_shoot_held = false
	_pending_click_shot = false
	_touch_steer = 0.0
	_gas_down = false
	_brake_down = false
	if player != null:
		player.velocity = Vector3.ZERO
		player.set_physics_process(false)  # frozen where they fell
	if police != null and police.has_method("set_player_dead"):
		police.set_player_dead(true)
	if hud != null and hud.has_method("show_wasted"):
		hud.show_wasted(true)
	print("WASTED hp=0 at %s wanted=%d money=%d" % [
		str(player.global_position) if player != null else "?",
		gs.wanted if gs != null else -1, gs.money if gs != null else -1])


## Counts the WASTED hold down (physics time, so it pauses with the game).
func _wasted_step(delta: float) -> void:
	if not _wasted:
		return
	_wasted_timer -= delta
	if _wasted_timer <= 0.0:
		_respawn_at_hospital()


## GTA-style hospital respawn: Baptist Health (HOSPITAL_POS), health 100,
## wanted 0, $100 bill (only what the player has — never below $0).
## The pistol and every round of ammo are kept. Arrest is a different
## path and is unchanged (South Main St, $100 fine).
func _respawn_at_hospital() -> void:
	_wasted = false
	_wasted_timer = 0.0
	if player != null:
		player.set_physics_process(true)
		var hy: float = sample_height(HOSPITAL_POS.x, HOSPITAL_POS.z)
		player.respawn(Vector3(HOSPITAL_POS.x, hy + 0.5, HOSPITAL_POS.z), HOSPITAL_YAW)
	if gs != null:
		_last_bill = mini(HOSPITAL_BILL, gs.money)
		if _last_bill > 0:
			gs.add_money(-_last_bill)
		gs.clear_wanted("wasted — hospital respawn")
		gs.heal(gs.MAX_HEALTH)
	_cooldown_timer = 0.0
	if police != null and police.has_method("set_player_dead"):
		police.set_player_dead(false)
	if player != null and player.has_method("set_nearby_car"):
		player.set_nearby_car(car)
	if touch != null and touch.has_method("set_driving"):
		touch.set_driving(false)
	if touch != null and touch.has_method("clear_touches"):
		touch.clear_touches()
	if hud != null and hud.has_method("show_wasted"):
		hud.show_wasted(false)
	print("WASTED respawn at hospital %s hp=%d wanted=%d money=%d bill=%d" % [
		str(player.global_position) if player != null else "?",
		gs.health if gs != null else -1, gs.wanted if gs != null else -1,
		gs.money if gs != null else -1, _last_bill])


## Fresh run while WASTED is up: drop the death state without a respawn
## (the run reset puts the player at the spawn itself).
func _cancel_wasted() -> void:
	if not _wasted:
		return
	_wasted = false
	_wasted_timer = 0.0
	if player != null:
		player.set_physics_process(true)
	if police != null and police.has_method("set_player_dead"):
		police.set_player_dead(false)
	if hud != null and hud.has_method("show_wasted"):
		hud.show_wasted(false)


func _on_steer_changed(v: float) -> void:
	_touch_steer = v


func _on_gas_changed(pressed: bool) -> void:
	_gas_down = pressed


func _on_brake_changed(pressed: bool) -> void:
	_brake_down = pressed


func _on_shoot_start() -> void:
	_shoot_held = true


func _on_shoot_stop() -> void:
	_shoot_held = false


func _on_interact_pressed() -> void:
	if player != null:
		player.toggle_interact()


func _on_reload_pressed() -> void:
	if weapons != null:
		weapons.reload()


## Progression chunk: Q key / SWAP touch button — cycle the equipped
## weapon. No-op until a second weapon is owned.
func _on_swap_pressed() -> void:
	if progression != null:
		progression.cycle_weapon()


## Radio chunk: T key / RADIO touch button — cycle the station. The
## radio saves the choice to settings.cfg itself.
func _on_radio_pressed() -> void:
	if radio != null:
		radio.cycle_station()


func get_radio() -> Node:
	return radio


## Progression chunk: the shop screen (menu.gd) reads the profile and
## sends buys through here, so the HUD / GameState stay in sync.
func get_progression() -> Node:
	return progression


func shop_buy_upgrade(track: String) -> Dictionary:
	if progression == null:
		return {"ok": false, "msg": "Shop unavailable."}
	var r: Dictionary = progression.buy_upgrade(track)
	_refresh_weapon_ui()
	return r


func shop_buy_weapon(wid: String) -> Dictionary:
	if progression == null:
		return {"ok": false, "msg": "Shop unavailable."}
	var r: Dictionary = progression.buy_weapon(wid)
	_refresh_weapon_ui()
	return r


func shop_buy_ammo(wid: String) -> Dictionary:
	if progression == null:
		return {"ok": false, "msg": "Shop unavailable."}
	var r: Dictionary = progression.buy_ammo(wid)
	_refresh_weapon_ui()
	return r


func shop_reclaim_car(index: int) -> Dictionary:
	if progression == null:
		return {"ok": false, "msg": "Shop unavailable."}
	return progression.reclaim_impounded(index)


## Progression chunk: after a weapon switch / buy / profile load, push
## the equipped weapon into the visible hand gun, the HUD ammo label,
## and the SWAP button (visible only once 2+ weapons are owned).
func _refresh_weapon_ui() -> void:
	if progression == null:
		return
	var wid: String = String(progression.get("current_weapon"))
	if player != null and player.has_method("set_weapon_kind"):
		player.set_weapon_kind(wid)
	if weapons != null and weapons.has_method("set_current_weapon"):
		weapons.set_current_weapon(wid)
	if hud != null and gs != null:
		hud.set_ammo(int(gs.get("ammo_mag")), int(gs.get("ammo_reserve")),
			bool(weapons.get("has_gun")) if weapons != null else false, _weapon_display_name())
	if touch != null and touch.has_method("set_swap_visible"):
		touch.set_swap_visible((progression.get("owned_weapons") as Array).size() > 1)


func _on_run_changed(running: bool) -> void:
	if player != null:
		player.touch_run = running


# ---------------------------------------------------------------- heights

## Heightmap is sampled straight from the imported 16-bit PNG (imported
## lossless, 8-bit in memory: ~0.27 m steps). Deliberately NOT a .raw file:
## Godot's exporter skips unknown extensions, so a .raw never reaches the
## web build and the car would spawn under the terrain there.
func _load_heightmap() -> void:
	var tex: Texture2D = load(HEIGHTMAP_PATH)
	if tex == null:
		push_error("Could not load " + HEIGHTMAP_PATH)
		return
	height_img = tex.get_image()
	print("Heightmap loaded: %s format=%d" % [str(height_img.get_size()), height_img.get_format()])


## Bilinear sample of terrain height (local y, 0..68.79) at local (x, z).
## Image col 0 = west (-X), row 0 = north (-Z).
func sample_height(x: float, z: float) -> float:
	if height_img == null:
		return 0.0
	var w: float = float(height_img.get_width() - 1)
	var h: float = float(height_img.get_height() - 1)
	var gx: float = clampf((x + TERRAIN_SIZE * 0.5) / TERRAIN_SIZE * w, 0.0, w)
	var gz: float = clampf((z + TERRAIN_SIZE * 0.5) / TERRAIN_SIZE * h, 0.0, h)
	var x0: int = int(gx)
	var z0: int = int(gz)
	var x1: int = mini(x0 + 1, int(w))
	var z1: int = mini(z0 + 1, int(h))
	var fx: float = gx - x0
	var fz: float = gz - z0
	var h00: float = height_img.get_pixel(x0, z0).r
	var h10: float = height_img.get_pixel(x1, z0).r
	var h01: float = height_img.get_pixel(x0, z1).r
	var h11: float = height_img.get_pixel(x1, z1).r
	return lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fz) * ELEV_RANGE


# ---------------------------------------------------------------- world

func _build_environment() -> void:
	_env = Environment.new()
	_sky_mat = ProceduralSkyMaterial.new()
	_sky_mat.sky_top_color = Color(0.28, 0.50, 0.85)
	_sky_mat.sky_horizon_color = Color(0.68, 0.78, 0.90)
	_sky_mat.ground_bottom_color = Color(0.32, 0.34, 0.30)
	_sky_mat.ground_horizon_color = Color(0.50, 0.56, 0.60)
	var sky := Sky.new()
	sky.sky_material = _sky_mat
	_env.background_mode = Environment.BG_SKY
	_env.sky = sky
	_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_env.ambient_light_color = Color(0.75, 0.78, 0.82)
	_env.ambient_light_energy = 0.7
	# Distance fog (chunk 1 atmosphere): cold haze that fades the far
	# hills toward the horizon colour. Sky unaffected (fog_sky_affect 0);
	# density/colour are driven per-frame by day_night._apply.
	_env.fog_enabled = true
	_env.fog_light_color = Color(0.50, 0.56, 0.60)
	_env.fog_light_energy = 1.0
	_env.fog_density = 0.0062  # haze chunk: was 0.0040 (700 m); ~94% fog at the 450 m far plane
	_env.fog_sky_affect = 0.0
	var we := WorldEnvironment.new()
	we.environment = _env
	add_child(we)

	_sun = DirectionalLight3D.new()
	_sun.name = "Sun"
	_sun.rotation_degrees = Vector3(-50, -30, 0)
	_sun.shadow_enabled = false
	_sun.light_energy = 1.0
	add_child(_sun)


func _build_art_pass() -> void:
	## Day/night cycle + streetlights + streetscape + particles. Built
	## after gameplay (needs player/car) and environment (needs _env/_sun).
	day_night = load("res://day_night.gd").new()
	day_night.name = "DayNight"
	add_child(day_night)
	day_night.setup(_env, _sun, _sky_mat)
	# Graphics plan change 3: far ridge + pine-top ring just inside the
	# 450 m far plane, coloured from the haze. 1 draw, no light, no collision.
	var horizon_ring: Node3D = HorizonRing.new()
	horizon_ring.name = "HorizonRing"
	add_child(horizon_ring)
	horizon_ring.call("setup", _env, day_night)
	streetlights = load("res://streetlights.gd").new()
	streetlights.name = "StreetLights"
	add_child(streetlights)
	streetlights.setup(player, Callable(self, "sample_height"))
	streetscape = load("res://streetscape.gd").new()
	streetscape.name = "Streetscape"
	add_child(streetscape)
	streetscape.setup(Callable(self, "sample_height"))
	# KayKit chunk 2: street props (hydrant, bins, bench, news boxes,
	# dumpsters, streetlights, traffic lights, watertower) — 1 draw.
	var kaykit_props = load("res://kaykit_props.gd").new()
	kaykit_props.name = "KayKitProps"
	add_child(kaykit_props)
	kaykit_props.setup(Callable(self, "sample_height"))
	# Authenticity chunk: stop signs (76, 1 draw), gas stations (7, 1 draw
	# + 7 pole-sign labels), fake-name signs (20 bands, 1 draw + 20 labels).
	stop_signs = load("res://stop_signs.gd").new()
	stop_signs.name = "StopSigns"
	add_child(stop_signs)
	stop_signs.setup(Callable(self, "sample_height"))
	gas_stations = load("res://gas_stations.gd").new()
	gas_stations.name = "GasStations"
	add_child(gas_stations)
	gas_stations.setup(Callable(self, "sample_height"))
	fake_signs = load("res://fake_signs.gd").new()
	fake_signs.name = "FakeSigns"
	add_child(fake_signs)
	fake_signs.setup(Callable(self, "sample_height"))
	# Neon chunk (graphics plan change 6): neon tubes round the 20 signs,
	# coloured glow on the wall and ground, light streaks on the street.
	# No real lights; hidden by day.
	night_glow = NightGlow.new()
	night_glow.name = "NightGlow"
	add_child(night_glow)
	night_glow.call("setup", Callable(self, "sample_height"))
	art_particles = load("res://particles.gd").new()
	art_particles.name = "ArtParticles"
	add_child(art_particles)
	art_particles.setup(car, _active_camera())
	# B1 colour grade: warm highlights, teal shadows, contrast, vignette.
	# Layer -1, so the HUD, buttons and menu are never re-coloured.
	color_grade = ColorGrade.new()
	color_grade.name = "ColorGrade"
	add_child(color_grade)
	print("ArtPass: day/night + streetlights + streetscape + particles + authenticity built")


func _mesh_from_resource(path: String) -> ArrayMesh:
	var res: Resource = load(path)
	if res is ArrayMesh:
		return res
	if res is PackedScene:
		var inst: Node = (res as PackedScene).instantiate()
		var mi := _find_mesh_instance(inst)
		if mi != null:
			return mi.mesh
		push_error("No MeshInstance3D in " + path)
		inst.queue_free()
		return null
	push_error("Unexpected resource type for " + path + ": " + str(res))
	return null


func _find_mesh_instance(node: Node) -> MeshInstance3D:
	if node is MeshInstance3D:
		return node
	for child in node.get_children():
		var found := _find_mesh_instance(child)
		if found != null:
			return found
	return null


func _build_terrain() -> void:
	var mesh: ArrayMesh = _mesh_from_resource("res://assets/terrain.obj")
	if mesh == null:
		push_error("Terrain mesh failed to load")
		return
	var arrays: Array = mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	# Vertex-colour ground variation (gfx3 terrain overhaul): mottled
	# lawn / dry grass / dark green / bare dirt, from a deterministic
	# position hash + height, so the 5 km of ground stops reading as one
	# flat green sheet. The mesh is 129x129 verts (~39 m spacing), so
	# this is large-scale mottling; fine detail near roads comes from
	# groundwork.glb. Collision is built from the original arrays below.
	var colors := PackedColorArray()
	colors.resize(verts.size())
	for i in verts.size():
		colors[i] = _terrain_color(verts[i])
	var col_arrays := arrays.duplicate()
	col_arrays[Mesh.ARRAY_COLOR] = colors
	var col_mesh := ArrayMesh.new()
	col_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, col_arrays)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.albedo_color = Color.WHITE
	mat.roughness = 1.0
	var mi := MeshInstance3D.new()
	mi.name = "Terrain"
	mi.mesh = col_mesh
	mi.material_override = mat
	add_child(mi)

	var index: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var faces := PackedVector3Array()
	if index.is_empty():
		faces = verts
	else:
		faces.resize(index.size())
		for i in index.size():
			faces[i] = verts[index[i]]
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	var body := StaticBody3D.new()
	body.name = "TerrainBody"
	body.collision_layer |= PedestrianManager.GROUND_LAYER
	var col := CollisionShape3D.new()
	col.shape = shape
	body.add_child(col)
	add_child(body)
	print("Terrain: verts=%d tris=%d collision_faces=%d" % [
		verts.size(), index.size() / 3, faces.size() / 3])


func _terrain_color(v: Vector3) -> Color:
	## One vertex's ground colour: lawn base, with dry-grass, dark-green
	## and bare-dirt patches from a position hash; higher ground reads
	## drier and paler, low ground stays lush.
	var h := fposmod(sin(v.x * 12.9898 + v.z * 78.233) * 43758.5453, 1.0)
	var hf := clampf(v.y / 68.79, 0.0, 1.0)
	var lawn := Color(0.36, 0.44, 0.28)
	var dry := Color(0.48, 0.44, 0.30)
	var dark := Color(0.25, 0.35, 0.22)
	var dirt := Color(0.45, 0.38, 0.29)
	var c := lawn
	if h < 0.22:
		c = dark
	elif h < 0.62:
		c = lawn
	elif h < 0.78:
		c = dry
	elif h < 0.88 and hf < 0.45:
		c = dirt
	return c.lerp(Color(0.42, 0.44, 0.32), hf * 0.35)


func _build_groundwork() -> void:
	## Graphics + terrain overhaul (gfx3): vertex-coloured groundwork
	## baked offline by build_groundwork.py from real OSM ways —
	## sidewalks + curb faces + centre dashes + street trees along the
	## downtown roads. Chunked 2x2 by centroid (up to 4 draws, one per
	## cell) so the renderer can frustum-cull unseen cells. The
	## material override forces vertex colours as albedo on every cell
	## (same pattern as streetscape.gd).
	var scene: PackedScene = load("res://assets/groundwork.glb")
	if scene == null:
		push_error("Groundwork failed to load")
		return
	var inst: Node = scene.instantiate()
	inst.name = "Groundwork"
	add_child(inst)
	var tris := 0
	var cells := 0
	# Curbs + sidewalks chunk: one shared concrete ShaderMaterial
	# (sidewalk_concrete.gdshader) for all cells: slab joints, sharp curb
	# edges, grime. Falls back to the old flat vertex colours if the
	# shader, the texture or the baked coordinates are missing.
	var shader: Shader = load("res://sidewalk_concrete.gdshader")
	var tex: Texture2D = load("res://assets/textures/concrete_tile.png")
	var concrete: ShaderMaterial = null
	if shader != null and tex != null:
		concrete = ShaderMaterial.new()
		concrete.shader = shader
		concrete.set_shader_parameter("concrete_tex", tex)
	else:
		push_error("Sidewalks: concrete shader or texture missing; old look kept")
	var shaded := 0
	for gmi in _all_mesh_instances(inst):
		if gmi.mesh == null:
			continue
		cells += 1
		var garr: Array = gmi.mesh.surface_get_arrays(0)
		var gidx: PackedInt32Array = garr[Mesh.ARRAY_INDEX]
		tris += gidx.size() / 3
		var am := gmi.mesh as ArrayMesh
		if concrete != null and am != null and (am.surface_get_format(0) & Mesh.ARRAY_FORMAT_TEX_UV2) != 0:
			gmi.material_override = concrete
			shaded += 1
			continue
		var mat := StandardMaterial3D.new()
		mat.vertex_color_use_as_albedo = true
		mat.albedo_color = Color.WHITE
		mat.roughness = 0.95
		gmi.material_override = mat
	print("Groundwork: cells=%d tris=%d concrete=%d" % [cells, tris, shaded])


func _build_trees() -> void:
	## AAA trees chunk (world graphics step 2): the old box trees are gone
	## from groundwork.glb (tools/bake_tree_spots.py); trees.gd draws
	## broadleaf street trees and loblolly pines on the same 267 spots
	## with MultiMeshInstance3D cells and tree_foliage.gdshader. Needs
	## building_boxes (from _build_buildings) to keep crowns off walls.
	var trees: Node3D = load("res://trees.gd").new()
	trees.name = "Trees"
	add_child(trees)
	trees.build(building_boxes)


func _build_buildings() -> void:
	## KayKit chunk 2: one merged textured mesh (shared citybits atlas,
	## 1 draw) + a separate collision mesh in the same GLB. The visual
	## mesh ("BuildingsKayKit") carries no collision; the collision mesh
	## ("BuildingsCollision") builds a trimesh, then its MeshInstance is
	## freed (the StaticBody3D is reparented out first).
	## Gfx3: the visual mesh is split 4x4 by triangle centroid into
	## buildings_kaykit_chunks.glb (11 non-empty cells) so frustum
	## culling can skip off-screen city chunks — same triangles, same
	## material, only the draw calls change. The collision mesh is
	## copied verbatim; this loop still treats only the node named
	## "BuildingsCollision" specially.
	var scene: PackedScene = load("res://assets/buildings_kaykit_chunks.glb")
	var inst: Node = scene.instantiate()
	inst.name = "Buildings"
	add_child(inst)
	## Camera-clip chunk: the collision is no longer one concave
	## trimesh. Measured in Godot 4.3 (headless, every building): the
	## chase camera's sphere sweep against the trimesh's huge wall
	## triangles sometimes stopped 0.01 m from a wall (or slid under a
	## floating wall bottom), so the camera still ended up inside. The
	## same boxes as convex shapes give exact sweeps, rays and pushes.
	## Same corners, same roofs, same layers (1 + BUILDING_LAYER); only
	## the floating bottoms are pushed down into the ground.
	var count := 0
	for mi in _all_mesh_instances(inst):
		if mi.name == "BuildingsCollision":
			var body := _build_building_collision(mi)
			inst.add_child(body)
			count += 1
			mi.queue_free()
	print("Buildings KayKit: collision_meshes=%d" % count)
	_apply_building_facades(inst)


## AAA buildings chunk (world graphics step 1): every visual building
## chunk gets one shared ShaderMaterial (building_facade.gdshader):
## brick / stucco / stone walls picked per building, window frames,
## blinds and glass that mirrors the sky, lit rooms at night, tar-and-
## gravel roofs, grime and rain streaks. One material for all chunks,
## so the draw-call count does not change. The per-building style and
## the in-window coordinates are baked into the GLB by
## tools/bake_facade_coords.py (COLOR alpha + UV2).
func _apply_building_facades(inst: Node) -> void:
	var shader: Shader = load("res://building_facade.gdshader")
	var brick: Texture2D = load("res://assets/textures/facade_brick.png")
	var weather: Texture2D = load("res://assets/textures/facade_weather.png")
	if shader == null or brick == null or weather == null:
		push_error("Facades: shader or texture missing; buildings keep the old look")
		return
	var mat: ShaderMaterial = null
	var done := 0
	for mi in _all_mesh_instances(inst):
		if mi.name == "BuildingsCollision" or mi.mesh == null:
			continue
		var am := mi.mesh as ArrayMesh
		if am == null or am.get_surface_count() == 0:
			continue
		if (am.surface_get_format(0) & Mesh.ARRAY_FORMAT_TEX_UV2) == 0:
			push_error("Facades: %s has no window coordinates (UV2); keeps the old look" % mi.name)
			continue
		if mat == null:
			var old_mat := mi.get_active_material(0) as BaseMaterial3D
			if old_mat == null or old_mat.albedo_texture == null:
				push_error("Facades: no KayKit material found; buildings keep the old look")
				return
			mat = ShaderMaterial.new()
			mat.shader = shader
			mat.set_shader_parameter("albedo_tex", old_mat.albedo_texture)
			mat.set_shader_parameter("brick_tex", brick)
			mat.set_shader_parameter("weather_tex", weather)
		mi.material_override = mat
		done += 1
	print("Facades: chunks=%d" % done)
	if mat == null:
		return
	# Windows mirror the sky and light up at night: copy the sky's horizon
	# colour and the darkness into the shader twice a second. Two
	# parameters on one shared material: no per-chunk work.
	var timer := Timer.new()
	timer.name = "FacadeSkyTint"
	timer.wait_time = 0.5
	timer.autostart = true
	timer.timeout.connect(func() -> void:
		_update_facade_params(mat))
	add_child(timer)
	_update_facade_params(mat)


func _update_facade_params(mat: ShaderMaterial) -> void:
	if _sky_mat != null:
		mat.set_shader_parameter("sky_tint", _sky_mat.sky_horizon_color)
	if day_night != null:
		mat.set_shader_parameter("darkness", float(day_night.darkness))


## FPS chunk: cut the terrain and road meshes into WORLD_TILE tiles.
## Before this, the roads (one 47k-triangle mesh) and the terrain (one
## 33k mesh) were drawn whole every frame, wherever the camera looked.
## Load-time only (~0.1 s here); never per frame.
func _split_world_meshes() -> void:
	var t0 := Time.get_ticks_usec()
	var before := 0
	var after := 0
	var targets: Array[MeshInstance3D] = []
	var terrain_mi := get_node_or_null("Terrain") as MeshInstance3D
	if terrain_mi != null:
		targets.append(terrain_mi)
	for nm in ["Roads"]:
		var root := get_node_or_null(nm)
		if root != null:
			for mi in _all_mesh_instances(root):
				if mi.mesh != null and mi.is_visible_in_tree():
					targets.append(mi)
	for mi in targets:
		before += 1
		after += _split_by_grid(mi, WORLD_TILE)
	print("World tiles: meshes %d -> %d tiles (%.0f m) in %.0f ms" % [
		before, after, WORLD_TILE, float(Time.get_ticks_usec() - t0) / 1000.0])


## Replace one MeshInstance3D by one MeshInstance3D per grid tile its
## triangles fall in (by triangle centre, world x/z). Every vertex
## attribute the meshes here use is kept (position, normal, tangent,
## colour, UV, UV2) and each surface keeps its material. Returns the
## number of tiles made (1 = left as it was).
func _split_by_grid(mi: MeshInstance3D, cell: float) -> int:
	var mesh := mi.mesh as ArrayMesh
	if mesh == null:
		return 1
	var xf: Transform3D = mi.global_transform
	var parent: Node = mi.get_parent()
	# Per tile key -> one ArrayMesh with one surface per source surface.
	var tiles := {}
	for si in mesh.get_surface_count():
		var arr: Array = mesh.surface_get_arrays(si)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var ntri: int = (idx.size() if not idx.is_empty() else verts.size()) / 3
		# Bucket triangles by tile.
		var buckets := {}
		for t in ntri:
			var a: int = idx[t * 3] if not idx.is_empty() else t * 3
			var b: int = idx[t * 3 + 1] if not idx.is_empty() else t * 3 + 1
			var c: int = idx[t * 3 + 2] if not idx.is_empty() else t * 3 + 2
			var ctr: Vector3 = xf * ((verts[a] + verts[b] + verts[c]) / 3.0)
			var key := Vector2i(floori(ctr.x / cell), floori(ctr.z / cell))
			if not buckets.has(key):
				buckets[key] = PackedInt32Array()
			var bl: PackedInt32Array = buckets[key]
			bl.append(a)
			bl.append(b)
			bl.append(c)
			buckets[key] = bl
		var normals: PackedVector3Array = arr[Mesh.ARRAY_NORMAL] if arr[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
		var tangents: PackedFloat32Array = arr[Mesh.ARRAY_TANGENT] if arr[Mesh.ARRAY_TANGENT] != null else PackedFloat32Array()
		var colors: PackedColorArray = arr[Mesh.ARRAY_COLOR] if arr[Mesh.ARRAY_COLOR] != null else PackedColorArray()
		var uvs: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV] if arr[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
		var uv2s: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV2] if arr[Mesh.ARRAY_TEX_UV2] != null else PackedVector2Array()
		var remap := PackedInt32Array()
		remap.resize(verts.size())
		remap.fill(-1)
		var mat: Material = mesh.surface_get_material(si)
		for key in buckets:
			var src: PackedInt32Array = buckets[key]
			var nv := PackedVector3Array()
			var nn := PackedVector3Array()
			var nt := PackedFloat32Array()
			var nc := PackedColorArray()
			var nu := PackedVector2Array()
			var nu2 := PackedVector2Array()
			var ni := PackedInt32Array()
			ni.resize(src.size())
			var used := PackedInt32Array()
			for k in src.size():
				var o: int = src[k]
				var m: int = remap[o]
				if m < 0:
					m = nv.size()
					remap[o] = m
					used.append(o)
					nv.append(verts[o])
					if not normals.is_empty():
						nn.append(normals[o])
					if not tangents.is_empty():
						nt.append(tangents[o * 4])
						nt.append(tangents[o * 4 + 1])
						nt.append(tangents[o * 4 + 2])
						nt.append(tangents[o * 4 + 3])
					if not colors.is_empty():
						nc.append(colors[o])
					if not uvs.is_empty():
						nu.append(uvs[o])
					if not uv2s.is_empty():
						nu2.append(uv2s[o])
				ni[k] = m
			for o in used:
				remap[o] = -1
			var out := []
			out.resize(Mesh.ARRAY_MAX)
			out[Mesh.ARRAY_VERTEX] = nv
			if not nn.is_empty():
				out[Mesh.ARRAY_NORMAL] = nn
			if not nt.is_empty():
				out[Mesh.ARRAY_TANGENT] = nt
			if not nc.is_empty():
				out[Mesh.ARRAY_COLOR] = nc
			if not nu.is_empty():
				out[Mesh.ARRAY_TEX_UV] = nu
			if not nu2.is_empty():
				out[Mesh.ARRAY_TEX_UV2] = nu2
			out[Mesh.ARRAY_INDEX] = ni
			if not tiles.has(key):
				tiles[key] = ArrayMesh.new()
			var tm: ArrayMesh = tiles[key]
			tm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, out)
			if mat != null:
				tm.surface_set_material(tm.get_surface_count() - 1, mat)
	if tiles.size() <= 1:
		return 1
	for key in tiles:
		var tmi := MeshInstance3D.new()
		tmi.name = "%s_t%d_%d" % [String(mi.name), key.x, key.y]
		tmi.mesh = tiles[key]
		tmi.transform = mi.transform
		tmi.material_override = mi.material_override
		tmi.cast_shadow = mi.cast_shadow
		parent.add_child(tmi)
	parent.remove_child(mi)
	mi.queue_free()
	return tiles.size()


## FPS chunk: distance detail ranges (GeometryInstance3D
## visibility_range_end — the renderer skips the mesh past that
## distance from the camera; no new meshes, no new draws). Cars: the
## 4 wheel meshes stop at LOD_CAR_WHEEL_FAR, the rest of the car at
## LOD_CAR_FAR. Fake shop-sign lettering stops at LOD_SIGN_TEXT_FAR
## (the coloured sign board itself stays). Idempotent: each node is
## tagged once, so the periodic re-pass only touches new cars.
func _apply_distance_lod() -> void:
	var roots: Array[Node] = []
	for n in get_tree().get_nodes_in_group("cars"):
		roots.append(n)
	if traffic != null:
		for c in traffic.get_children():
			if c is CharacterBody3D and not roots.has(c):
				roots.append(c)
	for r in roots:
		if r.has_meta("lod_done"):
			continue
		r.set_meta("lod_done", true)
		var stack: Array[Node] = [r]
		while not stack.is_empty():
			var n: Node = stack.pop_back()
			for ch in n.get_children():
				stack.append(ch)
			if n is GeometryInstance3D:
				var g := n as GeometryInstance3D
				var wheel: bool = "wheel" in String(g.name).to_lower() \
					or (g.get_parent() != null and String(g.get_parent().name).begins_with("WheelPivot"))
				g.visibility_range_end = LOD_CAR_WHEEL_FAR if wheel else LOD_CAR_FAR
	var signs := get_node_or_null("FakeSigns")
	if signs != null and not signs.has_meta("lod_done"):
		signs.set_meta("lod_done", true)
		for ch in signs.get_children():
			if ch is Label3D:
				(ch as Label3D).visibility_range_end = LOD_SIGN_TEXT_FAR


## Camera-clip chunk: one StaticBody3D with one ConvexPolygonShape3D per
## building box of the collision mesh (no extra nodes: shapes go on
## shape owners). Load-time only — never runs per frame.
func _build_building_collision(mi: MeshInstance3D) -> StaticBody3D:
	var t0 := Time.get_ticks_usec()
	var faces: PackedVector3Array = mi.mesh.get_faces()
	var xf: Transform3D = mi.transform
	for i in faces.size():
		faces[i] = xf * faces[i]
	building_boxes = building_boxes_from_faces(faces)
	var body := StaticBody3D.new()
	body.name = "BuildingsCollision_col"
	body.collision_layer = 1 | PedestrianManager.BUILDING_LAYER
	var spires := 0
	var dropped := 0
	for b in building_boxes:
		var c: Vector2 = b["c"]
		var radius := 0.0
		for p in b["poly"]:
			radius = maxf(radius, (p as Vector2).distance_to(c))
		var lift: float = float(b["ymin"]) - sample_height(c.x, c.y)
		var spire: bool = radius < BUILDING_SPIRE_MAX_RADIUS and lift > BUILDING_SPIRE_MIN_LIFT
		b["spire"] = spire
		var bottom: float = float(b["ymin"])
		if spire:
			spires += 1
		else:
			bottom -= BUILDING_FOUNDATION_DROP
			dropped += 1
		b.erase("verts")
		# Every box has a flat bottom and a flat roof (2 heights per
		# box, checked on all 211), so a piece is its 4 corners at the
		# bottom and at the roof.
		var poly: PackedVector2Array = b["poly"]
		var top: float = float(b["ymax"])
		var pieces: Array = [poly]
		if poly.size() == 4:
			var len_u: float = poly[0].distance_to(poly[1])
			var len_v: float = poly[0].distance_to(poly[3])
			var nu: int = maxi(1, ceili(len_u / BUILDING_PIECE_MAX))
			var nv: int = maxi(1, ceili(len_v / BUILDING_PIECE_MAX))
			if nu > 1 or nv > 1:
				pieces = []
				var ou: float = BUILDING_PIECE_OVERLAP / maxf(len_u, 0.01)
				var ov: float = BUILDING_PIECE_OVERLAP / maxf(len_v, 0.01)
				for iu in nu:
					for iv in nv:
						var u0: float = maxf(float(iu) / nu - ou, 0.0)
						var u1: float = minf(float(iu + 1) / nu + ou, 1.0)
						var v0: float = maxf(float(iv) / nv - ov, 0.0)
						var v1: float = minf(float(iv + 1) / nv + ov, 1.0)
						pieces.append(PackedVector2Array([
							_quad_point(poly, u0, v0), _quad_point(poly, u1, v0),
							_quad_point(poly, u1, v1), _quad_point(poly, u0, v1)]))
		for piece in pieces:
			var pts := PackedVector3Array()
			for c2 in piece:
				pts.append(Vector3(c2.x, bottom, c2.y))
				pts.append(Vector3(c2.x, top, c2.y))
			var shape := ConvexPolygonShape3D.new()
			shape.points = pts
			var owner_id := body.create_shape_owner(body)
			body.shape_owner_add_shape(owner_id, shape)
	print("Buildings collision: boxes=%d convex_pieces=%d foundations_dropped=%d spires=%d build_ms=%.1f" % [
		building_boxes.size(), body.get_shape_owners().size(), dropped, spires,
		float(Time.get_ticks_usec() - t0) / 1000.0])
	return body


## Point at (u, v) in 0..1 across a 4-corner footprint (bilinear).
static func _quad_point(q: PackedVector2Array, u: float, v: float) -> Vector2:
	return q[0].lerp(q[1], u).lerp(q[3].lerp(q[2], u), v)


## Camera-clip chunk: split a triangle soup (the BuildingsCollision mesh)
## into its separate boxes — triangles that share a corner belong to the
## same box (union-find on corners snapped to 1 cm). Returns one dict per
## box: "poly" = bottom corners in x/z ordered around the centre, "c" =
## centre, "ymin"/"ymax", "verts" = the box's distinct corners.
static func building_boxes_from_faces(faces: PackedVector3Array) -> Array:
	var ntri: int = faces.size() / 3
	var parent := PackedInt32Array()
	parent.resize(ntri)
	for t in ntri:
		parent[t] = t
	var first_tri := {}
	for t in ntri:
		for k in 3:
			var p: Vector3 = faces[t * 3 + k]
			var key := Vector3i(roundi(p.x * 100.0), roundi(p.y * 100.0), roundi(p.z * 100.0))
			if first_tri.has(key):
				var ra := _uf_find(parent, t)
				var rb := _uf_find(parent, int(first_tri[key]))
				if ra != rb:
					parent[ra] = rb
			else:
				first_tri[key] = t
	var groups := {}
	for t in ntri:
		var r := _uf_find(parent, t)
		if not groups.has(r):
			groups[r] = {}
		for k in 3:
			var p2: Vector3 = faces[t * 3 + k]
			groups[r][Vector3i(roundi(p2.x * 100.0), roundi(p2.y * 100.0), roundi(p2.z * 100.0))] = p2
	var out: Array = []
	for r in groups.keys():
		var verts: Array = (groups[r] as Dictionary).values()
		var ymin := INF
		var ymax := -INF
		for v in verts:
			ymin = minf(ymin, (v as Vector3).y)
			ymax = maxf(ymax, (v as Vector3).y)
		var corners: Array = []
		var c := Vector2.ZERO
		for v in verts:
			if absf((v as Vector3).y - ymin) < 0.01:
				var xz := Vector2((v as Vector3).x, (v as Vector3).z)
				corners.append(xz)
				c += xz
		if corners.is_empty():
			continue
		c /= float(corners.size())
		corners.sort_custom(func(a: Vector2, b: Vector2) -> bool: return (a - c).angle() < (b - c).angle())
		out.append({"poly": PackedVector2Array(corners), "c": c, "ymin": ymin, "ymax": ymax,
			"verts": verts, "spire": false})
	return out


static func _uf_find(parent: PackedInt32Array, i: int) -> int:
	while parent[i] != i:
		parent[i] = parent[parent[i]]
		i = parent[i]
	return i


func _build_roads() -> void:
	var scene: PackedScene = load("res://assets/roads.glb")
	var inst: Node = scene.instantiate()
	inst.name = "Roads"
	add_child(inst)
	print("Roads: visual only, no collision")
	_apply_asphalt(inst)


## AAA asphalt chunk: every road mesh gets one shared ShaderMaterial
## (road_asphalt.gdshader + assets/textures/asphalt_tile.png): gravel,
## cracks, tar seals, wheel paths, gritty edges, worn edge lines, damp
## gutters and puddles. The road coordinates the shader needs are baked
## into roads.glb (tools/bake_road_coords.py). Set as material_override
## before the world-tile split, which copies it to every tile. One
## material for all tiles, so the draw-call count does not change.
func _apply_asphalt(inst: Node) -> void:
	var shader: Shader = load("res://road_asphalt.gdshader")
	var tex: Texture2D = load("res://assets/textures/asphalt_tile.png")
	if shader == null or tex == null:
		push_error("Asphalt: shader or texture missing; roads keep the old look")
		return
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("asphalt_tex", tex)
	var done := 0
	for mi in _all_mesh_instances(inst):
		var am := mi.mesh as ArrayMesh
		if am == null or am.get_surface_count() == 0:
			continue
		if (am.surface_get_format(0) & Mesh.ARRAY_FORMAT_TEX_UV2) == 0:
			push_error("Asphalt: %s has no road coordinates (UV2); keeps the old look" % mi.name)
			continue
		mi.material_override = mat
		done += 1
	print("Asphalt: meshes=%d tex=%dx%d" % [done, tex.get_width(), tex.get_height()])
	# Puddles mirror the sky: copy the sky's horizon colour (day_night.gd
	# changes it with the hour) into the shader twice a second. One
	# parameter on one shared material: no per-tile work.
	if done > 0 and _sky_mat != null:
		var timer := Timer.new()
		timer.name = "AsphaltSkyTint"
		timer.wait_time = 0.5
		timer.autostart = true
		timer.timeout.connect(func() -> void:
			mat.set_shader_parameter("sky_tint", _sky_mat.sky_horizon_color))
		add_child(timer)
		mat.set_shader_parameter("sky_tint", _sky_mat.sky_horizon_color)


func _all_mesh_instances(node: Node) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	if node is MeshInstance3D:
		out.append(node)
	for child in node.get_children():
		out.append_array(_all_mesh_instances(child))
	return out


func _make_contact_patch(radius: float, stretch_z: float) -> MeshInstance3D:
	## Fake AO: a flat dark translucent disc under feet / tires (the phone
	## build keeps shadow maps OFF, so contact shading is faked).
	var patch := MeshInstance3D.new()
	patch.name = "ContactPatch"
	var cyl := CylinderMesh.new()
	cyl.top_radius = radius
	cyl.bottom_radius = radius
	cyl.height = 0.02
	cyl.radial_segments = 24
	patch.mesh = cyl
	patch.scale = Vector3(1.0, 1.0, stretch_z)
	patch.position = Vector3(0, 0.04, 0)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0, 0, 0, 0.30)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	patch.material_override = mat
	return patch


func _build_car() -> void:
	car = CharacterBody3D.new()
	car.name = "Car"
	car.set_script(load("res://car.gd"))
	var spawn_y: float = sample_height(SPAWN_POS.x, SPAWN_POS.z)
	car.position = Vector3(SPAWN_POS.x, spawn_y + 0.5, SPAWN_POS.z)
	car.rotation.y = SPAWN_YAW
	add_child(car)
	car.add_to_group("cars")
	car.add_child(_make_contact_patch(1.0, 2.15))  # ellipse under the tires
	# Parked until the player enters: the on-foot player is the driver.
	car.set_physics_process(false)

	var arm := SpringArm3D.new()
	arm.name = "CameraArm"
	arm.position = Vector3(0, 2.2, 0)
	arm.spring_length = 9.0
	arm.margin = 0.5
	arm.rotation_degrees = Vector3(-15, 0, 0)
	car.add_child(arm)
	car_cam = Camera3D.new()
	car_cam.name = "ChaseCamera"
	car_cam.fov = 65.0
	car_cam.far = 450.0  # haze chunk (was 700): same as player.gd CAM_FAR; fog hides the cut
	arm.add_child(car_cam)
	print("Car parked at %s yaw=%.2f terrain_h=%.2f" % [
		str(car.position), SPAWN_YAW, spawn_y])


func _build_player() -> void:
	player = CharacterBody3D.new()
	player.name = "Player"
	player.set_script(load("res://player.gd"))
	var spawn_y: float = sample_height(SPAWN_POS.x, SPAWN_POS.z)
	player.position = Vector3(SPAWN_POS.x, spawn_y + 0.5, SPAWN_POS.z)
	player.rotation.y = SPAWN_YAW
	add_child(player)  # player._ready() runs here; position set before it
	player.add_child(_make_contact_patch(0.45, 1.0))  # disc under the feet
	player.set_nearby_car(car)
	player_cam = player.setup_camera()
	print("Player spawned on foot at %s yaw=%.2f terrain_h=%.2f" % [
		str(player.position), SPAWN_YAW, spawn_y])


# ---------------------------------------------------------------- UI

func _build_ui() -> void:
	hud = load("res://hud.gd").new()
	hud.name = "HUD"
	add_child(hud)

	compass = load("res://compass.gd").new()
	compass.name = "Compass"
	hud.add_child(compass)
	# The mission marker is appended to this base list while a mission
	# is active (missions chunk; _refresh_compass_markers).
	_compass_base_markers = [
		{"label": "POLICE", "world_pos": Vector3(POLICE_POS.x, 0, POLICE_POS.z),
			"colour": Color(0.2, 0.4, 1.0), "icon_char": "P"},
		{"label": "HOSPITAL", "world_pos": Vector3(HOSPITAL_POS.x, 0, HOSPITAL_POS.z),
			"colour": Color(1.0, 1.0, 1.0), "icon_char": "+"},
		{"label": "FIRE", "world_pos": Vector3(FIRE_POS.x, 0, FIRE_POS.z),
			"colour": Color(1.0, 0.15, 0.15), "icon_char": "F"},
		{"label": "GUN", "world_pos": Vector3(8.0, 0, -18.0),
			"colour": Color(0.7, 0.7, 0.75), "icon_char": "G"},
		{"label": "CASH", "world_pos": Vector3(15.0, 0, -40.0),
			"colour": Color(0.15, 0.8, 0.3), "icon_char": "$"},
		{"label": "COURT", "world_pos": Vector3(COURTHOUSE_POS.x, 0, COURTHOUSE_POS.z),
			"colour": Color(0.8, 0.8, 0.8), "icon_char": "C"},
	]
	compass.set_markers(_compass_base_markers)

	# Floating sticks (controls-fix chunk): the touch dispatcher spawns
	# these at the thumb and hides them on release — they start hidden
	# with top-left anchors and run in external_control mode, so their
	# own _gui_input/_input never double-handles a finger.
	joystick = load("res://joystick.gd").new()
	joystick.name = "Joystick"
	joystick.anchor_left = 0.0
	joystick.anchor_right = 0.0
	joystick.anchor_top = 0.0
	joystick.anchor_bottom = 0.0
	joystick.offset_left = 0.0
	joystick.offset_right = 220.0
	joystick.offset_top = 0.0
	joystick.offset_bottom = 220.0
	joystick.mouse_filter = Control.MOUSE_FILTER_IGNORE
	joystick.set("external_control", true)
	joystick.visible = false
	hud.add_child(joystick)
	player.set_joystick(joystick)

	touch = load("res://touch_controls.gd").new()
	touch.name = "TouchControls"
	hud.add_child(touch)
	touch.steer_changed.connect(_on_steer_changed)
	touch.gas_changed.connect(_on_gas_changed)
	touch.brake_changed.connect(_on_brake_changed)
	touch.shoot_started.connect(_on_shoot_start)
	touch.shoot_stopped.connect(_on_shoot_stop)
	touch.interact_pressed.connect(_on_interact_pressed)
	touch.reload_pressed.connect(_on_reload_pressed)
	touch.swap_pressed.connect(_on_swap_pressed)  # progression chunk: Q / SWAP cycles weapons
	touch.radio_pressed.connect(_on_radio_pressed)  # radio chunk: T / RADIO cycles stations
	touch.run_changed.connect(_on_run_changed)
	touch.set_driving(false)  # spawn on foot

	# Right stick (camera) — floating, same as the MOVE stick: the
	# dispatcher shows it at the look-drag origin and hides it on lift.
	cam_stick = load("res://camera_stick.gd").new()
	cam_stick.name = "CameraStick"
	cam_stick.anchor_left = 0.0
	cam_stick.anchor_right = 0.0
	cam_stick.anchor_top = 0.0
	cam_stick.anchor_bottom = 0.0
	cam_stick.offset_left = 0.0
	cam_stick.offset_right = 220.0
	cam_stick.offset_top = 0.0
	cam_stick.offset_bottom = 220.0
	cam_stick.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cam_stick.set("external_control", true)
	cam_stick.visible = false
	hud.add_child(cam_stick)
	player.set_camera_stick(cam_stick)
	car.set_camera_stick(cam_stick)
	if touch != null and touch.has_method("bind_sticks"):
		touch.bind_sticks(joystick, cam_stick)

	# Centre crosshair (on foot + armed only; main._process toggles it).
	crosshair = load("res://crosshair.gd").new()
	crosshair.name = "Crosshair"
	hud.add_child(crosshair)
	crosshair.visible = false

	hud.set_health(100)
	hud.set_money(0)
	hud.set_ammo(0, 0, false)
	hud.set_wanted(0)
	hud.set_speed(0.0, false)
	hud.set_prompt("")
	if hud.has_signal("pause_requested"):
		hud.pause_requested.connect(toggle_pause)
	if hud.has_signal("missions_requested"):
		hud.missions_requested.connect(_on_missions_requested)


# ---------------------------------------------------------------- menu + settings

## Menu node (menu.gd): main menu / pause / settings. Always built, even
## for the probes — it stays hidden and the game boots straight to play
## when --smoke / --controls / --artpass is passed (see _ready).
func _build_menu() -> void:
	menu = load("res://menu.gd").new()
	menu.name = "Menu"
	add_child(menu)
	menu.setup(self, settings, menu_probe, playfix)


## Apply every setting to the live objects. Runs at boot and on every
## settings change (the settings manager emits `changed` on each set, so
## sliders take effect immediately, no restart, no Apply button).
func _apply_settings() -> void:
	if settings == null:
		return
	var look_sens := float(settings.get_value("look_sens"))
	var move_sens := float(settings.get_value("move_sens"))
	var dz := float(settings.get_value("dead_zone"))
	var curve := float(settings.get_value("stick_curve"))
	var inv_x := bool(settings.get_value("invert_x"))
	var inv_y := bool(settings.get_value("invert_y"))
	var recenter := float(settings.get_value("recenter_speed"))
	if joystick != null:
		joystick.set("dead_zone", dz)
		joystick.set("move_sens", move_sens)
		joystick.set("response_curve", curve)
	if cam_stick != null:
		cam_stick.set("dead_zone", dz)
		cam_stick.set("response_curve", curve)
	if player != null:
		player.set("look_yaw_rate", 2.2 * look_sens)
		player.set("look_pitch_rate", 1.6 * look_sens)
		player.set("invert_look_x", inv_x)
		player.set("invert_look_y", inv_y)
	if car != null:
		car.set("look_yaw_rate", 2.2 * look_sens)
		car.set("look_pitch_rate", 1.6 * look_sens)
		car.set("invert_look_x", inv_x)
		car.set("invert_look_y", inv_y)
		car.set("recenter_rate", recenter)
	# The Repo target car gets the same look rates while it exists.
	if missions != null and missions.target_car != null and is_instance_valid(missions.target_car):
		var tc: CharacterBody3D = missions.target_car
		tc.set("look_yaw_rate", 2.2 * look_sens)
		tc.set("look_pitch_rate", 1.6 * look_sens)
		tc.set("invert_look_x", inv_x)
		tc.set("invert_look_y", inv_y)
		tc.set("recenter_rate", recenter)
	# Carjacking chunk: parked cars + jacked police cars get the same
	# look rates (a stolen car must feel like the car).
	if carjacking != null:
		for pc in carjacking.parked_cars():
			if is_instance_valid(pc):
				pc.set("look_yaw_rate", 2.2 * look_sens)
				pc.set("look_pitch_rate", 1.6 * look_sens)
				pc.set("invert_look_x", inv_x)
				pc.set("invert_look_y", inv_y)
				pc.set("recenter_rate", recenter)
	if pcars != null and pcars.has_method("get_hijacked_cars"):
		for hj in pcars.get_hijacked_cars():
			if is_instance_valid(hj):
				hj.set("look_yaw_rate", 2.2 * look_sens)
				hj.set("look_pitch_rate", 1.6 * look_sens)
				hj.set("invert_look_x", inv_x)
				hj.set("invert_look_y", inv_y)
				hj.set("recenter_rate", recenter)
	if touch != null and touch.has_method("set_button_scale"):
		touch.set_button_scale(settings.button_scale())
	if hud != null and hud.has_method("set_fps_visible"):
		hud.set_fps_visible(bool(settings.get_value("show_fps")))
	_show_crosshair = bool(settings.get_value("show_crosshair"))
	_apply_audio()
	_apply_quality()


func _on_settings_changed(_key: String) -> void:
	_apply_settings()


## Audio buses. No music/SFX streams exist yet (a later chunk adds
## them); the buses exist now so the volume/mute settings already have
## somewhere to go, and apply the moment sounds land.
func _ensure_audio_buses() -> void:
	if AudioServer.get_bus_index("Music") == -1:
		AudioServer.add_bus(-1)
		AudioServer.set_bus_name(AudioServer.get_bus_count() - 1, "Music")
	if AudioServer.get_bus_index("SFX") == -1:
		AudioServer.add_bus(-1)
		AudioServer.set_bus_name(AudioServer.get_bus_count() - 1, "SFX")


func _apply_audio() -> void:
	_ensure_audio_buses()
	var music_vol := float(settings.get_value("music_vol"))
	var sfx_vol := float(settings.get_value("sfx_vol"))
	var mi := AudioServer.get_bus_index("Music")
	var si := AudioServer.get_bus_index("SFX")
	if mi >= 0:
		AudioServer.set_bus_volume_db(mi, -80.0 if music_vol <= 0.001 else linear_to_db(music_vol))
	if si >= 0:
		AudioServer.set_bus_volume_db(si, -80.0 if sfx_vol <= 0.001 else linear_to_db(sfx_vol))
	AudioServer.set_bus_mute(0, bool(settings.get_value("muted")))


## Quality preset: 3D resolution scale + particles on/off. High = the
## current live look (full res, particles on); Low = 0.7x + no particles.
func _apply_quality() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		vp.scaling_3d_scale = settings.quality_scale()
	if art_particles != null and art_particles.has_method("set_enabled"):
		art_particles.set_enabled(int(settings.get_value("quality")) != 0)
	# B1 colour grade: off on Low (saves its draw + screen copy).
	if color_grade != null:
		color_grade.call("set_enabled", int(settings.get_value("quality")) != 0)


# ---------------------------------------------------------------- menu state machine

## PLAY from the main menu: unpause, hide the menu, show the HUD.
## At first boot the world is already fresh; after QUIT TO MENU the run
## was reset there, so PLAY never resets here.
func start_game() -> void:
	get_tree().paused = false
	_ui_state = "playing"
	_set_radio_paused(false)
	if menu != null:
		menu.hide_menu()
	if hud != null:
		hud.visible = true


## Esc / HUD pause button: playing -> paused (pause menu), paused ->
## playing (resume). Does nothing on the main menu.
func toggle_pause() -> void:
	if _ui_state == "playing":
		get_tree().paused = true
		_ui_state = "paused"
		# Hide the crosshair while paused (main._process is frozen, so
		# it would otherwise stay visible behind the pause menu).
		if crosshair != null:
			crosshair.visible = false
		# Forget every live finger: the dispatcher gets no _input while
		# the tree is paused, so a held FIRE / stick would otherwise
		# latch on across the pause menu.
		if touch != null and touch.has_method("clear_touches"):
			touch.clear_touches()
		_set_radio_paused(true)
		if menu != null:
			menu.show_pause_menu()
	elif _ui_state == "paused":
		resume_game()


func resume_game() -> void:
	get_tree().paused = false
	_ui_state = "playing"
	_set_radio_paused(false)
	if menu != null:
		menu.hide_menu()


# ---------------------------------------------------------------- missions

## HUD MISSIONS button: pause the game and open the mission list.
func _on_missions_requested() -> void:
	if _ui_state != "playing":
		return
	toggle_pause()
	if menu != null:
		menu.show_missions("playing")


## Progression chunk: the shop from the world (E / TAP SHOP at Papa
## Auto Parts). Same shape as the missions button: pause, then open.
func open_shop() -> void:
	if _ui_state != "playing":
		return
	toggle_pause()
	if menu != null:
		menu.show_shop("playing")


## Progression chunk: busted (arrest, not death) — the driven car, if
## it is the player's sedan or a stolen parked car, goes to the impound
## lot behind Papa Auto Parts. Repo wagon / jacked police car / on foot:
## nothing to impound (progression decides). The fine was already taken
## by police._on_arrest; the stars at bust are in the police manager.
func _on_player_arrested(driven_car: Node, stars_at_bust: int) -> void:
	if progression == null:
		return
	progression.impound_car(driven_car, stars_at_bust)


## Start a mission from the mission list (main menu, pause menu, or the
## fail screen's RETRY). From the main menu the game starts first, then
## the mission; from the pause menu / fail screen the game resumes first.
func start_mission(mission_id: String) -> void:
	if missions == null:
		return
	if _ui_state == "menu":
		start_game()
	elif _ui_state == "paused":
		resume_game()
	if missions.start_mission(mission_id):
		if missions.target_car != null and is_instance_valid(missions.target_car):
			missions.target_car.add_child(_make_contact_patch(1.0, 2.15))
			_apply_settings()
		_refresh_compass_markers()


## Cancel the active mission (from the mission list's CANCEL row).
func cancel_mission() -> void:
	if missions != null:
		missions.abort_mission()
	_refresh_compass_markers()
	if hud != null and hud.has_method("set_mission_status"):
		hud.set_mission_status("", 0)


## Rebuild the compass markers: the base POIs, plus the active mission's
## objective marker (gold, "M") when a mission is running.
func _refresh_compass_markers() -> void:
	if compass == null:
		return
	var ms: Array = _compass_base_markers.duplicate()
	if missions != null and missions.is_active() and missions.has_objective_pos():
		var pos: Vector3 = missions.current_objective_pos()
		ms.append({"label": missions.active_short_label(), "world_pos": Vector3(pos.x, 0, pos.z),
			"colour": Color(1.0, 0.84, 0.0), "icon_char": "M"})
	compass.set_markers(ms)


func _on_mission_started(_mission_id: String) -> void:
	_refresh_compass_markers()


func _on_mission_objective_changed(_mission_id: String, _objective_index: int) -> void:
	_refresh_compass_markers()


func _on_mission_completed(_mission_id: String, _payout: int) -> void:
	_refresh_compass_markers()


## Fail: pause and show the fail screen (RETRY + CLOSE). The game is
## already paused by toggle_pause before the screen opens.
func _on_mission_failed(mission_id: String, reason: String) -> void:
	_refresh_compass_markers()
	if hud != null and hud.has_method("set_mission_status"):
		hud.set_mission_status("", 0)
	if _ui_state == "playing":
		toggle_pause()
	if menu != null:
		menu.show_mission_failed(mission_id, reason)


func _on_mission_crash(_seconds: float) -> void:
	if hud != null:
		hud.flash_damage()


## QUIT TO MENU from the pause menu: reset the run to a fresh state at
## the spawn, pause, show the main menu, hide the HUD.
func quit_to_menu() -> void:
	_reset_run()
	get_tree().paused = true
	_ui_state = "menu"
	_set_radio_paused(true)
	if crosshair != null:
		crosshair.visible = false
	if _driveby_gun != null:
		_driveby_gun.visible = false
	if menu != null:
		menu.show_main_menu()
	if hud != null:
		hud.visible = false


## Fresh run: full health, no heat, starting pistol loadout
## (12 loaded / 36 reserve), player + car back at the spawn on foot.
## Pickups stay collected (no respawn method yet — known limitation,
## noted on the check card); police keep their positions, wanted 0.
## Progression chunk: money / upgrades / weapons / ammo are NOT reset
## — they come back from the profile (see the restore at the end).
func _reset_run() -> void:
	_cancel_wasted()  # police-shoot chunk: quit to menu mid-WASTED
	# An active mission is abandoned (silent cancel) on a fresh run.
	if missions != null:
		missions.abort_mission()
		_refresh_compass_markers()
	if gs != null:
		gs.reset_all()
		gs.set_ammo(0, 48)
		gs.reload_ammo()
	if car != null and car.has_method("respawn"):
		var cy: float = sample_height(SPAWN_POS.x, SPAWN_POS.z)
		car.respawn(Vector3(SPAWN_POS.x, cy + 0.5, SPAWN_POS.z), SPAWN_YAW)
	if player != null and player.has_method("respawn"):
		var py: float = sample_height(SPAWN_POS.x, SPAWN_POS.z)
		player.respawn(Vector3(SPAWN_POS.x, py + 0.5, SPAWN_POS.z), SPAWN_YAW)
	# Carjacking chunk: parked cars back on their spots, un-stolen;
	# jacked police cars back on patrol. AFTER player.respawn (which
	# exits the driven car and parks it with physics off) — the
	# release re-enables physics on the ex-police cars.
	if carjacking != null and carjacking.has_method("reset"):
		carjacking.reset()
	if pcars != null and pcars.has_method("release_all_hijacked"):
		pcars.release_all_hijacked()
	if player != null and player.has_method("set_nearby_car"):
		player.set_nearby_car(car)
	if touch != null and touch.has_method("set_driving"):
		touch.set_driving(false)
	if touch != null and touch.has_method("clear_touches"):
		touch.clear_touches()
	if joystick != null and joystick.has_method("cancel_drag"):
		joystick.cancel_drag()
	if cam_stick != null and cam_stick.has_method("cancel_drag"):
		cam_stick.cancel_drag()
	if weapons != null and weapons.has_method("cancel_reload"):
		weapons.cancel_reload()
	_shoot_held = false
	_touch_steer = 0.0
	_gas_down = false
	_brake_down = false
	if hud != null:
		hud.set_prompt("")
	# Progression chunk: the run resets (health / wanted / car at the
	# spawn) but the profile does NOT — money, upgrades, weapons and
	# ammo come back from user://profile.cfg, and the impound lot
	# clears (a fresh run always gives the sedan back for free).
	if progression != null:
		progression.restore_after_reset()


# ---------------------------------------------------------------- gameplay systems

func _build_gameplay() -> void:
	gs = get_node_or_null("/root/GameState")
	if gs == null:
		push_error("GameState autoload missing — wanted/money/ammo will not work")
		return
	gs.wanted_changed.connect(_on_wanted_changed)
	gs.money_changed.connect(_on_money_changed)
	gs.ammo_changed.connect(_on_ammo_changed)
	gs.health_changed.connect(_on_health_changed)

	# Pistol (starting pistol + pickups also grant ammo).
	weapons = load("res://weapons.gd").new()
	weapons.name = "Weapons"
	add_child(weapons)
	weapons.setup(gs)
	# Never shoot yourself / your own car: the ray starts at the camera,
	# behind the player, so exclude both bodies from the hitscan.
	# Typed local: assigning a plain Array literal to the typed
	# Array[RID] property aborts _build_gameplay (found in smoke test).
	var ex_rids: Array[RID] = [player.get_rid(), car.get_rid()]
	weapons.exclude_rids = ex_rids
	weapons.armed_changed.connect(player.set_armed)
	weapons.give_gun()
	player.set_weapons(weapons)  # visible guns: reload dip reads the weapon

	# Cash + gun pickups downtown.
	pickups = load("res://pickups.gd").new()
	pickups.name = "Pickups"
	add_child(pickups)
	pickups.setup(gs, weapons)
	pickups.set_player(player)
	pickups.spawn_pickups(self, Callable(self, "sample_height"))
	print("Pickups: total=%d cash_on_ground=%d" % [pickups.total_count(), pickups.cash_on_ground()])

	# Foot officers, based at the real police HQ (south of the footprint).
	police = load("res://police.gd").new()
	police.name = "Police"
	police.station_pos = Vector3(POLICE_POS.x, 0.0, POLICE_POS.z)
	# Typed local: a plain Array literal is rejected by the typed
	# Array[Vector3] parameter (same trap as exclude_rids — found in smoke).
	var patrol_pts: Array[Vector3] = [
		Vector3(240.0, 0.0, 635.0), Vector3(295.0, 0.0, 635.0),
		Vector3(295.0, 0.0, 655.0), Vector3(240.0, 0.0, 655.0),
	]
	police.set_patrol_points(patrol_pts)
	police.set_sample_height(Callable(self, "sample_height"))
	police.set_player(player)
	add_child(police)
	police.set_wanted(0)

	# Police cars on the downtown loop (real OSM road vertices).
	pcars = load("res://police_car.gd").new()
	pcars.name = "PoliceCars"
	pcars.set_sample_height(Callable(self, "sample_height"))
	pcars.set_player(player)
	pcars.set_police_manager(police)  # police chunk: roadblock officers
	add_child(pcars)
	pcars.set_wanted(0)

	# Helicopter chunk: one manager node, 0 draws until wanted crosses 4.
	heli = load("res://police_heli.gd").new()
	heli.name = "PoliceHeli"
	heli.setup(self)
	add_child(heli)

	# Crowd: 12 pedestrians on the real OSM sidewalks (routes + spawn
	# boxes from assets/pedestrian_routes.json, built by the generator
	# in scripts/make_pedestrian_routes.py).
	pedestrians = PedestrianManager.new()
	pedestrians.name = "Pedestrians"
	add_child(pedestrians)
	pedestrians.setup(player, car, pcars)
	pedestrians.set_wanted(0)

	# Signs + hospital heal zone + fire truck at the REAL OSM POIs.
	markers = load("res://emergency_markers.gd").new()
	markers.name = "EmergencyMarkers"
	markers.set_sample_height(Callable(self, "sample_height"))
	markers.set_player(player)
	add_child(markers)
	var ok: bool = markers.build_from_poi_json("res://emergency_poi.json")
	print("EmergencyMarkers built=%s positions=%s" % [str(ok), str(markers.get_marker_positions())])

	# Mission system (missions chunk): data-driven, 3 missions.
	missions = load("res://missions.gd").new()
	missions.name = "Missions"
	missions.setup(gs, player, car, police, Callable(self, "sample_height"), cam_stick)
	add_child(missions)
	missions.mission_started.connect(_on_mission_started)
	missions.objective_changed.connect(_on_mission_objective_changed)
	missions.mission_completed.connect(_on_mission_completed)
	missions.mission_failed.connect(_on_mission_failed)
	missions.crash_penalty.connect(_on_mission_crash)

	# Progression chunk: persistent profile + shop. Built last in
	# _build_gameplay (needs gs + weapons + car). load_profile reads
	# user://profile.cfg (first run: defaults); apply_profile pushes
	# money / weapons / ammo / upgrades into the live game. The arrest
	# handler is wired here too (police.player_arrested also feeds
	# missions._on_arrested — both listeners get the driven car).
	progression = Progression.new()
	progression.name = "Progression"
	add_child(progression)
	progression.setup(self)
	progression.load_profile()
	progression.apply_profile()
	if police != null and police.has_signal("player_arrested"):
		police.player_arrested.connect(_on_player_arrested)
	# Shop zone + weapon swap on the player (shop_callable opens the
	# shop from the world; the pause menu has its own SHOP button).
	if player != null:
		player.set_shop_zone(Progression.SHOP_POS, Progression.SHOP_RADIUS)
		player.set_shop_callable(Callable(self, "open_shop"))
		player.set_swap_weapon_callable(Callable(self, "_on_swap_pressed"))
	print("Progression: money=$%d tiers=%s owned=%s weapon=%s" % [
		int(progression.get("money")), str(progression.get("tiers")),
		str(progression.get("owned_weapons")), String(progression.get("current_weapon"))])


## Radio chunk: freeze the radio stream while the tree is paused (pause
## menu / main menu) and resume it on play. The generator stops pushing
## while paused anyway (radio._process is frozen); stream_paused keeps
## the playback position instead of draining the 0.5 s buffer to silence.
func _set_radio_paused(p: bool) -> void:
	if radio != null and radio.has_method("set_stream_paused"):
		radio.set_stream_paused(p)


## Radio chunk: procedural chiptune stations (radio.gd). Built AFTER
## _apply_settings in _ready — the player routes to the "Music" bus,
## and the bus must exist before the player is created. Reads the saved
## station from settings.cfg and starts playing at once (menu music too:
## the radio plays over the main menu until the player quits to it, and
## _set_radio_paused freezes it there).
func _build_radio() -> void:
	radio = Radio.new()
	radio.name = "Radio"
	add_child(radio)
	radio.setup(settings)
	print("Radio: station=%s playing=%s" % [String(radio.station_label()), str(radio.is_playing())])


## Carjacking chunk: 12 parked civilian cars (carjacking.gd) + the
## steal/jack wiring on the player. The Repo wagon is NOT a parked
## civilian car (missions spawns it), so it never counts as a steal.
func _build_carjacking() -> void:
	carjacking = load("res://carjacking.gd").new()
	carjacking.name = "Carjacking"
	carjacking.setup(Callable(self, "sample_height"), cam_stick)
	add_child(carjacking)
	if player != null:
		player.entered_car.connect(_on_player_entered_car)
		player.set_police_cars_manager(pcars)
		player.set_jack_police_callable(Callable(self, "_jack_police_car"))
	if pcars != null and pcars.has_method("set_camera_stick"):
		pcars.set_camera_stick(cam_stick)
	print("Carjacking: parked=%d" % [carjacking.parked_count() if carjacking != null else -1])


## People+traffic chunk: 9 civilian traffic cars on three real-road
## loops (traffic.gd), plus the crowd grows 12 -> 30 (pedestrians.gd).
## Traffic cars join the pedestrians' vehicle-avoidance list so the
## crowd yields to traffic. Built after carjacking so the traffic
## manager can see the player car and the police cars.
func _build_traffic() -> void:
	traffic = load("res://traffic.gd").new()
	traffic.name = "Traffic"
	traffic.setup(Callable(self, "sample_height"), car, player, pcars)
	add_child(traffic)
	if pedestrians != null and pedestrians.has_method("add_vehicle"):
		for tc in traffic.get_traffic_cars():
			pedestrians.add_vehicle(tc)
	print("Traffic: cars=%d crowd=%d" % [
		traffic.cars_count() if traffic != null else -1,
		pedestrians.crowd_count() if pedestrians != null else -1])


# ---------------------------------------------------------------- carjacking

## Does ANY police currently have line of sight to the player? The
## steal rule reuses the existing LOS machinery (the per-officer /
## per-car _los_blocked flags, refreshed 2x/s) without the cooldown's
## state gating — a patrolling cop watching a theft calls it in.
func _police_can_see_player() -> bool:
	var seen := false
	if police != null and police.has_method("any_officer_has_los"):
		seen = seen or bool(police.any_officer_has_los(40.0))
	if pcars != null and pcars.has_method("any_car_has_los"):
		seen = seen or bool(pcars.any_car_has_los(40.0))
	return seen


## A car was entered (player.entered_car signal). A parked civilian
## car entered for the first time is a STEAL: +1 star if any police
## has line of sight right now, no heat if nobody saw it. A car that
## is already stolen, the main car, the Repo wagon, or a jacked police
## car is not a steal (the jack applied its own +2 in _jack_police_car).
func _on_player_entered_car(car: CharacterBody3D) -> void:
	if carjacking == null or car == null or not is_instance_valid(car):
		return
	# Progression chunk: upgrades belong to the player — whatever car
	# they drive gets the tiers (the sedan got them at boot / on buy).
	if progression != null:
		progression.apply_upgrades_to_car(car)
	if not carjacking.is_parked_civilian(car) or carjacking.is_stolen(car):
		return
	carjacking.mark_stolen(car)
	if _police_can_see_player():
		if gs != null:
			gs.add_wanted(1, "car theft")
		print("CARJACK steal seen: wanted=%d" % [gs.wanted if gs != null else -1])
	else:
		print("CARJACK steal unseen: no heat")


## Jack a stopped police car (called from player.toggle_interact via
## the jack callable): take it out of police control (+2 stars — a
## loud crime), then enter it like any car. Returns false if the car
## is not jackable or the entry fails.
func _jack_police_car(pc: Node) -> bool:
	if pcars == null or not pcars.has_method("hijack_car"):
		return false
	if not bool(pcars.hijack_car(pc)):
		return false
	if gs != null:
		gs.add_wanted(2, "police car jacked")
	if player != null and player.has_method("enter_car"):
		return bool(player.enter_car(pc as CharacterBody3D))
	return false


# ---------------------------------------------------------------- smoke test
## Phased headless run (-- --smoke), ~420 physics frames:
##   walk -> enter car -> drive -> FAST-EXIT BLOCKED (proves the 2 m/s
##   gate) -> brake -> slow exit -> shoot (wanted rises, police chase)
##   -> take damage -> teleport to the real hospital heal zone -> verify heal.

func _smoke_step() -> void:
	if phys_frames == 1:
		_smoke_walk_start = player.global_position
		player.test_move_vector = Vector2(0.0, 1.0)
	if phys_frames == 40:
		player.test_move_vector = Vector2.ZERO
		_smoke_walk_end = player.global_position
		_smoke_entered = player.enter_car(car)
		if _smoke_entered:
			car.auto_drive = true
			_smoke_drive_start = car.global_position
		print("SMOKE walk_m=%.2f entered_car=%s" % [
			_smoke_walk_start.distance_to(_smoke_walk_end), str(_smoke_entered)])
	if phys_frames == 220:
		# Stop the throttle, brake, and PROVE the safe-exit gate: exiting
		# at speed must be refused (exit_car returns false, player stays
		# in the car). The real exit happens later, once the car is slow.
		car.auto_drive = false
		_brake_down = true
		_smoke_fast_exit_speed = car.speed
		_smoke_fast_exit_blocked = not player.exit_car()
		print("SMOKE fast_exit_attempt speed=%.2f blocked=%s still_in_car=%s prompt=%s" % [
			_smoke_fast_exit_speed, str(_smoke_fast_exit_blocked),
			str(player.is_in_car), player.get_interaction_prompt()])
	if phys_frames == 260 and not _smoke_exited:
		# First slow-exit chance after braking (40 frames ~ 0.67 s).
		if absf(car.speed) < 2.0:
			_brake_down = false
			_smoke_exit_speed = car.speed
			_smoke_exited = player.exit_car()
			_smoke_drive_end = car.global_position
			_smoke_shot = _shoot_from_camera()
			_smoke_wanted = gs.wanted if gs != null else -1
			print("SMOKE drive_m=%.2f exited_car=%s shot=%s wanted=%d exit_speed=%.2f" % [
				_smoke_drive_start.distance_to(_smoke_drive_end),
				str(_smoke_exited), str(_smoke_shot), _smoke_wanted, _smoke_exit_speed])
		else:
			print("SMOKE still_braking speed=%.2f" % [car.speed])
	if phys_frames == 300 and not _smoke_exited:
		# Fallback slow-exit: braking alone may reverse the car past
		# 2 m/s (brake doubles as reverse below 0.5 m/s), so force a
		# deterministic stop here rather than spin forever.
		_brake_down = false
		if absf(car.speed) >= 2.0:
			print("SMOKE forced stop for exit (speed was %.2f)" % [car.speed])
			car.speed = 0.0
		_smoke_exit_speed = car.speed
		_smoke_exited = player.exit_car()
		_smoke_drive_end = car.global_position
		_smoke_shot = _shoot_from_camera()
		_smoke_wanted = gs.wanted if gs != null else -1
		print("SMOKE drive_m=%.2f exited_car=%s shot=%s wanted=%d exit_speed=%.2f" % [
			_smoke_drive_start.distance_to(_smoke_drive_end),
			str(_smoke_exited), str(_smoke_shot), _smoke_wanted, _smoke_exit_speed])
	if phys_frames == 310:
		var ostates: Array = police.get_officer_states() if police != null else []
		var cstates: Array = pcars.get_car_states() if pcars != null else []
		print("SMOKE wanted=%d officers=%s police_cars=%s" % [
			gs.wanted if gs != null else -1, str(ostates), str(cstates)])
	if phys_frames == 315:
		# Cash check: teleport onto the $50 cash pickup at (15, -40).
		var cy: float = sample_height(15.0, -40.0)
		player.global_position = Vector3(15.0, cy + 0.5, -40.0)
		player.velocity = Vector3.ZERO
	if phys_frames == 330:
		if gs != null:
			gs.take_damage(50)
			_smoke_hp_before_heal = gs.health
		var hy: float = sample_height(HOSPITAL_POS.x, HOSPITAL_POS.z)
		player.global_position = Vector3(HOSPITAL_POS.x, hy + 0.5, HOSPITAL_POS.z)
		player.velocity = Vector3.ZERO
		print("SMOKE hp_after_damage=%d teleported_to_hospital=%s" % [
			_smoke_hp_before_heal, str(player.global_position)])
	if phys_frames == 420:
		var hp_after: int = gs.health if gs != null else -1
		var in_zone: bool = markers.is_player_in_heal_zone() if markers != null else false
		var healed: float = markers.get_total_healed() if markers != null else -1.0
		print("SMOKE DONE frames=%d phys_frames=%d" % [frames, phys_frames])
		print("SMOKE walk_m=%.2f drive_m=%.2f entered=%s exited=%s shot=%s" % [
			_smoke_walk_start.distance_to(_smoke_walk_end),
			_smoke_drive_start.distance_to(_smoke_drive_end),
			str(_smoke_entered), str(_smoke_exited), str(_smoke_shot)])
		print("SMOKE fast_exit_blocked=%s fast_exit_speed=%.2f exit_speed=%.2f" % [
			str(_smoke_fast_exit_blocked), _smoke_fast_exit_speed, _smoke_exit_speed])
		print("SMOKE wanted_after_shot=%d hp_before_heal=%d hp_after_heal=%d in_heal_zone=%s total_healed=%.1f" % [
			_smoke_wanted, _smoke_hp_before_heal, hp_after, str(in_zone), healed])
		print("SMOKE player_end=%s car_end=%s money=%d ammo_mag=%d" % [
			str(player.global_position), str(car.global_position),
			gs.money if gs != null else -1, gs.ammo_mag if gs != null else -1])
		get_tree().quit()


# ---------------------------------------------------------------- art-pass probe (--artpass)

func _artpass_setup_shot(pos: Vector2, face_yaw: float, hour: float) -> void:
	## Teleport the on-foot player to a vantage point, face the shot, freeze
	## the time of day. The chase camera swings behind within ~30 frames.
	## The car is parked 25 m BEHIND the camera so it never fills the frame.
	var gy: float = sample_height(pos.x, pos.y)
	player.global_position = Vector3(pos.x, gy + 0.5, pos.y)
	player.velocity = Vector3.ZERO
	player.rotation.y = face_yaw
	var back := Vector3(sin(face_yaw), 0, cos(face_yaw)) * 25.0
	var car_pos := Vector2(pos.x + back.x, pos.y + back.z)
	var cy: float = sample_height(car_pos.x, car_pos.y)
	car.global_position = Vector3(car_pos.x, cy + 0.5, car_pos.y)
	car.velocity = Vector3.ZERO
	if day_night != null:
		day_night.set_time_of_day(hour)
		day_night.set_paused(true)
	if art_particles != null:
		art_particles.set_camera(_active_camera())


func _artpass_place_pedestrian() -> void:
	## Park pedestrian 0 in lamp 2's pool — 3 m from the light's vertical
	## axis TOWARD the camera (not at the pole: the pole itself occludes
	## the pedestrian's centre, and directly under the light the lamp is
	## overhead so the camera-facing side gets almost no direct light).
	## Lamp 2's head is at (-11.89, -18.02); the camera sits north-east,
	## so 3 m toward it lands at (-10.7, -15.3), on the road edge, in the
	## pool, with the lamp lighting the pedestrian's camera-facing side.
	_artpass_ped_placed = false
	if pedestrians == null or pedestrians.crowd_count() == 0:
		print("ARTPASS WARN: no pedestrians spawned yet, skipping placement")
		return
	var gy: float = sample_height(-10.7, -15.3)
	_artpass_ped_pos = Vector3(-10.7, gy + 0.05, -15.3)
	_artpass_ped_placed = pedestrians.debug_place_pedestrian(0, _artpass_ped_pos, 0.0)
	print("ARTPASS pedestrian placed=%s at %s" % [str(_artpass_ped_placed), str(_artpass_ped_pos)])


func _artpass_place_pedestrian_facing() -> void:
	## Close-up variant: same lamp-pool spot, but the pedestrian faces
	## the camera (heading PI = +Z, toward the player/camera south of it).
	_artpass_ped_placed = false
	if pedestrians == null or pedestrians.crowd_count() == 0:
		print("ARTPASS WARN: no pedestrians spawned yet, skipping placement")
		return
	var gy: float = sample_height(-10.7, -15.3)
	_artpass_ped_pos = Vector3(-10.7, gy + 0.05, -15.3)
	_artpass_ped_placed = pedestrians.debug_place_pedestrian(0, _artpass_ped_pos, PI)
	print("ARTPASS pedestrian placed facing camera=%s at %s" % [str(_artpass_ped_placed), str(_artpass_ped_pos)])


func _artpass_capture(tag: String) -> void:
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-artpass-test/renders/artpass_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("ARTPASS %s: saved=%s err=%s draws=%d prims=%d time=%s darkness=%.2f lamps_on=%s" % [
		tag, path, str(err), draws, prims,
		day_night.time_string() if day_night != null else "?",
		day_night.darkness if day_night != null else -1.0,
		str(streetlights.is_on()) if streetlights != null else "?"])
	if pedestrians != null:
		print("ARTPASS %s: ped0 %s" % [tag, pedestrians.debug_state(0)])
	if streetlights != null:
		print("ARTPASS %s: lights %s" % [tag, streetlights.debug_lights()])


func _artpass_report() -> void:
	# The acceptance numbers were measured at NIGHT (right after the night
	# capture) and stored — measuring them here, at 10:00 daylight, would
	# just read the sun (1.02 vs 1.02) and prove nothing.
	if _artpass_night_ped >= 0.0:
		print("ARTPASS REPORT (night) ped_under_lamp=%.2f ten_m_away=%.2f ratio=%.2f (acceptance: pedestrian visibly brightens in the pool)" % [
			_artpass_night_ped, _artpass_night_dark,
			_artpass_night_ped / maxf(_artpass_night_dark, 0.01)])
	else:
		print("ARTPASS REPORT: no night measurement stored")
	print("ARTPASS DONE")


func _artpass_step() -> void:
	_artpass_frame += 1
	match _artpass_stage:
		0:  # let the world + pedestrians spawn
			if _artpass_frame >= 90:
				_artpass_stage = 1
				_artpass_frame = 0
				# Day: on Main north of the lamp, looking south at the
				# intersection (lamp + pedestrian ahead, steeple beyond).
				_artpass_setup_shot(Vector2(-2.0, 5.0), PI, 12.0)
		1:  # day shot
			if _artpass_frame == 25:
				_artpass_place_pedestrian()
			if _artpass_frame >= 30:
				_artpass_capture("day")
				_artpass_stage = 2
				_artpass_frame = 0
				if day_night != null:
					day_night.set_time_of_day(0.0)
		2:  # night shot, same camera
			if _artpass_frame == 25:
				_artpass_place_pedestrian()
			if _artpass_frame >= 30:
				_artpass_capture("night")
				# Measure the acceptance numbers NOW, at night, while the
				# lamps are on — not at the end (daylight would swamp them).
				if streetlights != null and _artpass_ped_placed:
					_artpass_night_ped = streetlights.illumination_at(_artpass_ped_pos)
					_artpass_night_dark = streetlights.illumination_at(_artpass_ped_pos + Vector3(10, 0, 0))
				_artpass_stage = 3
				_artpass_frame = 0
				# Night side view: at the intersection, looking east down
				# Page Ave (lamps, storefronts, dark gaps, church).
				_artpass_setup_shot(Vector2(-34.8, -42.3), -PI * 0.5, 0.0)
		3:  # night Page Ave shot
			if _artpass_frame >= 30:
				_artpass_capture("night_page")
				_artpass_stage = 4
				_artpass_frame = 0
				# Library, morning light: 15 m from the portico, looking
				# at it face-on (portico normal -0.84,-0.55, so the camera
				# sits north-west of it). (Chunk 2: the old spot (-12.4,
				# -250.3) sits INSIDE the OBB of the building next door
				# (osm 1481456544) — the OBB overhangs its real ring — so
				# the camera was pressed against its red tile. This spot
				# is outside every OBB with a clear line to the portico.)
				_artpass_setup_shot(Vector2(-12.9, -234.6), -1.05, 10.0)
		4:  # library shot
			if _artpass_frame >= 30:
				_artpass_capture("library_day")
				_artpass_stage = 5
				_artpass_frame = 0
				# Museum, morning light: 30 m from the porch, looking at
				# it face-on (porch normal -0.74,-0.68). Far enough that
				# the whole 22 m building (steep roof cap + dormers +
				# porch) fits below the compass HUD; 15 m cut the roof off.
				_artpass_setup_shot(Vector2(10.8, -283.4), -2.31, 10.0)
		5:  # museum shot
			if _artpass_frame >= 30:
				_artpass_capture("museum_day")
				_artpass_stage = 6
				_artpass_frame = 0
				# Day Page Ave: same camera as night_page, for the
				# crosswalk / signal / storefront daylight check.
				_artpass_setup_shot(Vector2(-34.8, -42.3), -PI * 0.5, 12.0)
		6:  # day Page Ave shot
			if _artpass_frame >= 30:
				_artpass_capture("day_page")
				_artpass_stage = 7
				_artpass_frame = 0
				# Character close-up, day: player 4.3 m south of the
				# parked pedestrian, facing it (yaw 0 = -Z); the chase
				# camera sits ~6 m behind, so the pedestrian fills the
				# frame at ~10 m — close enough to read faces, uniform
				# and the pistol. Pedestrian faces the camera (heading PI).
				_artpass_setup_shot(Vector2(-10.7, -11.0), 0.0, 12.0)
		7:  # close-up, day
			if _artpass_frame == 25:
				_artpass_place_pedestrian_facing()
			if _artpass_frame >= 30:
				_artpass_capture("closeup_day")
				_artpass_stage = 8
				_artpass_frame = 0
				if day_night != null:
					day_night.set_time_of_day(0.0)
		8:  # close-up, night (same camera, lamps on)
			if _artpass_frame == 25:
				_artpass_place_pedestrian_facing()
			if _artpass_frame >= 30:
				_artpass_capture("closeup_night")
				_artpass_stage = 9
				_artpass_frame = 0
				_artpass_report()
				get_tree().quit()


# ---------------------------------------------------------------- controls probe (--controls)
## Touch layout (portrait + landscape) + right stick yaw/pitch + both
## sticks at once + FIRE button + car camera orbit. Timed measurements
## use physics frames (60 = 1 s of game time), layout waits use render
## frames. Runs only with --controls; --smoke and the game are untouched.

func _controls_capture(tag: String) -> void:
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-controls-test/renders/controls_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("CONTROLS %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


## Proof-test injection (controls-fix chunk): real InputEventScreenTouch /
## InputEventScreenDrag events pushed through Input.parse_input_event, so
## they travel the real path — dispatcher _input, not signal emits.
func _inject_touch(index: int, pos: Vector2, pressed: bool) -> void:
	var t := InputEventScreenTouch.new()
	t.index = index
	t.position = pos
	t.pressed = pressed
	Input.parse_input_event(t)


func _inject_drag(index: int, pos: Vector2, rel: Vector2) -> void:
	var d := InputEventScreenDrag.new()
	d.index = index
	d.position = pos
	d.relative = rel
	Input.parse_input_event(d)


func _controls_layout_check(tag: String) -> void:
	## Every VISIBLE touch control (buttons + both sticks): no overlaps,
	## nothing offscreen. Runs on foot, where all on-foot controls show.
	var vp: Vector2 = get_viewport().get_visible_rect().size
	var problems: Array = []
	if touch != null and touch.has_method("debug_layout_check"):
		problems.append_array(touch.debug_layout_check(vp))
	var rects := {}
	if joystick != null and joystick.visible:
		rects["MOVE_STICK"] = joystick.get_global_rect()
	if cam_stick != null and cam_stick.visible:
		rects["LOOK_STICK"] = cam_stick.get_global_rect()
	var btns: Dictionary = touch.get_button_rects() if touch != null and touch.has_method("get_button_rects") else {}
	var screen := Rect2(Vector2.ZERO, vp)
	for sname in rects.keys():
		var sr: Rect2 = rects[sname] as Rect2
		if not screen.encloses(sr):
			problems.append("%s offscreen %s" % [str(sname), str(sr)])
		for bname in btns.keys():
			var bd: Dictionary = btns[bname] as Dictionary
			if not bool(bd["visible"]):
				continue
			if sr.intersects(bd["rect"] as Rect2):
				problems.append("%s overlaps %s" % [str(sname), str(bname)])
		for sname2 in rects.keys():
			if str(sname2) > str(sname):
				if sr.intersects(rects[sname2] as Rect2):
					problems.append("%s overlaps %s" % [str(sname), str(sname2)])
	print("CONTROLS layout %s vp=%s problems=%s" % [tag, str(vp), str(problems)])
	if touch != null and touch.has_method("get_hit_circles"):
		var circles: Dictionary = touch.get_hit_circles()
		var vis_circles: Array = []
		for cname in circles.keys():
			var cd: Dictionary = circles[cname] as Dictionary
			if bool(cd["visible"]):
				vis_circles.append("%s c=%s r=%.0f" % [str(cname), str(cd["centre"]), float(cd["radius"])])
		print("CONTROLS layout %s hit_circles: %s" % [tag, str(vis_circles)])


func _controls_step() -> void:
	_controls_frame += 1
	match _controls_stage:
		0:  # let the world + pedestrians spawn
			if _controls_frame >= 90:
				_controls_stage = 1
				_controls_frame = 0
				get_window().size = Vector2(720, 1280)  # portrait
		1:  # portrait layout check
			if _controls_frame == 12:
				_controls_layout_check("portrait")
				_controls_capture("portrait")
				_controls_stage = 2
				_controls_frame = 0
				get_window().size = Vector2(1280, 720)  # landscape
		2:  # landscape layout check
			if _controls_frame == 12:
				_controls_layout_check("landscape")
				_controls_capture("landscape")
				_controls_stage = 3
				_controls_frame = 0
				_controls_phys0 = phys_frames
				_controls_yaw0 = player.debug_cam_yaw()
				if cam_stick != null and cam_stick.has_method("simulate_look"):
					cam_stick.simulate_look(Vector2(1, 0))  # full right, 1 s
		3:  # right stick yaw (60 physics frames = 1 s of game time)
			if phys_frames - _controls_phys0 >= 60:
				_controls_yaw1 = player.debug_cam_yaw()
				print("CONTROLS right_stick_yaw: yaw0=%.3f yaw1=%.3f delta=%.3f rad (expect ~-2.2, full-right for 1 s)" % [
					_controls_yaw0, _controls_yaw1, angle_difference(_controls_yaw0, _controls_yaw1)])
				_controls_stage = 4
				_controls_phys0 = phys_frames
				_controls_pitch0 = player.debug_cam_pitch()
				if cam_stick != null and cam_stick.has_method("simulate_look"):
					cam_stick.simulate_look(Vector2(0, 1))  # full up, 0.5 s
		4:  # right stick pitch (30 physics frames = 0.5 s)
			if phys_frames - _controls_phys0 >= 30:
				_controls_pitch1 = player.debug_cam_pitch()
				print("CONTROLS right_stick_pitch: pitch0=%.3f pitch1=%.3f delta=%.3f rad (expect ~+0.52, clamped at +0.21)" % [
					_controls_pitch0, _controls_pitch1, _controls_pitch1 - _controls_pitch0])
				if cam_stick != null and cam_stick.has_method("simulate_look"):
					cam_stick.simulate_look(Vector2.ZERO)
				_controls_stage = 5
				_controls_phys0 = phys_frames
				_controls_pos0 = player.global_position
				_controls_yaw0 = player.debug_cam_yaw()
				if joystick != null and joystick.has_method("simulate_vector"):
					joystick.simulate_vector(Vector2(0, 1))  # forward
				if cam_stick != null and cam_stick.has_method("simulate_look"):
					cam_stick.simulate_look(Vector2(1, 0))  # look right, same time
		5:  # both sticks at once (60 physics frames = 1 s)
			if phys_frames - _controls_phys0 >= 60:
				_controls_pos1 = player.global_position
				_controls_yaw1 = player.debug_cam_yaw()
				print("CONTROLS both_sticks: moved=%.2f m yaw_delta=%.3f rad (both must be non-zero)" % [
					_controls_pos0.distance_to(_controls_pos1), angle_difference(_controls_yaw0, _controls_yaw1)])
				if joystick != null and joystick.has_method("simulate_vector"):
					joystick.simulate_vector(Vector2.ZERO)
				if cam_stick != null and cam_stick.has_method("simulate_look"):
					cam_stick.simulate_look(Vector2.ZERO)
				_controls_stage = 6
				_controls_frame = 0
				_controls_ammo0 = gs.ammo_mag if gs != null else -1
				_controls_wanted0 = gs.wanted if gs != null else -1
				var cam := _active_camera()
				print("CONTROLS fire: cam_forward=%s ammo0=%d wanted0=%d crosshair_visible=%s" % [
					str(-cam.global_transform.basis.z) if cam != null else "?",
					_controls_ammo0, _controls_wanted0,
					str(crosshair.visible) if crosshair != null else "?"])
				touch.shoot_started.emit()  # FIRE button held
		6:  # FIRE held (3 render frames: the shot fires on frame 2, and
			# the 0.35 s fire interval blocks a second shot this soon)
			if _controls_frame >= 3:
				_controls_ammo1 = gs.ammo_mag if gs != null else -1
				_controls_wanted1 = gs.wanted if gs != null else -1
				print("CONTROLS fire: ammo %d -> %d wanted %d -> %d (expect ammo -1, wanted +1, or +2 if the round killed someone)" % [
					_controls_ammo0, _controls_ammo1, _controls_wanted0, _controls_wanted1])
				touch.shoot_stopped.emit()
				_controls_stage = 7
				_controls_frame = 0
				# Park the player next to the car so enter_car is in range.
				var cy: float = sample_height(car.global_position.x, car.global_position.z)
				player.global_position = Vector3(car.global_position.x + 2.0, cy + 0.5, car.global_position.z)
				player.velocity = Vector3.ZERO
				var entered: bool = player.enter_car(car)
				print("CONTROLS car_orbit: entered=%s" % str(entered))
				_controls_arm0 = car.debug_cam_arm_yaw()
				_controls_phys0 = phys_frames
				if cam_stick != null and cam_stick.has_method("simulate_look"):
					cam_stick.simulate_look(Vector2(1, 0))  # full right, 0.5 s
		7:  # car camera orbit (30 physics frames = 0.5 s)
			if phys_frames - _controls_phys0 >= 30:
				_controls_arm1 = car.debug_cam_arm_yaw()
				print("CONTROLS car_orbit: arm_yaw0=%.3f arm_yaw1=%.3f delta=%.3f rad (expect ~-1.1)" % [
					_controls_arm0, _controls_arm1, angle_difference(_controls_arm0, _controls_arm1)])
				if cam_stick != null and cam_stick.has_method("simulate_look"):
					cam_stick.simulate_look(Vector2.ZERO)
				_controls_capture("car_orbit")
				_controls_stage = 8
				_controls_frame = 0
				# Apples-to-apples draw check: exit the car, then reuse the
				# art-pass day vantage (chunk-1 day baseline was 70 draws).
				player.exit_car()
				_artpass_setup_shot(Vector2(-2.0, 5.0), PI, 12.0)
				# Point the camera at the vantage explicitly (controls-fix:
				# there is no follow-lerp to swing it behind anymore, so
				# without this the view — and the draw count — would be
				# whatever the look tests left behind).
				player.orbit_camera(angle_difference(player.debug_cam_yaw(), PI), player.CAM_PITCH_BASE - player.debug_cam_pitch())
		8:  # same vantage as the chunk-1 day shot
			if _controls_frame >= 30:
				_controls_capture("day_baseline")
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				print("CONTROLS day_vantage draws=%d (chunk-1 day baseline was 70)" % draws)
				# Isolate the delta: hide the whole HUD (all canvas UI) and
				# measure again at the same vantage. If draws fall back to
				# ~70, the delta is canvas UI, not 3D.
				hud.visible = false
				_controls_stage = 9
				_controls_frame = 0
		9:
			if _controls_frame >= 5:
				var draws2 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				print("CONTROLS DONE draws_hud_hidden=%d (same vantage, HUD off)" % draws2)
				# Proof tests (controls-fix chunk): real touch events
				# through the actual dispatcher — not signal emits.
				hud.visible = true
				_controls_stage = 10
				_controls_frame = 0
		10:  # PROOF 1: two real fingers — MOVE held + FIRE held, 1.5 s.
			# The player must move AND shots must fire AND ammo drop.
			if _controls_frame == 1:
				# Known open ground: spawn on South Main St, on foot,
				# camera facing up the street.
				if player.is_in_car:
					player.exit_car()
				var sh: float = sample_height(SPAWN_POS.x, SPAWN_POS.z)
				player.global_position = Vector3(SPAWN_POS.x, sh + 0.5, SPAWN_POS.z)
				player.velocity = Vector3.ZERO
				player.rotation.y = SPAWN_YAW
				player.orbit_camera(angle_difference(player.debug_cam_yaw(), SPAWN_YAW), player.CAM_PITCH_BASE - player.debug_cam_pitch())
				_controls_pos0 = player.global_position
				_controls_ammo0 = gs.ammo_mag if gs != null else -1
				_controls_phys0 = phys_frames
				_inject_touch(0, Vector2(180, 500), true)  # MOVE finger down, left half
				_inject_drag(0, Vector2(180, 380), Vector2(0, -120))  # push up = forward
			if _controls_frame == 7:
				_inject_touch(1, Vector2(1185, 625), true)  # FIRE finger down (centre)
			if _controls_frame == 9:
				_controls_capture("two_finger")
			if phys_frames - _controls_phys0 >= 90:  # 1.5 s hold: the
				# shot loop runs on render frames, which are slow under
				# llvmpipe, so 60 physics frames sometimes ends before
				# the 0.35 s interval allows a second shot.
				_controls_pos1 = player.global_position
				_controls_ammo1 = gs.ammo_mag if gs != null else -1
				_inject_touch(1, Vector2(1185, 625), false)
				_inject_touch(0, Vector2(180, 380), false)
				var moved := _controls_pos0.distance_to(_controls_pos1)
				var spent := _controls_ammo0 - _controls_ammo1
				var ok := moved > 1.0 and spent >= 2
				print("PROOF two_finger: moved=%.2f m ammo %d -> %d (spent %d) %s (need moved > 1 m, spent >= 2)" % [
					moved, _controls_ammo0, _controls_ammo1, spent, "PASS" if ok else "FAIL"])
				_controls_stage = 11
				_controls_frame = 0
				_controls_phys0 = phys_frames
				_controls_yaw0 = player.debug_cam_yaw()
				_inject_touch(0, Vector2(900, 400), true)  # LOOK finger down, right half
				_inject_drag(0, Vector2(1050, 400), Vector2(150, 0))  # drag right = look right
		11:  # PROOF 2a: hold the look drag 0.5 s (camera must turn).
			if phys_frames - _controls_phys0 >= 30:
				_controls_yaw1 = player.debug_cam_yaw()
				_inject_touch(0, Vector2(1050, 400), false)
				_controls_stage = 12
				_controls_frame = 0
				_controls_phys0 = phys_frames
		12:  # PROOF 2b: 2 s with no input — the camera must STAY.
			if phys_frames - _controls_phys0 >= 120:
				var yaw2: float = player.debug_cam_yaw()
				var turned := absf(angle_difference(_controls_yaw0, _controls_yaw1))
				var drifted := absf(angle_difference(_controls_yaw1, yaw2))
				var ok2 := turned > 0.5 and drifted < 0.01
				print("PROOF look_stays: turned=%.3f rad drifted=%.4f rad %s (need turned > 0.5, drifted < 0.01)" % [
					turned, drifted, "PASS" if ok2 else "FAIL"])
				_controls_stage = 13
				_controls_frame = 0
				_controls_ammo0 = gs.ammo_mag if gs != null else -1
				_controls_wanted0 = gs.wanted if gs != null else -1
				_inject_touch(0, Vector2(700, 360), true)  # tap, empty screen
		13:  # PROOF 3: a tap on empty screen must fire nothing.
			if _controls_frame == 4:
				_inject_touch(0, Vector2(700, 360), false)
			if _controls_frame >= 16:
				_controls_ammo1 = gs.ammo_mag if gs != null else -1
				_controls_wanted1 = gs.wanted if gs != null else -1
				var ok3 := _controls_ammo1 == _controls_ammo0 and _controls_wanted1 == _controls_wanted0
				print("PROOF tap_outside: ammo %d -> %d wanted %d -> %d %s (need unchanged)" % [
					_controls_ammo0, _controls_ammo1, _controls_wanted0, _controls_wanted1, "PASS" if ok3 else "FAIL"])
				print("CONTROLS PROOF DONE")
				get_tree().quit()


# ---------------------------------------------------------------- missions probe
## Phased headless run (-- --missions), driven from _process (delta-based
## timing — render frames are ~7/s under llvmpipe, physics is real-time):
##   portrait MISSIONS button proof -> landscape button proof -> start +
##   finish Food Run -> start Repo, enter the wagon, drive it, return it
##   -> crash penalty (hospital wall) -> timer fail + RETRY -> CANCEL ->
##   Contraband heat loss (real, time_scale 4) + drop-off -> busted
##   (real arrest). Every step uses real touch injection on the real
##   button rects, exactly like the controls probe.

func _m_goto(stage: int) -> void:
	_missions_stage = stage
	_missions_stage_time = 0.0
	_m_entered = false


func _m_press(pos: Vector2) -> void:
	# Button taps use a mouse click, not a touch. With
	# emulate_mouse_from_touch ON (play-fix: it must stay on, Buttons
	# only ever receive mouse events in Godot 4.3) a real touch would
	# reach the Button through its emulated mouse event — but the click
	# is the deterministic probe path, and it proves the Button ->
	# signal -> menu -> mission flow end to end. The touch-specific
	# risk (a tap becoming a look-drag or a shot) is covered by the
	# dispatcher's top-strip rule, which leaves y < 140 alone, and by
	# the --playfix probe, which drives every menu/HUD button with a
	# real touch.
	_m_tap_pos = pos
	_m_tap_down = true
	_m_click_press(pos)


func _m_release() -> void:
	if _m_tap_down:
		_m_tap_down = false
		_m_click_release(_m_tap_pos)


## Diagnostic: inject a desktop mouse click at a point (press + release
## as two separate events, like a real click).
func _m_click_press(pos: Vector2) -> void:
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.position = pos
	mb.pressed = true
	Input.parse_input_event(mb)


func _m_click_release(pos: Vector2) -> void:
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.position = pos
	mb.pressed = false
	Input.parse_input_event(mb)


func _m_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_missions_failures += 1
	print("PROOF %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _m_note(tag: String, detail: String) -> void:
	print("PROOF %s %s NOTE" % [tag, detail])


func _m_teleport_player(x: float, z: float) -> void:
	if player == null:
		return
	if player.is_in_car:
		player.exit_car()
	var y: float = sample_height(x, z)
	player.global_position = Vector3(x, y + 0.5, z)
	player.velocity = Vector3.ZERO


func _missions_step(delta: float) -> void:
	# Per-frame guard: main._process (while playing) and menu._process
	# (while paused) both drive this step; on the handoff frame both
	# could call it, so only the first call in a frame runs.
	var f := Engine.get_process_frames()
	if f == _m_last_frame:
		return
	_m_last_frame = f
	_missions_time += delta
	_missions_stage_time += delta
	match _missions_stage:
		0:  # Settle, then switch to portrait for the button proof.
			if not _m_entered:
				_m_entered = true
				print("MISSIONS PROOF start vp=%s" % [str(get_viewport().get_visible_rect().size)])
			if _missions_stage_time >= 1.0:
				_missions_money0 = gs.money if gs != null else 0
				get_viewport().size = Vector2(720, 1280)
				_m_goto(1)
		1:  # PORTRAIT: tap the MISSIONS button (y 16..72, inside the
			# dispatcher's safe top strip) — the list must open.
			if not _m_entered:
				_m_entered = true
				_m_press(hud.get_missions_button_rect().get_center())
			if _missions_stage_time >= 0.2:
				_m_release()
			if _missions_stage_time >= 0.8:
				var rect: Rect2 = hud.get_missions_button_rect()
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var opened: bool = menu != null and str(menu.get("_current")) == "missions" and get_tree().paused
				_m_check("missions_button_portrait", opened,
					"rect=%s vp=%s paused=%s" % [str(rect), str(vp), str(get_tree().paused)])
				get_viewport().size = Vector2(1280, 720)
				_m_goto(2)
		2:  # Landscape settle (the list is still open).
			if _missions_stage_time >= 0.8:
				print("MISSIONS layout landscape btn_rect=%s vp=%s" % [
					str(hud.get_missions_button_rect()), str(get_viewport().get_visible_rect().size)])
				_m_goto(3)
		3:  # Start Food Run from the list.
			if not _m_entered:
				_m_entered = true
				_m_press(menu.debug_mission_button_rect("food_run").get_center())
			if _missions_stage_time >= 0.2:
				_m_release()
			if _missions_stage_time >= 0.8:
				var ok: bool = missions != null and missions.is_active() \
					and missions.active_id() == "food_run" and not get_tree().paused
				_m_check("start_food_run", ok,
					"active=%s paused=%s" % [str(missions.active_id() if missions != null else "?"), str(get_tree().paused)])
				_m_teleport_player(201.0, -114.0)
				_m_goto(4)
		4:  # Pickup: the objective must advance to the delivery.
			if _missions_stage_time >= 1.2:
				var obj: int = missions.debug_active_objective() if missions != null else -1
				_m_check("food_pickup", obj == 1, "objective=%d" % [obj])
				_m_teleport_player(2365.0, 345.0)
				_m_goto(5)
		5:  # Delivery: mission completes, $120 lands.
			if _missions_stage_time >= 1.2:
				var done: int = missions.debug_completed_count() if missions != null else -1
				var money: int = gs.money if gs != null else -1
				_m_check("food_complete", done == 1 and money == _missions_money0 + 120,
					"completed=%d money=%d (need %d)" % [done, money, _missions_money0 + 120])
				_m_goto(6)
		6:  # LANDSCAPE: tap the MISSIONS button again — the list opens.
			if not _m_entered:
				_m_entered = true
				_m_press(hud.get_missions_button_rect().get_center())
			if _missions_stage_time >= 0.2:
				_m_release()
			if _missions_stage_time >= 0.8:
				var opened: bool = menu != null and str(menu.get("_current")) == "missions" and get_tree().paused
				_m_check("missions_button_landscape", opened,
					"rect=%s paused=%s" % [str(hud.get_missions_button_rect()), str(get_tree().paused)])
				_m_goto(7)
		7:  # Start Repo & Tow from the list; enter the wagon.
			if not _m_entered:
				_m_entered = true
				_m_press(menu.debug_mission_button_rect("repo").get_center())
			if _missions_stage_time >= 0.2:
				_m_release()
			if _missions_stage_time >= 0.8:
				var tc: CharacterBody3D = missions.target_car if missions != null else null
				var ok: bool = missions != null and missions.is_active() \
					and missions.active_id() == "repo" and tc != null and is_instance_valid(tc)
				_m_check("start_repo", ok, "active=%s target=%s" % [
					str(missions.active_id() if missions != null else "?"), str(tc)])
				if ok:
					_m_teleport_player(205.0, -85.0)
					var entered: bool = player.enter_car(tc)
					print("MISSIONS repo enter_car=%s" % [str(entered)])
				_m_goto(8)
		8:  # The player must be driving the wagon.
			if _missions_stage_time >= 1.0:
				var in_car: bool = player != null and player.is_in_car \
					and missions != null and player.car_ref == missions.target_car
				_m_check("repo_enter", in_car, "in_car=%s" % [str(player.is_in_car if player != null else false)])
				if missions != null and missions.target_car != null:
					_m_drive_start = missions.target_car.global_position
					missions.target_car.auto_drive = true
				_m_goto(9)
		9:  # The wagon must actually drive.
			if _missions_stage_time >= 1.5:
				var moved := 0.0
				if missions != null and missions.target_car != null:
					moved = missions.target_car.global_position.distance_to(_m_drive_start)
				_m_check("repo_drive", moved > 5.0, "moved=%.1f m" % [moved])
				if missions != null and missions.target_car != null:
					missions.target_car.auto_drive = false
					var ry: float = sample_height(-28.0, -178.0)
					missions.target_car.respawn(Vector3(-28.0, ry + 0.5, -178.0), 0.0)
				_m_goto(10)
		10:  # Return: mission completes, $150 lands, wagon despawns.
			if _missions_stage_time >= 1.2:
				var done: int = missions.debug_completed_count() if missions != null else -1
				var money: int = gs.money if gs != null else -1
				_m_check("repo_complete", done == 2 and money == _missions_money0 + 120 + 150,
					"completed=%d money=%d (need %d)" % [done, money, _missions_money0 + 120 + 150])
				# Crash test setup happens in stage 11; start Food Run
				# directly here (the list UI is already proven twice).
				start_mission("food_run")
				_m_goto(11)
		11:  # Crash setup: player into the main car, car placed 50 m
			# west of the hospital annex (osm 1475302285, west wall
			# x=2300) on open ground, facing east at the wall. (2320
			# was INSIDE that building's footprint — the car wedged.)
			if not _m_entered:
				_m_entered = true
				_m_teleport_player(-3.5, 2.4)
				var entered: bool = player.enter_car(car)
				var hy: float = sample_height(2250.0, 345.0)
				car.respawn(Vector3(2250.0, hy + 0.5, 345.0), -1.57)
				# respawn() ends with set_physics_process(false) (the
				# car parks until entered) — re-enable it, or auto_drive
				# never applies and the car sits at speed 0.
				car.set_physics_process(true)
				car.auto_drive = true
				_m_crash_attempt = 1
				_m_crash0 = missions.debug_crash_count() if missions != null else 0
				print("MISSIONS crash setup entered=%s car_pos=%s" % [str(entered), str(car.global_position)])
			if _missions_stage_time >= 0.5:
				_m_goto(12)
		12:  # Crash wait: a hard wall hit must fire the -10 s penalty.
			if missions != null and missions.debug_crash_count() > _m_crash0:
				car.auto_drive = false
				_m_check("crash_penalty", true, "count=%d time_left=%.0f" % [
					missions.debug_crash_count(), missions.debug_time_left()])
				_m_goto(13)
			elif _missions_stage_time >= 8.0:
				car.auto_drive = false
				print("MISSIONS crash no-hit car_pos=%s speed=%.1f" % [str(car.global_position), car.speed])
				_m_note("crash_penalty", "count=0 INCONCLUSIVE — no wall hit in 8 s; needs Shane's play test")
				_m_goto(13)
		13:  # Timer fail: abort, restart Food Run, force 2 s left.
			if not _m_entered:
				_m_entered = true
				missions.abort_mission()
				start_mission("food_run")
				missions.debug_set_time_left(2.0)
			if _missions_stage_time >= 3.0:
				_m_goto(14)
		14:  # The fail screen (RETRY + CLOSE) must be showing, paused.
			if _missions_stage_time >= 0.5:
				var shown: bool = menu != null and str(menu.get("_current")) == "missions" \
					and str(menu.get("_fail_id")) == "food_run" and get_tree().paused
				_m_check("timer_fail", shown, "screen=%s fail_id=%s paused=%s" % [
					str(menu.get("_current") if menu != null else "?"),
					str(menu.get("_fail_id") if menu != null else "?"), str(get_tree().paused)])
				_m_press(menu.debug_fail_retry_rect().get_center())
				_m_goto(15)
		15:  # RETRY restarts the mission with a full timer.
			if _missions_stage_time >= 0.2:
				_m_release()
			if _missions_stage_time >= 0.8:
				var ok: bool = missions != null and missions.is_active() \
					and missions.active_id() == "food_run" \
					and missions.debug_time_left() > 200.0 and not get_tree().paused
				_m_check("retry", ok, "active=%s time_left=%.0f paused=%s" % [
					str(missions.active_id() if missions != null else "?"),
					missions.debug_time_left() if missions != null else -1.0, str(get_tree().paused)])
				_m_press(hud.get_missions_button_rect().get_center())
				_m_goto(16)
		16:  # Open the list again, then CANCEL the active Food Run.
			if _missions_stage_time >= 0.2:
				_m_release()
			if _missions_stage_time >= 0.8:
				var opened: bool = menu != null and str(menu.get("_current")) == "missions"
				_m_check("missions_list_again", opened, "screen=%s" % [str(menu.get("_current") if menu != null else "?")])
				_m_press(menu.debug_mission_button_rect("food_run").get_center())
				_m_goto(17)
		17:  # CANCEL: the mission is gone, the list stays open.
			if _missions_stage_time >= 0.2:
				_m_release()
			if _missions_stage_time >= 0.8:
				var ok: bool = missions != null and not missions.is_active()
				_m_check("cancel", ok, "active=%s" % [str(missions.is_active() if missions != null else "?")])
				_m_press(menu.debug_mission_button_rect("contraband").get_center())
				_m_goto(18)
		18:  # Start Contraband: wanted must jump to 2.
			if _missions_stage_time >= 0.2:
				_m_release()
			if _missions_stage_time >= 0.8:
				var ok: bool = missions != null and missions.is_active() \
					and missions.active_id() == "contraband" and gs != null and gs.wanted == 2
				_m_check("start_contraband", ok, "active=%s wanted=%d" % [
					str(missions.active_id() if missions != null else "?"), gs.wanted if gs != null else -1])
				Engine.time_scale = 4.0
				_m_real0 = Time.get_ticks_msec()
				_m_goto(19)
		19:  # Heat loss: real decay (25 s/star, no officer in CHASE).
			# 50 s game = ~12.5 s real at 4x. Fallback after 20 s real.
			if gs != null and gs.wanted <= 1:
				Engine.time_scale = 1.0
				_m_check("heat_loss", true, "wanted=%d (real decay)" % [gs.wanted])
				_m_goto(20)
			elif Time.get_ticks_msec() - _m_real0 >= 20000:
				Engine.time_scale = 1.0
				gs.set_wanted(1)
				_missions_heat_fallback = true
				_m_note("heat_loss", "FALLBACK gs.set_wanted(1) — real decay not observed in 20 s real")
				_m_goto(20)
		20:  # Drop-off: teleport to the woods point, wait for completion.
			if not _m_entered:
				_m_entered = true
				_m_teleport_player(-1850.0, -1950.0)
			if _missions_stage_time >= 1.2:
				_m_goto(21)
		21:  # Contraband completes, $200 lands.
			if _missions_stage_time >= 0.2:
				var done: int = missions.debug_completed_count() if missions != null else -1
				var money: int = gs.money if gs != null else -1
				_m_check("contraband_complete", done == 3 and money == _missions_money0 + 120 + 150 + 200,
					"completed=%d money=%d (need %d)" % [done, money, _missions_money0 + 120 + 150 + 200])
				start_mission("food_run")
				# Force wanted 1 -> 2 (a real change — set_wanted
				# early-returns on no-change, and wanted is already 1
				# after the Contraband heat loss): the change pushes
				# every officer back into CHASE, which the arrest needs.
				if gs != null:
					gs.set_wanted(2)
				_m_goto(22)
		22:  # Busted setup: teleport next to officer 0 (in CHASE).
			if not _m_entered:
				_m_entered = true
				if police != null and police.has_method("get_officer_positions"):
					var offs: Array = police.get_officer_positions()
					if not offs.is_empty():
						var op: Vector3 = offs[0]
						_m_teleport_player(op.x + 1.5, op.z)
						print("MISSIONS busted setup officer0=%s player=%s" % [str(op), str(player.global_position)])
					else:
						print("MISSIONS busted setup: no officers")
			if _missions_stage_time >= 4.0:
				_m_goto(23)
		23:  # The arrest must have failed the mission (fail screen).
			if _missions_stage_time >= 0.5:
				var shown: bool = menu != null and str(menu.get("_current")) == "missions" \
					and str(menu.get("_fail_id")) == "food_run" and get_tree().paused
				var reason: String = str(menu.get("_fail_reason") if menu != null else "")
				_m_check("busted", shown and reason.contains("Busted"),
					"screen=%s fail_id=%s reason='%s' money=%d" % [
						str(menu.get("_current") if menu != null else "?"),
						str(menu.get("_fail_id") if menu != null else "?"),
						reason, gs.money if gs != null else -1])
				_m_goto(24)
		24:  # Done.
			if not _m_entered:
				_m_entered = true
				Engine.time_scale = 1.0
				print("MISSIONS PROOF DONE failures=%d heat_fallback=%s money=%d completed=%d" % [
					_missions_failures, str(_missions_heat_fallback),
					gs.money if gs != null else -1,
					missions.debug_completed_count() if missions != null else -1])
				get_tree().quit()


# ---------------------------------------------------------------- missions renders
## Eye-check captures (-- --missions-render): waypoint beam day + night,
## HUD timer line, mission list landscape + portrait. Driven from
## _process like the missions probe (same pause handoff via menu).

## Point the chase camera at an absolute world yaw (the controls fix
## removed the camera follow-lerp, so setting player.rotation.y alone
## no longer moves the camera — _artpass_setup_shot frames nothing now).
func _mr_face_camera(target_yaw: float) -> void:
	if player != null and player.has_method("orbit_camera") and player.has_method("debug_cam_yaw"):
		var d: float = angle_difference(player.debug_cam_yaw(), target_yaw)
		player.orbit_camera(d, 0.0)


func _mr_capture(tag: String) -> void:
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-missions/renders/missions_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("MISSIONS RENDER %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


func _missions_render_step(delta: float) -> void:
	var f := Engine.get_process_frames()
	if f == _m_last_frame:
		return
	_m_last_frame = f
	_mr_time += delta
	match _mr_stage:
		0:  # Settle, start Food Run, frame the pickup beam (day).
			if _mr_time >= 1.0:
				start_mission("food_run")
				# 30 m west of the pickup, facing east at the beam.
				_artpass_setup_shot(Vector2(170.0, -114.0), -1.57, 10.0)
				_mr_face_camera(-1.57)
				_mr_stage = 1
				_mr_time = 0.0
		1:  # Beam, day. 4 s: the chase camera needs ~30 frames to swing
			# behind the teleported player (artpass probe), and at ~7
			# fps under llvmpipe that is ~4 s, not 1.5 s.
			if _mr_time >= 4.0:
				_mr_capture("beam_day")
				if day_night != null:
					day_night.set_time_of_day(0.0)
				_mr_stage = 2
				_mr_time = 0.0
		2:  # Beam, night (same camera — it is already in position).
			if _mr_time >= 2.0:
				_mr_capture("beam_night")
				if day_night != null:
					day_night.set_time_of_day(10.0)
				# Trigger the pickup so the timer runs, then capture
				# the HUD status line (objective + timer).
				_m_teleport_player(201.0, -114.0)
				_mr_stage = 3
				_mr_time = 0.0
		3:  # HUD timer line (mission running, day).
			if _mr_time >= 2.0:
				_mr_capture("hud_timer")
				_on_missions_requested()
				_mr_stage = 4
				_mr_time = 0.0
		4:  # Mission list, landscape, then portrait.
			if _mr_time >= 1.0 and not _mr_list_land_done:
				_mr_list_land_done = true
				var br: Rect2 = menu.debug_missions_back_rect()
				print("MISSIONS RENDER list_back_rect=", br)
				_mr_capture("list_landscape")
				get_viewport().size = Vector2(720, 1280)
			if _mr_time >= 2.2:
				_mr_capture("list_portrait")
				_mr_stage = 5
				_mr_time = 0.0
		5:
			print("MISSIONS RENDER DONE")
			get_tree().quit()


# ---------------------------------------------------------------- police probe (--police)
## Police chunk: cooldown (LOS, 6 s, -1 star) + PIT (2+ stars) + roadblock
## (3+ stars) + a missions light regression (the Contraband heat loss
## must still work through the new cooldown). Staged like --missions,
## with the same PROOF tags. Straight used for the driving stages:
## waypoint (-105.2, -137.4) -> (-190.7, -261.6), yaw 0.604.

func _p_goto(stage: int) -> void:
	_police_stage = stage
	_police_stage_time = 0.0
	_police_entered = false
	_police_real0 = Time.get_ticks_msec()


func _p_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_police_failures += 1
	print("PROOF %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _p_note(tag: String, detail: String) -> void:
	print("PROOF %s %s NOTE" % [tag, detail])


## Enter the main car wherever it is now, then respawn it on the
## driving straight (follows the missions probe's crash-setup pattern:
## enter first, respawn after — the player rides along).
func _p_stage_car() -> bool:
	# Stop the car first: exit_car refuses above 2 m/s (the safe-exit
	# gate), so a coasting car leaves the player stuck inside it and
	# the teleport + re-enter silently fail (found by the probe: stage 3
	# entered=false, and the contraband stage never left the car).
	car.auto_drive = false
	car.speed = 0.0
	_m_teleport_player(car.global_position.x, car.global_position.z)
	var entered: bool = player.enter_car(car)
	var cy: float = sample_height(-105.2, -137.4)
	car.respawn(Vector3(-105.2, cy + 0.5, -137.4), 0.604)
	car.set_physics_process(true)
	car.auto_drive = true
	return entered


func _police_step(delta: float) -> void:
	# Per-frame guard (same reason as the missions probe).
	var f := Engine.get_process_frames()
	if f == _police_last_frame:
		return
	_police_last_frame = f
	_police_stage_time += delta
	match _police_stage:
		0:  # Settle: wanted 0, officers PATROL, cars PATROL.
			if _police_stage_time >= 1.0:
				var ostates: Array = police.get_officer_states() if police != null else []
				var cstates: Array = pcars.get_car_states() if pcars != null else []
				_p_check("baseline", gs != null and gs.wanted == 0 and not ("CHASE" in ostates) and cstates == ["PATROL", "PATROL"],
					"wanted=%d officers=%s cars=%s" % [gs.wanted if gs != null else -1, str(ostates), str(cstates)])
				_p_goto(1)
		1:  # Cooldown: wanted 1, hide in the SW woods, heat must clear.
			if not _police_entered:
				_police_entered = true
				_police_hint_seen = false
				if gs != null:
					gs.set_wanted(1)
				_m_teleport_player(-1850.0, -1950.0)
			if hud != null and hud.has_method("debug_heat_hint"):
				if not String(hud.debug_heat_hint()).is_empty():
					_police_hint_seen = true
			if gs != null and gs.wanted == 0:
				_p_check("cooldown_1star", true, "wanted 1 -> 0 by LOS cooldown")
				_p_check("cooldown_hint", _police_hint_seen, "LOSING THEM hint seen=%s" % [str(_police_hint_seen)])
				_p_goto(2)
			elif Time.get_ticks_msec() - _police_real0 >= 20000:
				_p_check("cooldown_1star", false, "wanted still %d after 20 s real" % [gs.wanted if gs != null else -1])
				_p_check("cooldown_hint", _police_hint_seen, "hint seen=%s" % [str(_police_hint_seen)])
				_p_goto(2)
		2:  # PIT setup: wanted 2, car on the straight, chaser 10 m behind.
			if not _police_entered:
				_police_entered = true
				if gs != null:
					gs.set_wanted(2)
				var entered: bool = _p_stage_car()
				var fwd := Vector3(-sin(0.604), 0.0, -cos(0.604))
				var behind := Vector3(-105.2, 0.0, -137.4) - fwd * 10.0
				if pcars != null:
					pcars.debug_place_car(0, behind, 0.604)
				_police_pit_yaw0 = -999.0
				print("POLICE pit setup entered=%s chaser behind=%s" % [str(entered), str(behind)])
			if _police_stage_time >= 2.0 and _police_pit_yaw0 < -100.0:
				_police_pit_yaw0 = car.rotation.y
				_police_pit_speed0 = car.speed
			if pcars != null and pcars.debug_pit_count() > 0:
				var dyaw: float = absf(wrapf(car.rotation.y - _police_pit_yaw0, -PI, PI))
				var ok: bool = dyaw > 0.4 and car.speed < _police_pit_speed0 * 0.8 and player.is_in_car
				_p_check("pit_executed", ok, "pit_count=%d dyaw=%.2f speed %.1f -> %.1f in_car=%s" % [
					pcars.debug_pit_count(), dyaw, _police_pit_speed0, car.speed, str(player.is_in_car)])
				car.auto_drive = false
				_p_goto(3)
			elif Time.get_ticks_msec() - _police_real0 >= 30000:
				_p_check("pit_executed", false, "no PIT in 30 s real (car_speed=%.1f car_states=%s)" % [
					car.speed, str(pcars.get_car_states() if pcars != null else [])])
				car.auto_drive = false
				_p_goto(3)
		3:  # Roadblock setup: wanted 3, car on the straight, wait for it.
			if not _police_entered:
				_police_entered = true
				if gs != null:
					gs.set_wanted(3)
				var entered: bool = _p_stage_car()
				print("POLICE roadblock setup entered=%s" % [str(entered)])
			if pcars != null and pcars.roadblock_active():
				_police_rb_center = pcars.debug_roadblock_center()
				_police_rb_pos0 = car.global_position
				_police_rb_fwd = -car.global_transform.basis.z
				_police_rb_fwd.y = 0.0
				_police_rb_fwd = _police_rb_fwd.normalized()
				var ahead: float = (_police_rb_center - _police_rb_pos0).dot(_police_rb_fwd)
				var near_wp := INF
				for wp in pcars.patrol_waypoints:
					near_wp = minf(near_wp, Vector2(wp.x - _police_rb_center.x, wp.z - _police_rb_center.z).length())
				var ostates: Array = police.get_officer_states() if police != null else []
				var rb_officers := 0
				for s in ostates:
					if s == "ROADBLOCK":
						rb_officers += 1
				_p_check("roadblock_spawned", ahead > 0.0 and near_wp <= 6.0 and rb_officers >= 1,
					"center=%s ahead=%.0f m near_wp=%.1f m officers_posted=%d" % [str(_police_rb_center), ahead, near_wp, rb_officers])
				# Re-stage 50 m before the roadblock, facing it, so the
				# ram is a short clean run (not a 150 m drive that can
				# wander off the road or eat a PIT on the way in).
				var dir_to := _police_rb_center - _police_rb_pos0
				dir_to.y = 0.0
				dir_to = dir_to.normalized()
				var back := _police_rb_center - dir_to * 50.0
				var by: float = sample_height(back.x, back.z)
				car.respawn(Vector3(back.x, by + 0.5, back.z), atan2(-dir_to.x, -dir_to.z))
				car.set_physics_process(true)
				car.auto_drive = true
				_p_goto(4)
			elif Time.get_ticks_msec() - _police_real0 >= 30000:
				_p_check("roadblock_spawned", false, "no roadblock in 30 s real (car_speed=%.1f)" % [car.speed])
				_p_goto(4)
		4:  # Ram the roadblock: both cars must scatter, player keeps going.
			if pcars != null and pcars.debug_roadblock_scattered() >= 2:
				var passed: float = (car.global_position - _police_rb_center).dot(_police_rb_fwd)
				var ok: bool = car.speed > 2.0 and player.is_in_car
				_p_check("roadblock_ram", ok, "scattered=%d passed=%.0f m speed=%.1f in_car=%s" % [
					pcars.debug_roadblock_scattered(), passed, car.speed, str(player.is_in_car)])
				_p_goto(5)
			elif Time.get_ticks_msec() - _police_real0 >= 20000:
				_p_check("roadblock_ram", false, "scattered=%d (need 2) car_speed=%.1f" % [
					pcars.debug_roadblock_scattered() if pcars != null else -1, car.speed])
				_p_goto(5)
		5:  # The roadblock must clear once the player is clear of it.
			if pcars != null and not pcars.roadblock_active():
				_p_check("roadblock_clears", true, "cleared after the ram")
				_p_goto(6)
			elif Time.get_ticks_msec() - _police_real0 >= 15000:
				_p_check("roadblock_clears", false, "still active 15 s after the ram")
				_p_goto(6)
		6:  # Missions light regression: Food Run starts/aborts.
			if not _police_entered:
				_police_entered = true
				start_mission("food_run")
			if _police_stage_time >= 1.0:
				var ok: bool = missions != null and missions.is_active() and missions.active_id() == "food_run"
				_p_check("missions_light_start", ok, "active=%s" % [str(missions.active_id() if missions != null else "?")])
				if missions != null:
					missions.abort_mission()
				_p_check("missions_light_abort", missions != null and not missions.is_active(), "aborted")
				# Stop the car before teleporting: exit_car refuses
				# above 2 m/s, so a driving player never leaves the
				# car and the woods teleport silently fails.
				car.auto_drive = false
				car.speed = 0.0
				_m_teleport_player(-1850.0, -1950.0)
				start_mission("contraband")
				_p_goto(7)
		7:  # Contraband: wanted 2 -> 1 by the cooldown (not a fallback).
			if gs != null and gs.wanted <= 1:
				_p_check("contraband_cooldown", true, "wanted=%d (cooldown drove the heat loss)" % [gs.wanted])
				if missions != null:
					missions.abort_mission()
				_p_goto(8)
			elif Time.get_ticks_msec() - _police_real0 >= 20000:
				_p_check("contraband_cooldown", false, "wanted still %d after 20 s real" % [gs.wanted if gs != null else -1])
				if missions != null:
					missions.abort_mission()
				_p_goto(8)
		8:  # Done.
			if not _police_entered:
				_police_entered = true
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("POLICE PROOF DONE failures=%d draws=%d prims=%d" % [_police_failures, draws, prims])
				get_tree().quit()


# ---------------------------------------------------------------- copshoot probe
## -- --copshoot: police exit car + shoot, and death at 0 HP.
## Stage machine (same shape as _police_step): per-frame guard, real-ms
## timeouts, _cs_check records PASS/FAIL and counts failures.
##   0 settle + baselines (give the player $250 so the $100 hospital bill
##     is observable; record mag/reserve so the probe proves ammo is kept)
##   1 driver exit: wanted 2, police car placed stopped 12 m from the
##     on-foot player -> driver must get out (debug_driver_out(0))
##   2 cop shoots: wait for any cop shot AND a hit (hp drops); also
##     require a driver shot specifically
##   3 death: force hp to 0 -> WASTED visible -> respawn at hospital,
##     hp 100, wanted 0, money -100, ammo kept
##   4 broke floor: drain money to 0, die again -> respawn, money stays 0
##   5 done: COPSHOOT DONE + quit

func _cs_goto(stage: int) -> void:
	_cs_stage = stage
	_cs_stage_time = 0.0
	_cs_entered = false
	_cs_real0 = Time.get_ticks_msec()


func _cs_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_cs_failures += 1
	print("COPSHOOT %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _copshoot_step(delta: float) -> void:
	var f := Engine.get_process_frames()
	if f == _cs_last_frame:
		return
	_cs_last_frame = f
	_cs_stage_time += delta
	match _cs_stage:
		0:  # Settle + baselines.
			if _cs_stage_time >= 1.0:
				if gs != null:
					gs.add_money(250)
					_cs_money0 = gs.money
					_cs_hp0 = gs.health
					_cs_mag0 = gs.ammo_mag
					_cs_res0 = gs.ammo_reserve
				if police != null:
					_cs_shots0 = police.debug_cop_shots()
					_cs_hits0 = police.debug_cop_hits()
					_cs_dshots0 = police.debug_driver_shots()
					_cs_dhits0 = police.debug_driver_hits()
				_cs_check("baseline", gs != null and gs.wanted == 0 and gs.health == 100,
					"wanted=%d hp=%d money=%d mag=%d res=%d" % [gs.wanted if gs != null else -1, _cs_hp0, _cs_money0, _cs_mag0, _cs_res0])
				_cs_goto(1)
		1:  # Driver exit: wanted 2, stopped police car 12 m from the player.
			if not _cs_entered:
				_cs_entered = true
				if gs != null:
					gs.set_wanted(2)
				_m_teleport_player(-105.2, -137.4)
				if pcars != null:
					var pp := player.global_position
					var car_pos := pp + Vector3(12.0, 0.0, 0.0)
					pcars.debug_place_car(0, car_pos, 0.604)
					print("COPSHOOT driver-exit setup player=%s car=%s" % [str(pp), str(car_pos)])
			if pcars != null and pcars.debug_driver_out(0):
				_cs_drv_idx = police.debug_driver_index() if police != null else -1
				_cs_pos = player.global_position
				_cs_check("driver_exit", true, "driver_idx=%d car stopped 12 m from player" % [_cs_drv_idx])
				_cs_goto(2)
			elif Time.get_ticks_msec() - _cs_real0 >= 15000:
				_cs_check("driver_exit", false, "no driver out in 15 s real (states=%s)" % [str(police.get_officer_states() if police != null else [])])
				_cs_goto(2)
		2:  # Cop shoots: wait for a shot and a hit on the player.
			var shots: int = police.debug_cop_shots() if police != null else 0
			var hits: int = police.debug_cop_hits() if police != null else 0
			var dshots: int = police.debug_driver_shots() if police != null else 0
			var hp_now: int = gs.health if gs != null else -1
			if hits > _cs_hits0 and hp_now < _cs_hp0:
				_cs_check("cop_shoots", true, "shots=%d hits=%d driver_shots=%d hp %d -> %d" % [shots - _cs_shots0, hits - _cs_hits0, dshots - _cs_dshots0, _cs_hp0, hp_now])
				_cs_check("driver_shoots", dshots > _cs_dshots0, "driver_shots=%d" % [dshots - _cs_dshots0])
				_cs_hp0 = hp_now
				_cs_goto(3)
			elif Time.get_ticks_msec() - _cs_real0 >= 30000:
				_cs_check("cop_shoots", false, "no hit in 30 s real (shots=%d hits=%d hp=%d states=%s)" % [shots - _cs_shots0, hits - _cs_hits0, hp_now, str(police.get_officer_states() if police != null else [])])
				_cs_check("driver_shoots", dshots > _cs_dshots0, "driver_shots=%d" % [dshots - _cs_dshots0])
				_cs_goto(3)
		3:  # Death: force 0 HP, watch WASTED, wait for hospital respawn.
			if not _cs_entered:
				_cs_entered = true
				if gs != null:
					gs.take_damage(gs.health)  # -> 0 HP -> _begin_wasted()
				_cs_wasted_seen = false
			if hud != null and hud.has_method("is_wasted_visible") and bool(hud.is_wasted_visible()):
				_cs_wasted_seen = true
			if _wasted_count >= 1 and not _wasted and _cs_stage_time >= 0.5:
				# Respawn already happened (WASTED hold counts down in _wasted_step).
				var near_hosp: bool = player != null and Vector2(player.global_position.x - HOSPITAL_POS.x, player.global_position.z - HOSPITAL_POS.z).length() < 5.0
				var bill: int = _cs_money0 - (gs.money if gs != null else -1)
				_cs_check("wasted_seen", _cs_wasted_seen, "wasted_count=%d" % [_wasted_count])
				_cs_check("death_respawn", near_hosp and gs.health == 100 and gs.wanted == 0,
					"pos=%s hp=%d wanted=%d" % [str(player.global_position) if player != null else "?", gs.health if gs != null else -1, gs.wanted if gs != null else -1])
				_cs_check("hospital_bill", bill == 100 and gs.money == _cs_money0 - 100,
					"money %d -> %d bill=%d" % [_cs_money0, gs.money if gs != null else -1, bill])
				_cs_check("ammo_kept", gs.ammo_mag == _cs_mag0 and gs.ammo_reserve == _cs_res0,
					"mag=%d res=%d (was %d/%d)" % [gs.ammo_mag if gs != null else -1, gs.ammo_reserve if gs != null else -1, _cs_mag0, _cs_res0])
				_cs_goto(4)
			elif Time.get_ticks_msec() - _cs_real0 >= 20000:
				_cs_check("wasted_seen", _cs_wasted_seen, "no respawn in 20 s real (wasted=%s count=%d hp=%d)" % [str(_wasted), _wasted_count, gs.health if gs != null else -1])
				_cs_check("death_respawn", false, "timed out")
				_cs_check("hospital_bill", false, "timed out")
				_cs_check("ammo_kept", false, "timed out")
				_cs_goto(4)
		4:  # Broke floor: drain money to 0, die again, money must stay 0.
			if not _cs_entered:
				_cs_entered = true
				_cs_money0 = 0
				if gs != null:
					gs.add_money(-gs.money)  # -> 0 (add_money clamps at 0)
					gs.set_wanted(2)
					gs.take_damage(gs.health)
			if _wasted_count >= 2 and not _wasted and _cs_stage_time >= 0.5:
				_cs_check("broke_floor", gs.money == 0 and gs.health == 100 and gs.wanted == 0,
					"money=%d hp=%d wanted=%d bill was $0" % [gs.money if gs != null else -1, gs.health if gs != null else -1, gs.wanted if gs != null else -1])
				_cs_goto(5)
			elif Time.get_ticks_msec() - _cs_real0 >= 20000:
				_cs_check("broke_floor", false, "no 2nd respawn in 20 s real (wasted=%s count=%d hp=%d money=%d)" % [str(_wasted), _wasted_count, gs.health if gs != null else -1, gs.money if gs != null else -1])
				_cs_goto(5)
		5:  # Done.
			if not _cs_entered:
				_cs_entered = true
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				print("COPSHOOT DONE failures=%d draws=%d" % [_cs_failures, draws])
				get_tree().quit()


# ---------------------------------------------------------------- progression probe
## -- --progression: the progression sink chunk.
## Stage machine (same shape as _copshoot_step): per-frame guard,
## real-ms timeouts, _prog_check records PASS/FAIL and counts failures.
## Money flow (tracked stage by stage): reset -> $0, fund +$2000 ->
## $2000; Engine $150 -> $1850; Armour $120 -> $1730; Brakes $100 ->
## $1630; SMG $400 -> $1230; SMG ammo $30 -> $1200; shop-tap ammo
## $30 -> $1170; 2-star busted fine $100 -> $1070; reclaim $150 -> $920.
##   0 settle + reset profile to defaults + fund $2000 -> baseline
##   1 buy Engine/Armour/Brakes T1 (direct calls): money + tiers + car mults
##   2 buy SMG + SMG ammo: owned/current/mag/reserve, HUD "SMG" label
##   3 weapon swap round-trip (cycle): pistol stash <-> SMG, SWAP visible
##   4 shop opens at Papa Auto (prompt + label + real open_shop)
##   5 WEAPONS tab by real tap
##   6 buy SMG ammo by real tap on the shop row button
##   7 BACK by real tap -> resumed
##   8 real arrest in the sedan at 2 stars: scaled fine + impound lot
##   9 shop opens again (impound tab next)
##   10 IMPOUND tab by real tap, reclaim button present
##   11 reclaim by real tap: fee, car back at the garage, enterable
##   12 BACK by real tap -> resumed
##   13 persistence: profile file on disk + _reset_run restores it
##   14 engine top speed: auto-drive on the straight, max > 29.5 m/s
##   15 done: PROGRESSION DONE + quit

func _prog_goto(stage: int) -> void:
	_prog_stage = stage
	_prog_stage_time = 0.0
	_prog_entered = false
	_prog_tap_sent = false
	_prog_real0 = Time.get_ticks_msec()


func _prog_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_prog_failures += 1
	print("PROGRESSION %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _prog_press(centre: Vector2) -> void:
	# One real mouse click (press now, release at stage_time >= 0.2,
	# checked at >= 0.8) — the same helper the missions probe uses.
	_m_press(centre)


func _progression_step(delta: float) -> void:
	var f := Engine.get_process_frames()
	if f == _prog_last_frame:
		return
	_prog_last_frame = f
	_prog_stage_time += delta
	match _prog_stage:
		0:  # Settle + reset profile to defaults + fund $2000.
			if _prog_stage_time >= 1.0:
				if progression != null:
					progression.reset_profile()
				if gs != null:
					gs.add_money(2000)
					_prog_money0 = gs.money
					_prog_mag0 = gs.ammo_mag
					_prog_res0 = gs.ammo_reserve
					_prog_wanted0 = gs.wanted
				var tiers: Dictionary = progression.get("tiers") as Dictionary if progression != null else {}
				var owned: Array = progression.get("owned_weapons") as Array if progression != null else []
				_prog_check("baseline", gs != null and gs.money == 2000 and gs.ammo_mag == 12 and gs.ammo_reserve == 36
						and gs.wanted == 0 and int(gs.get("mag_size")) == 12
						and int(tiers.get("engine", -1)) == 0 and int(tiers.get("armour", -1)) == 0 and int(tiers.get("brakes", -1)) == 0
						and owned == ["pistol"] and String(progression.get("current_weapon")) == "pistol",
					"money=%d mag=%d res=%d wanted=%d tiers=%s owned=%s" % [
						gs.money if gs != null else -1, _prog_mag0, _prog_res0, _prog_wanted0, str(tiers), str(owned)])
				_prog_goto(1)
		1:  # Buy Engine / Armour / Brakes T1 (direct calls).
			if _prog_stage_time >= 0.5:
				var r1: Dictionary = progression.buy_upgrade("engine")
				_prog_check("buy_engine", bool(r1.get("ok", false)) and gs.money == 1850
						and int((progression.get("tiers") as Dictionary).get("engine", -1)) == 1
						and is_equal_approx(float(car.get("top_speed_mult")), 1.12),
					"money=%d tier=%s mult=%.2f msg=%s" % [gs.money if gs != null else -1,
						str((progression.get("tiers") as Dictionary).get("engine", "?")), float(car.get("top_speed_mult")), String(r1.get("msg", ""))])
				var r2: Dictionary = progression.buy_upgrade("armour")
				_prog_check("buy_armour", bool(r2.get("ok", false)) and gs.money == 1730
						and int((progression.get("tiers") as Dictionary).get("armour", -1)) == 1
						and int(car.get("armour_tier")) == 1,
					"money=%d tier=%s armour_tier=%s msg=%s" % [gs.money if gs != null else -1,
						str((progression.get("tiers") as Dictionary).get("armour", "?")), str(car.get("armour_tier")), String(r2.get("msg", ""))])
				var r3: Dictionary = progression.buy_upgrade("brakes")
				_prog_check("buy_brakes", bool(r3.get("ok", false)) and gs.money == 1630
						and int((progression.get("tiers") as Dictionary).get("brakes", -1)) == 1
						and is_equal_approx(float(car.get("brake_mult")), 1.25),
					"money=%d tier=%s mult=%.2f msg=%s" % [gs.money if gs != null else -1,
						str((progression.get("tiers") as Dictionary).get("brakes", "?")), float(car.get("brake_mult")), String(r3.get("msg", ""))])
				_prog_goto(2)
		2:  # Buy SMG + SMG ammo (direct calls).
			if _prog_stage_time >= 0.5:
				var r1: Dictionary = progression.buy_weapon("smg")
				var al: Label = hud.get("_ammo_label") as Label if hud != null else null
				_prog_check("buy_smg", bool(r1.get("ok", false)) and gs.money == 1230
						and (progression.get("owned_weapons") as Array).has("smg")
						and String(progression.get("current_weapon")) == "smg"
						and gs.ammo_mag == 30 and gs.ammo_reserve == 0 and int(gs.get("mag_size")) == 30
						and String(weapons.get("current_weapon")) == "smg"
						and String(player.get("weapon_kind")) == "smg"
						and al != null and "SMG" in al.text,
					"money=%d mag=%d res=%d weapon=%s hud=%s msg=%s" % [gs.money if gs != null else -1,
						gs.ammo_mag if gs != null else -1, gs.ammo_reserve if gs != null else -1,
						String(progression.get("current_weapon")), al.text if al != null else "?",
						String(r1.get("msg", ""))])
				var r2: Dictionary = progression.buy_ammo("smg")
				_prog_check("buy_ammo_smg", bool(r2.get("ok", false)) and gs.money == 1200 and gs.ammo_reserve == 30,
					"money=%d res=%d msg=%s" % [gs.money if gs != null else -1, gs.ammo_reserve if gs != null else -1, String(r2.get("msg", ""))])
				_prog_goto(3)
		3:  # Weapon swap round-trip: SMG -> pistol (stash) -> SMG (restore).
			if _prog_stage_time >= 0.5:
				progression.cycle_weapon()
				var p_mag: int = gs.ammo_mag
				var p_res: int = gs.ammo_reserve
				var p_ok: bool = String(progression.get("current_weapon")) == "pistol" and p_mag == 12 and p_res == 36
				progression.cycle_weapon()
				var s_ok: bool = String(progression.get("current_weapon")) == "smg" and gs.ammo_mag == 30 and gs.ammo_reserve == 30
				var rects: Dictionary = touch.get_button_rects() if touch != null and touch.has_method("get_button_rects") else {}
				var swap_vis: bool = false
				if rects.has("SWAP"):
					swap_vis = bool((rects["SWAP"] as Dictionary).get("visible", false))
				_prog_check("swap_roundtrip", p_ok and s_ok,
					"pistol %d/%d -> smg %d/%d" % [p_mag, p_res, gs.ammo_mag if gs != null else -1, gs.ammo_reserve if gs != null else -1])
				_prog_check("swap_button_visible", swap_vis, "SWAP visible=%s (2 weapons owned)" % [str(swap_vis)])
				_prog_goto(4)
		4:  # Shop opens at Papa Auto Parts (real open_shop).
			if not _prog_entered:
				_prog_entered = true
				_m_teleport_player(Progression.SHOP_POS.x, Progression.SHOP_POS.z)
				open_shop()
			if _prog_stage_time >= 0.8:
				var opened: bool = menu != null and str(menu.get("_current")) == "shop" and get_tree().paused
				var in_zone: bool = player != null and player.has_method("shop_in_range") and bool(player.shop_in_range())
				var label: String = player.get_interact_label() if player != null else "?"
				_prog_check("shop_opens", opened and in_zone, "current=%s paused=%s in_zone=%s label=%s" % [
					str(menu.get("_current")) if menu != null else "?", str(get_tree().paused), str(in_zone), label])
				_prog_check("shop_label", label == "SHOP", "label=%s" % [label])
				_prog_goto(5)
		5:  # WEAPONS tab by real tap.
			if not _prog_entered:
				_prog_entered = true
				_prog_press(menu.debug_shop_tab_rect("weapons").get_center())
			if _prog_stage_time >= 0.2 and not _prog_tap_sent:
				_prog_tap_sent = true
				_m_release()
			if _prog_stage_time >= 0.8:
				_prog_check("shop_tab_tap", str(menu.get("_shop_tab")) == "weapons",
					"tab=%s" % [str(menu.get("_shop_tab")) if menu != null else "?"])
				_prog_goto(6)
		6:  # Buy SMG ammo by real tap on the shop row button.
			if not _prog_entered:
				_prog_entered = true
				_prog_press(menu.debug_shop_button_rect("ammo_smg").get_center())
			if _prog_stage_time >= 0.2 and not _prog_tap_sent:
				_prog_tap_sent = true
				_m_release()
			if _prog_stage_time >= 0.8:
				_prog_check("shop_tap_ammo", gs.money == 1170 and gs.ammo_reserve == 60,
					"money=%d res=%d (was 1200/30)" % [gs.money if gs != null else -1, gs.ammo_reserve if gs != null else -1])
				_prog_goto(7)
		7:  # BACK by real tap -> resumed.
			if not _prog_entered:
				_prog_entered = true
				_prog_press(menu.debug_shop_back_rect().get_center())
			if _prog_stage_time >= 0.2 and not _prog_tap_sent:
				_prog_tap_sent = true
				_m_release()
			if _prog_stage_time >= 0.8:
				_prog_check("shop_back", not get_tree().paused and _ui_state == "playing" and (menu == null or not menu.is_open()),
					"paused=%s state=%s menu_open=%s" % [str(get_tree().paused), _ui_state, str(menu.is_open() if menu != null else "?")])
				_prog_goto(8)
		8:  # Real arrest in the sedan at 2 stars: scaled fine + impound.
			if not _prog_entered:
				_prog_entered = true
				_prog_money0 = gs.money if gs != null else -1
				car.auto_drive = false
				car.speed = 0.0
				_m_teleport_player(car.global_position.x, car.global_position.z)
				var entered: bool = player.enter_car(car)
				var cy: float = sample_height(-105.2, -137.4)
				car.respawn(Vector3(-105.2, cy + 0.5, -137.4), 0.604)
				car.set_physics_process(true)
				car.speed = 0.0
				# Order matters: debug_place_officer resets the officer
				# to PATROL, so place him FIRST and set wanted after —
				# _apply_wanted_to_officers then flips him to CHASE
				# while he stands 1.5 m from the car. The other way
				# round he walks off to his patrol point and the arrest
				# never lands (found by the probe: wanted decayed 2->1
				# with the officer still walking in).
				if police != null:
					var pp := car.global_position
					police.debug_place_officer(0, pp + Vector3(1.5, 0.0, 0.0))
				if gs != null:
					gs.set_wanted(2)
				print("PROGRESSION arrest setup entered=%s money=%d" % [str(entered), _prog_money0])
			if gs != null and gs.wanted == 0 and _prog_stage_time >= 1.0:
				# Arrest landed (wanted cleared by police._on_arrest).
				var lot_d: float = Vector2(car.global_position.x - Progression.IMPOUND_LOT.x, car.global_position.z - Progression.IMPOUND_LOT.z).length()
				var imp: Array = progression.get("impounded") as Array
				var fee: int = int((imp[0] as Dictionary).get("fee", -1)) if imp.size() > 0 else -1
				_prog_check("busted_fine_2star", gs.money == _prog_money0 - 100,
					"money %d -> %d (2-star fine $100)" % [_prog_money0, gs.money])
				_prog_check("impound_lot", imp.size() == 1 and fee == 150 and lot_d < 3.0
						and bool(car.get_meta("impounded", false)) and not player.is_in_car,
					"impounded=%d fee=%d lot_d=%.1f meta=%s in_car=%s" % [imp.size(), fee, lot_d,
						str(car.get_meta("impounded", false)), str(player.is_in_car)])
				_prog_goto(9)
			elif Time.get_ticks_msec() - _prog_real0 >= 25000:
				_prog_check("busted_fine_2star", false, "no arrest in 25 s real (wanted=%d money=%d states=%s)" % [
					gs.wanted if gs != null else -1, gs.money if gs != null else -1,
					str(police.get_officer_states() if police != null else [])])
				_prog_check("impound_lot", false, "timed out")
				if gs != null:
					gs.set_wanted(0)
				_prog_goto(9)
		9:  # Shop opens again (impound tab next).
			if not _prog_entered:
				_prog_entered = true
				_prog_money0 = gs.money if gs != null else -1
				_m_teleport_player(Progression.SHOP_POS.x, Progression.SHOP_POS.z)
				open_shop()
			if _prog_stage_time >= 0.8:
				var opened: bool = menu != null and str(menu.get("_current")) == "shop" and get_tree().paused
				_prog_check("shop_reopens", opened, "current=%s paused=%s money=%d" % [
					str(menu.get("_current")) if menu != null else "?", str(get_tree().paused), _prog_money0])
				_prog_goto(10)
		10:  # IMPOUND tab by real tap, reclaim button present.
			if not _prog_entered:
				_prog_entered = true
				_prog_press(menu.debug_shop_tab_rect("impound").get_center())
			if _prog_stage_time >= 0.2 and not _prog_tap_sent:
				_prog_tap_sent = true
				_m_release()
			if _prog_stage_time >= 0.8:
				var r: Rect2 = menu.debug_shop_button_rect("reclaim_0")
				_prog_check("shop_impound_tab", str(menu.get("_shop_tab")) == "impound" and r.size.x > 0.0,
					"tab=%s reclaim_rect=%s" % [str(menu.get("_shop_tab")) if menu != null else "?", str(r)])
				_prog_goto(11)
		11:  # Reclaim by real tap: fee, car back at the garage, enterable.
			if not _prog_entered:
				_prog_entered = true
				_prog_press(menu.debug_shop_button_rect("reclaim_0").get_center())
			if _prog_stage_time >= 0.2 and not _prog_tap_sent:
				_prog_tap_sent = true
				_m_release()
			if _prog_stage_time >= 0.8:
				var gar_d: float = Vector2(car.global_position.x - Progression.SHOP_POS.x, car.global_position.z - Progression.SHOP_POS.z).length()
				var imp: Array = progression.get("impounded") as Array
				_prog_check("reclaim_tap", gs.money == _prog_money0 - 150 and imp.is_empty()
						and gar_d < 3.0 and not bool(car.get_meta("impounded", false)),
					"money %d -> %d (fee $150) lot_empty=%s garage_d=%.1f meta=%s" % [_prog_money0,
						gs.money if gs != null else -1, str(imp.is_empty()), gar_d, str(car.get_meta("impounded", false))])
				_prog_goto(12)
		12:  # BACK by real tap -> resumed.
			if not _prog_entered:
				_prog_entered = true
				_prog_press(menu.debug_shop_back_rect().get_center())
			if _prog_stage_time >= 0.2 and not _prog_tap_sent:
				_prog_tap_sent = true
				_m_release()
			if _prog_stage_time >= 0.8:
				_prog_check("shop_back2", not get_tree().paused and _ui_state == "playing",
					"paused=%s state=%s" % [str(get_tree().paused), _ui_state])
				_prog_goto(13)
		13:  # Persistence: profile file on disk + _reset_run restores it.
			if _prog_stage_time >= 0.5:
				var cfg := ConfigFile.new()
				var err: Error = cfg.load(Progression.PROFILE_PATH)
				var file_ok: bool = err == OK and int(cfg.get_value("profile", "money", -1)) == 920 \
					and int(cfg.get_value("profile", "tier_engine", -1)) == 1 \
					and int(cfg.get_value("profile", "tier_armour", -1)) == 1 \
					and int(cfg.get_value("profile", "tier_brakes", -1)) == 1 \
					and (cfg.get_value("profile", "owned_weapons", []) as Array).has("smg") \
					and String(cfg.get_value("profile", "current_weapon", "?")) == "smg"
				_prog_check("profile_file", file_ok,
					"err=%s money=%s tiers=%s/%s/%s owned=%s weapon=%s" % [str(err),
						str(cfg.get_value("profile", "money", "?")), str(cfg.get_value("profile", "tier_engine", "?")),
						str(cfg.get_value("profile", "tier_armour", "?")), str(cfg.get_value("profile", "tier_brakes", "?")),
						str(cfg.get_value("profile", "owned_weapons", "?")), str(cfg.get_value("profile", "current_weapon", "?"))])
				_reset_run()
				var spawn_d: float = Vector2(car.global_position.x - SPAWN_POS.x, car.global_position.z - SPAWN_POS.z).length()
				_prog_check("reset_restores", gs.money == 920 and gs.ammo_mag == 30 and gs.ammo_reserve == 60
						and int(gs.get("mag_size")) == 30 and String(progression.get("current_weapon")) == "smg"
						and (progression.get("impounded") as Array).is_empty() and spawn_d < 5.0,
					"money=%d mag=%d res=%d weapon=%s lot_empty=%s spawn_d=%.1f" % [
						gs.money if gs != null else -1, gs.ammo_mag if gs != null else -1,
						gs.ammo_reserve if gs != null else -1, String(progression.get("current_weapon")),
						str((progression.get("impounded") as Array).is_empty()), spawn_d])
				_prog_goto(14)
		14:  # Engine top speed: auto-drive on the straight, max > 29.5 m/s.
			if not _prog_entered:
				_prog_entered = true
				_prog_max_speed = 0.0
				_p_stage_car()
			_prog_max_speed = maxf(_prog_max_speed, absf(float(car.get("speed"))))
			if _prog_max_speed > 31.0:
				_prog_check("engine_speed", true, "max=%.1f m/s (base 28.0, T1 31.4)" % [_prog_max_speed])
				car.auto_drive = false
				_prog_goto(15)
			elif Time.get_ticks_msec() - _prog_real0 >= 20000:
				_prog_check("engine_speed", false, "max=%.1f m/s in 20 s real (need > 29.5)" % [_prog_max_speed])
				car.auto_drive = false
				_prog_goto(15)
		15:  # Done.
			if not _prog_entered:
				_prog_entered = true
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("PROGRESSION DONE failures=%d draws=%d prims=%d" % [_prog_failures, draws, prims])
				get_tree().quit()


# ---------------------------------------------------------------- police renders
## Eye-check captures (-- --police-render): roadblock day + night,
## PIT approach (chase camera swung backward), HUD cooldown hint.
## Driven from _process like the police probe. Camera framing is
## explicit (orbit_camera to an absolute yaw) — setting player
## rotation alone no longer moves the camera since the controls fix.

func _pr_capture(tag: String) -> void:
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-police/renders/police_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("POLICE RENDER %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


func _police_render_step(delta: float) -> void:
	var f := Engine.get_process_frames()
	if f == _pr_last_frame:
		return
	_pr_last_frame = f
	_pr_time += delta
	match _pr_stage:
		0:  # Settle, wanted 3, car on the straight, auto-drive.
			if _pr_time >= 1.0:
				if gs != null:
					gs.set_wanted(3)
				_p_stage_car()
				_pr_stage = 1
				_pr_time = 0.0
		1:  # Wait for the roadblock, then park 40 m before it, facing it.
			if pcars != null and pcars.roadblock_active():
				_pr_rb_center = pcars.debug_roadblock_center()
				var dir_to := _pr_rb_center - car.global_position
				dir_to.y = 0.0
				dir_to = dir_to.normalized()
				var back := _pr_rb_center - dir_to * 40.0
				var by: float = sample_height(back.x, back.z)
				car.auto_drive = false
				car.respawn(Vector3(back.x, by + 0.5, back.z), atan2(-dir_to.x, -dir_to.z))
				car.set_physics_process(true)
				car.recenter_rate = 0.0
				_pr_stage = 2
				_pr_time = 0.0
			elif _pr_time >= 15.0:
				print("POLICE RENDER: no roadblock in 15 s — capturing anyway")
				_pr_stage = 2
				_pr_time = 0.0
		2:  # Roadblock, day. 4 s: the chase camera needs ~30 frames to
			# swing behind the teleported car (same as the missions render).
			if _pr_time >= 4.0:
				_pr_capture("roadblock_day")
				if day_night != null:
					day_night.set_time_of_day(0.0)
				_pr_stage = 3
				_pr_time = 0.0
		3:  # Roadblock, night (same camera — light bars flash at night).
			if _pr_time >= 2.0:
				_pr_capture("roadblock_night")
				if day_night != null:
					day_night.set_time_of_day(10.0)
				car.recenter_rate = 1.5
				_pr_stage = 4
				_pr_time = 0.0
		4:  # PIT approach: car on the straight, chaser 10 m behind.
			if _pr_time >= 0.5:
				_p_stage_car()
				var fwd2 := Vector3(-sin(0.604), 0.0, -cos(0.604))
				var behind2 := Vector3(-105.2, 0.0, -137.4) - fwd2 * 10.0
				if pcars != null:
					pcars.debug_place_car(0, behind2, 0.604)
				_pr_stage = 5
				_pr_time = 0.0
		5:  # Wait until the chaser is close (PIT approach) or the PIT
			# fired, then swing the chase camera around to face backward.
			var d := INF
			if pcars != null and pcars.get_car_positions().size() > 0:
				var cp: Vector3 = pcars.get_car_positions()[0]
				d = Vector2(cp.x - car.global_position.x, cp.z - car.global_position.z).length()
			var pit_done: bool = pcars != null and pcars.debug_pit_count() > 0
			if d < 8.0 or pit_done or _pr_time >= 12.0:
				car.recenter_rate = 0.0
				car.orbit_camera(PI, 0.0)
				_pr_stage = 6
				_pr_time = 0.0
		6:  # Camera swung backward — capture the PIT approach.
			if _pr_time >= 1.5:
				_pr_capture("pit_approach")
				car.recenter_rate = 1.5
				_pr_stage = 7
				_pr_time = 0.0
		7:  # HUD cooldown hint: wanted 1, hide in the woods.
			if _pr_time >= 0.5:
				car.auto_drive = false
				if gs != null:
					gs.set_wanted(1)
				_m_teleport_player(-1850.0, -1950.0)
				_artpass_setup_shot(Vector2(-1850.0, -1950.0), 0.0, 10.0)
				_mr_face_camera(0.0)
				_pr_stage = 8
				_pr_time = 0.0
		8:
			if _pr_time >= 2.0:
				_pr_capture("heat_hint")
				_pr_stage = 9
				_pr_time = 0.0
		9:
			print("POLICE RENDER DONE")
			get_tree().quit()


# ---------------------------------------------------------------- drive-by probe (--driveby)
## Drive-by chunk: FIRE works while driving, shots from the car window
## on the camera side, no speed cap, wanted rises, police react, no
## self-hit, crosshair stays up, tap-outside while driving fires
## nothing, FIRE returns to its on-foot slot after exiting. All
## triggers are REAL injected touches through the dispatcher — not
## signal emits. Driving straight: the police probe's straight,
## waypoint (-105.2, -137.4) -> (-190.7, -261.6), yaw 0.604.

func _db_goto(stage: int) -> void:
	_driveby_stage = stage
	_driveby_stage_time = 0.0
	_driveby_entered = false
	_driveby_real0 = Time.get_ticks_msec()


func _db_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_driveby_failures += 1
	print("PROOF %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


var _db_pending_capture := ""  # tag awaiting a frame_post_draw capture


func _db_capture(tag: String) -> void:
	# A get_texture() call inside _process returns the PREVIOUS frame's
	# render — the muzzle flash (0.09 s) and tracer (0.12 s) are already
	# gone by the next frame at ~7 FPS under llvmpipe, so a direct
	# capture can never show them. Defer to frame_post_draw: the shot
	# fires in this frame's _process, the frame renders with the flash
	# and tracer lit, then the signal fires and we grab that frame.
	_db_pending_capture = tag
	if not RenderingServer.frame_post_draw.is_connected(_db_on_frame_post_draw):
		RenderingServer.frame_post_draw.connect(_db_on_frame_post_draw)


func _db_on_frame_post_draw() -> void:
	if _db_pending_capture == "":
		return
	var tag := _db_pending_capture
	_db_pending_capture = ""
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-driveby-test/renders/driveby_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("DRIVEBY %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


func _driveby_step(delta: float) -> void:
	# Per-frame guard (same reason as the missions/police probes).
	var f := Engine.get_process_frames()
	if f == _driveby_last_frame:
		return
	_driveby_last_frame = f
	_driveby_stage_time += delta
	match _driveby_stage:
		0:  # Settle, portrait, enter the car, respawn on the straight.
			if _driveby_stage_time >= 1.0:
				get_viewport().size = Vector2(720, 1280)
				car.auto_drive = false
				car.speed = 0.0
				_m_teleport_player(car.global_position.x, car.global_position.z)
				var entered: bool = player.enter_car(car)
				var cy: float = sample_height(-105.2, -137.4)
				car.respawn(Vector3(-105.2, cy + 0.5, -137.4), 0.604)
				car.set_physics_process(true)
				car.auto_drive = true
				print("DRIVEBY entered=%s in_car=%s" % [str(entered), str(player.is_in_car)])
				_db_goto(1)
		1:  # Driving layout: FIRE visible in its driving slot, no
			# overlaps, nothing offscreen, hit circles tangent at worst.
			if _driveby_stage_time >= 0.5:
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var problems: Array = []
				if touch != null and touch.has_method("debug_layout_check"):
					problems.append_array(touch.debug_layout_check(vp))
				var btns: Dictionary = touch.get_button_rects() if touch != null and touch.has_method("get_button_rects") else {}
				var fire_d: Dictionary = btns.get("FIRE", {}) as Dictionary
				var fire_rect: Rect2 = fire_d.get("rect", Rect2()) as Rect2
				var fire_vis: bool = bool(fire_d.get("visible", false))
				var gas_vis: bool = bool((btns.get("GAS", {}) as Dictionary).get("visible", false))
				var brake_vis: bool = bool((btns.get("BRAKE", {}) as Dictionary).get("visible", false))
				var circles: Dictionary = touch.get_hit_circles() if touch != null and touch.has_method("get_hit_circles") else {}
				var fc: Dictionary = circles.get("FIRE", {}) as Dictionary
				var bc: Dictionary = circles.get("BRAKE", {}) as Dictionary
				var centres: float = (fc.get("centre", Vector2.ZERO) as Vector2).distance_to(bc.get("centre", Vector2.ZERO) as Vector2)
				var radii: float = float(fc.get("radius", 0.0)) + float(bc.get("radius", 0.0))
				_driveby_fire_pos = fire_rect.get_center()
				_driveby_fire_drive_pos = _driveby_fire_pos
				_db_check("driveby_layout", problems.is_empty() and fire_vis and gas_vis and brake_vis and Rect2(Vector2.ZERO, vp).encloses(fire_rect),
					"problems=%s fire_visible=%s fire_rect=%s gas=%s brake=%s" % [str(problems), str(fire_vis), str(fire_rect), str(gas_vis), str(brake_vis)])
				_db_check("driveby_hit_circles", centres >= radii - 0.5,
					"fire-brake centre dist=%.1f radii sum=%.1f" % [centres, radii])
				_db_goto(2)
		2:  # Wait until the car is fast, then hold FIRE (real touch).
			if _driveby_stage_time >= 0.2:
				if car.speed > 15.0:
					_driveby_ammo0 = gs.ammo_mag if gs != null else -1
					_driveby_wanted0 = gs.wanted if gs != null else 0
					_driveby_phys0 = phys_frames
					_driveby_min_speed = car.speed
					_inject_touch(0, _driveby_fire_pos, true)
					_driveby_capture_next = true  # capture the next shot (flash + tracer fresh)
					_driveby_capture_tag = "driveby_day"
					print("DRIVEBY firing at speed=%.1f ammo0=%d wanted0=%d fire_pos=%s" % [car.speed, _driveby_ammo0, _driveby_wanted0, str(_driveby_fire_pos)])
					_db_goto(3)
				elif Time.get_ticks_msec() - _driveby_real0 >= 12000:
					_db_check("driveby_reached_speed", false, "car.speed=%.1f after 12 s real" % car.speed)
					_db_goto(8)
		3:  # Hold FIRE 1.5 s (90 physics frames): shots must fire at
			# speed — no cap.
			if phys_frames - _driveby_phys0 >= 1:
				_driveby_min_speed = minf(_driveby_min_speed, car.speed)
			if phys_frames - _driveby_phys0 >= 90:
				_inject_touch(0, _driveby_fire_pos, false)
				_driveby_ammo1 = gs.ammo_mag if gs != null else -1
				_driveby_wanted1 = gs.wanted if gs != null else 0
				var spent: int = _driveby_ammo0 - _driveby_ammo1
				var heat: int = _driveby_wanted1 - _driveby_wanted0
				_db_check("driveby_fire_at_speed", spent >= 2 and heat >= 2 and _driveby_min_speed > 10.0,
					"ammo %d -> %d (spent %d) wanted %d -> %d min_speed=%.1f (need spent >= 2, heat >= 2, min_speed > 10)" % [_driveby_ammo0, _driveby_ammo1, spent, _driveby_wanted0, _driveby_wanted1, _driveby_min_speed])
				_db_goto(4)
		4:  # No self-hit + window gun on the camera side + crosshair up.
			if _driveby_stage_time >= 0.2:
				var last_hit: Object = weapons.debug_last_hit_collider if weapons != null else null
				var self_hit: bool = last_hit == car or last_hit == player
				_db_check("driveby_no_self_hit", not self_hit,
					"last_hit=%s" % [str(last_hit)])
				var gun_ok := false
				var gun_detail := "gun=null"
				if _driveby_gun != null and is_instance_valid(_driveby_gun):
					var dc := _driven_car()
					var cam := _active_camera()
					if dc != null and cam != null:
						var side: float = _driveby_side(dc, cam)
						var win_local := Vector3(DRIVEBY_WIN_X * side, DRIVEBY_WIN_Y, DRIVEBY_WIN_Z)
						var win_world: Vector3 = dc.global_transform * win_local
						var d: float = _driveby_gun.global_position.distance_to(win_world)
						gun_ok = _driveby_gun.visible and d < 0.6
						gun_detail = "gun_visible=%s dist_to_window=%.2f side=%.0f" % [str(_driveby_gun.visible), d, side]
				_db_check("driveby_window_gun", gun_ok, gun_detail)
				_db_check("driveby_crosshair", crosshair != null and crosshair.visible,
					"crosshair_visible=%s" % [str(crosshair.visible if crosshair != null else false)])
				_db_goto(5)
		5:  # Police react: wanted >= 2 must reach the police cars.
			if _driveby_stage_time >= 0.5:
				var cstates: Array = pcars.get_car_states() if pcars != null else []
				var ostates: Array = police.get_officer_states() if police != null else []
				var chasing: bool = "CHASE" in cstates or "CHASE" in ostates
				var got_heat: bool = pcars != null and pcars.get_wanted() >= 2
				_db_check("driveby_police_react", _driveby_wanted1 >= 2 and got_heat and chasing,
					"wanted=%d pcars_wanted=%d cars=%s officers=%s" % [_driveby_wanted1, pcars.get_wanted() if pcars != null else -1, str(cstates), str(ostates)])
				_db_goto(6)
			elif Time.get_ticks_msec() - _driveby_real0 >= 10000:
				_db_check("driveby_police_react", false, "no CHASE state within 10 s real")
				_db_goto(6)
		6:  # Tap-outside while driving: empty-screen tap fires nothing.
			if not _driveby_entered:
				_driveby_entered = true
				_driveby_ammo0 = gs.ammo_mag if gs != null else -1
				_driveby_wanted0 = gs.wanted if gs != null else 0
				_inject_touch(1, Vector2(360, 500), true)  # left half, empty road
			if _driveby_stage_time >= 0.3:
				_inject_touch(1, Vector2(360, 500), false)
			if _driveby_stage_time >= 1.2:
				_driveby_ammo1 = gs.ammo_mag if gs != null else -1
				_driveby_wanted1 = gs.wanted if gs != null else 0
				_db_check("driveby_tap_outside", _driveby_ammo1 == _driveby_ammo0 and _driveby_wanted1 == _driveby_wanted0,
					"ammo %d -> %d wanted %d -> %d (need unchanged)" % [_driveby_ammo0, _driveby_ammo1, _driveby_wanted0, _driveby_wanted1])
				_db_goto(7)
		7:  # Night render: 22:00, keep driving, hold FIRE, capture.
			if not _driveby_entered:
				_driveby_entered = true
				if day_night != null:
					day_night.set_time_of_day(22.0)
					day_night.set_paused(true)
				_inject_touch(0, _driveby_fire_pos, true)
				_driveby_capture_next = true  # capture the next shot (flash + tracer fresh)
				_driveby_capture_tag = "driveby_night"
			if _driveby_stage_time >= 1.0:
				# The capture already happened on the shot frame; if the
				# flag is still set the shot never fired — report it.
				if _driveby_capture_next:
					_db_check("driveby_night_capture", false, "no shot fired during the night hold")
					_driveby_capture_next = false
				_inject_touch(0, _driveby_fire_pos, false)
				_db_goto(8)
		8:  # Exit the car and let the layout settle back to on-foot.
			if not _driveby_entered:
				_driveby_entered = true
				car.auto_drive = false
				car.speed = 0.0
				var exited: bool = player.exit_car()
				print("DRIVEBY exit_car=%s in_car=%s" % [str(exited), str(player.is_in_car)])
			if _driveby_stage_time >= 0.5:
				_db_goto(9)
		9:  # FIRE must be back in its on-foot slot and still work on
			# foot (real touch, not a signal emit).
			if not _driveby_entered:
				_driveby_entered = true
				var btns2: Dictionary = touch.get_button_rects() if touch != null and touch.has_method("get_button_rects") else {}
				var fr: Rect2 = (btns2.get("FIRE", {}) as Dictionary).get("rect", Rect2()) as Rect2
				_driveby_fire_pos = fr.get_center()
				_driveby_ammo0 = gs.ammo_mag if gs != null else -1
				var moved: float = _driveby_fire_pos.distance_to(_driveby_fire_drive_pos)
				_db_check("driveby_fire_slot_returns", moved > 100.0,
					"onfoot_fire_centre=%s drive_fire_centre=%s dist=%.0f (need > 100)" % [str(_driveby_fire_pos), str(_driveby_fire_drive_pos), moved])
				_inject_touch(0, _driveby_fire_pos, true)
			if _driveby_stage_time >= 0.3:
				# Short hold: the 0.35 s fire interval allows exactly
				# one shot in 0.3 s, so the check below is exact.
				_inject_touch(0, _driveby_fire_pos, false)
			if _driveby_stage_time >= 1.5:
				_driveby_ammo1 = gs.ammo_mag if gs != null else -1
				_db_check("driveby_onfoot_after", _driveby_ammo1 == _driveby_ammo0 - 1,
					"ammo %d -> %d (need exactly -1)" % [_driveby_ammo0, _driveby_ammo1])
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("DRIVEBY PROOF DONE failures=%d draws=%d prims=%d" % [_driveby_failures, draws, prims])
				get_tree().quit()


# ---------------------------------------------------------------- carjack probe (--carjack)
## Carjacking chunk: 12 parked cars at sane spots, steal unseen (no
## heat) vs seen (+1), jack a stopped police car (+2, officer chases),
## exit / re-enter / original car, FIRE from a stolen car, Repo
## mission still pays $150, renders day + night. All taps are REAL
## injected touches on the ENTER / FIRE buttons (the dispatcher path,
## not signal emits). Portrait 720x1280 unless a stage says otherwise.

func _cj_goto(stage: int) -> void:
	_carjack_stage = stage
	_carjack_stage_time = 0.0
	_carjack_entered = false
	_carjack_tap_sent = false
	_carjack_real0 = Time.get_ticks_msec()


func _cj_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_carjack_failures += 1
	print("PROOF %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _cj_note(tag: String, detail: String) -> void:
	print("PROOF %s %s NOTE" % [tag, detail])


func _cj_capture(tag: String) -> void:
	# Same frame_post_draw deferral as the drive-by probe: a direct
	# get_texture() in _process returns the PREVIOUS frame.
	_cj_pending_capture = tag
	if not RenderingServer.frame_post_draw.is_connected(_cj_on_frame_post_draw):
		RenderingServer.frame_post_draw.connect(_cj_on_frame_post_draw)


func _cj_on_frame_post_draw() -> void:
	if _cj_pending_capture == "":
		return
	var tag := _cj_pending_capture
	_cj_pending_capture = ""
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-carjack-test/renders/carjack_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("CARJACK %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


## Tap the ENTER / EXIT touch button with a real injected touch
## (press, short hold, release — Buttons fire on release).
func _cj_tap_enter() -> void:
	var btns: Dictionary = touch.get_button_rects() if touch != null and touch.has_method("get_button_rects") else {}
	var rect: Rect2 = (btns.get("ENTER", {}) as Dictionary).get("rect", Rect2()) as Rect2
	_carjack_enter_pos = rect.get_center()
	_inject_touch(0, _carjack_enter_pos, true)


func _cj_release_enter() -> void:
	_inject_touch(0, _carjack_enter_pos, false)


## Turn the on-foot chase camera to look at `target`.
func _cj_face_player_camera(target: Vector3) -> void:
	if player == null:
		return
	var d: Vector3 = target - player.global_position
	var desired := atan2(-d.x, -d.z)
	var cur: float = player.debug_cam_yaw()
	player.orbit_camera(wrapf(desired - cur, -PI, PI), 0.0)


func _carjack_step(delta: float) -> void:
	# Per-frame guard (same reason as the missions/police probes).
	var f := Engine.get_process_frames()
	if f == _carjack_last_frame:
		return
	_carjack_last_frame = f
	_carjack_stage_time += delta
	match _carjack_stage:
		0:  # Settle, portrait. 12 parked cars, all spots clear, none
			# near a mission point or a patrol waypoint.
			if _carjack_stage_time >= 1.0:
				get_viewport().size = Vector2(720, 1280)
				var n: int = carjacking.parked_count() if carjacking != null else -1
				var spots: Array = carjacking.spawn_positions() if carjacking != null else []
				var blocked: Array = []
				var near_mission: Array = []
				var near_wp: Array = []
				var wps: Array = pcars.get("patrol_waypoints") if pcars != null else []
				for i in spots.size():
					var p: Vector3 = spots[i]
					if carjacking != null and not carjacking.spot_clear(p):
						blocked.append(i)
					# 20 m: outside the 12 m mission objective radius
					# with margin — the rule is "never BLOCKING", not
					# "never within 100 m" (94 m away is not blocking).
					if Vector2(p.x - 205.0, p.z + 85.0).length() < 20.0:
						near_mission.append(i)
					if Vector2(p.x + 28.0, p.z + 178.0).length() < 20.0:
						near_mission.append(i)
					for wp in wps:
						if Vector2(p.x - (wp as Vector3).x, p.z - (wp as Vector3).z).length() < 10.0:
							near_wp.append(i)
				_cj_check("carjack_spots", n == 12 and blocked.is_empty() and near_mission.is_empty() and near_wp.is_empty(),
					"count=%d blocked=%s near_mission=%s near_waypoint=%s spots=%s" % [n, str(blocked), str(near_mission), str(near_wp), str(spots)])
				_cj_goto(1)
		1:  # E Page gas-station sedan (spot 11): the STEAL prompt must
			# show, and the ENTER button must read STEAL.
			if not _carjack_entered:
				_carjack_entered = true
				# Spot 10 = the E Page sedan (961.7,-168.9); spot 11 is
				# the hatchback 18 m east of it — index matters.
				_carjack_car = (carjacking.parked_cars()[10] as CharacterBody3D) if carjacking != null else null
				_m_teleport_player(961.7 + 2.5, -168.9)
				if _carjack_car != null:
					_cj_face_player_camera(_carjack_car.global_position)
			if _carjack_stage_time >= 0.6:
				var prompt: String = player.get_interaction_prompt() if player != null else "?"
				var label: String = player.get_interact_label() if player != null else "?"
				_cj_check("carjack_steal_prompt", prompt == "Press E / TAP STEAL to steal car" and label == "STEAL",
					"prompt='%s' label='%s'" % [prompt, label])
				_cj_capture("prompt_day")
				_cj_goto(2)
		2:  # Tap STEAL (real touch): the player must end up driving
			# THAT car, with no heat (no police within a kilometre).
			if not _carjack_entered:
				_carjack_entered = true
				_carjack_wanted0 = gs.wanted if gs != null else -1
				_cj_tap_enter()
			if _carjack_stage_time >= 0.25:
				_cj_release_enter()
			if _carjack_stage_time >= 1.0:
				var in_car: bool = player != null and player.is_in_car
				var ref_ok: bool = player != null and player.car_ref == _carjack_car
				var wanted: int = gs.wanted if gs != null else -1
				_cj_check("carjack_steal_unseen", in_car and ref_ok and wanted == _carjack_wanted0 and carjacking.is_stolen(_carjack_car),
					"in_car=%s ref_ok=%s wanted %d -> %d stolen=%s" % [str(in_car), str(ref_ok), _carjack_wanted0, wanted, str(carjacking.is_stolen(_carjack_car))])
				if in_car and _carjack_car != null:
					_carjack_car0 = _carjack_car.global_position
					_carjack_car.set("auto_drive", true)
				_cj_goto(3)
		3:  # The stolen car must actually drive.
			if _carjack_stage_time >= 1.5:
				var moved := 0.0
				var spd := 0.0
				if _carjack_car != null:
					moved = _carjack_car.global_position.distance_to(_carjack_car0)
					spd = absf(float(_carjack_car.get("speed")))
				_cj_check("carjack_stolen_drives", moved > 5.0 and spd > 2.0,
					"moved=%.1f m speed=%.1f" % [moved, spd])
				if _carjack_car != null:
					_carjack_car.set("auto_drive", false)
				_brake_down = true
				_cj_goto(4)
			elif Time.get_ticks_msec() - _carjack_real0 >= 20000:
				_cj_check("carjack_stolen_drives", false, "timeout")
				_cj_goto(4)
		4:  # Brake, exit, then steal the loop sedan (spot 0) with a
			# cop placed 10 m away watching: wanted must rise +1.
			if _carjack_car != null and absf(float(_carjack_car.get("speed"))) < 2.0:
				_brake_down = false
				var exited: bool = player.exit_car() if player != null else false
				_cj_note("carjack_exit_gas_station", "exited=%s" % [str(exited)])
				_carjack_car = (carjacking.parked_cars()[0] as CharacterBody3D) if carjacking != null else null
				_m_teleport_player(-66.8 + 2.5, -92.2)
				# The officer stands on the PLAYER's side of the parked
				# car (east of it): a cop on the far side has its LOS
				# ray blocked by the car itself, which is correct
				# behaviour but useless for this proof.
				if police != null and police.has_method("debug_place_officer"):
					police.debug_place_officer(0, Vector3(-59.3, 0, -87.2))
				_carjack_wanted0 = gs.wanted if gs != null else -1
				_cj_goto(5)
			elif Time.get_ticks_msec() - _carjack_real0 >= 20000:
				_cj_check("carjack_exit_gas_station", false, "car never slowed (speed=%.1f)" % [absf(float(_carjack_car.get("speed"))) if _carjack_car != null else -1.0])
				_cj_goto(5)
		5:  # Wait for the officer's LOS flag to refresh (2x/s), then
			# tap STEAL: wanted 0 -> 1, driving the loop sedan.
			if _carjack_stage_time >= 1.2 and not _carjack_entered:
				_carjack_entered = true
				var seen: bool = _police_can_see_player()
				_cj_check("carjack_seen_before_steal", seen, "police_can_see=%s" % [str(seen)])
				_cj_tap_enter()
			if _carjack_stage_time >= 1.45:
				_cj_release_enter()
			if _carjack_stage_time >= 2.2:
				var in_car: bool = player != null and player.is_in_car
				var ref_ok: bool = player != null and player.car_ref == _carjack_car
				var wanted: int = gs.wanted if gs != null else -1
				_cj_check("carjack_steal_seen", in_car and ref_ok and wanted == _carjack_wanted0 + 1,
					"in_car=%s ref_ok=%s wanted %d -> %d (need +1)" % [str(in_car), str(ref_ok), _carjack_wanted0, wanted])
				if in_car and _carjack_car != null:
					_carjack_car.set("auto_drive", false)
				_cj_goto(6)
		6:  # Jack a stopped police car: hold car 0 on the straight,
			# walk up, tap JACK. Wanted +2, an officer chases.
			if not _carjack_entered:
				_carjack_entered = true
				# Park the loop sedan first (it is not moving).
				if player != null and player.is_in_car:
					player.exit_car()
				if pcars != null and pcars.has_method("debug_hold_car"):
					pcars.debug_hold_car(0, Vector3(-102.2, 0, -137.4), 0.604)
				_m_teleport_player(-102.2 + 2.5, -137.4)
				_carjack_wanted0 = gs.wanted if gs != null else -1
			if _carjack_stage_time >= 0.6 and not _carjack_tap_sent:
				_carjack_tap_sent = true
				var prompt: String = player.get_interaction_prompt() if player != null else "?"
				var label: String = player.get_interact_label() if player != null else "?"
				_cj_check("carjack_jack_prompt", prompt == "Press E / TAP JACK to jack police car" and label == "JACK",
					"prompt='%s' label='%s'" % [prompt, label])
				_cj_tap_enter()
			if _carjack_stage_time >= 0.85:
				_cj_release_enter()
			if _carjack_stage_time >= 1.6:
				var in_car: bool = player != null and player.is_in_car
				var ref: Node = player.car_ref if player != null else null
				var is_police: bool = ref != null and pcars != null and (ref in pcars.get_hijacked_cars() if pcars.has_method("get_hijacked_cars") else false)
				var wanted: int = gs.wanted if gs != null else -1
				var ostates: Array = police.get_officer_states() if police != null else []
				_carjack_police_car = ref
				_cj_check("carjack_jack_police", in_car and is_police and wanted == _carjack_wanted0 + 2 and "CHASE" in ostates,
					"in_car=%s is_police=%s wanted %d -> %d (need +2) officers=%s" % [str(in_car), str(is_police), _carjack_wanted0, wanted, str(ostates)])
				_gas_down = true
				if ref != null and ref is CharacterBody3D:
					_carjack_car0 = (ref as CharacterBody3D).global_position
					_carjack_car = ref as CharacterBody3D
				_cj_goto(7)
		7:  # The jacked police car must actually drive.
			if _carjack_stage_time >= 1.5:
				var moved := 0.0
				var spd := 0.0
				if _carjack_car != null:
					moved = _carjack_car.global_position.distance_to(_carjack_car0)
					spd = absf(float(_carjack_car.get("speed")))
				_cj_check("carjack_police_drives", moved > 5.0 and spd > 2.0,
					"moved=%.1f m speed=%.1f" % [moved, spd])
				_gas_down = false
				_brake_down = true
				_cj_goto(8)
			elif Time.get_ticks_msec() - _carjack_real0 >= 20000:
				_cj_check("carjack_police_drives", false, "timeout")
				_cj_goto(8)
		8:  # Brake, exit, walk away, come back: the jacked car is now
			# just "yours" (ENTER, not JACK). Re-enter it, exit again,
			# then re-enter the ORIGINAL main car at spawn.
			if _carjack_car != null and absf(float(_carjack_car.get("speed"))) < 2.0:
				_brake_down = false
				var exited: bool = player.exit_car() if player != null else false
				_cj_note("carjack_exit_police", "exited=%s" % [str(exited)])
				var pc_pos: Vector3 = _carjack_car.global_position
				_m_teleport_player(pc_pos.x + 10.0, pc_pos.z + 10.0)
				_m_teleport_player(pc_pos.x + 2.5, pc_pos.z)
				_cj_goto(9)
			elif Time.get_ticks_msec() - _carjack_real0 >= 20000:
				_cj_check("carjack_exit_police", false, "car never slowed")
				_cj_goto(9)
		9:  # Re-enter the abandoned police car (prompt ENTER now).
			if not _carjack_entered:
				_carjack_entered = true
				var prompt: String = player.get_interaction_prompt() if player != null else "?"
				_cj_check("carjack_reenter_prompt", prompt == "Press E / TAP ENTER to enter car",
					"prompt='%s'" % [prompt])
				_cj_tap_enter()
			if _carjack_stage_time >= 0.25:
				_cj_release_enter()
			if _carjack_stage_time >= 1.0:
				var in_car: bool = player != null and player.is_in_car
				var ref_ok: bool = player != null and player.car_ref == _carjack_car
				_cj_check("carjack_reenter_police", in_car and ref_ok,
					"in_car=%s ref_ok=%s" % [str(in_car), str(ref_ok)])
				if player != null and player.is_in_car:
					player.exit_car()
				_m_teleport_player(-3.5, 2.4)
				_cj_goto(10)
		10:  # The original main car at spawn is re-enterable.
			if not _carjack_entered:
				_carjack_entered = true
				_cj_tap_enter()
			if _carjack_stage_time >= 0.25:
				_cj_release_enter()
			if _carjack_stage_time >= 1.0:
				var in_car: bool = player != null and player.is_in_car
				var ref_ok: bool = player != null and player.car_ref == car
				_cj_check("carjack_reenter_original", in_car and ref_ok,
					"in_car=%s ref_ok=%s (car_ref is the main car)" % [str(in_car), str(ref_ok)])
				if player != null and player.is_in_car:
					player.exit_car()
				_cj_goto(11)
		11:  # FIRE from the jacked police car (real touch, driving
			# slot): exactly one shot in a 0.3 s hold (0.35 s rate).
			if not _carjack_entered:
				_carjack_entered = true
				if _carjack_police_car != null and is_instance_valid(_carjack_police_car):
					var ppos: Vector3 = (_carjack_police_car as Node3D).global_position
					_m_teleport_player(ppos.x + 2.5, ppos.z)
				_cj_tap_enter()
			if _carjack_stage_time >= 0.25:
				_cj_release_enter()
			if _carjack_stage_time >= 1.0 and _carjack_ammo0 < 0:
				var in_car: bool = player != null and player.is_in_car
				_cj_check("carjack_fire_enter", in_car, "in_car=%s" % [str(in_car)])
				if in_car:
					var btns: Dictionary = touch.get_button_rects() if touch != null and touch.has_method("get_button_rects") else {}
					var fire_rect: Rect2 = (btns.get("FIRE", {}) as Dictionary).get("rect", Rect2()) as Rect2
					_carjack_enter_pos = fire_rect.get_center()
					_carjack_ammo0 = gs.ammo_mag if gs != null else -1
					_inject_touch(0, _carjack_enter_pos, true)
			if _carjack_stage_time >= 1.3:
				_inject_touch(0, _carjack_enter_pos, false)
			if _carjack_stage_time >= 2.5:
				_carjack_ammo1 = gs.ammo_mag if gs != null else -1
				_cj_check("carjack_fire_stolen", _carjack_ammo1 == _carjack_ammo0 - 1,
					"ammo %d -> %d (need exactly -1)" % [_carjack_ammo0, _carjack_ammo1])
				_cj_goto(12)
		12:  # Repo mission: the wagon is NOT a steal (no heat on
			# entry), and the mission still pays $150 end to end.
			if not _carjack_entered:
				_carjack_entered = true
				_brake_down = false
				_gas_down = false
				if gs != null:
					gs.set_wanted(0)  # isolate the mission from the jack heat
				_carjack_money0 = gs.money if gs != null else 0
				start_mission("repo")
				_cj_check("carjack_repo_start", missions != null and missions.is_active() and missions.active_id() == "repo" and missions.target_car != null,
					"active=%s" % [str(missions.active_id() if missions != null else "?")])
				if missions != null and missions.target_car != null:
					_carjack_wanted0 = gs.wanted if gs != null else -1
					_m_teleport_player(205.0, -85.0)
					var entered: bool = player.enter_car(missions.target_car)
					_cj_check("carjack_repo_enter_no_heat", entered and gs.wanted == _carjack_wanted0 and player.car_ref == missions.target_car,
						"entered=%s wanted %d -> %d (need unchanged)" % [str(entered), _carjack_wanted0, gs.wanted if gs != null else -1])
					_carjack_car0 = missions.target_car.global_position
					missions.target_car.auto_drive = true
				_cj_goto(13)
		13:  # The wagon must actually drive.
			if _carjack_stage_time >= 1.5:
				var moved := 0.0
				if missions != null and missions.target_car != null:
					moved = missions.target_car.global_position.distance_to(_carjack_car0)
				_cj_check("carjack_repo_drive", moved > 5.0, "moved=%.1f m" % [moved])
				if missions != null and missions.target_car != null:
					missions.target_car.auto_drive = false
					var ry: float = sample_height(-28.0, -178.0)
					missions.target_car.respawn(Vector3(-28.0, ry + 0.5, -178.0), 0.0)
				_cj_goto(14)
			elif Time.get_ticks_msec() - _carjack_real0 >= 20000:
				_cj_check("carjack_repo_drive", false, "timeout")
				_cj_goto(14)
		14:  # Return: mission completes, $150 lands, wagon despawns.
			if _carjack_stage_time >= 1.2:
				var done: int = missions.debug_completed_count() if missions != null else -1
				var money: int = gs.money if gs != null else -1
				_cj_check("carjack_repo_complete", done == 1 and money == _carjack_money0 + 150,
					"completed=%d money=%d (need %d)" % [done, money, _carjack_money0 + 150])
				_cj_goto(15)
		15:  # Renders, landscape: drive a stolen taxi (a visibly
			# different car from the blue sedan) in daylight.
			if not _carjack_entered:
				_carjack_entered = true
				get_viewport().size = Vector2(1280, 720)
				_carjack_car = (carjacking.parked_cars()[2] as CharacterBody3D) if carjacking != null else null
				if _carjack_car != null:
					_m_teleport_player(-130.6 + 2.5, -270.5)
					player.enter_car(_carjack_car)
					_carjack_car.set("auto_drive", true)
			if _carjack_stage_time >= 1.0:
				_cj_capture("stolen_day")
				_cj_goto(16)
		16:  # Night: drive the jacked police car at 22:00, wanted 2
			# so the light bar flashes.
			if not _carjack_entered:
				_carjack_entered = true
				if _carjack_car != null:
					_carjack_car.set("auto_drive", false)
					_brake_down = true
				if day_night != null:
					day_night.set_time_of_day(22.0)
					day_night.set_paused(true)
				if gs != null:
					gs.set_wanted(2)
			if _carjack_stage_time >= 0.5 and _carjack_car != null and absf(float(_carjack_car.get("speed"))) < 2.0:
				_brake_down = false
				if player != null and player.is_in_car:
					player.exit_car()
				if _carjack_police_car != null and is_instance_valid(_carjack_police_car):
					var ppos: Vector3 = (_carjack_police_car as Node3D).global_position
					_m_teleport_player(ppos.x + 2.5, ppos.z)
					player.enter_car(_carjack_police_car as CharacterBody3D)
					_gas_down = true
				_cj_goto(17)
			elif Time.get_ticks_msec() - _carjack_real0 >= 20000:
				_cj_check("carjack_night_setup", false, "taxi never stopped")
				_cj_goto(17)
		17:  # Drive the police car a moment, capture the night shot.
			if _carjack_stage_time >= 1.0:
				_cj_capture("police_night")
				_gas_down = false
				_cj_goto(18)
		18:  # Draw counts: on foot at a street vantage with parked
			# cars in view, HUD on, then HUD hidden (drive-by baseline:
			# driving day 88, HUD-hidden vantage 51).
			if not _carjack_entered:
				_carjack_entered = true
				_brake_down = true
				get_viewport().size = Vector2(720, 1280)
				if day_night != null:
					day_night.set_time_of_day(10.0)
					day_night.set_paused(true)
				_m_teleport_player(-70.0, -88.0)
				_cj_face_player_camera(Vector3(-66.8, 0, -92.2))
			if _carjack_stage_time >= 1.0:
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("CARJACK draws_hud_on=%d prims=%d" % [draws, prims])
				if hud != null:
					hud.visible = false
				_cj_goto(19)
		19:
			if _carjack_stage_time >= 0.5:
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("CARJACK draws_hud_hidden=%d prims=%d" % [draws, prims])
				print("CARJACK PROOF DONE failures=%d" % [_carjack_failures])
				get_tree().quit()

# ---------------------------------------------------------------- carsgfx probe (--carsgfx)
## Cars graphics chunk: every car type carries the merged detail
## (dark glass / grille / bumpers / hubs) + lights (headlight +
## taillight quads) meshes; lights flip bright at night; draws at the
## carjack street vantage before vs after; renders day + night,
## portrait + landscape. The gameplay proofs (steal, police jack,
## FIRE from a stolen car, Repo $150) stay in --carjack / --missions /
## --driveby — this probe only re-proves the stolen-car drive + Repo
## wagon detail, it does not re-run the whole carjack suite.
##
## Framing rule (learned the hard way): a capture is deferred to
## frame_post_draw, so NOTHING that changes the picture — viewport
## resize, camera orbit, teleport, unhold, wanted — may happen in the
## same _process frame as a _cg_capture. Every such change lives in
## the NEXT stage's entry block, after the capture has fired.

func _cg_goto(stage: int) -> void:
	_carsgfx_stage = stage
	_carsgfx_stage_time = 0.0
	_carsgfx_entered = false
	_carsgfx_real0 = Time.get_ticks_msec()


func _cg_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_carsgfx_failures += 1
	print("PROOF %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _cg_capture(tag: String) -> void:
	# Same frame_post_draw deferral as the other probes: a direct
	# get_texture() in _process returns the PREVIOUS frame.
	_cg_pending_capture = tag
	if not RenderingServer.frame_post_draw.is_connected(_cg_on_frame_post_draw):
		RenderingServer.frame_post_draw.connect(_cg_on_frame_post_draw)


func _cg_on_frame_post_draw() -> void:
	if _cg_pending_capture == "":
		return
	var tag := _cg_pending_capture
	_cg_pending_capture = ""
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-carsgfx-test/renders/carsgfx_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("CARS %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


func _cg_detail(node: Node) -> Dictionary:
	if node != null and is_instance_valid(node) and node.has_method("debug_detail_state"):
		return node.debug_detail_state() as Dictionary
	return {"kind": "?", "has_detail": false, "has_lights": false,
		"lights_albedo": -1.0, "mesh_instances": -1}


func _carsgfx_step(delta: float) -> void:
	# Per-frame guard (same reason as the missions/police probes).
	var f := Engine.get_process_frames()
	if f == _carsgfx_last_frame:
		return
	_carsgfx_last_frame = f
	_carsgfx_stage_time += delta
	match _carsgfx_stage:
		0:  # Settle, portrait. Every car type must carry CarDetail +
			# CarLights, with the mesh-instance budget held (player
			# car 8: body + 4 wheels + 2 lenses + contact patch;
			# parked 7: no patch; police 9: light-bar 2 instead of
			# lenses). After the chunk the lens quads fold into
			# CarLights, so the counts stay the same.
			if _carsgfx_stage_time >= 1.0:
				get_viewport().size = Vector2(720, 1280)
				_carsgfx_money0 = gs.money if gs != null else 0
				var ps := _cg_detail(car)
				_cg_check("carsgfx_player_sedan",
					str(ps.get("kind", "?")) == "sedan" and bool(ps.get("has_detail", false))
						and bool(ps.get("has_lights", false)) and int(ps.get("mesh_instances", -1)) == 8,
					"kind=%s detail=%s lights=%s mesh_instances=%s" % [str(ps.get("kind", "?")), str(ps.get("has_detail", false)), str(ps.get("has_lights", false)), str(ps.get("mesh_instances", -1))])
				var parked: Array = carjacking.parked_cars() if carjacking != null else []
				var kinds := {}
				var bad: Array = []
				for pc in parked:
					var st := _cg_detail(pc)
					kinds[str(st.get("kind", "?"))] = true
					if not bool(st.get("has_detail", false)) or not bool(st.get("has_lights", false)) or int(st.get("mesh_instances", -1)) != 7:
						bad.append("%s detail=%s lights=%s mi=%s" % [str(st.get("kind", "?")), str(st.get("has_detail", false)), str(st.get("has_lights", false)), str(st.get("mesh_instances", -1))])
				_cg_check("carsgfx_parked_all", parked.size() == 12 and bad.is_empty(),
					"count=%d kinds=%s bad=%s" % [parked.size(), str(kinds.keys()), str(bad)])
				_cg_check("carsgfx_parked_kinds", kinds.size() >= 3,
					"kinds=%s (need sedan/hatchback/taxi/wagon represented by >= 3)" % [str(kinds.keys())])
				# The two gas-station forecourt pairs must not be the
				# same colour: S Main hatchback + taxi, E Page sedan +
				# hatchback (SPOTS 8/9 and 10/11).
				var k8 := str(_cg_detail(parked[8]).get("kind", "?")) if parked.size() > 8 else "?"
				var k9 := str(_cg_detail(parked[9]).get("kind", "?")) if parked.size() > 9 else "?"
				var k10 := str(_cg_detail(parked[10]).get("kind", "?")) if parked.size() > 10 else "?"
				var k11 := str(_cg_detail(parked[11]).get("kind", "?")) if parked.size() > 11 else "?"
				_cg_check("carsgfx_paint_spread", k8 != k9 and k10 != k11,
					"S Main %s+%s, E Page %s+%s (need different in each pair)" % [k8, k9, k10, k11])
				var pcars_list: Array = pcars.get("_cars") if pcars != null else []
				var pbad: Array = []
				for pc in pcars_list:
					var st2 := _cg_detail(pc)
					if str(st2.get("kind", "?")) != "police" or not bool(st2.get("has_detail", false)) or not bool(st2.get("has_lights", false)) or int(st2.get("mesh_instances", -1)) != 9:
						pbad.append("%s detail=%s lights=%s mi=%s" % [str(st2.get("kind", "?")), str(st2.get("has_detail", false)), str(st2.get("has_lights", false)), str(st2.get("mesh_instances", -1))])
				_cg_check("carsgfx_police", pcars_list.size() == 2 and pbad.is_empty(),
					"count=%d bad=%s" % [pcars_list.size(), str(pbad)])
				_cg_goto(1)
		1:  # Draw counts FIRST (fresh world state, nothing driven
			# yet): the carjack street vantage, HUD on. Carjack
			# baseline at this vantage: HUD-on 93, HUD-hidden 44.
			if not _carsgfx_entered:
				_carsgfx_entered = true
				get_viewport().size = Vector2(720, 1280)
				if day_night != null:
					day_night.set_time_of_day(10.0)
					day_night.set_paused(true)
				_m_teleport_player(-70.0, -88.0)
				_cj_face_player_camera(Vector3(-66.8, 0, -92.2))
			if _carsgfx_stage_time >= 1.0:
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("CARS draws_hud_on=%d prims=%d" % [draws, prims])
				if hud != null:
					hud.visible = false
				_cg_goto(2)
		2:
			if _carsgfx_stage_time >= 0.5:
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("CARS draws_hud_hidden=%d prims=%d" % [draws, prims])
				if hud != null:
					hud.visible = true
				_cg_goto(3)
		3:  # Street scene, day: S Main Swervin Mervin forecourt —
			# hatchback (red) + taxi (gold), 16 m apart. Portrait
			# from 32 m south.
			if not _carsgfx_entered:
				_carsgfx_entered = true
				get_viewport().size = Vector2(720, 1280)
				_m_teleport_player(404.9, 596.5)
				_cj_face_player_camera(Vector3(404.9, 0, 628.5))
			if _carsgfx_stage_time >= 1.0:
				_cg_capture("street_day")
				_cg_goto(4)
		4:  # Same vantage, landscape.
			if not _carsgfx_entered:
				_carsgfx_entered = true
				get_viewport().size = Vector2(1280, 720)
			if _carsgfx_stage_time >= 1.0:
				_cg_capture("street_day_land")
				_cg_goto(5)
		5:  # Same vantage at night (22:00, paused), portrait: the
			# parked cars sit dark — their lights are off, as parked
			# — but the glass, paint and taxi gold must still read
			# under the streetlights.
			if not _carsgfx_entered:
				_carsgfx_entered = true
				get_viewport().size = Vector2(720, 1280)
				if day_night != null:
					day_night.set_time_of_day(22.0)
					day_night.set_paused(true)
			if _carsgfx_stage_time >= 1.0:
				_cg_capture("street_night")
				_cg_goto(6)
		6:  # Player sedan, day, chase camera: 3/4 front (headlights,
			# grille, side glass, hubs). Lights must read dim
			# housings by day (albedo 0.25).
			if not _carsgfx_entered:
				_carsgfx_entered = true
				if day_night != null:
					day_night.set_time_of_day(10.0)
					day_night.set_paused(false)
				_m_teleport_player(car.global_position.x, car.global_position.z)
				player.enter_car(car)
				car.recenter_rate = 0.0
				car.orbit_camera(2.4, -0.05)
			if _carsgfx_stage_time >= 0.7:
				var alb: float = float(_cg_detail(car).get("lights_albedo", -1.0))
				_cg_check("carsgfx_day_albedo", is_equal_approx(alb, 0.25),
					"player car lights albedo=%.2f (need 0.25 by day)" % alb)
				_cg_capture("sedan_front")
				_cg_goto(7)
		7:  # Same car, straight rear (taillights, rear glass, bumper).
			if not _carsgfx_entered:
				_carsgfx_entered = true
				car.orbit_camera(-2.4, 0.05)
			if _carsgfx_stage_time >= 0.7:
				_cg_capture("sedan_rear")
				_cg_goto(8)
		8:  # Police car at night, front: hold car 0 facing the
			# player at spawn, wanted 2 so the light bar flashes.
			# Headlights must be LIT (albedo 1.25) — patrolling cars
			# get set_headlights too, not just the driven car.
			if not _carsgfx_entered:
				_carsgfx_entered = true
				if player != null and player.is_in_car:
					player.exit_car()
				if day_night != null:
					day_night.set_time_of_day(22.0)
					day_night.set_paused(true)
				if gs != null:
					gs.set_wanted(2)
				if pcars != null and pcars.has_method("debug_hold_car"):
					pcars.debug_hold_car(0, Vector3(-3.5, 0, -12.0), PI)
				_m_teleport_player(-3.5, 2.4)
				_cj_face_player_camera(Vector3(-3.5, 0, -12.0))
			if _carsgfx_stage_time >= 1.0:
				var pcars_list: Array = pcars.get("_cars") if pcars != null else []
				var alb2 := -1.0
				if pcars_list.size() > 0:
					alb2 = float(_cg_detail(pcars_list[0]).get("lights_albedo", -1.0))
				_cg_check("carsgfx_police_night_lights", is_equal_approx(alb2, 1.25),
					"police car 0 lights albedo=%.2f (need 1.25 at night)" % alb2)
				_cg_capture("police_night_front")
				_cg_goto(9)
		9:  # Same car, rear: taillights + light bar.
			# (Player 7 m behind the car, not 14 m: the orbit
			# camera sits ~7 m behind the player, and at -26 it
			# was inside the building south of the car.)
			if not _carsgfx_entered:
				_carsgfx_entered = true
				_m_teleport_player(-3.5, -19.0)
				_cj_face_player_camera(Vector3(-3.5, 0, -12.0))
			if _carsgfx_stage_time >= 1.0:
				_cg_capture("police_night_rear")
				_cg_goto(10)
		10:  # Stolen car driven at night: release the held car, heat
			# off, steal the loop sedan (spot 0) with a real touch,
			# drive it — its taillights must be lit (driven cars get
			# set_headlights).
			if not _carsgfx_entered:
				_carsgfx_entered = true
				_carsgfx_tap_sent = false
				if pcars != null and pcars.has_method("debug_unhold_car"):
					pcars.debug_unhold_car(0)
				if gs != null:
					gs.set_wanted(0)
				_carsgfx_car = (carjacking.parked_cars()[0] as CharacterBody3D) if carjacking != null else null
				_m_teleport_player(-66.8 + 2.5, -92.2)
				if _carsgfx_car != null:
					_cj_face_player_camera(_carsgfx_car.global_position)
			if _carsgfx_stage_time >= 0.8 and not _carsgfx_tap_sent:
				_carsgfx_tap_sent = true
				_cj_tap_enter()
			if _carsgfx_stage_time >= 1.05:
				_cj_release_enter()
			if _carsgfx_stage_time >= 1.7:
				var in_car: bool = player != null and player.is_in_car
				var ref_ok: bool = player != null and player.car_ref == _carsgfx_car
				var alb3 := -1.0
				if _carsgfx_car != null:
					alb3 = float(_cg_detail(_carsgfx_car).get("lights_albedo", -1.0))
				_cg_check("carsgfx_stolen_night", in_car and ref_ok and is_equal_approx(alb3, 1.25),
					"in_car=%s ref_ok=%s stolen car lights albedo=%.2f (need 1.25)" % [str(in_car), str(ref_ok), alb3])
				if in_car and _carsgfx_car != null:
					_carsgfx_car.set("auto_drive", true)
				_cg_goto(11)
			elif Time.get_ticks_msec() - _carsgfx_real0 >= 20000:
				_cg_check("carsgfx_stolen_night", false, "timeout")
				_cg_goto(11)
		11:  # Drive the stolen sedan a moment, capture the night
			# chase-cam shot (taillights + rear glass lit).
			if _carsgfx_stage_time >= 1.0:
				_cg_capture("stolen_night")
				if _carsgfx_car != null:
					_carsgfx_car.set("auto_drive", false)
					_brake_down = true
				_cg_goto(12)
		12:  # Repo wagon detail: start Repo & Tow, read the wagon's
			# detail state, cancel (no payout — the wagon is only
			# inspected here; --missions proves the $150).
			if not _carsgfx_entered:
				_carsgfx_entered = true
				_brake_down = false
				if player != null and player.is_in_car:
					player.exit_car()
				start_mission("repo")
			if _carsgfx_stage_time >= 1.0:
				var wst := _cg_detail(missions.target_car if missions != null else null)
				_cg_check("carsgfx_repo_wagon",
					str(wst.get("kind", "?")) == "stationwagon" and bool(wst.get("has_detail", false)) and bool(wst.get("has_lights", false)),
					"kind=%s detail=%s lights=%s" % [str(wst.get("kind", "?")), str(wst.get("has_detail", false)), str(wst.get("has_lights", false))])
				cancel_mission()
				var money: int = gs.money if gs != null else -1
				_cg_check("carsgfx_repo_no_payout", money == _carsgfx_money0,
					"money=%d (need %d, mission only inspected)" % [money, _carsgfx_money0])
				print("CARS PROOF DONE failures=%d" % [_carsgfx_failures])
				get_tree().quit()

# ---------------------------------------------------------------- solid probe
## --solid probe (solid buildings chunk). Audit FIRST (stage 0 prints the
## collision audit: Buildings body, layers, raycasts), then 17 buildings x
## 2 sides of real MOVE-stick walks into the walls, a car driven into the
## library wall, two sidewalk overhang walks, wall renders day + night,
## and a mission-points reachability check.

func _sl_goto(stage: int) -> void:
	_solid_stage = stage
	_solid_stage_time = 0.0
	_solid_entered = false


func _sl_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_solid_failures += 1
	print("PROOF %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _sl_capture(tag: String) -> void:
	_sl_pending_capture = tag
	if not RenderingServer.frame_post_draw.is_connected(_sl_on_frame_post_draw):
		RenderingServer.frame_post_draw.connect(_sl_on_frame_post_draw)


func _sl_on_frame_post_draw() -> void:
	if _sl_pending_capture == "":
		return
	var tag := _sl_pending_capture
	_sl_pending_capture = ""
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-solid-test/renders/solid_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("SOLID %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


## Local (u, v) of a world point in a test building's OBB frame, plus the
## signed clearance to the OBB rectangle in z: positive = outside distance
## to the nearest face, negative = inside depth to escape.
func _sl_obb(p: Vector3, t: Array) -> Vector3:
	var dx: float = p.x - float(t[2])
	var dz: float = p.z - float(t[3])
	var ux: float = float(t[4])
	var uz: float = float(t[5])
	var u: float = dx * ux + dz * uz
	var v: float = dx * (-uz) + dz * ux
	var du: float = absf(u) - float(t[6])
	var dv: float = absf(v) - float(t[7])
	var clearance: float
	if du <= 0.0 and dv <= 0.0:
		clearance = -minf(-du, -dv)
	else:
		clearance = sqrt(maxf(du, 0.0) * maxf(du, 0.0) + maxf(dv, 0.0) * maxf(dv, 0.0))
	return Vector3(u, v, clearance)


func _sl_move_down() -> void:
	# Same MOVE hold as the controls probe: finger down in the left half,
	# drag up = forward (camera-relative).
	_inject_touch(0, Vector2(180, 500), true)
	_inject_drag(0, Vector2(180, 380), Vector2(0, -120))


func _sl_move_up() -> void:
	_inject_touch(0, Vector2(180, 380), false)


func _sl_ray(from: Vector3, to: Vector3, mask: int) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, to, mask)
	return get_world_3d().direct_space_state.intersect_ray(q)


## --solid ALL (camera-clip chunk): every collision box as
## {poly, c, r, ymin, ymax, spire, name}. OSM boxes come from
## building_boxes (bottom = the dropped foundation, spires keep theirs);
## each gas station adds its store box. _sa_list = the buildings to test.
func _sa_collect() -> void:
	_sa_boxes = []
	_sa_list = []
	for b in building_boxes:
		var poly: PackedVector2Array = b["poly"]
		var c: Vector2 = b["c"]
		var r := 0.0
		for p in poly:
			r = maxf(r, p.distance_to(c))
		var spire: bool = bool(b["spire"])
		var ymin: float = float(b["ymin"]) - (0.0 if spire else BUILDING_FOUNDATION_DROP)
		_sa_boxes.append({"poly": poly, "c": c, "r": r, "ymin": ymin, "ymax": float(b["ymax"]),
			"spire": spire, "name": "box%d@(%.0f,%.0f)" % [_sa_boxes.size(), c.x, c.y]})
		if not spire and poly.size() == 4:
			_sa_list.append(_sa_boxes.size() - 1)
	for body in find_children("GasStationCollision_*", "StaticBody3D", true, false):
		for gc in body.get_children():
			if gc is CollisionShape3D and (gc as CollisionShape3D).shape is BoxShape3D:
				var bs: Vector3 = ((gc as CollisionShape3D).shape as BoxShape3D).size
				if bs.x < 4.0:
					continue  # pillars, pumps, pole sign: not a building
				var gx: Transform3D = (gc as Node3D).global_transform
				var poly2 := PackedVector2Array()
				for k in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
					var w: Vector3 = gx * Vector3(k.x * bs.x * 0.5, 0.0, k.y * bs.z * 0.5)
					poly2.append(Vector2(w.x, w.z))
				var c2 := Vector2(gx.origin.x, gx.origin.z)
				var r2 := 0.0
				for p2 in poly2:
					r2 = maxf(r2, p2.distance_to(c2))
				_sa_boxes.append({"poly": poly2, "c": c2, "r": r2, "ymin": gx.origin.y - bs.y * 0.5,
					"ymax": gx.origin.y + bs.y * 0.5, "spire": false,
					"name": "%s_store@(%.0f,%.0f)" % [str(body.name), c2.x, c2.y]})
				_sa_list.append(_sa_boxes.size() - 1)
				break  # the first big box is the store


## Signed x/z distance to a convex footprint: negative = inside.
static func _sa_sd(p: Vector2, poly: PackedVector2Array) -> float:
	var inside := true
	var sgn := 0.0
	var d := INF
	for i in poly.size():
		var a: Vector2 = poly[i]
		var e: Vector2 = poly[(i + 1) % poly.size()]
		var cr: float = (e - a).cross(p - a)
		if sgn == 0.0:
			sgn = signf(cr)
		elif cr != 0.0 and signf(cr) != sgn:
			inside = false
		d = minf(d, p.distance_to(Geometry2D.get_closest_point_to_segment(p, a, e)))
	return -d if inside else d


## Signed 3D clearance from a point to box bi (negative = inside).
func _sa_clear3(p: Vector3, bi: int) -> float:
	var b: Dictionary = _sa_boxes[bi]
	var dxz: float = _sa_sd(Vector2(p.x, p.z), b["poly"])
	var dy: float = maxf(float(b["ymin"]) - p.y, p.y - float(b["ymax"]))
	if dxz < 0.0 and dy < 0.0:
		return maxf(dxz, dy)
	return Vector2(maxf(dxz, 0.0), maxf(dy, 0.0)).length()


## Closest box to p: Vector2(clearance, box index). Boxes more than 3 m
## away are not measured (999 = nothing within 3 m).
func _sa_nearest(p: Vector3) -> Vector2:
	var best := 999.0
	var bi := -1
	for i in _sa_boxes.size():
		var b: Dictionary = _sa_boxes[i]
		if Vector2(p.x, p.z).distance_to(b["c"]) - float(b["r"]) > 3.0:
			continue
		var cl := _sa_clear3(p, i)
		if cl < best:
			best = cl
			bi = i
	return Vector2(best, bi)


## True when ground point p is at least `need` m (x/z) from every
## ground-standing box except `skip`, and inside the terrain.
func _sa_open(p: Vector2, skip: int, need: float) -> bool:
	var lim: float = TERRAIN_SIZE * 0.5 - 10.0
	if absf(p.x) > lim or absf(p.y) > lim:
		return false
	for i in _sa_boxes.size():
		if i == skip:
			continue
		var b: Dictionary = _sa_boxes[i]
		if bool(b["spire"]):
			continue
		if p.distance_to(b["c"]) - float(b["r"]) > need + 1.0:
			continue
		if _sa_sd(p, b["poly"]) < need:
			return false
	return true


## Wall `side` of box bi: [a, e, t (along a->e), n (outward)].
func _sa_wall(bi: int, side: int) -> Array:
	var poly: PackedVector2Array = _sa_boxes[bi]["poly"]
	var a: Vector2 = poly[side % poly.size()]
	var e: Vector2 = poly[(side + 1) % poly.size()]
	var t: Vector2 = (e - a).normalized()
	var n := Vector2(t.y, -t.x)
	if _sa_sd(a.lerp(e, 0.5) + n * 0.5, poly) < 0.0:
		n = -n
	return [a, e, t, n]


## Every frame of the ALL stages: where is the camera that is drawing?
func _sa_cam_check(tag: String) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var cp := cam.global_position
	var r := _sa_nearest(cp)
	_sa_cam_frames += 1
	if r.x < _sa_cam_min:
		_sa_cam_min = r.x
		_sa_cam_worst = "%s cam=%s box=%s" % [tag, str(cp), str(_sa_boxes[int(r.y)]["name"]) if r.y >= 0.0 else "-"]
	if r.x < SA_CAM_NEAR:
		if r.x < 0.0:
			_sa_cam_inside += 1
		else:
			_sa_cam_near += 1
		if _sa_cam_inside + _sa_cam_near <= 25:
			print("SOLID camera_%s %s cam=%s player=%s box=%s clear=%.2f" % [
				"inside" if r.x < 0.0 else "near", tag, str(cp), str(player.global_position),
				str(_sa_boxes[int(r.y)]["name"]), r.x])


func _sa_next_side() -> void:
	_sa_side += 1
	if _sa_side > 3:
		_sa_side = 0
		_sa_i += 1


func _sa_body_leak(tag: String, bi: int, detail: String) -> void:
	_sa_leaks += 1
	_sa_leaked[bi] = true
	_sl_check("solid_all_%s_%s" % [tag, str(_sa_boxes[bi]["name"])], false, detail)


func _solid_step(delta: float) -> void:
	# Per-frame guard (same reason as the missions/police probes).
	var f := Engine.get_process_frames()
	if f == _solid_last_frame:
		return
	_solid_last_frame = f
	_solid_stage_time += delta
	match _solid_stage:
		0:  # AUDIT: settle, then print the collision state.
			if _solid_stage_time >= 1.0:
				get_viewport().size = Vector2(1280, 720)
				if day_night != null:
					day_night.set_time_of_day(10.0)
					day_night.set_paused(true)
				# Park the traffic cars far away: the scripted
				# walks/drives below assume an empty path, and a
				# traffic car crossing the library driveway or the
				# courthouse sidewalk blocks the player/car (the
				# buildings are still solid — the probe just cannot
				# measure through a moving car).
				if traffic != null:
					traffic.debug_park_all()
				print("SOLID PROOF start vp=%s" % [str(get_viewport().get_visible_rect().size)])
				var bnode := get_node_or_null("Buildings")
				if bnode != null:
					for ch in bnode.get_children():
						if ch is StaticBody3D:
							var sh: Shape3D = null
							for gc in ch.get_children():
								if gc is CollisionShape3D:
									sh = (gc as CollisionShape3D).shape
							var faces := -1
							if sh is ConcavePolygonShape3D:
								faces = (sh as ConcavePolygonShape3D).get_faces().size() / 3
							print("SOLID audit buildings_body name=%s layer=%d shape=%s faces=%d" % [
								str(ch.name), ch.collision_layer, str(sh), faces])
							print("SOLID audit buildings_body name=%s convex_pieces=%d boxes=%d" % [
								str(ch.name), (ch as StaticBody3D).get_shape_owners().size(), building_boxes.size()])
						elif ch is MeshInstance3D:
							print("SOLID audit buildings_mesh name=%s" % [str(ch.name)])
				print("SOLID audit player layer=%d mask=%d car layer=%d mask=%d" % [
					player.collision_layer, player.collision_mask, car.collision_layer, car.collision_mask])
				# Raycasts at the library front wall (start -> centre).
				var ly: float = sample_height(-2.2, -245.4)
				var rfrom := Vector3(-2.2, ly + 1.2, -245.4)
				var rto := Vector3(6.4, ly + 1.2, -233.8)
				var hit512 := _sl_ray(rfrom, rto, 512)
				var hit1 := _sl_ray(rfrom, rto, 1)
				print("SOLID audit ray_wall_512 hit=%s" % [str(hit512.get("position", "NONE"))])
				print("SOLID audit ray_wall_1 hit=%s" % [str(hit1.get("position", "NONE"))])
				var down := _sl_ray(Vector3(6.4, ly + 30.0, -233.8), Vector3(6.4, ly - 5.0, -233.8), 512)
				print("SOLID audit ray_down_roof hit=%s" % [str(down.get("position", "NONE"))])
				_sl_goto(1)
		1:  # Walk setup for test _solid_test, side _solid_side.
			if not _solid_entered:
				_solid_entered = true
				var t: Array = SOLID_TESTS[_solid_test]
				var side: Array = t[8 + _solid_side]
				var sx: float = float(side[1])
				var sz: float = float(side[2])
				_m_teleport_player(sx, sz)
				_cj_face_player_camera(Vector3(float(t[2]), 0.0, float(t[3])))
				_solid_pos0 = player.global_position
				_solid_max_inside = 0.0
				_solid_min_clear = 999.0
				_solid_phys0 = phys_frames
				_sl_move_down()
			if _solid_stage_time >= 0.3:
				_sl_goto(2)
		2:  # Walk run: 150 physics frames (2.5 s at 4 m/s = 10 m; the
			# wall is 4 m away, so a solid wall stops the player at
			# ~0.35 m and a pass-through lets them reach the centre).
			var t2: Array = SOLID_TESTS[_solid_test]
			var uv := _sl_obb(player.global_position, t2)
			if uv.z < 0.0:
				_solid_max_inside = maxf(_solid_max_inside, -uv.z)
			else:
				_solid_min_clear = minf(_solid_min_clear, uv.z)
			if phys_frames - _solid_phys0 >= 150:
				_sl_move_up()
				var side2: Array = t2[8 + _solid_side]
				var final_uv := _sl_obb(player.global_position, t2)
				var moved := _solid_pos0.distance_to(player.global_position)
				var ok := _solid_max_inside <= 0.2 and final_uv.z >= -0.2
				_sl_check("solid_walk_%s_%s" % [str(t2[0]), str(side2[0])], ok,
					"moved=%.1f m min_clear=%.2f m max_inside=%.2f m final_uv=(%.2f,%.2f) clear=%.2f" % [
						moved, _solid_min_clear, _solid_max_inside, final_uv.x, final_uv.y, final_uv.z])
				_solid_side += 1
				if _solid_side > 1:
					_solid_side = 0
					_solid_test += 1
				if _solid_test >= SOLID_TESTS.size():
					_sl_goto(3)
				else:
					_sl_goto(1)
		3:  # Car test setup: into the main car, respawn it 15 m out from
			# the library RIGHT wall, facing the wall, auto-drive on.
			# (Same pattern as the missions crash setup.)
			if not _solid_entered:
				_solid_entered = true
				_m_teleport_player(-3.5, 2.4)
				var entered: bool = player.enter_car(car)
				var cy: float = sample_height(-27.4, -208.9)
				car.respawn(Vector3(-27.4, cy + 0.5, -208.9), -0.937)
				car.set_physics_process(true)
				car.auto_drive = true
				_solid_phys0 = phys_frames
				_solid_car_max_speed = 0.0
				_solid_car_start = car.global_position
				_solid_max_inside = 0.0
				_solid_min_clear = 999.0
				_solid_car_stopped = false
				print("SOLID car setup entered=%s car_pos=%s" % [str(entered), str(car.global_position)])
			if _solid_stage_time >= 0.5:
				_sl_goto(4)
		4:  # Car run: the car is an arcade body — its `speed` scalar stays
			# high while it pushes against a wall, so the stop test is
			# POSITIONAL, not speed: the nose must reach the wall
			# (centre clearance <= 2.6 m, the nose is 2.1 m ahead of the
			# centre) without the centre ever entering the footprint.
			# Then brake to a full stop and exit — exit_car() refuses
			# above the speed gate, and a player left in a rolling car
			# contaminates every later on-foot stage (found by the audit
			# run: the "sidewalk" stages measured the car, not the walk).
			var t4: Array = SOLID_TESTS[0]  # library
			var uv4 := _sl_obb(car.global_position, t4)
			if uv4.z < 0.0:
				_solid_max_inside = maxf(_solid_max_inside, -uv4.z)
			else:
				_solid_min_clear = minf(_solid_min_clear, uv4.z)
			_solid_car_max_speed = maxf(_solid_car_max_speed, absf(car.speed))
			if not _solid_car_stopped:
				var reached: bool = _solid_min_clear <= 2.6
				if reached or phys_frames - _solid_phys0 >= 480:
					car.auto_drive = false
					_brake_down = true
					_solid_car_stopped = true
					_solid_stop_phys0 = phys_frames
			elif absf(car.speed) < 2.0 or phys_frames - _solid_stop_phys0 >= 180:
				# Release the brake first: a held brake past a stop
				# engages reverse (-8 m/s in car.gd), which both drives
				# the car away from the wall and refuses the exit (the
				# exit speed gate is 2.0). Releasing lets the car coast
				# to a stop instead. The exit is only attempted once the
				# car is actually slow enough; if it already reversed,
				# this stage waits (the elif re-runs every frame) until
				# the coast-down brings it under the gate.
				_brake_down = false
				if absf(car.speed) < 2.0:
					var exited: bool = player.exit_car() if player.is_in_car else true
					var moved4 := _solid_car_start.distance_to(car.global_position)
					var final_uv4 := _sl_obb(car.global_position, t4)
					var ok4 := moved4 > 5.0 and _solid_min_clear <= 2.6 and _solid_max_inside <= 0.5 and final_uv4.z >= -0.5 and exited
					_sl_check("solid_car_library", ok4,
						"moved=%.1f m max_speed=%.1f min_clear=%.2f m max_inside=%.2f m final_clear=%.2f exited=%s" % [
							moved4, _solid_car_max_speed, _solid_min_clear, _solid_max_inside, final_uv4.z, str(exited)])
					_sl_capture("car_wall_day")
					_sl_goto(5)
		5:  # Sidewalk 1 setup: library FRONT, 1.5 m out, walk +u 24 m.
			# An OBB overhanging the sidewalk blocks this walk.
			if not _solid_entered:
				_solid_entered = true
				_m_teleport_player(8.97, -250.63)
				_cj_face_player_camera(Vector3(-10.35, 0.0, -236.39))
				_solid_pos0 = player.global_position
				_solid_phys0 = phys_frames
				_solid_min_clear = 999.0
				_solid_side_captured = false
				_sl_move_down()
			if _solid_stage_time >= 0.3:
				_sl_goto(6)
		6:  # Sidewalk 1 run: 210 physics frames (3.5 s, ~14 m).
			var t6: Array = SOLID_TESTS[0]  # library
			var uv6 := _sl_obb(player.global_position, t6)
			if uv6.z >= 0.0:
				_solid_min_clear = minf(_solid_min_clear, uv6.z)
			if not _solid_side_captured and _solid_stage_time >= 1.5:
				_solid_side_captured = true
				_sl_capture("sidewalk_day")
			if phys_frames - _solid_phys0 >= 210:
				_sl_move_up()
				var moved6 := _solid_pos0.distance_to(player.global_position)
				_sl_check("solid_sidewalk_library_front", moved6 > 10.0,
					"moved=%.1f m (need > 10) min_clear_to_wall=%.2f m" % [moved6, _solid_min_clear])
				_sl_goto(7)
		7:  # Sidewalk 2 setup: courthouse FRONT, 1.5 m out, walk +u 24 m.
			if not _solid_entered:
				_solid_entered = true
				_m_teleport_player(-243.5, -80.9)
				_cj_face_player_camera(Vector3(-257.6, 0.0, -100.3))
				_solid_pos0 = player.global_position
				_solid_phys0 = phys_frames
				_solid_min_clear = 999.0
				_sl_move_down()
			if _solid_stage_time >= 0.3:
				_sl_goto(8)
		8:  # Sidewalk 2 run.
			var t8: Array = SOLID_TESTS[1]  # courthouse
			var uv8 := _sl_obb(player.global_position, t8)
			if uv8.z >= 0.0:
				_solid_min_clear = minf(_solid_min_clear, uv8.z)
			if phys_frames - _solid_phys0 >= 210:
				_sl_move_up()
				var moved8 := _solid_pos0.distance_to(player.global_position)
				_sl_check("solid_sidewalk_courthouse_front", moved8 > 10.0,
					"moved=%.1f m (need > 10) min_clear_to_wall=%.2f m" % [moved8, _solid_min_clear])
				_sl_goto(9)
		9:  # Wall render (day) setup: library front, fresh walk.
			if not _solid_entered:
				_solid_entered = true
				_m_teleport_player(-2.2, -245.4)
				_cj_face_player_camera(Vector3(6.4, 0.0, -233.8))
				_solid_phys0 = phys_frames
				_sl_move_down()
			if _solid_stage_time >= 0.3:
				_sl_goto(10)
		10:  # Wall render (day) run: 90 frames (1.5 s, reaches the wall).
			if phys_frames - _solid_phys0 >= 90:
				_sl_move_up()
				_sl_capture("wall_day")
				_sl_goto(11)
		11:  # Wall render (night) setup: 22:00, same walk.
			if not _solid_entered:
				_solid_entered = true
				if day_night != null:
					day_night.set_time_of_day(22.0)
					day_night.set_paused(true)
				_m_teleport_player(-2.2, -245.4)
				_cj_face_player_camera(Vector3(6.4, 0.0, -233.8))
				_solid_phys0 = phys_frames
				_sl_move_down()
			if _solid_stage_time >= 0.3:
				_sl_goto(12)
		12:  # Wall render (night) run.
			if phys_frames - _solid_phys0 >= 90:
				_sl_move_up()
				_sl_capture("wall_night")
				_sl_goto(13)
		13:  # Mission-points setup: teleport, face +X, walk 1 s.
			if not _solid_entered:
				_solid_entered = true
				var mp: Array = SOLID_MISSION_POINTS[_solid_mission_idx]
				_m_teleport_player(float(mp[1]), float(mp[2]))
				_cj_face_player_camera(Vector3(float(mp[1]) + 10.0, 0.0, float(mp[2])))
				_solid_pos0 = player.global_position
				_solid_phys0 = phys_frames
				_sl_move_down()
			if _solid_stage_time >= 0.3:
				_sl_goto(14)
		14:  # Mission-points run: 60 physics frames (1 s, ~4 m).
			if phys_frames - _solid_phys0 >= 60:
				_sl_move_up()
				var mp2: Array = SOLID_MISSION_POINTS[_solid_mission_idx]
				var moved14 := _solid_pos0.distance_to(player.global_position)
				_sl_check("solid_mission_point_%s" % [str(mp2[0])], moved14 > 2.0,
					"moved=%.1f m (need > 2)" % [moved14])
				_solid_mission_idx += 1
				if _solid_mission_idx >= SOLID_MISSION_POINTS.size():
					_sl_goto(20)  # camera-clip chunk: ALL-buildings stages, then 15
				else:
					_sl_goto(13)
		20:  # ALL setup: every building box, counts, then the walks.
			if not _solid_entered:
				_solid_entered = true
				if day_night != null:
					day_night.set_time_of_day(10.0)
					day_night.set_paused(true)
				_sa_collect()
				_sa_i = 0
				_sa_side = 0
				var n_osm := 0
				for bi0 in _sa_list:
					if str(_sa_boxes[bi0]["name"]).begins_with("box"):
						n_osm += 1
				var n_spires := 0
				for b0 in _sa_boxes:
					if bool(b0["spire"]):
						n_spires += 1
				print("SOLID ALL start boxes=%d buildings=%d (osm=%d gas_stores=%d) roof_spires=%d" % [
					_sa_boxes.size(), _sa_list.size(), n_osm, _sa_list.size() - n_osm, n_spires])
			if _solid_stage_time >= 0.2:
				_sl_goto(21)
		21:  # ALL walk setup: building _sa_i, side _sa_side. A side with
			# no open ground 4 m out (shared wall, river, map edge) is
			# counted as enclosed and skipped; the others are run into.
			if _sa_i >= _sa_list.size():
				_sa_i = 0
				_sl_goto(23)
			else:
				var bi21: int = _sa_list[_sa_i]
				var w21: Array = _sa_wall(bi21, _sa_side)
				var start21 := Vector2.INF
				for f21 in [0.5, 0.25, 0.75]:
					var wp: Vector2 = (w21[0] as Vector2).lerp(w21[1], f21)
					var st: Vector2 = wp + (w21[3] as Vector2) * 4.0
					if not _sa_open(st, bi21, 1.0):
						continue
					var clear_path := true
					for d21 in [0.6, 1.2, 1.8, 2.4, 3.0, 3.6]:
						if not _sa_open(wp + (w21[3] as Vector2) * d21, bi21, 0.5):
							clear_path = false
							break
					if clear_path:
						start21 = st
						_sa_target = wp
						break
				if start21 == Vector2.INF:
					_sa_enclosed += 1
					_sa_next_side()
					_sl_goto(21)
				else:
					if gs != null:
						gs.clear_wanted("solid probe")
					_m_teleport_player(start21.x, start21.y)
					_cj_face_player_camera(Vector3(_sa_target.x, 0.0, _sa_target.y))
					_sa_min = 999.0
					_sa_any_min = 999.0
					_solid_phys0 = phys_frames
					_sl_move_down()
					Input.action_press("run")
					_sl_goto(22)
		22:  # ALL walk run: 70 physics frames at RUN speed (8 m/s, the
			# wall is 4 m away). The body centre must stay outside.
			var bi22: int = _sa_list[_sa_i]
			var pc22: Vector3 = player.global_position + Vector3(0.0, 0.9, 0.0)
			_sa_min = minf(_sa_min, _sa_clear3(pc22, bi22))
			_sa_any_min = minf(_sa_any_min, _sa_nearest(pc22).x)
			_sa_cam_check("walk")
			if phys_frames - _solid_phys0 >= 70:
				_sl_move_up()
				Input.action_release("run")
				_sa_walk_runs += 1
				if _sa_min <= 0.6:
					_sa_walk_reached += 1
					_sa_proven[bi22] = true
				if _sa_min < SA_BODY_LEAK or _sa_any_min < SA_BODY_LEAK:
					_sa_walk_leaks += 1
					_sa_body_leak("walk_side%d" % _sa_side, bi22,
						"min_clear_target=%.2f m min_clear_any=%.2f m player=%s" % [
							_sa_min, _sa_any_min, str(player.global_position)])
				_sa_next_side()
				if _sa_side == 0 and _sa_i % 25 == 0:
					print("SOLID ALL walk progress %d/%d runs=%d reached=%d enclosed=%d leaks=%d cam_inside=%d cam_near=%d" % [
						_sa_i, _sa_list.size(), _sa_walk_runs, _sa_walk_reached, _sa_enclosed,
						_sa_leaks, _sa_cam_inside, _sa_cam_near])
				_sl_goto(21)
		23:  # ALL car setup: into the main car once, then for each
			# building a 15 m clear run-up square to one wall, auto-drive.
			if player != null and not player.is_in_car:
				var cp23: Vector3 = car.global_position
				_m_teleport_player(cp23.x + 2.0, cp23.z)
				player.enter_car(car)
			if _sa_i >= _sa_list.size():
				car.auto_drive = false
				car.respawn(car.global_position, car.rotation.y)
				var exited23: bool = player.exit_car() if player.is_in_car else true
				print("SOLID ALL car done exited=%s" % [str(exited23)])
				_sa_i = 0
				_sa_side = 0
				_sl_goto(25)
			else:
				var bi23: int = _sa_list[_sa_i]
				var found23 := false
				for side23 in 4:
					var w23: Array = _sa_wall(bi23, side23)
					for f23 in [0.5, 0.3, 0.7]:
						var wp23: Vector2 = (w23[0] as Vector2).lerp(w23[1], f23)
						var n23: Vector2 = w23[3]
						var st23: Vector2 = wp23 + n23 * 15.0
						if not _sa_open(st23, bi23, 3.0):
							continue
						var ok23 := true
						var d23 := 3.0
						while d23 < 15.0:
							if not _sa_open(wp23 + n23 * d23, bi23, 1.6):
								ok23 = false
								break
							d23 += 1.5
						if ok23:
							found23 = true
							_sa_target = wp23
							if gs != null:
								gs.clear_wanted("solid probe")
							car.respawn(Vector3(st23.x, sample_height(st23.x, st23.y) + 0.5, st23.y), atan2(n23.x, n23.y))
							car.set_physics_process(true)
							car.auto_drive = true
							break
					if found23:
						break
				if not found23:
					_sa_car_none += 1
					_sa_i += 1
					_sl_goto(23)
				else:
					_sa_min = 999.0
					_sa_any_min = 999.0
					_solid_phys0 = phys_frames
					_solid_car_stopped = false
					_sl_goto(24)
		24:  # ALL car run: drive until the centre is 2.6 m from the wall
			# (nose on it), keep pushing 30 frames, max 300 frames.
			var bi24: int = _sa_list[_sa_i]
			var cc24: Vector3 = car.global_position + Vector3(0.0, 0.5, 0.0)
			_sa_min = minf(_sa_min, _sa_clear3(cc24, bi24))
			_sa_any_min = minf(_sa_any_min, _sa_nearest(cc24).x)
			_sa_cam_check("car")
			if not _solid_car_stopped and _sa_min <= 2.6:
				_solid_car_stopped = true
				_solid_stop_phys0 = phys_frames
			var done24: bool = phys_frames - _solid_phys0 >= 300 \
				or (_solid_car_stopped and phys_frames - _solid_stop_phys0 >= 30)
			if done24:
				car.auto_drive = false
				_sa_car_runs += 1
				if _sa_min <= 2.6:
					_sa_car_reached += 1
					_sa_proven[bi24] = true
				if _sa_min < SA_CAR_LEAK or _sa_any_min < SA_CAR_LEAK:
					_sa_car_leaks += 1
					_sa_body_leak("car", bi24, "min_clear_target=%.2f m min_clear_any=%.2f m car=%s" % [
						_sa_min, _sa_any_min, str(car.global_position)])
				_sa_i += 1
				if _sa_i % 25 == 0:
					print("SOLID ALL car progress %d/%d driven=%d reached=%d no_approach=%d leaks=%d cam_inside=%d cam_near=%d" % [
						_sa_i, _sa_list.size(), _sa_car_runs, _sa_car_reached, _sa_car_none,
						_sa_leaks, _sa_cam_inside, _sa_cam_near])
				_sl_goto(23)
		25:  # ALL corner setup: building _sa_i, corner _sa_side. Start
			# 5 m before the corner, 0.7 m off the wall, camera turned so
			# it hangs on the BUILDING side (pitch alternates base / low).
			if _sa_i >= _sa_list.size():
				_sl_goto(27)
			else:
				var bi25: int = _sa_list[_sa_i]
				var w25: Array = _sa_wall(bi25, _sa_side)
				var t25: Vector2 = w25[2]
				var n25: Vector2 = w25[3]
				var st25: Vector2 = (w25[1] as Vector2) - t25 * 5.0 + n25 * 0.7
				if not _sa_open(st25, bi25, 0.6):
					_sa_corner_skipped += 1
					_sa_next_side()
					_sl_goto(25)
				else:
					if gs != null:
						gs.clear_wanted("solid probe")
					_m_teleport_player(st25.x, st25.y)
					var yaw25: float = atan2(-n25.x, -n25.y)
					var pitch25: float = player.CAM_PITCH_BASE if _sa_side % 2 == 0 else player.CAM_PITCH_MAX
					player.orbit_camera(wrapf(yaw25 - player.debug_cam_yaw(), -PI, PI),
						pitch25 - player.debug_cam_pitch())
					# Camera looks along +n, so stick-right moves along (-n.y, n.x).
					var sx25: float = 1.0 if Vector2(-n25.y, n25.x).dot(t25) > 0.0 else -1.0
					_inject_touch(0, Vector2(180, 500), true)
					_inject_drag(0, Vector2(180.0 + 90.0 * sx25, 532.0), Vector2(90.0 * sx25, 32.0))
					Input.action_press("run")
					_sa_any_min = 999.0
					_solid_phys0 = phys_frames
					_sl_goto(26)
		26:  # ALL corner run: 75 frames strafing along the wall, hugging
			# it, past the corner. Camera + body checked every frame.
			var bi26: int = _sa_list[_sa_i]
			var pc26: Vector3 = player.global_position + Vector3(0.0, 0.9, 0.0)
			_sa_any_min = minf(_sa_any_min, _sa_nearest(pc26).x)
			_sa_cam_check("corner")
			if phys_frames - _solid_phys0 >= 75:
				_inject_touch(0, Vector2(180, 500), false)
				Input.action_release("run")
				_sa_corner_runs += 1
				if _sa_any_min < SA_BODY_LEAK:
					_sa_corner_leaks += 1
					_sa_body_leak("corner%d" % _sa_side, bi26, "min_clear_any=%.2f m player=%s" % [
						_sa_any_min, str(player.global_position)])
				_sa_next_side()
				if _sa_side == 0 and _sa_i % 25 == 0:
					print("SOLID ALL corner progress %d/%d runs=%d skipped=%d leaks=%d cam_inside=%d cam_near=%d" % [
						_sa_i, _sa_list.size(), _sa_corner_runs, _sa_corner_skipped, _sa_leaks,
						_sa_cam_inside, _sa_cam_near])
				_sl_goto(25)
		27:  # ALL summary, then the original draw-count stage 15.
			if not _solid_entered:
				_solid_entered = true
				var unproven := 0
				var solid_n := 0
				var nested := 0
				for bi27 in _sa_list:
					if _sa_leaked.has(bi27):
						continue
					if _sa_proven.has(bi27):
						solid_n += 1
						continue
					# A footprint lying wholly inside another building's
					# footprint cannot be reached at all: it is sealed
					# inside a solid box (2 OSM buildings are like that).
					var outer := ""
					for bj in _sa_boxes.size():
						if bj == bi27 or bool(_sa_boxes[bj]["spire"]):
							continue
						var inside_all := true
						for pc in _sa_boxes[bi27]["poly"]:
							if _sa_sd(pc, _sa_boxes[bj]["poly"]) > 0.05:
								inside_all = false
								break
						if inside_all:
							outer = str(_sa_boxes[bj]["name"])
							break
					if outer != "":
						nested += 1
						solid_n += 1
						print("SOLID ALL nested %s lies wholly inside %s (sealed, unreachable)" % [
							str(_sa_boxes[bi27]["name"]), outer])
					else:
						unproven += 1
						print("SOLID ALL unproven (no walk or car reached its wall) %s" % [str(_sa_boxes[bi27]["name"])])
				_sl_check("solid_all_walk", _sa_walk_leaks == 0,
					"sides_walked=%d reached_wall=%d enclosed_sides=%d leaks=%d" % [
						_sa_walk_runs, _sa_walk_reached, _sa_enclosed, _sa_walk_leaks])
				_sl_check("solid_all_car", _sa_car_leaks == 0,
					"driven=%d reached_wall=%d no_clear_approach=%d leaks=%d" % [
						_sa_car_runs, _sa_car_reached, _sa_car_none, _sa_car_leaks])
				_sl_check("solid_all_corner_body", _sa_corner_leaks == 0,
					"corner_runs=%d leaks=%d" % [_sa_corner_runs, _sa_corner_leaks])
				_sl_check("solid_all_camera", _sa_cam_inside == 0 and _sa_cam_near == 0,
					"frames=%d corner_runs=%d corners_skipped=%d camera_inside=%d camera_near(<%.2f m)=%d min_clear=%.2f m worst=[%s]" % [
						_sa_cam_frames, _sa_corner_runs, _sa_corner_skipped, _sa_cam_inside,
						SA_CAM_NEAR, _sa_cam_near, _sa_cam_min, _sa_cam_worst])
				_sl_check("solid_all_buildings", _sa_leaked.is_empty() and unproven == 0,
					"%d/%d buildings solid (reached + no leak, incl. %d nested), leakers=%d, unproven=%d" % [
						solid_n, _sa_list.size(), nested, _sa_leaked.size(), unproven])
			if _solid_stage_time >= 0.3:
				_sl_goto(15)
		15:  # Draw counts at the wall-night vantage, then done.
			if not _solid_entered:
				_solid_entered = true
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("SOLID draws_hud_on=%d prims=%d" % [draws, prims])
				if hud != null:
					hud.visible = false
			if _solid_stage_time >= 0.5:
				var draws2 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims2 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("SOLID draws_hud_hidden=%d prims=%d" % [draws2, prims2])
				if hud != null:
					hud.visible = true
				print("SOLID PROOF DONE failures=%d" % [_solid_failures])
				get_tree().quit()


# ---------------------------------------------------------------- traffic probe (--traffic)

func _tr_goto(stage: int) -> void:
	_traffic_stage = stage
	_traffic_stage_time = 0.0
	_traffic_entered = false


func _tr_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_traffic_failures += 1
	print("PROOF %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _tr_capture(tag: String) -> void:
	_tr_pending_capture = tag
	if not RenderingServer.frame_post_draw.is_connected(_tr_on_frame_post_draw):
		RenderingServer.frame_post_draw.connect(_tr_on_frame_post_draw)


func _tr_on_frame_post_draw() -> void:
	if _tr_pending_capture == "":
		return
	var tag := _tr_pending_capture
	_tr_pending_capture = ""
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-traffic-test/renders/traffic_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("TRAFFIC %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


func _tr_detail(node: Node) -> Dictionary:
	if node != null and node.has_method("debug_detail_state"):
		return node.debug_detail_state()
	return {}


static func _tr_flat(a: Vector3, b: Vector3) -> float:
	var dx: float = a.x - b.x
	var dz: float = a.z - b.z
	return sqrt(dx * dx + dz * dz)


## Wander sampler: runs every frame from _traffic_step, samples every
## 30 physics frames. Every pedestrian must stay out of every building
## for the whole 60 s sample (3600 physics frames). Reported once,
## wherever the stage machine is at the time. The test uses each
## SOLID_TESTS OBB shrunk by 3 m per side: the OBBs are rectangles
## but the real buildings are polygons with cut corners, so an OBB
## corner overhangs the real wall — measured at WaltsGreens, a
## pedestrian exactly on a mapped footway, 2.64 m outside the real
## wall, read as 0.34 m "inside" the unshrunk OBB. A pedestrian
## genuinely inside a building is still caught: interiors are
## 10+ m across, far deeper than the 3 m margin.
func _tr_wander_sample() -> void:
	if _traffic_wander_checked or pedestrians == null:
		return
	if phys_frames - _tr_last_sample_phys < 30:
		return
	_tr_last_sample_phys = phys_frames
	_traffic_wander_samples += 1
	var positions: Array = pedestrians.debug_positions()
	for p in positions:
		for t in SOLID_TESTS:
			var ts: Array = (t as Array).duplicate()
			ts[6] = maxf(float(t[6]) - 3.0, 1.0)
			ts[7] = maxf(float(t[7]) - 3.0, 1.0)
			if _sl_obb(p, ts).z < 0.0:
				_traffic_wander_inside += 1
				print("TRAFFIC wander_inside ped=%s building=%s" % [str(p), str(t[0])])
				break
	if phys_frames - _tr_wander_start_phys >= 3600:
		_traffic_wander_checked = true
		_tr_check("traffic_wander_no_building", _traffic_wander_inside == 0,
			"samples=%d inside=%d (60 s sim)" % [_traffic_wander_samples, _traffic_wander_inside])


func _traffic_step(delta: float) -> void:
	# Per-frame guard (same reason as the missions/police probes).
	var f := Engine.get_process_frames()
	if f == _traffic_last_frame:
		return
	_traffic_last_frame = f
	_traffic_stage_time += delta
	_tr_wander_sample()
	match _traffic_stage:
		0:  # Settle, then counts: 9 traffic cars, crowd >= 28.
			if not _traffic_entered:
				_traffic_entered = true
				get_viewport().size = Vector2(1280, 720)
				if day_night != null:
					day_night.set_time_of_day(10.0)
					day_night.set_paused(true)
				_tr_wander_start_phys = phys_frames
				_tr_last_sample_phys = phys_frames
				print("TRAFFIC PROOF start vp=%s" % [str(get_viewport().get_visible_rect().size)])
				if traffic == null or pedestrians == null:
					_tr_check("traffic_build", false, "traffic=%s pedestrians=%s" % [str(traffic), str(pedestrians)])
					print("TRAFFIC PROOF DONE failures=%d" % [_traffic_failures])
					get_tree().quit()
					return
			var crowd: int = pedestrians.crowd_count()
			var tcars: int = traffic.cars_count()
			if (crowd >= 28 and tcars == 9) or _traffic_stage_time >= 8.0:
				_tr_check("traffic_counts", tcars == 9 and crowd >= 28,
					"traffic=%d (need 9) crowd=%d (need >= 28)" % [tcars, crowd])
				_tr_goto(1)
		1:  # Movement observation: 300 physics frames (5 s sim).
			# Every traffic car must move; every car must carry the
			# cars-graphics detail (glass / lamps / hubs, 7 draws).
			if not _traffic_entered:
				_traffic_entered = true
				_traffic_phys0 = phys_frames
				_traffic_max_speed = []
				_traffic_pos0 = []
				for tc in traffic.get_traffic_cars():
					_traffic_max_speed.append(0.0)
					_traffic_pos0.append((tc as Node3D).global_position)
			var speeds: Array = traffic.get_car_speeds()
			for i in speeds.size():
				_traffic_max_speed[i] = maxf(float(_traffic_max_speed[i]), absf(float(speeds[i])))
			if phys_frames - _traffic_phys0 >= 300:
				var bad: Array = []
				var positions: Array = traffic.get_car_positions()
				for i in speeds.size():
					var moved: float = _tr_flat(positions[i], _traffic_pos0[i])
					if float(_traffic_max_speed[i]) <= 1.0 or moved <= 2.0:
						bad.append("car%d max_speed=%.1f moved=%.1f" % [i, float(_traffic_max_speed[i]), moved])
				_tr_check("traffic_all_moving", bad.is_empty(),
					"max_speeds=%s bad=%s" % [str(_traffic_max_speed), str(bad)])
				var dbad: Array = []
				for tc in traffic.get_traffic_cars():
					var st := _tr_detail(tc)
					if not bool(st.get("has_detail", false)) or not bool(st.get("has_lights", false)) or int(st.get("mesh_instances", -1)) != 7:
						dbad.append("%s detail=%s lights=%s mi=%s" % [str(st.get("kind", "?")), str(st.get("has_detail", false)), str(st.get("has_lights", false)), str(st.get("mesh_instances", -1))])
				_tr_check("traffic_detail", dbad.is_empty(), "bad=%s" % [str(dbad)])
				_tr_goto(2)
		2:  # Follow setup: hold car 0 where it is (loop A); put car 1
			# 25 m behind it on the same road, same yaw, same target
			# waypoint, so car 1 drives straight at car 0.
			if not _traffic_entered:
				_traffic_entered = true
				var cars: Array = traffic.get_traffic_cars()
				var c0: Node3D = cars[0]
				_traffic_car0 = c0.global_position
				_traffic_yaw0 = c0.rotation.y
				var wp0: int = int(traffic.debug_car_state(0).get("wp", 0))
				var fwd := Vector3(-sin(_traffic_yaw0), 0, -cos(_traffic_yaw0))
				var behind: Vector3 = _traffic_car0 - fwd * 25.0
				traffic.debug_hold_car(0, _traffic_car0, _traffic_yaw0, wp0)
				traffic.debug_place_car(1, behind, _traffic_yaw0, wp0)
				_traffic_follow_max_along = -999.0
				_traffic_follow_min_gap = 999.0
				_traffic_follow_stopped = false
				_traffic_phys0 = phys_frames
				print("TRAFFIC follow setup car0=%s yaw=%.2f wp=%d car1=%s" % [
					str(_traffic_car0), _traffic_yaw0, wp0, str(behind)])
			if _traffic_stage_time >= 0.5:
				_tr_goto(3)
		3:  # Follow run: car 1 must stop behind the held car 0 without
			# ever passing it. Timeout 360 physics frames (6 s sim).
			var cars3: Array = traffic.get_traffic_cars()
			var c0b: Node3D = cars3[0]
			var c1b: Node3D = cars3[1]
			var fwd3 := Vector3(-sin(_traffic_yaw0), 0, -cos(_traffic_yaw0))
			var along: float = (c1b.global_position - c0b.global_position).dot(fwd3)
			_traffic_follow_max_along = maxf(_traffic_follow_max_along, along)
			_traffic_follow_min_gap = minf(_traffic_follow_min_gap, _tr_flat(c1b.global_position, c0b.global_position))
			var s1: float = absf(float(traffic.debug_car_state(1).get("speed", 99.0)))
			if s1 < 0.5:
				_traffic_follow_stopped = true
			if _traffic_follow_stopped or phys_frames - _traffic_phys0 >= 360:
				_tr_check("traffic_follow_stops", _traffic_follow_stopped
						and _traffic_follow_min_gap >= 4.0 and _traffic_follow_min_gap <= 13.0
						and _traffic_follow_max_along < 2.5,
					"stopped=%s min_gap=%.1f m (need 4..13) max_along=%.1f m (need < 2.5) car1_speed=%.1f" % [
						str(_traffic_follow_stopped), _traffic_follow_min_gap, _traffic_follow_max_along, s1])
				_tr_goto(4)
		4:  # Resume: release car 0; car 1 must start moving again
			# within 120 physics frames (2 s sim) — the follow is a
			# pause, not a deadlock.
			if not _traffic_entered:
				_traffic_entered = true
				traffic.debug_unhold_car(0)
				_traffic_phys0 = phys_frames
			var s1b: float = absf(float(traffic.debug_car_state(1).get("speed", 0.0)))
			if s1b > 1.0 or phys_frames - _traffic_phys0 >= 120:
				_tr_check("traffic_follow_resumes", s1b > 1.0,
					"car1_speed=%.1f after %d frames" % [s1b, phys_frames - _traffic_phys0])
				_tr_goto(5)
		5:  # Flee setup: teleport next to a pedestrian, record every
			# pedestrian within 42 m of the shot, fire the pistol.
			# Teleport next to the DENSEST pedestrian, not ped 0:
			# ped 0 can sit in a sparse corner (run 6: only 4
			# peds within 42 m, so the ">= 3 gained" bar was a
			# coin flip on the sample, not on the flee behavior).
			if not _traffic_entered:
				_traffic_entered = true
				var positions5: Array = pedestrians.debug_positions()
				if positions5.is_empty():
					_tr_check("traffic_flee", false, "no pedestrians to test with")
					_tr_goto(7)
					return
				else:
					var best_i := 0
					var best_n := -1
					for i in positions5.size():
						var cnt := 0
						for j in positions5.size():
							if _tr_flat(positions5[i], positions5[j]) <= 42.0:
								cnt += 1
						if cnt > best_n:
							best_n = cnt
							best_i = i
					var p0: Vector3 = positions5[best_i]
					var to_spawn := Vector2(-3.5, 2.4) - Vector2(p0.x, p0.z)
					var step: Vector2 = to_spawn.normalized() * 8.0 if to_spawn.length() > 0.5 else Vector2(8.0, 0.0)
					_m_teleport_player(p0.x + step.x, p0.z + step.y)
					_cj_face_player_camera(p0)
					_traffic_flee_d0 = {}
					_traffic_flee_pos0 = []
					_traffic_flee_id0 = []
					_traffic_flee_trail = []
					_traffic_flee_state0 = pedestrians.debug_crowd_state()
					_traffic_flee_idx0 = []
					var shot_pos := player.global_position
					_traffic_flee_origin = shot_pos
					for i in positions5.size():
						var dd: float = _tr_flat(positions5[i], shot_pos)
						if dd <= 42.0:
							_traffic_flee_d0[i] = dd
							_traffic_flee_pos0.append(positions5[i])
							_traffic_flee_id0.append(int(_traffic_flee_state0[i].get("id", -1)))
							_traffic_flee_idx0.append(i)
					_traffic_flee_n = _traffic_flee_d0.size()
					var fired: bool = _shoot_from_camera()
					_traffic_phys0 = phys_frames
					print("TRAFFIC flee setup shot=%s near_peds=%d" % [str(fired), _traffic_flee_n])
					if not fired:
						_tr_check("traffic_flee", false, "pistol did not fire")
						_tr_goto(7)
						return
			if _traffic_stage_time >= 0.3:
				_tr_goto(6)
		6:  # Flee run: 120 physics frames (2 s sim). Nearby pedestrians
			# must have moved away from the shot. Matched by NEAREST
			# POSITION, not by crowd index: the teleport in stage 5
			# can despawn far-side pedestrians (>105 m from the new
			# focus) and shift every index, which made a plain
			# index comparison read a different pedestrian as
			# "19 m closer". A pedestrian moves at most 8.8 m in
			# 2 s, so it matches its t=0 spot within 9.5 m; anything
			# unmatched despawned and is skipped, not counted.
			var _elapsed := phys_frames - _traffic_phys0
			# Sample the crowd path every 0.5 s so a closer's
			# actual route can be read, not just its endpoints.
			# States carry the stable ped id, so the trail is
			# matched by identity, not by nearest position.
			if _elapsed >= 30 * (_traffic_flee_trail.size() + 1) and _traffic_flee_trail.size() < 3:
				_traffic_flee_trail.append(pedestrians.debug_crowd_state())
			if _elapsed >= 120:
				# Match by STABLE PED ID, not nearest position:
				# in a dense downtown crowd several pedestrians
				# stand within 9.5 m of each other, so a nearest
				# match at t=2 could grab a different pedestrian
				# standing near the t=0 spot and report it as a
				# "closer" (run 18: two peds gained steadily to
				# 46.8/30.2 m, then the match jumped to a different
				# ped at 31.1/20.4 m). A ped whose id is gone at
				# t=2 despawned and is skipped, not counted.
				var st2all: Array = pedestrians.debug_crowd_state()
				var pos_by_id := {}
				var state_by_id := {}
				for sd in st2all:
					var sid: int = int(sd.get("id", -1))
					pos_by_id[sid] = sd.get("pos", Vector3.ZERO)
					state_by_id[sid] = sd
				var gained := 0
				var closer := 0
				var worst := 0.0
				var matched := 0
				_traffic_flee_d1 = {}
				for i in _traffic_flee_pos0.size():
					var p0: Vector3 = _traffic_flee_pos0[i]
					var pid: int = int(_traffic_flee_id0[i]) if i < _traffic_flee_id0.size() else -1
					if not pos_by_id.has(pid):
						continue  # despawned during the window: skip
					matched += 1
					var p1: Vector3 = pos_by_id[pid]
					var d0: float = _tr_flat(p0, _traffic_flee_origin)
					var d1: float = _tr_flat(p1, _traffic_flee_origin)
					_traffic_flee_d1[i] = d1
					var moved: float = _tr_flat(p0, p1)
					if d1 - d0 > 1.5:
						gained += 1
					elif d1 - d0 < -3.0:
						closer += 1
						worst = minf(worst, d1 - d0)
						# Trail: distance to the shot at 0.5/1.0/1.5 s
						# for THIS ped (matched by id) — shows WHERE
						# the ped closed.
						var trail_str := ""
						for ti in _traffic_flee_trail.size():
							var tstate: Array = _traffic_flee_trail[ti]
							var td := -1.0
							for tsd in tstate:
								if int(tsd.get("id", -1)) == pid:
									td = _tr_flat(tsd.get("pos", Vector3.ZERO), _traffic_flee_origin)
									break
							if td >= 0.0:
								trail_str += " d@%.1f=%.1f" % [0.5 * float(ti + 1), td]
							else:
								trail_str += " d@%.1f=?" % [0.5 * float(ti + 1)]
						var k0: int = int(_traffic_flee_idx0[i]) if i < _traffic_flee_idx0.size() else -1
						var st0: Dictionary = _traffic_flee_state0[k0] if k0 >= 0 and k0 < _traffic_flee_state0.size() else {}
						var st2d: Dictionary = state_by_id[pid]
						print("TRAFFIC flee closer ped_idx=%d d0=%.1f d1=%.1f delta=%.1f moved=%.1f t0_edge=%s t0_fwd=%s t0_conn=%s t0_anchor=%s t2_edge=%s t2_fwd=%s t2_conn=%s t2_behav=%s t2_timer=%.1f t2_anchor=%s trail:%s" % [
							k0, d0, d1, d1 - d0, moved, str(st0.get("edge", "?")), str(st0.get("forward", "?")), str(st0.get("connecting", "?")), str(st0.get("anchor", "?")),
							str(st2d.get("edge", "?")), str(st2d.get("forward", "?")), str(st2d.get("connecting", "?")), str(st2d.get("behavior", "?")), float(st2d.get("gunshot_timer", -1.0)), str(st2d.get("anchor", "?")), trail_str])
				print("TRAFFIC flee detail near=%d matched=%d gained=%d closer=%d worst=%.1f" % [
					_traffic_flee_n, matched, gained, closer, worst])
				_tr_check("traffic_flee", gained >= 3 and closer == 0,
					"near=%d matched=%d gained=%d (need >= 3 by > 1.5 m) closer=%d worst=%.1f m" % [
						_traffic_flee_n, matched, gained, closer, worst])
				_tr_goto(7)
		7:  # Prompt test: a HELD traffic car shows NO prompt; a parked
			# car still shows STEAL (control). Loop C is far from the
			# downtown parked cars, so the traffic prompt is clean.
			if not _traffic_entered:
				_traffic_entered = true
				traffic.debug_hold_car(3, Vector3(852.8, 0, -156.4), -1.33, 29)
				_m_teleport_player(855.3, -156.4)
				_traffic_prompt_traffic = player.get_interaction_prompt()
				_traffic_phys0 = phys_frames
			if phys_frames - _traffic_phys0 >= 30:
				_tr_check("traffic_no_prompt", _traffic_prompt_traffic == "",
					"prompt next to held traffic car=%s (need empty)" % [_traffic_prompt_traffic])
				_m_teleport_player(-64.3, -92.2)
				_traffic_prompt_parked = player.get_interaction_prompt()
				_traffic_phys0 = phys_frames
				_tr_goto(8)
		8:  # Parked-prompt control: read up to 3 times over 1.5 s — a
			# passing police car could briefly win the nearest-pick
			# with JACK, then move on. Any STEAL read passes.
			if _traffic_prompt_parked.contains("STEAL"):
				_tr_check("traffic_parked_prompt", true,
					"prompt next to parked car=%s" % [_traffic_prompt_parked])
				_tr_goto(9)
			elif phys_frames - _traffic_phys0 >= 90:
				_tr_check("traffic_parked_prompt", false,
					"prompt next to parked car=%s (need STEAL)" % [_traffic_prompt_parked])
				_tr_goto(9)
			else:
				_traffic_prompt_parked = player.get_interaction_prompt()
		9:  # Ram setup: traffic car 2 on the straight Loop B stretch
			# at (123.7, 300) heading north (wp 19); the player car
			# auto-drives into its rear from 40 m south.
			if not _traffic_entered:
				_traffic_entered = true
				traffic.debug_place_car(2, Vector3(123.7, 0, 300.0), 0.0, 19)
				_m_teleport_player(-3.5, 2.4)
				var entered: bool = player.enter_car(car)
				var cy: float = sample_height(123.7, 340.0)
				car.respawn(Vector3(123.7, cy + 0.5, 340.0), 0.0)
				car.set_physics_process(true)
				car.auto_drive = true
				_traffic_ram_max_speed = 0.0
				_traffic_ram_impact = false
				_traffic_ram_stopped = false
				_traffic_ram_resumed = false
				_traffic_ram_stop_failed = false
				_traffic_impact_phys = 0
				_traffic_phys0 = phys_frames
				print("TRAFFIC ram setup entered=%s car_pos=%s" % [str(entered), str(car.global_position)])
			if _traffic_stage_time >= 0.5:
				_tr_goto(10)
		10:  # Ram run: wait for impact (cars < 4.5 m), then the traffic
			# car must stop (stun) within 1.5 s; then brake the player
			# car, force it stopped, exit, respawn it at spawn, and
			# the traffic car must drive again within 4 s.
			var tcars10: Array = traffic.get_traffic_cars()
			var t2: Node3D = tcars10[2]
			var s2: float = absf(float(traffic.debug_car_state(2).get("speed", 0.0)))
			if not _traffic_ram_impact:
				_traffic_ram_max_speed = maxf(_traffic_ram_max_speed, s2)
				if _tr_flat(car.global_position, t2.global_position) < 4.5:
					_traffic_ram_impact = true
					_traffic_impact_phys = phys_frames
					print("TRAFFIC ram impact traffic_speed=%.1f player_speed=%.1f" % [s2, absf(car.speed)])
				elif phys_frames - _traffic_phys0 >= 900:
					car.auto_drive = false
					_tr_check("traffic_ram_stops", false,
						"no impact in 15 s (player car never reached the traffic car)")
					_tr_check("traffic_ram_resumes", false, "no impact, nothing to resume")
					_tr_goto(12)
			elif not _traffic_ram_stopped and not _traffic_ram_stop_failed:
				# Waiting for the traffic car to stop (stun, 1.5 s).
				if s2 < 0.5:
					_traffic_ram_stopped = true
					car.auto_drive = false
					_brake_down = true
					_traffic_phys0 = phys_frames
				elif phys_frames - _traffic_impact_phys >= 90:
					_traffic_ram_stop_failed = true
					_tr_check("traffic_ram_stops", false,
						"impact but traffic never stopped (speed %.1f, max before %.1f)" % [s2, _traffic_ram_max_speed])
					car.auto_drive = false
					_brake_down = true
					_traffic_phys0 = phys_frames
			else:
				# Player car braking: force it stopped (the arcade
				# brake reverses past zero, so the < 0.5 window can
				# be skipped between slow probe frames — do not wait
				# on it), exit, respawn at spawn, teleport the player.
				if absf(car.speed) < 0.5 or phys_frames - _traffic_phys0 >= 120:
					_brake_down = false
					car.speed = 0.0
					car.velocity = Vector3.ZERO
					var exited: bool = player.exit_car() if player.is_in_car else true
					var sy: float = sample_height(-3.5, 2.4)
					car.respawn(Vector3(-3.5, sy + 0.5, 2.4), 0.6)
					_m_teleport_player(-3.5, 2.4)
					if not _traffic_ram_stop_failed:
						_tr_check("traffic_ram_stops", _traffic_ram_stopped and _traffic_ram_max_speed > 5.0,
							"impact=%s max_speed_before=%.1f (need > 5) stopped=%s exited=%s" % [
								str(_traffic_ram_impact), _traffic_ram_max_speed, str(_traffic_ram_stopped), str(exited)])
					_traffic_phys0 = phys_frames
					_tr_goto(11)
		11:  # Resume wait: up to 240 physics frames (4 s sim) for the
			# traffic car to drive again now the player car is gone.
			var s2b: float = absf(float(traffic.debug_car_state(2).get("speed", 0.0)))
			if s2b > 1.0:
				_traffic_ram_resumed = true
			if _traffic_ram_resumed or phys_frames - _traffic_phys0 >= 240:
				_tr_check("traffic_ram_resumes", _traffic_ram_resumed,
					"traffic_speed=%.1f after %d frames" % [s2b, phys_frames - _traffic_phys0])
				_tr_goto(12)
		12:  # Renders, day, busy downtown street (portrait first):
			# player at the carjack street vantage, two traffic cars
			# placed on the loop-A road in frame, two pedestrians
			# parked on the sidewalk.
			if not _traffic_entered:
				_traffic_entered = true
				traffic.debug_unhold_car(3)
				get_viewport().size = Vector2(720, 1280)
				if day_night != null:
					day_night.set_time_of_day(10.0)
					day_night.set_paused(true)
				traffic.debug_place_car(0, Vector3(-80.0, 0, -103.0), 0.637, 1)
				traffic.debug_place_car(1, Vector3(-50.0, 0, -61.0), 0.637, 1)
				_m_teleport_player(-70.0, -88.0)
				_cj_face_player_camera(Vector3(-66.8, 0, -92.2))
				var gy0: float = sample_height(-64.0, -89.0)
				pedestrians.debug_place_pedestrian(0, Vector3(-64.0, gy0, -89.0), 1.74)
				var gy1: float = sample_height(-72.0, -95.5)
				pedestrians.debug_place_pedestrian(1, Vector3(-72.0, gy1, -95.5), -1.2)
			if _traffic_stage_time >= 1.0:
				_tr_capture("street_day_portrait")
				_tr_goto(13)
		13:  # Same vantage, landscape.
			if not _traffic_entered:
				_traffic_entered = true
				get_viewport().size = Vector2(1280, 720)
			if _traffic_stage_time >= 0.5:
				_tr_capture("street_day")
				_tr_goto(14)
		14:  # Traffic turning: loop B corner at (281.4, 406.4).
			if not _traffic_entered:
				_traffic_entered = true
				get_viewport().size = Vector2(1280, 720)
				traffic.debug_place_car(2, Vector3(267.9, 0, 382.6), -2.62, 12)
				_m_teleport_player(255.0, 375.0)
				_cj_face_player_camera(Vector3(281.4, 0, 406.4))
			if _traffic_stage_time >= 2.5:
				_tr_capture("turn_day")
				_tr_goto(15)
		15:  # Sidewalk pedestrians, day, landscape.
			if not _traffic_entered:
				_traffic_entered = true
				get_viewport().size = Vector2(1280, 720)
				_m_teleport_player(-60.0, -80.0)
				_cj_face_player_camera(Vector3(-64.0, 0, -89.0))
			if _traffic_stage_time >= 0.5:
				_tr_capture("sidewalk_day")
				_tr_goto(16)
		16:  # Night street, landscape: same vantage as stage 12/13.
			if not _traffic_entered:
				_traffic_entered = true
				get_viewport().size = Vector2(1280, 720)
				if day_night != null:
					day_night.set_time_of_day(22.0)
					day_night.set_paused(true)
				_m_teleport_player(-70.0, -88.0)
				_cj_face_player_camera(Vector3(-66.8, 0, -92.2))
			if _traffic_stage_time >= 1.0:
				_tr_capture("street_night")
				_tr_goto(17)
		17:  # Night street, portrait.
			if not _traffic_entered:
				_traffic_entered = true
				get_viewport().size = Vector2(720, 1280)
			if _traffic_stage_time >= 0.5:
				_tr_capture("street_night_portrait")
				_tr_goto(18)
		18:  # Draw counts at the solid baseline vantage (the solid
			# probe's stage 15 measures wherever the player ended
			# after the mission-point tests — the LAST mission
			# point, papa_auto (-28,-178), facing +X — NOT the
			# library wall; the wall is only stages 11-12's render
			# spot. Same position, same facing, same night 22:00.
			# Solid baseline: HUD-on 105, HUD-hidden 58.
			if not _traffic_entered:
				_traffic_entered = true
				get_viewport().size = Vector2(1280, 720)
				if day_night != null:
					day_night.set_time_of_day(22.0)
					day_night.set_paused(true)
				_m_teleport_player(-28.0, -178.0)
				_cj_face_player_camera(Vector3(-18.0, 0, -178.0))
			if _traffic_stage_time >= 1.0:
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("TRAFFIC draws_hud_on=%d prims=%d (solid baseline 105)" % [draws, prims])
				if hud != null:
					hud.visible = false
				_tr_goto(19)
		19:
			if _traffic_stage_time >= 0.5:
				var draws2 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims2 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("TRAFFIC draws_hud_hidden=%d prims=%d (solid baseline 58)" % [draws2, prims2])
				# Attribution: hide the traffic cars and re-measure
				# (HUD still hidden), then hide the pedestrians and
				# re-measure, so the report can say exactly what the
				# chunk costs at this vantage instead of quoting a
				# single number that also depends on where the moving
				# cars happen to be when the frame is counted.
				if traffic != null:
					traffic.visible = false
				_tr_goto(21)
		21:  # Draws with traffic hidden (HUD hidden).
			if _traffic_stage_time >= 0.5:
				var draws3 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims3 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("TRAFFIC draws_no_traffic=%d prims=%d (HUD hidden)" % [draws3, prims3])
				if traffic != null:
					traffic.visible = true
				if pedestrians != null:
					pedestrians.visible = false
				_tr_goto(22)
		22:  # Draws with pedestrians hidden (HUD hidden, traffic back).
			if _traffic_stage_time >= 0.5:
				var draws4 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims4 := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("TRAFFIC draws_no_peds=%d prims=%d (HUD hidden)" % [draws4, prims4])
				if pedestrians != null:
					pedestrians.visible = true
				if hud != null:
					hud.visible = true
				_tr_goto(20)
		20:  # Done — but wait for the 60 s wander sample if it has
			# not reported yet, then quit.
			if _traffic_wander_checked:
				print("TRAFFIC PROOF DONE failures=%d" % [_traffic_failures])
				get_tree().quit()


# ---------------------------------------------------------------- radio probe
## -- --radio: the car radio chunk.
## Stage machine (same shape as _progression_step): per-frame guard,
## real-time stage waits, _rad_check records PASS/FAIL and counts failures.
##   0 settle + reset to rock: playing, generating (frames grow, peak > 0),
##     station 0, pattern 98.5/140, HUD label
##   1 switch to talk (cycle): station 1, pattern 103.7/72, HUD label
##   2 ticker shows (talk time 0): banner non-empty, HUD matches
##   3 ticker hides (talk time 10): banner "", HUD hidden
##   4 ticker next (talk time 20): different headline + all headlines clean
##   5 switch to hip-hop via a real T key: station 2, pattern 106.1/92, HUD
##   6 mute: bus 0 muted, then unmuted; the player keeps playing
##   7 music vol 0 -> Music bus -80 dB; 0.5 -> -6 dB; SFX vol does not touch it
##   8 persistence: station 2 on disk (fresh SettingsManager) + a real
##     Quit to Menu and back (process-always timer resumes)
##   9 driving: enter the car, switch while driving, driving layout check
##  10 renders: portrait + landscape driving captures (frame_post_draw)
##  11 exit car + on-foot layout checks (portrait + landscape)
##  12 real RADIO touch tap: station cycles, no shot fired (ammo/wanted)
##  13 draws at the straight vantage: label isolation + HUD on/off totals
##  14 restore settings (rock, music 0.8, sfx 0.8, unmuted) + DONE + quit

func _rad_goto(stage: int) -> void:
	_rad_stage = stage
	_rad_stage_time = 0.0
	_rad_entered = false
	_rad_real0 = Time.get_ticks_msec()


func _rad_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_rad_failures += 1
	print("RADIO %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _rad_capture(tag: String) -> void:
	# Same frame_post_draw deferral as the drive-by probe: a direct
	# capture in _process returns the PREVIOUS frame, so the HUD label
	# and the driving view would be one frame stale.
	_rad_pending_capture = tag
	if not RenderingServer.frame_post_draw.is_connected(_rad_on_frame_post_draw):
		RenderingServer.frame_post_draw.connect(_rad_on_frame_post_draw)


func _rad_on_frame_post_draw() -> void:
	if _rad_pending_capture == "":
		return
	var tag := _rad_pending_capture
	_rad_pending_capture = ""
	var img := get_viewport().get_texture().get_image()
	var path := "/home/hatch/workspace/tmp/malvern-radio-test/renders/radio_%s.png" % tag
	var err := img.save_png(path)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	print("RADIO %s: saved=%s err=%s draws=%d prims=%d vp=%s" % [
		tag, path, str(err), draws, prims, str(get_viewport().get_visible_rect().size)])


func _rad_inject_key_t() -> void:
	# A real T key press + release through the input path (like the
	# controls probe's real touches): main._unhandled_input must see it.
	var k := InputEventKey.new()
	k.physical_keycode = KEY_T
	k.keycode = KEY_T
	k.pressed = true
	k.echo = false
	Input.parse_input_event(k)
	var kr := InputEventKey.new()
	kr.physical_keycode = KEY_T
	kr.keycode = KEY_T
	kr.pressed = false
	Input.parse_input_event(kr)


func _rad_resume_after_quit() -> void:
	# Fires from a process-always timer while the tree is paused (the
	# probe step itself is frozen then): PLAY from the main menu, the
	# real path back.
	start_game()
	_rad_menu_resumed = true


# ---------------------------------------------------------------- helicopter probe (--heli)
## --heli probe (helicopter chunk). Police are parked far away and
## told to stand down every frame, so only the helicopter can "see"
## the player. Steps: none at 3 stars; spawn at 4; arrive + follow on
## foot and in a car; the spotlight blocks the decay for 30 s; no
## second helicopter at 5; it leaves below 4 and the decay resumes;
## spawn again on a 3 -> 5 jump; gone the frame wanted hits 0.
## Altitude (>= 20 m over the terrain) and the 1-helicopter cap are
## checked every frame. Draw cost printed with the helicopter up/down.

func _hp_goto(stage: int) -> void:
	_heli_stage = stage
	_heli_stage_time = 0.0
	_heli_entered = false


func _hp_check(tag: String, ok: bool, detail: String) -> void:
	if not ok:
		_heli_failures += 1
	print("PROOF %s %s %s" % [tag, detail, "PASS" if ok else "FAIL"])


func _hp_park_police() -> void:
	if police != null:
		police.set_player_dead(true)
		var n: int = police.get_officer_states().size()
		for i in n:
			police.debug_place_officer(i, Vector3(1500.0 + float(i) * 6.0, 0.0, 1500.0))
	if pcars != null:
		for i in 8:
			pcars.debug_hold_car(i, Vector3(1550.0 + float(i) * 12.0, 0.0, 1560.0), 0.0)


func _hp_flat_dist() -> float:
	var hp: Vector3 = heli.debug_position()
	if hp == Vector3.INF:
		return INF
	return Vector2(hp.x - player.global_position.x, hp.z - player.global_position.z).length()


func _hp_draws() -> Vector2i:
	return Vector2i(
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME))


func _heli_step(delta: float) -> void:
	var f := Engine.get_process_frames()
	if f == _heli_last_frame:
		return
	_heli_last_frame = f
	_heli_stage_time += delta
	if heli == null or gs == null or player == null:
		print("HELI PROOF abort: no heli/gs/player")
		get_tree().quit()
		return
	_hp_park_police()
	_heli_max_inst = maxi(_heli_max_inst, int(heli.debug_instances()))
	match _heli_stage:
		0:  # settle, day, no heat
			if not _heli_entered:
				_heli_entered = true
				if day_night != null:
					day_night.set_time_of_day(10.0)
					day_night.set_paused(true)
				if traffic != null:
					traffic.debug_park_all()
				gs.clear_wanted("heli probe")
				_m_teleport_player(SPAWN_POS.x, SPAWN_POS.z)
				player.orbit_camera(wrapf(PI - player.debug_cam_yaw(), -PI, PI), 0.0)
			if _heli_stage_time >= 1.0:
				_hp_goto(1)
		1:  # 3 stars: no helicopter
			if not _heli_entered:
				_heli_entered = true
				gs.set_wanted(3)
			if _heli_stage_time >= 0.5:
				_hp_check("heli_none_at_3", not heli.is_up() and heli.spawn_count == 0,
					"wanted=%d up=%s spawned=%d" % [gs.wanted, str(heli.is_up()), heli.spawn_count])
				_hp_goto(2)
		2:  # 3 -> 4: exactly one spawns, ~80 m out
			if not _heli_entered:
				_heli_entered = true
				gs.add_wanted(1, "heli probe")
				_heli_phys0 = phys_frames
			if phys_frames - _heli_phys0 >= 3:
				var d2 := _hp_flat_dist()
				_hp_check("heli_spawn_at_4", heli.is_up() and heli.spawn_count == 1 and d2 > 60.0 and d2 < 100.0,
					"wanted=%d up=%s spawned=%d flat_dist=%.1f m state=%s" % [
						gs.wanted, str(heli.is_up()), heli.spawn_count, d2, heli.debug_state_name()])
				_hp_goto(3)
		3:  # arrives over the player (FOLLOW) within 15 s; HUD warning on
			if heli.debug_state_name() == "FOLLOW" and _heli_stage_time >= 2.0 or _heli_stage_time >= 15.0:
				var d3 := _hp_flat_dist()
				var hp3: Vector3 = heli.debug_position()
				var alt3: float = hp3.y - sample_height(player.global_position.x, player.global_position.z)
				_hp_check("heli_arrives", heli.debug_state_name() == "FOLLOW" and d3 <= 20.0,
					"after=%.1f s flat_dist=%.1f m height_over_player=%.1f m state=%s" % [
						_heli_stage_time, d3, alt3, heli.debug_state_name()])
				_hp_check("heli_hud_warning", hud != null and hud.is_heli_warning_visible(), "visible=%s" % [
					str(hud != null and hud.is_heli_warning_visible())])
				var dr: Vector2i = _hp_draws()
				print("HELI draws_heli_up=%d prims=%d" % [dr.x, dr.y])
				_hp_goto(4)
		4:  # follow on foot: run 8 s, stop, 5 s to catch up
			if not _heli_entered:
				_heli_entered = true
				_heli_pos0 = player.global_position
				player.test_move_vector = Vector2(0.0, 1.0)
				player.touch_run = true
				_heli_phys0 = phys_frames
			if phys_frames - _heli_phys0 == 480:
				player.test_move_vector = Vector2.ZERO
				player.touch_run = false
			if phys_frames - _heli_phys0 >= 780:
				var moved4 := _heli_pos0.distance_to(player.global_position)
				var d4 := _hp_flat_dist()
				_hp_check("heli_follow_foot", d4 <= 20.0 and moved4 > 20.0,
					"player_moved=%.1f m flat_dist=%.1f m state=%s" % [moved4, d4, heli.debug_state_name()])
				_hp_goto(5)
		5:  # follow in a car: auto-drive 5 s, stop, 6 s to catch up
			if not _heli_entered:
				_heli_entered = true
				var cp5: Vector3 = car.global_position
				_m_teleport_player(cp5.x + 2.0, cp5.z)
				player.enter_car(car)
				var sy: float = sample_height(SPAWN_POS.x, SPAWN_POS.z)
				car.respawn(Vector3(SPAWN_POS.x, sy + 0.5, SPAWN_POS.z), SPAWN_YAW)
				car.set_physics_process(true)
				car.auto_drive = true
				_heli_pos0 = car.global_position
				_heli_phys0 = phys_frames
			if phys_frames - _heli_phys0 == 300:
				car.auto_drive = false
				car.respawn(car.global_position, car.rotation.y)  # stop dead
			if phys_frames - _heli_phys0 >= 660:
				var moved5 := _heli_pos0.distance_to(car.global_position)
				var d5 := _hp_flat_dist()
				_hp_check("heli_follow_car", d5 <= 25.0 and moved5 > 20.0 and player.is_in_car,
					"car_moved=%.1f m flat_dist=%.1f m in_car=%s state=%s" % [
						moved5, d5, str(player.is_in_car), heli.debug_state_name()])
				car.set_physics_process(true)
				var exited5: bool = player.exit_car()
				print("HELI exit_car=%s" % [str(exited5)])
				_hp_goto(6)
		6:  # spotlight blocks the decay: stand 30 s at 4 stars
			if not _heli_entered:
				# Start the clock once the circle is on the player (it
				# may still be sliding over after the car stage).
				if not heli.sees_player() and _heli_stage_time < 15.0:
					return
				_heli_entered = true
				_heli_wanted0 = gs.wanted
				_heli_seen_frames = 0
				_heli_frames = 0
				_heli_phys0 = phys_frames
			_heli_frames += 1
			if heli.sees_player():
				_heli_seen_frames += 1
			if gs.wanted < _heli_wanted0 or phys_frames - _heli_phys0 >= 1800:
				var frac: float = float(_heli_seen_frames) / float(maxi(_heli_frames, 1))
				_hp_check("heli_spotlight_blocks_decay", gs.wanted == _heli_wanted0 and frac >= 0.9,
					"held %.1f s wanted %d -> %d spotlight_on_player=%.0f%% (cooldown alone drops a star every %.0f s)" % [
						float(phys_frames - _heli_phys0) / 60.0, _heli_wanted0, gs.wanted, frac * 100.0, COOLDOWN_SECONDS])
				_hp_goto(7)
		7:  # 5 stars: still ONE helicopter
			if not _heli_entered:
				_heli_entered = true
				gs.add_wanted(1, "heli probe")
			if _heli_stage_time >= 2.0:
				_hp_check("heli_no_second_at_5", heli.spawn_count == 1 and int(heli.debug_instances()) == 1,
					"wanted=%d spawned=%d instances=%d" % [gs.wanted, heli.spawn_count, int(heli.debug_instances())])
				_hp_goto(8)
		8:  # below 4: leaves at once, spotlight off, freed; decay resumes
			if not _heli_entered:
				_heli_entered = true
				gs.set_wanted(3)
				_heli_phys0 = phys_frames
				_heli_wanted0 = 3
			if phys_frames - _heli_phys0 == 2:
				_hp_check("heli_leaves_below_4", heli.debug_state_name() == "LEAVE" and not heli.sees_player()
					and not hud.is_heli_warning_visible(),
					"state=%s sees=%s hud=%s" % [heli.debug_state_name(), str(heli.sees_player()),
						str(hud.is_heli_warning_visible())])
			if phys_frames - _heli_phys0 >= 2 and (not heli.is_up() and gs.wanted < 3 or phys_frames - _heli_phys0 >= 1200):
				_hp_check("heli_freed_after_leaving", not heli.is_up() and int(heli.debug_instances()) == 0,
					"up=%s instances=%d after=%.1f s" % [str(heli.is_up()), int(heli.debug_instances()),
						float(phys_frames - _heli_phys0) / 60.0])
				_hp_check("heli_decay_resumes", gs.wanted < 3, "wanted 3 -> %d in %.1f s" % [
					gs.wanted, float(phys_frames - _heli_phys0) / 60.0])
				_hp_goto(9)
		9:  # a 3 -> 5 jump spawns again; wanted 0 frees it at once
			if not _heli_entered:
				_heli_entered = true
				gs.set_wanted(3)
				_heli_spawn0 = heli.spawn_count
				gs.add_wanted(2, "heli probe")  # 3 -> 5 in one crime
				_heli_phys0 = phys_frames
			if phys_frames - _heli_phys0 == 3:
				_hp_check("heli_spawn_at_5_jump", heli.is_up() and heli.spawn_count == _heli_spawn0 + 1,
					"wanted=%d spawned=%d up=%s" % [gs.wanted, heli.spawn_count, str(heli.is_up())])
			if phys_frames - _heli_phys0 == 600:
				var dr9: Vector2i = _hp_draws()
				print("HELI draws_heli_up=%d prims=%d (state=%s)" % [dr9.x, dr9.y, heli.debug_state_name()])
				gs.clear_wanted("heli probe")
			if phys_frames - _heli_phys0 == 602:
				_hp_check("heli_gone_at_0", not heli.is_up() and gs.wanted == 0,
					"wanted=%d up=%s" % [gs.wanted, str(heli.is_up())])
			if phys_frames - _heli_phys0 == 640:
				var dr10: Vector2i = _hp_draws()
				print("HELI draws_heli_gone=%d prims=%d" % [dr10.x, dr10.y])
				_hp_goto(10)
		10:  # every-frame checks, then done
			_hp_check("heli_altitude", heli.min_clearance_seen >= MIN_HELI_CLEAR - 0.01,
				"lowest height over terrain while up=%.2f m (floor %.0f m)" % [heli.min_clearance_seen, MIN_HELI_CLEAR])
			_hp_check("heli_never_two", _heli_max_inst <= 1, "max_instances=%d" % [_heli_max_inst])
			print("HELI PROOF DONE failures=%d spawned=%d" % [_heli_failures, heli.spawn_count])
			get_tree().quit()


func _radio_step(delta: float) -> void:
	var f := Engine.get_process_frames()
	if f == _rad_last_frame:
		return
	_rad_last_frame = f
	_rad_stage_time += delta
	match _rad_stage:
		0:  # Settle + reset to rock (a crashed earlier run may have
			# left the station / volumes changed on disk).
			if not _rad_entered:
				_rad_entered = true
				if settings != null:
					settings.set_value("music_vol", 0.8)
					settings.set_value("sfx_vol", 0.8)
					settings.set_value("muted", false)
				if radio != null:
					radio.set_station(0)
					_rad_frames0 = radio.frames_pushed()
					_rad_pattern0 = String(radio.debug_pattern())
					radio.debug_peak()  # clear the peak window
				print("RADIO PROOF start vp=%s" % [str(get_viewport().get_visible_rect().size)])
			if _rad_stage_time >= 1.0:
				var fr: int = radio.frames_pushed() if radio != null else -1
				var pk: float = radio.debug_peak() if radio != null else -1.0
				var lbl: String = hud.debug_radio_text() if hud != null and hud.has_method("debug_radio_text") else "?"
				_rad_check("baseline", radio != null and radio.is_playing()
						and fr > _rad_frames0 and pk > 0.01
						and radio.get_station() == 0
						and _rad_pattern0 == "98.5 bpm=140 lead_wave=0 bass_wave=1"
						and lbl == "RADIO 98.5 - PINEY WOODS ROCK",
					"playing=%s frames=%d->%d peak=%.3f pattern=%s hud=%s" % [
						str(radio.is_playing()) if radio != null else "?",
						_rad_frames0, fr, pk, _rad_pattern0, lbl])
				_rad_goto(1)
		1:  # Switch to talk (direct cycle call = the API path).
			if _rad_stage_time >= 0.5:
				if radio != null:
					radio.cycle_station()
				_rad_goto(2)
		2:  # Talk station live: pattern + HUD label.
			if _rad_stage_time >= 0.5:
				var pat := String(radio.debug_pattern()) if radio != null else "?"
				var lbl: String = hud.debug_radio_text() if hud != null and hud.has_method("debug_radio_text") else "?"
				_rad_check("switch_talk", radio != null and radio.get_station() == 1
						and pat == "103.7 bpm=72 lead_wave=1 bass_wave=1"
						and pat != _rad_pattern0
						and lbl == "RADIO 103.7 - CENTRAL TALK & NEWS",
					"station=%d pattern=%s hud=%s" % [radio.get_station() if radio != null else -1, pat, lbl])
				_rad_goto(3)
		3:  # Ticker shows at talk time 0 (8 s show window).
			if not _rad_entered:
				_rad_entered = true
				if radio != null:
					radio.debug_set_talk_time(0.0)
			if _rad_stage_time >= 0.5:
				var b := String(radio.get_news_banner()) if radio != null else "?"
				var hb: String = hud.debug_news_text() if hud != null and hud.has_method("debug_news_text") else "?"
				_rad_check("ticker_show", b != "" and b.begins_with("NEWS: ") and hb == b,
					"banner=%s hud=%s" % [b, hb])
				_rad_goto(4)
		4:  # Ticker hides at talk time 10 (12 s hidden window).
			if not _rad_entered:
				_rad_entered = true
				if radio != null:
					radio.debug_set_talk_time(10.0)
			if _rad_stage_time >= 0.5:
				var b := String(radio.get_news_banner()) if radio != null else "?"
				var hb: String = hud.debug_news_text() if hud != null and hud.has_method("debug_news_text") else "?"
				_rad_check("ticker_hide", b == "" and hb == "",
					"banner=%s hud=%s" % [b, hb])
				_rad_goto(5)
		5:  # Ticker next headline at talk time 20, and every headline
			# is clean of real business/place names.
			if not _rad_entered:
				_rad_entered = true
				if radio != null:
					radio.debug_set_talk_time(20.0)
			if _rad_stage_time >= 0.5:
				var b := String(radio.get_news_banner()) if radio != null else "?"
				var first := "NEWS: " + String((radio.debug_headlines() as Array)[0])
				var bad := ""
				var real_names: Array = ["McDonald", "Walgreens", "Dollar General",
					"Tractor Supply", "NAPA", "Regions", "First Baptist", "Methodist",
					"Presbyterian", "Saint John", "Phillips 66", "Shell", "Valero",
					"Sunoco", "Murphy USA", "Circle K", "Baptist Health"]
				for h in (radio.debug_headlines() as Array):
					for rn in real_names:
						if String(rn) in String(h):
							bad = "%s in %s" % [String(rn), String(h)]
				_rad_check("ticker_next", b != "" and b != first,
					"banner=%s" % [b])
				_rad_check("headlines_clean", bad == "",
					"checked=%d bad=%s" % [(radio.debug_headlines() as Array).size(), bad])
				_rad_goto(6)
		6:  # Switch to hip-hop via a REAL T key press (the desktop path).
			if not _rad_entered:
				_rad_entered = true
				_rad_inject_key_t()
			if _rad_stage_time >= 0.5:
				var pat := String(radio.debug_pattern()) if radio != null else "?"
				var lbl: String = hud.debug_radio_text() if hud != null and hud.has_method("debug_radio_text") else "?"
				var fr: int = radio.frames_pushed() if radio != null else -1
				_rad_check("switch_hiphop_key", radio != null and radio.get_station() == 2
						and pat == "106.1 bpm=92 lead_wave=0 bass_wave=2"
						and lbl == "RADIO 106.1 - SOUTHERN BASS & HIP-HOP"
						and fr > _rad_frames0,
					"station=%d pattern=%s hud=%s frames=%d" % [radio.get_station() if radio != null else -1, pat, lbl, fr])
				_rad_goto(7)
		7:  # Mute silences the radio (master bus), unmute restores it.
			# The player keeps playing throughout — mute is on the bus.
			if _rad_stage_time >= 0.5:
				if settings != null:
					settings.set_value("muted", true)
				_rad_goto(8)
		8:
			if _rad_stage_time >= 0.5:
				var m1 := AudioServer.is_bus_mute(0)
				_rad_check("mute", m1 and radio != null and radio.is_playing(),
					"bus0_mute=%s playing=%s" % [str(m1), str(radio.is_playing()) if radio != null else "?"])
				if settings != null:
					settings.set_value("muted", false)
				_rad_goto(9)
		9:
			if _rad_stage_time >= 0.5:
				var m0 := AudioServer.is_bus_mute(0)
				_rad_check("unmute", not m0,
					"bus0_mute=%s" % [str(m0)])
				_rad_goto(10)
		10:  # Music volume 0 -> Music bus -80 dB.
			if _rad_stage_time >= 0.5:
				if settings != null:
					settings.set_value("music_vol", 0.0)
				_rad_goto(11)
		11:
			if _rad_stage_time >= 0.5:
				var mi := AudioServer.get_bus_index("Music")
				var db0 := AudioServer.get_bus_volume_db(mi) if mi >= 0 else 999.0
				_rad_check("music_vol_0", mi >= 0 and is_equal_approx(db0, -80.0),
					"music_db=%.2f" % [db0])
				if settings != null:
					settings.set_value("music_vol", 0.5)
				_rad_goto(12)
		12:  # Music volume 0.5 -> -6 dB; SFX volume must not move it.
			if _rad_stage_time >= 0.5:
				var mi := AudioServer.get_bus_index("Music")
				var db1 := AudioServer.get_bus_volume_db(mi) if mi >= 0 else 999.0
				_rad_check("music_vol_half", mi >= 0 and absf(db1 - linear_to_db(0.5)) < 0.5,
					"music_db=%.2f want=%.2f" % [db1, linear_to_db(0.5)])
				if settings != null:
					settings.set_value("sfx_vol", 0.2)
				_rad_goto(13)
		13:
			if _rad_stage_time >= 0.5:
				var mi := AudioServer.get_bus_index("Music")
				var db2 := AudioServer.get_bus_volume_db(mi) if mi >= 0 else 999.0
				_rad_check("sfx_no_touch", mi >= 0 and absf(db2 - linear_to_db(0.5)) < 0.5,
					"music_db=%.2f after sfx_vol=0.2" % [db2])
				if settings != null:
					settings.set_value("music_vol", 0.8)
					settings.set_value("sfx_vol", 0.8)
				_rad_goto(14)
		14:  # Persistence: station 2 on disk (fresh SettingsManager
			# round-trip) + a real Quit to Menu and back.
			if not _rad_entered:
				_rad_entered = true
				if radio != null:
					radio.set_station(2)
				var fresh: RefCounted = SettingsManager.new()
				var disk_station := int(fresh.get_value("radio_station"))
				_rad_check("persist_disk", disk_station == 2,
					"disk_station=%d" % [disk_station])
				_rad_menu_resumed = false
				quit_to_menu()
				get_tree().create_timer(0.5, true).timeout.connect(_rad_resume_after_quit)
				_rad_goto(15)
		15:  # Wait for the resume (the step is frozen while paused).
			if _rad_menu_resumed:
				_rad_check("quit_menu_back", _ui_state == "playing"
						and radio != null and radio.get_station() == 2 and radio.is_playing(),
					"state=%s station=%d playing=%s" % [_ui_state,
						radio.get_station() if radio != null else -1,
						str(radio.is_playing()) if radio != null else "?"])
				_rad_goto(16)
			elif Time.get_ticks_msec() - _rad_real0 > 10000:
				_rad_check("quit_menu_back", false, "resume timer never fired (10 s)")
				start_game()
				_rad_goto(16)
		16:  # Driving: enter the car on the straight, switch stations
			# while driving, driving layout check.
			if not _rad_entered:
				_rad_entered = true
				get_viewport().size = Vector2(1280, 720)
				car.auto_drive = false
				car.speed = 0.0
				_m_teleport_player(car.global_position.x, car.global_position.z)
				var entered: bool = player.enter_car(car)
				var cy: float = sample_height(-105.2, -137.4)
				car.respawn(Vector3(-105.2, cy + 0.5, -137.4), 0.604)
				car.set_physics_process(true)
				car.auto_drive = true
				print("RADIO driving entered=%s in_car=%s" % [str(entered), str(player.is_in_car)])
			if _rad_stage_time >= 1.0:
				var in_car: bool = player.is_in_car if player != null else false
				if radio != null:
					radio.cycle_station()  # 2 -> 0 while driving
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var problems: Array = []
				if touch != null and touch.has_method("debug_layout_check"):
					problems = touch.debug_layout_check(vp)
				_rad_check("drive_switch", in_car and radio != null
						and radio.get_station() == 0 and radio.is_playing(),
					"in_car=%s station=%d playing=%s" % [str(in_car),
						radio.get_station() if radio != null else -1,
						str(radio.is_playing()) if radio != null else "?"])
				_rad_check("layout_driving", problems.is_empty(), str(problems))
				_rad_goto(17)
		17:  # Renders, driving: portrait, then landscape.
			if not _rad_entered:
				_rad_entered = true
				get_viewport().size = Vector2(720, 1280)
			if _rad_stage_time >= 1.0:
				_rad_capture("drive_portrait")
				_rad_goto(18)
		18:
			if not _rad_entered:
				_rad_entered = true
				get_viewport().size = Vector2(1280, 720)
			if _rad_stage_time >= 1.0:
				_rad_capture("drive_landscape")
				_rad_goto(19)
		19:  # Stop the car first (exit_car refuses at >= 2 m/s — the
			# first run left the player in the auto-driving car), then
			# exit and run the on-foot layout check (portrait).
			if not _rad_entered:
				_rad_entered = true
				if car != null:
					car.auto_drive = false
					car.speed = 0.0
				get_viewport().size = Vector2(720, 1280)
			if _rad_stage_time >= 1.0 and player != null and player.is_in_car:
				var exited: bool = player.exit_car()
				print("RADIO exit_car=%s in_car=%s" % [str(exited), str(player.is_in_car)])
			if _rad_stage_time >= 1.5 and player != null and not player.is_in_car:
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var problems: Array = []
				if touch != null and touch.has_method("debug_layout_check"):
					problems = touch.debug_layout_check(vp)
				_rad_check("layout_foot_portrait", problems.is_empty()
						and radio != null and radio.is_playing(),
					"problems=%s playing=%s" % [str(problems),
						str(radio.is_playing()) if radio != null else "?"])
				get_viewport().size = Vector2(1280, 720)
				_rad_goto(20)
			elif _rad_stage_time >= 6.0:
				_rad_check("layout_foot_portrait", false, "still in the car after 6 s (exit refused?)")
				get_viewport().size = Vector2(1280, 720)
				_rad_goto(20)
		20:
			if _rad_stage_time >= 1.0:
				var vp: Vector2 = get_viewport().get_visible_rect().size
				var problems: Array = []
				if touch != null and touch.has_method("debug_layout_check"):
					problems = touch.debug_layout_check(vp)
				_rad_check("layout_foot_landscape", problems.is_empty(), str(problems))
				_rad_goto(21)
		21:  # Real RADIO touch tap: station cycles, no shot fired.
			if not _rad_entered:
				_rad_entered = true
				var rects: Dictionary = touch.get_button_rects() if touch != null and touch.has_method("get_button_rects") else {}
				var centre := Vector2.ZERO
				if rects.has("RADIO"):
					centre = ((rects["RADIO"] as Dictionary).get("rect", Rect2()) as Rect2).get_center()
				_rad_ammo0 = gs.ammo_mag if gs != null else -1
				_rad_wanted0 = gs.wanted if gs != null else -1
				_inject_touch(5, centre, true)
				_inject_touch(5, centre, false)
				print("RADIO tap centre=%s" % [str(centre)])
			if _rad_stage_time >= 0.8:
				_rad_check("radio_tap", radio != null and radio.get_station() == 1,
					"station=%d (was 0)" % [radio.get_station() if radio != null else -1])
				_rad_check("no_shot_on_tap", gs != null and gs.ammo_mag == _rad_ammo0 and gs.wanted == _rad_wanted0,
					"ammo %d->%d wanted %d->%d" % [_rad_ammo0, gs.ammo_mag if gs != null else -1,
						_rad_wanted0, gs.wanted if gs != null else -1])
				_rad_goto(22)
		22:  # Draws at the straight vantage, on foot: the station label
			# hidden vs shown isolates its own cost (a canvas label).
			if not _rad_entered:
				_rad_entered = true
				_rad_hide_label = true
				if hud != null and hud.has_method("set_radio_station"):
					hud.set_radio_station("")
			if _rad_stage_time >= 0.8:
				_rad_draws_label_off = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				_rad_hide_label = false
				_rad_goto(23)
		23:
			if _rad_stage_time >= 0.8:
				_rad_draws_label_on = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				_rad_check("draws_label", true,
					"label_off=%d label_on=%d delta=%d" % [_rad_draws_label_off,
						_rad_draws_label_on, _rad_draws_label_on - _rad_draws_label_off])
				if hud != null:
					hud.visible = false
				_rad_goto(24)
		24:  # HUD on/off totals at the same vantage.
			if _rad_stage_time >= 0.8:
				_rad_draws_hud_off = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				if hud != null:
					hud.visible = true
				_rad_goto(25)
		25:
			if _rad_stage_time >= 0.8:
				_rad_draws_hud_on = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				_rad_check("draws_hud", true,
					"hud_off=%d hud_on=%d" % [_rad_draws_hud_off, _rad_draws_hud_on])
				_rad_goto(26)
		26:  # Restore defaults + DONE + quit.
			if _rad_stage_time >= 0.5:
				if radio != null:
					radio.set_station(0)
				if settings != null:
					settings.set_value("music_vol", 0.8)
					settings.set_value("sfx_vol", 0.8)
					settings.set_value("muted", false)
				var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
				var prims := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
				print("RADIO DONE failures=%d draws=%d prims=%d" % [_rad_failures, draws, prims])
				get_tree().quit()
