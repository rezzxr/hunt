extends Node3D
## ProceduralAudioAndHUD.gd — звуковой движок без единого аудиофайла: непрерывный шум ветра
## в кронах и грохота выстрела с эхом, глухих шагов, стука сердца при задержке дыхания и щелчков
## затвора — всё через AudioStreamGenerator/процедурный PCM. Плюс минималистичный охотничий HUD:
## компас С/Ю/З/В, индикатор направления и силы ветра, шум/заметность/стамина, счётчик трофеев,
## дальомер в прицеле, пульс и подсказки следов.

var world: Node = null
var controller: Node = null
var weapon: Node = null
var hud: HuntingHUD = null
var hud_layer: CanvasLayer

var session_time := 0.0
var trophy_count := 0

var mix_rate := 48000.0
var wind_player: AudioStreamPlayer
var wind_playback: AudioStreamGeneratorPlayback = null
var wind_brown_l := 0.0
var wind_brown_r := 0.0
var wind_prev_l := 0.0
var wind_prev_r := 0.0
var gust_phase := 0.0

var one_shots: Array = []
var pcm_gunshot: PackedVector2Array
var pcm_heartbeat: PackedVector2Array
var pcm_breath_in: PackedVector2Array
var pcm_breath_out: PackedVector2Array
var pcm_bolt: PackedVector2Array
var pcm_reload_start: PackedVector2Array
var pcm_reload_done: PackedVector2Array
var pcm_dry: PackedVector2Array
var pcm_chime: PackedVector2Array
var pcm_steps: Array = []

var heartbeat_timer := 0.0
var was_holding := false
var hitmarker_t := 0.0
var popup_text := ""
var popup_sub := ""
var popup_t := 0.0
var rangefinder := 0.0
var track_info := ""
var track_timer := 0.0
var sense_on := false
var card: Dictionary = {}
var card_t := 0.0
var mark_info := ""
var pcm_roar: PackedVector2Array
var pcm_howl: PackedVector2Array
var pcm_snort: PackedVector2Array
var pcm_grunt: PackedVector2Array
var pcm_call: PackedVector2Array
var pcm_thump: PackedVector2Array
var pcm_wing: PackedVector2Array


class HuntingHUD:
	extends Control
	var g = null
	var _banner_text := ""
	var _banner_t := 0.0

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_preset(Control.PRESET_FULL_RECT)

	func _draw() -> void:
		if g == null or g.controller == null or g.weapon == null:
			return
		var controller = g.controller
		var weapon = g.weapon
		var cam = controller.camera
		if cam == null:
			return
		var font := get_theme_default_font()
		var W := size.x
		var H := size.y
		var cx := W * 0.5

		# ---------- урон: красная виньетка по краям экрана ----------
		var dfl: float = controller.damage_flash
		if dfl > 0.01:
			var da := dfl * 0.55
			var band := 46.0 + 18.0 * (1.0 - dfl)
			draw_rect(Rect2(0.0, 0.0, W, band), Color(0.72, 0.02, 0.02, da))
			draw_rect(Rect2(0.0, H - band, W, band), Color(0.72, 0.02, 0.02, da))
			draw_rect(Rect2(0.0, 0.0, band, H), Color(0.72, 0.02, 0.02, da * 0.9))
			draw_rect(Rect2(W - band, 0.0, band, H), Color(0.72, 0.02, 0.02, da * 0.9))
			draw_rect(Rect2(band, band, W - band * 2.0, H - band * 2.0),
				Color(0.9, 0.08, 0.06, da * 0.55), false, 3.0)

		# ---------- плашка-баннер (п.18) ----------
		if _banner_t > 0.0:
			var ba := clampf(_banner_t / 0.5, 0.0, 1.0)
			var bw := minf(760.0, W * 0.8)
			var bx := cx - bw * 0.5
			var by := H * 0.22
			draw_rect(Rect2(bx, by, bw, 52.0), Color(0.03, 0.04, 0.03, 0.82 * ba))
			draw_rect(Rect2(bx, by, bw, 52.0), Color(0.75, 0.65, 0.35, 0.65 * ba), false, 2.0)
			draw_string(font, Vector2(bx + 16.0, by + 34.0), _banner_text,
					HORIZONTAL_ALIGNMENT_CENTER, bw - 32.0, 22,
					Color(0.95, 0.9, 0.7, ba))

		# ---------- компас ----------
		var fwd: Vector3 = -cam.global_transform.basis.z
		var heading := rad_to_deg(atan2(fwd.x, -fwd.z))
		heading = wrapf(heading, 0.0, 360.0)
		var comp_y := 34.0
		draw_rect(Rect2(cx - 258.0, comp_y - 17.0, 516.0, 40.0), Color(0.0, 0.0, 0.0, 0.34))
		draw_rect(Rect2(cx - 258.0, comp_y - 17.0, 516.0, 1.0), Color(0.75, 0.66, 0.4, 0.5))
		var ppd := 3.35
		for k in range(-70, 71, 10):
			var x := cx + float(k) * ppd
			var major := (k % 30 == 0)
			var tick_h := 9.0 if major else 5.0
			draw_line(
				Vector2(x, comp_y + 4.0), Vector2(x, comp_y + 4.0 + tick_h),
				Color(0.85, 0.85, 0.8, 0.75 if major else 0.4), 1.0
			)
		var cardinals := [[0.0, "С"], [90.0, "В"], [180.0, "Ю"], [270.0, "З"]]
		for c in cardinals:
			var rel: float = wrapf(c[0] - heading, -180.0, 180.0)
			if absf(rel) <= 70.0:
				var lx := cx + rel * ppd
				var col := Color(1, 0.92, 0.7, 0.96) if c[0] == 0.0 else Color(0.95, 0.95, 0.9, 0.9)
				draw_string(font, Vector2(lx - 10.0, comp_y - 3.0), c[1], HORIZONTAL_ALIGNMENT_CENTER, 20.0, 16, col)
		var head_txt := "%03d°" % int(round(heading))
		draw_string(font, Vector2(cx - 30.0, comp_y + 30.0), head_txt, HORIZONTAL_ALIGNMENT_CENTER, 60.0, 13, Color(0.9, 0.9, 0.85, 0.85))

		# ---------- ветер ----------
		if g.world != null:
			var wd = g.world.wind_dir
			var ws: float = g.world.wind_speed
			var wind_bearing := rad_to_deg(atan2(wd.x, -wd.z))
			var wrel := wrapf(wind_bearing - heading, -180.0, 180.0)
			var arrow_c := Vector2(cx, comp_y + 54.0)
			var ang := deg_to_rad(wrel - 90.0)
			var len_k := clampf(ws / 6.0, 0.25, 1.0) * 17.0
			var dir2 := Vector2(cos(ang), sin(ang))
			var tip := arrow_c + dir2 * len_k
			var left := arrow_c - dir2 * 6.0 + Vector2(-dir2.y, dir2.x) * 5.0
			var right := arrow_c - dir2 * 6.0 - Vector2(-dir2.y, dir2.x) * 5.0
			var wcol := Color(0.55, 0.85, 1.0, 0.9)
			draw_colored_polygon(PackedVector2Array([tip, left, right]), wcol)
			draw_line(arrow_c - dir2 * 6.0, arrow_c - dir2 * 14.0, wcol, 2.0)
			var wtxt := "Ветер %.1f м/с" % ws
			draw_string(font, Vector2(cx + 26.0, comp_y + 58.0), wtxt, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color(0.75, 0.9, 1.0, 0.9))

		# ---------- шум / заметность / стамина ----------
		var bar_x := 26.0
		var bar_y := H - 118.0
		var noise_v: float = controller.get_total_noise()
		_draw_bar(font, Vector2(bar_x, bar_y), 170.0, "Шум", clampf(noise_v / 1.5, 0.0, 1.0), Color(0.95, 0.6, 0.25))
		_draw_bar(font, Vector2(bar_x, bar_y + 26.0), 170.0, "Заметность", controller.visibility_level, Color(0.9, 0.3, 0.25))
		_draw_bar(font, Vector2(bar_x, bar_y + 52.0), 170.0, "Сила", controller.stamina / 100.0, Color(0.5, 0.85, 0.4))
		_draw_bar(font, Vector2(bar_x, bar_y + 78.0), 170.0, "Здоровье",
			controller.health / maxf(controller.max_health, 1.0), Color(0.85, 0.28, 0.26))
		if g.sense_on:
			draw_string(font, Vector2(bar_x, H - 14.0), "Q — ОХОТНИЧЬЕ ЧУТЬЁ: СЛЕДЫ ПОДСВЕЧЕНЫ",
				HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color(0.55, 0.95, 0.7, 0.95))

		# ---------- пульс и дыхание ----------
		var pulse: float = controller.pulse
		var heart_c := Vector2(bar_x + 8.0, bar_y + 96.0)
		var hcol := Color(0.95, 0.3, 0.32, 0.95) if controller.holding_breath or pulse > 92.0 else Color(0.75, 0.4, 0.4, 0.8)
		var hs := 6.0
		draw_circle(heart_c + Vector2(-hs * 0.42, 0.0), hs * 0.55, hcol)
		draw_circle(heart_c + Vector2(hs * 0.42, 0.0), hs * 0.55, hcol)
		draw_colored_polygon(PackedVector2Array([
			heart_c + Vector2(-hs * 0.95, -1.0), heart_c + Vector2(hs * 0.95, -1.0), heart_c + Vector2(0.0, hs * 1.15),
		]), hcol)
		draw_string(font, Vector2(bar_x + 22.0, bar_y + 100.0), "Пульс %d" % int(pulse), HORIZONTAL_ALIGNMENT_LEFT, -1.0, 14, Color(0.9, 0.8, 0.8, 0.9))
		if controller.holding_breath:
			var bx := bar_x
			var by := bar_y + 112.0
			draw_rect(Rect2(bx, by, 170.0, 7.0), Color(0, 0, 0, 0.45))
			draw_rect(Rect2(bx, by, 170.0 * clampf(controller.breath_left, 0.0, 1.0), 7.0), Color(0.4, 0.75, 1.0, 0.9))
			draw_string(font, Vector2(bx, by + 20.0), "ЗАДЕРЖКА ДЫХАНИЯ", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color(0.55, 0.85, 1.0, 0.95))

		# ---------- правый блок ----------
		var rx := W - 26.0
		draw_string(font, Vector2(rx - 190.0, H - 92.0), "Трофеи: %d" % g.trophy_count, HORIZONTAL_ALIGNMENT_RIGHT, 190.0, 17, Color(1, 0.86, 0.5, 0.95))
		var ammo_txt: String
		if weapon.reloading:
			ammo_txt = "Перезарядка..."
		else:
			ammo_txt = "Патроны: %d/5" % weapon.ammo
		draw_string(font, Vector2(rx - 190.0, H - 68.0), ammo_txt, HORIZONTAL_ALIGNMENT_RIGHT, 190.0, 15, Color(0.9, 0.9, 0.85, 0.9))
		if weapon.aim_blend > 0.5 and g.rangefinder > 0.5:
			draw_string(font, Vector2(rx - 190.0, H - 44.0), "Дальность: %d м" % int(round(g.rangefinder)), HORIZONTAL_ALIGNMENT_RIGHT, 190.0, 16, Color(0.7, 0.95, 0.7, 0.95))
		draw_string(font, Vector2(rx - 190.0, H - 22.0), "Охота %s" % _fmt_time(g.session_time), HORIZONTAL_ALIGNMENT_RIGHT, 190.0, 13, Color(0.7, 0.7, 0.68, 0.7))

		# ---------- прицел на бедре ----------
		var aiming: bool = weapon.aim_blend > 0.45
		if not aiming:
			var cc := Vector2(cx, H * 0.5)
			draw_circle(cc, 2.0, Color(1, 1, 1, 0.75))
			for d4 in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
				draw_line(cc + d4 * 7.0, cc + d4 * 14.0, Color(1, 1, 1, 0.55), 1.5)

		# ---------- прицел: кратность зума и mil-деления ----------
		if aiming:
			draw_string(font, Vector2(cx - 50.0, 44.0), "%dx" % int(weapon.zoom_x),
				HORIZONTAL_ALIGNMENT_CENTER, 100.0, 18, Color(1.0, 1.0, 1.0, 0.92))
			var mil_marks := [[26.0, "1"], [52.0, "2"], [78.0, "3"], [104.0, "4"]]
			for mm2 in mil_marks:
				var myy: float = H * 0.5 + float(mm2[0])
				draw_line(Vector2(cx + 6.0, myy), Vector2(cx + 16.0, myy), Color(1.0, 1.0, 1.0, 0.55), 1.0)
				draw_line(Vector2(cx - 16.0, myy), Vector2(cx - 6.0, myy), Color(1.0, 1.0, 1.0, 0.55), 1.0)
				draw_string(font, Vector2(cx + 19.0, myy + 4.0), str(mm2[1]),
					HORIZONTAL_ALIGNMENT_LEFT, 24.0, 11, Color(1.0, 1.0, 1.0, 0.6))

		# ---------- бинокль: пометка цели ----------
		if g.mark_info != "":
			var mp := Vector2(cx, H * 0.5)
			var mcol := Color(0.6, 1.0, 0.7, 0.9)
			for k4 in [Vector2(1.0, 1.0), Vector2(-1.0, 1.0), Vector2(1.0, -1.0), Vector2(-1.0, -1.0)]:
				draw_line(mp + Vector2(15.0 * k4.x, 15.0 * k4.y), mp + Vector2(27.0 * k4.x, 15.0 * k4.y), mcol, 2.0)
				draw_line(mp + Vector2(15.0 * k4.x, 15.0 * k4.y), mp + Vector2(15.0 * k4.x, 27.0 * k4.y), mcol, 2.0)
			draw_string(font, Vector2(cx - 150.0, H * 0.5 + 48.0), g.mark_info,
				HORIZONTAL_ALIGNMENT_CENTER, 300.0, 17, Color(0.7, 1.0, 0.75, 0.95))

		# ---------- карточка трофея (осмотр E) ----------
		if g.card_t > 0.0 and not g.card.is_empty():
			var ca := clampf(g.card_t / 1.2, 0.0, 1.0)
			var cw := 430.0
			var ch := 210.0
			var bx0 := W - cw - 30.0
			var by0 := H * 0.5 - ch * 0.5
			draw_rect(Rect2(bx0, by0, cw, ch), Color(0.04, 0.05, 0.04, 0.88 * ca))
			draw_rect(Rect2(bx0, by0, cw, ch), Color(0.75, 0.62, 0.3, 0.75 * ca), false, 2.0)
			var reg := str(g.card.get("region", "body"))
			draw_string(font, Vector2(bx0 + 16.0, by0 + 30.0), str(g.card.get("name", "Трофей")),
				HORIZONTAL_ALIGNMENT_LEFT, cw - 32.0, 22, Color(1.0, 0.86, 0.5, ca))
			# схема зверя (силуэт) с точкой поражённого органа
			var sil := Vector2(bx0 + 92.0, by0 + 122.0)
			var sil_col := Color(0.5, 0.55, 0.46, 0.85 * ca)
			var body_pts := PackedVector2Array()
			for k5 in 25:
				var aa := TAU * float(k5) / 24.0
				body_pts.append(sil + Vector2(cos(aa) * 54.0, sin(aa) * 25.0))
			draw_polyline(body_pts, sil_col, 3.0)
			var head_pts := PackedVector2Array()
			for k6 in 17:
				var ab := TAU * float(k6) / 16.0
				head_pts.append(sil + Vector2(72.0 + cos(ab) * 19.0, -16.0 + sin(ab) * 12.0))
			draw_polyline(head_pts, sil_col, 3.0)
			for lx in [-36.0, -16.0, 24.0, 44.0]:
				draw_line(sil + Vector2(lx, 18.0), sil + Vector2(lx, 44.0), sil_col, 3.0)
			var organ_pos := sil + Vector2(6.0, 4.0)
			match reg:
				"brain":
					organ_pos = sil + Vector2(84.0, -18.0)
				"heart":
					organ_pos = sil + Vector2(18.0, 6.0)
				"lungs":
					organ_pos = sil + Vector2(30.0, -2.0)
			draw_circle(organ_pos, 11.0, Color(1.0, 0.2, 0.2, ca * 0.35))
			draw_circle(organ_pos, 6.0, Color(1.0, 0.25, 0.25, ca))
			var region_ru := "корпус"
			match reg:
				"brain":
					region_ru = "голова (мозг)"
				"heart":
					region_ru = "сердце"
				"lungs":
					region_ru = "лёгкие"
			var card_lines := [
				"Орган: %s" % region_ru,
				"Дистанция выстрела: %d м" % int(round(float(g.card.get("dist", 0.0)))),
				"Энергия пули: %d Дж" % int(round(float(g.card.get("energy", 0.0)))),
				"Вес трофея: %d кг" % int(g.card.get("weight", 0)),
			]
			for li in card_lines.size():
				draw_string(font, Vector2(bx0 + 186.0, by0 + 74.0 + float(li) * 32.0),
					str(card_lines[li]), HORIZONTAL_ALIGNMENT_LEFT, cw - 202.0, 16,
					Color(0.9, 0.92, 0.86, ca))

		# ---------- хитмаркер ----------
		if g.hitmarker_t > 0.0:
			var a := clampf(g.hitmarker_t / 0.35, 0.0, 1.0)
			var cc2 := Vector2(cx, H * 0.5)
			var col2 := Color(1, 0.3, 0.25, a)
			for s in [1.0, -1.0]:
				draw_line(cc2 + Vector2(8.0 * s, 8.0 * s), cc2 + Vector2(15.0 * s, 15.0 * s), col2, 2.0)
				draw_line(cc2 + Vector2(8.0 * s, -8.0 * s), cc2 + Vector2(15.0 * s, -15.0 * s), col2, 2.0)

		# ---------- всплывающий трофей ----------
		if g.popup_t > 0.0 and g.popup_text != "":
			var pa := clampf(g.popup_t / 1.2, 0.0, 1.0)
			var py := H * 0.3
			var tcol := Color(1, 0.85, 0.45, pa)
			draw_string(font, Vector2(cx - 300.0, py), g.popup_text, HORIZONTAL_ALIGNMENT_CENTER, 600.0, 30, tcol)
			if g.popup_sub != "":
				draw_string(font, Vector2(cx - 300.0, py + 28.0), g.popup_sub, HORIZONTAL_ALIGNMENT_CENTER, 600.0, 16, Color(0.9, 0.9, 0.85, pa * 0.9))

		# ---------- информация о следе ----------
		if g.track_info != "":
			var ty := H * 0.565
			var tw := float(g.track_info.length()) * 8.2 + 24.0
			draw_rect(Rect2(cx - tw * 0.5, ty - 16.0, tw, 24.0), Color(0, 0, 0, 0.5))
			draw_string(font, Vector2(cx - tw * 0.5 + 12.0, ty + 2.0), g.track_info, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 15, Color(1, 0.75, 0.35, 0.95))

	func _draw_bar(font: Font, pos: Vector2, w: float, label: String, frac: float, col: Color) -> void:
		draw_rect(Rect2(pos, Vector2(w, 13.0)), Color(0, 0, 0, 0.42))
		draw_rect(Rect2(pos, Vector2(w * clampf(frac, 0.0, 1.0), 13.0)), col)
		draw_rect(Rect2(pos, Vector2(w, 13.0)), Color(1, 1, 1, 0.12), false, 1.0)
		draw_string(font, Vector2(pos.x + w + 9.0, pos.y + 12.0), label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color(0.92, 0.92, 0.88, 0.9))

	func _fmt_time(t: float) -> String:
		var m := int(t) / 60
		var s := int(t) % 60
		return "%02d:%02d" % [m, s]


func setup(w: Node, c: Node, wp: Node) -> void:
	world = w
	controller = c
	weapon = wp
	if hud != null:
		hud.g = self
	if controller != null:
		controller.footstep.connect(_on_footstep)
		controller.breath_changed.connect(_on_breath_changed)


func _ready() -> void:
	mix_rate = AudioServer.get_mix_rate()
	_build_wind_player()
	_synth_all()
	hud_layer = CanvasLayer.new()
	hud_layer.name = "HUD"
	add_child(hud_layer)
	hud = HuntingHUD.new()
	hud.g = self
	hud_layer.add_child(hud)


# ================================================================= синтез PCM
func _vec_from_mono(mono: PackedFloat32Array, right_scale: float = 0.97, right_delay: int = 0) -> PackedVector2Array:
	var n := mono.size()
	var out := PackedVector2Array()
	out.resize(n)
	for i in n:
		var l: float = mono[i]
		var ri := i - right_delay
		var r: float = mono[ri] * right_scale if ri >= 0 else l * right_scale
		out[i] = Vector2(clampf(l, -1.0, 1.0), clampf(r, -1.0, 1.0))
	return out


func _synth_all() -> void:
	pcm_gunshot = _synth_gunshot()
	pcm_heartbeat = _synth_heartbeat()
	pcm_breath_in = _synth_breath(false)
	pcm_breath_out = _synth_breath(true)
	pcm_bolt = _synth_click(1.0)
	pcm_reload_start = _synth_click(0.8)
	pcm_reload_done = _synth_click(1.25)
	pcm_dry = _synth_click(0.55)
	pcm_chime = _synth_chime()
	pcm_roar = _synth_roar()
	pcm_howl = _synth_howl()
	pcm_snort = _synth_snort()
	pcm_grunt = _synth_grunt()
	pcm_call = _synth_call()
	pcm_thump = _synth_thump()
	pcm_wing = _synth_wing()
	for i in 5:
		pcm_steps.append(_synth_step(i))


func _synth_gunshot() -> PackedVector2Array:
	"""Раскатистый выстрел: удар пороха +2-секундное эхо по лесу."""
	var dur := 2.4
	var n := int(dur * mix_rate)
	var base := PackedFloat32Array()
	base.resize(n)
	var echo := PackedFloat32Array()
	echo.resize(n)
	var lp := 0.0
	for i in n:
		var t := float(i) / mix_rate
		var w := randf_range(-1.0, 1.0)
		var env := exp(-t / 0.030)
		var crackv := w * env * 1.2
		var body := sin(TAU * 72.0 * t) * exp(-t / 0.11) * 0.9
		var sub := sin(TAU * 34.0 * t + 0.4) * exp(-t / 0.3) * 0.7
		var tail_w := randf_range(-1.0, 1.0)
		lp += (tail_w - lp) * 0.05
		var tail := lp * exp(-t / 1.1) * 2.4
		base[i] = crackv + body + sub + tail
		lp += (base[i] - lp) * 0.11
		echo[i] = lp
	var mono := PackedFloat32Array()
	mono.resize(n)
	for i in n:
		var v := base[i] * 0.6
		if i >= int(0.17 * mix_rate):
			v += echo[i - int(0.17 * mix_rate)] * 0.55
		if i >= int(0.42 * mix_rate):
			v += echo[i - int(0.42 * mix_rate)] * 0.34
		if i >= int(0.79 * mix_rate):
			v += echo[i - int(0.79 * mix_rate)] * 0.22
		if i >= int(1.25 * mix_rate):
			v += echo[i - int(1.25 * mix_rate)] * 0.14
		if i >= int(1.80 * mix_rate):
			v += echo[i - int(1.80 * mix_rate)] * 0.08
		mono[i] = v
	return _vec_from_mono(mono, 0.95, 90)


func _synth_heartbeat() -> PackedVector2Array:
	var dur := 0.6
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var ph1 := 0.0
	var ph2 := 0.0
	for i in n:
		var t := float(i) / mix_rate
		var f1 := 58.0 - 24.0 * clampf(t / 0.1, 0.0, 1.0)
		ph1 += TAU * f1 / mix_rate
		var env1 := exp(-t / 0.085) if t < 0.24 else 0.0
		var v := sin(ph1) * env1 * 0.95
		if t > 0.26:
			var td := t - 0.26
			var f2 := 50.0 - 18.0 * clampf(td / 0.08, 0.0, 1.0)
			ph2 += TAU * f2 / mix_rate
			v += sin(ph2) * exp(-td / 0.07) * 0.6
		v += randf_range(-1.0, 1.0) * exp(-t / 0.006) * 0.18
		mono[i] = v * 0.85
	return _vec_from_mono(mono, 1.0, 0)


func _synth_breath(exhale: bool) -> PackedVector2Array:
	var dur := 0.6 if exhale else 0.34
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var lp := 0.0
	var hp_prev := 0.0
	for i in n:
		var t := float(i) / mix_rate
		var w := randf_range(-1.0, 1.0)
		var hp := w - hp_prev
		hp_prev = w
		lp += (hp - lp) * (0.16 if exhale else 0.24)
		var band := lp * 1.6 + hp * 0.25
		var env: float
		if exhale:
			env = clampf(t / 0.08, 0.0, 1.0) * exp(-t / 0.34)
		else:
			env = clampf(t / 0.03, 0.0, 1.0) * exp(-t / 0.16)
		mono[i] = band * env * 1.4
	return _vec_from_mono(mono, 0.9, 40)


func _synth_click(pitch_scale: float) -> PackedVector2Array:
	var dur := 0.16
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	for i in n:
		var t := float(i) / mix_rate
		var v := 0.0
		var e1 := exp(-t / 0.011)
		v += sin(TAU * 2650.0 * pitch_scale * t) * e1 * 0.5
		v += sin(TAU * 4300.0 * pitch_scale * t) * e1 * 0.3
		v += randf_range(-1.0, 1.0) * exp(-t / 0.004) * 0.7
		var t2 := t - 0.052
		if t2 > 0.0:
			var e2 := exp(-t2 / 0.013)
			v += sin(TAU * 2100.0 * pitch_scale * t2) * e2 * 0.55
			v += randf_range(-1.0, 1.0) * exp(-t2 / 0.005) * 0.5
		var t3 := t - 0.1
		if t3 > 0.0:
			v += sin(TAU * 3400.0 * pitch_scale * t3) * exp(-t3 / 0.02) * 0.3
		mono[i] = v * 0.8
	return _vec_from_mono(mono, 1.0, 25)


func _synth_chime() -> PackedVector2Array:
	var dur := 1.1
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	for i in n:
		var t := float(i) / mix_rate
		var v := sin(TAU * 784.0 * t) * exp(-t / 0.5) * 0.4
		v += sin(TAU * 1175.0 * t) * exp(-t / 0.4) * 0.3
		v += sin(TAU * 1568.0 * t) * exp(-t / 0.32) * 0.22
		v += sin(TAU * 392.0 * t) * exp(-t / 0.6) * 0.2
		mono[i] = v
	return _vec_from_mono(mono, 0.98, 30)


func _synth_step(variant: int) -> PackedVector2Array:
	var dur := 0.22
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var r := RandomNumberGenerator.new()
	r.seed = 7000 + variant * 137
	var lp := 0.0
	var hp_prev := 0.0
	var f_var := 0.85 + float(variant) * 0.07
	for i in n:
		var t := float(i) / mix_rate
		var w := r.randf_range(-1.0, 1.0)
		lp += (w - lp) * 0.11
		var hp := w - hp_prev
		hp_prev = w
		var env := clampf(t / 0.01, 0.0, 1.0) * exp(-t / 0.05)
		var env2 := 0.0
		if t > 0.045:
			env2 = clampf((t - 0.045) / 0.008, 0.0, 1.0) * exp(-(t - 0.045) / 0.04)
		var thump := lp * 2.4 * (env + env2 * 0.7)
		var swish := hp * 0.5 * exp(-t / 0.09)
		mono[i] = (thump + swish) * f_var * 0.7
	return _vec_from_mono(mono, 0.88, 60)


func _synth_roar() -> PackedVector2Array:
	"""Рык медведя: низкий гул с шумом и рычанием."""
	var dur := 1.3
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var ph := 0.0
	var lp := 0.0
	for i in n:
		var t := float(i) / mix_rate
		var f := 68.0 + 26.0 * sin(t * 9.0) - 20.0 * clampf(t / 1.1, 0.0, 1.0)
		ph += TAU * f / mix_rate
		var env := clampf(t / 0.05, 0.0, 1.0) * exp(-t / 0.62)
		var w := randf_range(-1.0, 1.0)
		lp += (w - lp) * 0.06
		var growl := sin(ph) * 0.7 + sin(ph * 2.01) * 0.25 + lp * 0.9
		var rasp := sin(ph * 3.7 + lp * 14.0) * 0.18 * env
		mono[i] = (growl * env + rasp) * 0.85
	return _vec_from_mono(mono, 1.0, 60)


func _synth_howl() -> PackedVector2Array:
	"""Волчий вой: тон с вибрато и подъёмом-спадом."""
	var dur := 1.7
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var ph := 0.0
	for i in n:
		var t := float(i) / mix_rate
		var shape := sin(clampf(t / 1.5, 0.0, 1.0) * PI)
		var f := 380.0 + 240.0 * shape + 22.0 * sin(TAU * 6.5 * t)
		ph += TAU * f / mix_rate
		var env := clampf(t / 0.18, 0.0, 1.0) * (0.35 + 0.65 * shape)
		var v := sin(ph) * 0.75 + sin(ph * 2.0) * 0.18 + sin(ph * 0.5) * 0.1
		mono[i] = v * env * 0.7
	return _vec_from_mono(mono, 0.96, 70)


func _synth_snort() -> PackedVector2Array:
	"""Оленье фырканье: серия коротких резких выдохов через нос."""
	var dur := 0.75
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var lp := 0.0
	var r := RandomNumberGenerator.new()
	r.seed = 4211
	for i in n:
		var t := float(i) / mix_rate
		var burst_t := fposmod(t, 0.24)
		var burst_idx := int(t / 0.24)
		var burst_gain := 1.0
		if burst_idx >= 4:
			burst_gain = 0.0
		var w := r.randf_range(-1.0, 1.0)
		lp += (w - lp) * 0.35
		var hp := w - lp
		var env := clampf(burst_t / 0.008, 0.0, 1.0) * exp(-burst_t / 0.075) * burst_gain
		var body := sin(TAU * (430.0 - burst_idx * 40.0) * t) * 0.5
		mono[i] = (hp * 0.9 + body) * env * 0.8
	return _vec_from_mono(mono, 0.9, 55)


func _synth_grunt() -> PackedVector2Array:
	"""Кабанье хрюканье-рычание с быстрым вибрато."""
	var dur := 0.9
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var ph := 0.0
	var lp := 0.0
	var r := RandomNumberGenerator.new()
	r.seed = 5133
	for i in n:
		var t := float(i) / mix_rate
		var shape := clampf(t / 0.06, 0.0, 1.0) * exp(-t / 0.5)
		var f := 145.0 + 42.0 * sin(TAU * 8.0 * t) - 30.0 * clampf(t / 0.8, 0.0, 1.0)
		ph += TAU * f / mix_rate
		var w := r.randf_range(-1.0, 1.0)
		lp += (w - lp) * 0.08
		var growl := sin(ph) * 0.8 + sin(ph * 2.03) * 0.3 + lp * 0.55
		mono[i] = growl * shape * 0.8
	return _vec_from_mono(mono, 0.97, 50)


func _synth_call() -> PackedVector2Array:
	"""Охотничий манок: зов оленя — свист с вибрато в три тяга."""
	var dur := 1.5
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var ph := 0.0
	for i in n:
		var t := float(i) / mix_rate
		var seg := fposmod(t, 0.5)
		var burst := 1.0 if t < 1.4 else 0.0
		var f := 2050.0 - 260.0 * (seg / 0.5) + 55.0 * sin(TAU * 11.0 * t)
		ph += TAU * f / mix_rate
		var env := clampf(seg / 0.03, 0.0, 1.0) * exp(-seg / 0.26) * burst
		var v := sin(ph) * 0.72 + sin(ph * 1.5) * 0.2
		mono[i] = v * env * 0.8
	return _vec_from_mono(mono, 0.9, 40)


func _synth_thump() -> PackedVector2Array:
	"""Глухой удар когтя/лапы по корпусу."""
	var dur := 0.5
	var n := int(dur * mix_rate)
	var mono := PackedFloat32Array()
	mono.resize(n)
	var lp := 0.0
	for i in n:
		var t := float(i) / mix_rate
		var w := randf_range(-1.0, 1.0)
		lp += (w - lp) * 0.09
		var env := clampf(t / 0.006, 0.0, 1.0) * exp(-t / 0.12)
		var thud := sin(TAU * 95.0 * t) * exp(-t / 0.09) * 0.9
		mono[i] = (thud + lp * 1.4 * exp(-t / 0.05)) * env
	return _vec_from_mono(mono, 1.0, 30)


# ================================================================= воспроизведение
func _build_wind_player() -> void:
	wind_player = AudioStreamPlayer.new()
	wind_player.name = "WindLoop"
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = mix_rate
	gen.buffer_length = 0.4
	wind_player.stream = gen
	wind_player.volume_db = -7.0
	add_child(wind_player)
	wind_player.play()
	wind_playback = wind_player.get_stream_playback() as AudioStreamGeneratorPlayback


func _synth_wing() -> PackedVector2Array:
	"""Взмах крыльев: шумовой всплеск с быстрым спадом (п.36)."""
	var sr := mix_rate
	var n := int(sr * 0.22)
	var out := PackedVector2Array()
	out.resize(n)
	var lp := 0.0
	for i in n:
		var t := float(i) / sr
		var env := exp(-t * 18.0) * (1.0 - exp(-t * 400.0))
		var w := randf_range(-1.0, 1.0)
		lp = lp * 0.72 + w * 0.28
		var v := lp * env * 0.75
		out[i] = Vector2(v, v * 0.92)
	return out


func _wind_sample(ws: float) -> Vector2:
	var wl := randf_range(-1.0, 1.0)
	var wr := randf_range(-1.0, 1.0)
	wind_brown_l = (wind_brown_l + wl * 0.045) * 0.991
	wind_brown_r = (wind_brown_r + wr * 0.045) * 0.991
	var rustle_l := wl - wind_prev_l
	var rustle_r := wr - wind_prev_r
	wind_prev_l = wl
	wind_prev_r = wr
	gust_phase += 0.0009
	var gust := 0.62 + 0.38 * (sin(gust_phase * 6.283) * 0.5 + 0.5) * (0.7 + 0.3 * sin(gust_phase * 17.0))
	var amp := ws * 0.16 * gust
	var rustle_g := clampf((ws - 0.6) * 0.4, 0.0, 0.55)
	var l := wind_brown_l * 2.1 + rustle_l * rustle_g
	var r := wind_brown_r * 2.1 + rustle_r * rustle_g
	return Vector2(clampf(l * amp, -0.9, 0.9), clampf(r * amp, -0.9, 0.9))


func _push_wind() -> void:
	if wind_playback == null:
		return
	var avail := wind_playback.get_frames_available()
	if avail <= 0:
		return
	var ws := 2.0
	if world != null and world.has_method("get_wind_speed"):
		ws = world.get_wind_speed()
	var take: int = mini(avail, 1200)
	var buf := PackedVector2Array()
	buf.resize(take)
	for i in take:
		buf[i] = _wind_sample(ws)
	wind_playback.push_buffer(buf)


func _play_pcm(samples: PackedVector2Array, vol_db: float) -> void:
	if samples.is_empty():
		return
	var p := AudioStreamPlayer.new()
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = mix_rate
	gen.buffer_length = 0.3
	p.stream = gen
	p.volume_db = vol_db
	add_child(p)
	p.play()
	var pb := p.get_stream_playback() as AudioStreamGeneratorPlayback
	if pb == null:
		p.queue_free()
		return
	one_shots.append({
		"pb": pb,
		"player": p,
		"samples": samples,
		"cursor": 0,
		"finish_at": Time.get_ticks_msec() / 1000.0 + float(samples.size()) / mix_rate + 0.4,
	})


func _pump_one_shots() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	for i in range(one_shots.size() - 1, -1, -1):
		var os: Dictionary = one_shots[i]
		var pb = os["pb"]
		if pb == null or not is_instance_valid(os["player"]):
			one_shots.remove_at(i)
			continue
		var cursor: int = os["cursor"]
		var samples: PackedVector2Array = os["samples"]
		if cursor < samples.size():
			var avail: int = pb.get_frames_available()
			var remain: int = samples.size() - cursor
			var take: int = mini(mini(avail, remain), 4096)
			if take > 0:
				pb.push_buffer(samples.slice(cursor, cursor + take))
				os["cursor"] = cursor + take
		if now >= os["finish_at"]:
			var pl = os["player"]
			pl.queue_free()
			one_shots.remove_at(i)


# ================================================================= события
func show_banner(text: String) -> void:
	"""Плашка-уведомление в центре экрана (F2/наборы, п.18)."""
	if hud != null:
		hud._banner_text = text
		hud._banner_t = 3.0


func on_gunshot(loudness: float) -> void:
	var vol := -1.5 + randf_range(-1.5, 1.5) - (1.0 - clampf(loudness, 0.0, 1.0)) * 8.0
	_play_pcm(pcm_gunshot, vol)


func on_weapon_sfx(kind: String) -> void:
	match kind:
		"bolt":
			_play_pcm(pcm_bolt, -14.0)
		"reload_start":
			_play_pcm(pcm_reload_start, -12.0)
		"reload_done":
			_play_pcm(pcm_reload_done, -11.0)
		"dry_after_last":
			_play_pcm(pcm_dry, -16.0)
		"shot_mech":
			_play_pcm(pcm_bolt, -22.0)
		"zoom":
			_play_pcm(pcm_dry, -26.0)


func on_call_used() -> void:
	_play_pcm(pcm_call, -6.0)


func on_animal_sound(kind: String) -> void:
	match kind:
		"bear_roar":
			_play_pcm(pcm_roar, -4.0)
		"wolf_howl":
			_play_pcm(pcm_howl, -9.0)
		"deer_snort":
			_play_pcm(pcm_snort, -8.0)
		"boar_grunt":
			_play_pcm(pcm_grunt, -7.0)
		"player_hit":
			_play_pcm(pcm_thump, -3.0)
		"bird_wing":
			_play_pcm(pcm_wing, -9.0)


func on_binocular_toggled() -> void:
	mark_info = ""


func show_trophy_card(trophy: Dictionary) -> void:
	if trophy.is_empty():
		return
	card = trophy
	card_t = 9.0
	_play_pcm(pcm_chime, -10.0)


func show_trophy(trophy: Dictionary, count: int) -> void:
	trophy_count = count
	popup_text = "%s — трофей %d" % [str(trophy.get("name", "Зверь")), int(trophy.get("score", 0))]
	var sub_parts: Array = []
	if trophy.has("region"):
		var reg := str(trophy["region"])
		match reg:
			"brain":
				sub_parts.append("выстрел в голову")
			"heart":
				sub_parts.append("выстрел в сердце")
			"lungs":
				sub_parts.append("выстрел в лёгкие")
			_:
				sub_parts.append("по корпусу")
	if trophy.has("tines"):
		sub_parts.append("%d отростков" % int(trophy["tines"]))
	if trophy.has("weight"):
		sub_parts.append("вес %d кг" % int(trophy["weight"]))
	popup_sub = " · ".join(sub_parts)
	popup_t = 3.4
	_play_pcm(pcm_chime, -9.0)


func notify(text: String) -> void:
	"""Короткая плашка статуса (погода и пр., п.5)."""
	show_banner(text)


func flash_hitmarker() -> void:
	hitmarker_t = 0.35


func _on_footstep(intensity: float) -> void:
	if pcm_steps.is_empty():
		return
	var idx := randi() % pcm_steps.size()
	_play_pcm(pcm_steps[idx], -15.0 + intensity * 16.0)


func _on_breath_changed(holding: bool) -> void:
	if holding:
		_play_pcm(pcm_breath_in, -17.0)
	else:
		_play_pcm(pcm_breath_out, -12.0)


# ================================================================= цикл
func _process(delta: float) -> void:
	session_time += delta
	if hitmarker_t > 0.0:
		hitmarker_t -= delta
	if popup_t > 0.0:
		popup_t -= delta
	if card_t > 0.0:
		card_t -= delta
	_push_wind()
	_pump_one_shots()
	_update_heartbeat(delta)
	if hud != null:
		hud._banner_t = maxf(0.0, hud._banner_t - delta)
	_update_sensors(delta)


func _update_heartbeat(delta: float) -> void:
	if controller == null:
		return
	var holding: bool = controller.holding_breath
	var pulse: float = controller.pulse
	var active := holding or pulse > 96.0
	if active:
		heartbeat_timer -= delta
		if heartbeat_timer <= 0.0:
			var vol := -9.0 if holding else -17.0
			_play_pcm(pcm_heartbeat, vol)
			heartbeat_timer = 60.0 / maxf(pulse, 45.0) * (1.12 if holding else 1.0)
	else:
		heartbeat_timer = minf(heartbeat_timer, 0.4)
	if was_holding and not holding:
		heartbeat_timer = 0.0
	was_holding = holding


func _update_sensors(delta: float) -> void:
	if weapon == null or controller == null:
		return
	# дальомер в прицеле
	rangefinder = 0.0
	if weapon.aim_blend > 0.5:
		var cam = controller.camera
		if cam != null:
			var from: Vector3 = cam.global_position
			var dir: Vector3 = -cam.global_transform.basis.z
			var q := PhysicsRayQueryParameters3D.create(from, from + dir * 500.0, 1 | 4 | 8)
			q.collide_with_areas = true
			var r := get_world_3d().direct_space_state.intersect_ray(q)
			if not r.is_empty():
				rangefinder = from.distance_to(r.position)
	# пометка цели в бинокле (10x)
	if controller.binocular and not weapon.aiming:
		var cam3 = controller.camera
		if cam3 != null:
			var f3: Vector3 = cam3.global_position
			var d3: Vector3 = -cam3.global_transform.basis.z
			var q3 := PhysicsRayQueryParameters3D.create(f3, f3 + d3 * 600.0, 1 | 4 | 8)
			q3.collide_with_areas = true
			var r3 := get_world_3d().direct_space_state.intersect_ray(q3)
			mark_info = ""
			if not r3.is_empty() and r3.collider is Area3D:
				var an: Node = r3.collider
				while an != null and not an.has_method("apply_hit"):
					an = an.get_parent()
				if an != null and an.has_method("is_dead"):
					var type_name := "Зверь"
					var type_v: Variant = an.get("animal_type")
					if type_v != null:
						match str(type_v):
							"deer":
								type_name = "Олень"
							"boar":
								type_name = "Кабан"
							"wolf":
								type_name = "Волк"
							"bear":
								type_name = "Медведь"
					if an.is_dead():
						type_name += " (добыча)"
					mark_info = "%s · %d м" % [type_name, int(round(f3.distance_to(r3.position)))]
	else:
		mark_info = ""
	# наведение на след
	track_timer -= delta
	if track_timer <= 0.0:
		track_timer = 0.12
		track_info = ""
		var cam2 = controller.camera
		if cam2 != null:
			var f2: Vector3 = cam2.global_position
			var d2: Vector3 = -cam2.global_transform.basis.z
			var q2 := PhysicsRayQueryParameters3D.create(f2, f2 + d2 * 70.0, 16)
			q2.collide_with_areas = true
			var r2 := get_world_3d().direct_space_state.intersect_ray(q2)
			if not r2.is_empty() and r2.collider is Area3D:
				track_info = str((r2.collider as Area3D).get_meta("track_info", ""))
