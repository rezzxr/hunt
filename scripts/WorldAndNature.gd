extends Node3D
## WorldAndNature.gd — бесшовный открытый мир: SDFGI-окружение, объёмный туман с лучами света,
## процедурный террейн 256×256 через FastNoiseLite + SurfaceTool, трипланарный шейдер земли,
## вода с глубинной пеной, тысячи деревьев/кустов/травы на MultiMesh с вершинным ветром,
## динамический ветер, цикл суток, пыльца-индикатор ветра и система следов для выслеживания.

signal time_changed(hour: float)
signal wind_changed(dir: Vector3, speed: float)

const WORLD_SIZE := 1024.0
const TERRAIN_RES := 256
const WATER_LEVEL := -1.2
const DAY_LENGTH := 600.0

const L_WORLD := 1

const PineScene := preload("res://assets/models_cc0/pine_1.glb")
const Pine2Scene := preload("res://assets/models_cc0/pine_2.glb")
const BirchScene := preload("res://assets/models_cc0/birch_1.glb")
const Birch2Scene := preload("res://assets/models_cc0/birch_3.glb")
const OakScene := preload("res://assets/models_cc0/oak_1.glb")
const MapleScene := preload("res://assets/models_cc0/maple_2.glb")
const BushScene := preload("res://assets/models_cc0/bush_large.glb")
const Bush2Scene := preload("res://assets/models_cc0/bush.glb")
const RockScene := preload("res://assets/models_cc0/rock_1.glb")
const Rock2Scene := preload("res://assets/models_cc0/rock_2.glb")
const FallenLogScene := preload("res://assets/models/fallen_log.glb")

# ---------------------------------------------------------------- статик-поле высот
static var _hills: FastNoiseLite = null
static var _ridge: FastNoiseLite = null
static var _detail: FastNoiseLite = null
static var _clearing: FastNoiseLite = null
static var _forest: FastNoiseLite = null
static var _spawn_h: float = NAN


static func _ensure_noise() -> void:
	if _hills != null:
		return
	_hills = FastNoiseLite.new()
	_hills.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_hills.seed = 1337
	_hills.frequency = 0.0021
	_hills.fractal_type = FastNoiseLite.FRACTAL_FBM
	_hills.fractal_octaves = 5
	_hills.fractal_gain = 0.5
	_hills.fractal_lacunarity = 2.05
	_ridge = FastNoiseLite.new()
	_ridge.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_ridge.seed = 991
	_ridge.frequency = 0.0042
	_ridge.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	_ridge.fractal_octaves = 4
	_ridge.fractal_gain = 0.5
	_detail = FastNoiseLite.new()
	_detail.noise_type = FastNoiseLite.TYPE_PERLIN
	_detail.seed = 5150
	_detail.frequency = 0.03
	_detail.fractal_type = FastNoiseLite.FRACTAL_FBM
	_detail.fractal_octaves = 3
	_clearing = FastNoiseLite.new()
	_clearing.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_clearing.seed = 4242
	_clearing.frequency = 0.0065
	_clearing.fractal_type = FastNoiseLite.FRACTAL_FBM
	_clearing.fractal_octaves = 3
	_forest = FastNoiseLite.new()
	_forest.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_forest.seed = 777
	_forest.frequency = 0.0045
	_forest.fractal_type = FastNoiseLite.FRACTAL_FBM
	_forest.fractal_octaves = 3


static func river_z(x: float) -> float:
	return 70.0 * sin(x * 0.0048) + 34.0 * sin(x * 0.0121 + 1.7) - 20.0 * sin(x * 0.0027 - 0.6)


static func _base_height(x: float, z: float) -> float:
	_ensure_noise()
	var h := _hills.get_noise_2d(x, z) * 34.0
	var r := 1.0 - absf(_ridge.get_noise_2d(x * 0.8 + 40.0, z * 0.8 - 90.0))
	h += (r * r) * 16.0 - 6.0
	h += _detail.get_noise_2d(x, z) * 1.6
	# скалистые утёсы: жёсткий порог гребня — обрывы с плоскими вершинами
	var crag := _ridge.get_noise_2d(x * 1.6 - 220.0, z * 1.6 + 140.0)
	if crag > 0.42:
		var plateau := smoothstep(0.42, 0.72, crag)
		h += plateau * 26.0
	# глубокие лесные овраги: узкие борозды вдоль второго хребта
	var gully := absf(_detail.get_noise_2d(x * 0.55 + 610.0, z * 0.55 - 330.0))
	if gully < 0.075:
		var cut := 1.0 - smoothstep(0.0, 0.075, gully)
		h -= cut * 9.5
	# каменистое русло горной реки: галечные террасы у магистрального русла уже
	# вырезаны в height_at; здесь добавляем боковые сечения-уступы
	var terrace := _hills.get_noise_2d(x * 0.9 + 90.0, z * 0.9 + 510.0)
	if terrace > 0.55:
		h += (terrace - 0.55) * 14.0
	return h


static func height_at(x: float, z: float) -> float:
	_ensure_noise()
	var h := _base_height(x, z)
	# плоская поляна спавна
	if _spawn_h != _spawn_h:
		_spawn_h = _base_height(0.0, 0.0)
	var ds := sqrt(x * x + z * z)
	var flat := 1.0 - smoothstep(16.0, 52.0, ds)
	if flat > 0.0:
		h = lerpf(h, _spawn_h, flat * 0.94)
	# русло реки
	var d_river := absf(z - river_z(x))
	var carve := 1.0 - smoothstep(9.0, 32.0, d_river)
	if carve > 0.0:
		var bed := WATER_LEVEL - 2.4 + _detail.get_noise_2d(x * 0.5 + 300.0, z * 0.5) * 0.7
		h = lerpf(h, bed, carve * 0.96)
	# озеро Восточное
	var dl := sqrt((x - 235.0) * (x - 235.0) + (z + 210.0) * (z + 210.0))
	var lake := 1.0 - smoothstep(45.0, 95.0, dl)
	if lake > 0.0:
		var lb := WATER_LEVEL - 3.5 + _detail.get_noise_2d(x * 0.4 - 120.0, z * 0.4 + 70.0) * 0.8
		h = lerpf(h, lb, lake * 0.97)
	# озеро Западное
	var dl2 := sqrt((x + 300.0) * (x + 300.0) + (z - 140.0) * (z - 140.0))
	var lake2 := 1.0 - smoothstep(28.0, 60.0, dl2)
	if lake2 > 0.0:
		h = lerpf(h, WATER_LEVEL - 3.0 + _detail.get_noise_2d(x * 0.6, z * 0.6) * 0.5, lake2 * 0.95)
	return h


static func normal_at(x: float, z: float) -> Vector3:
	var e := 1.5
	var h_l := height_at(x - e, z)
	var h_r := height_at(x + e, z)
	var h_d := height_at(x, z - e)
	var h_u := height_at(x, z + e)
	return Vector3(-(h_r - h_l) / (2.0 * e), 1.0, -(h_u - h_d) / (2.0 * e)).normalized()


static func slope_at(x: float, z: float) -> float:
	return normal_at(x, z).y


# ---------------------------------------------------------------- состояние
var day_time := 0.30
var wind_dir := Vector3(1, 0, 0.3).normalized()
var wind_speed := 2.5
var wind_heading := 0.6

var sun: DirectionalLight3D
var env_node: WorldEnvironment
var env: Environment
var sky_mat: ProceduralSkyMaterial
var _sky_mat: ShaderMaterial = null
var wetness := 0.0
var weather_state := 0
var weather_names: PackedStringArray = PackedStringArray([
	"Ясно", "Облачно", "Ливень", "Туманное утро",
])
var water_mat: ShaderMaterial
var terrain_mat: ShaderMaterial
var terrain_mi: MeshInstance3D

var bush_points: Array = []
var tree_grid: Dictionary = {}
var grass_mm: MultiMeshInstance3D = null
var grass_mat: ShaderMaterial = null
var grass_mesh: ArrayMesh = null
var grass_center := Vector3.ZERO
var grass_ready := false
var _grass_rng := RandomNumberGenerator.new()
var tracks: Array = []
var pollen: GPUParticles3D
var follow_target: Node3D = null

var wind_mats: Array = []
var time_mats: Array = []

var rng := RandomNumberGenerator.new()
var _wind_phase := 0.0


func _ready() -> void:
	rng.seed = 0xC0FF_EE11
	_ensure_noise()
	_build_environment()
	_build_light()
	_build_terrain()
	_build_water()
	_build_vegetation()
	_build_pollen()
	_build_navigation()


func set_follow_target(t: Node3D) -> void:
	follow_target = t


func get_wind() -> Vector3:
	var v := wind_dir * wind_speed
	v.y = sin(_wind_phase * 0.9) * wind_speed * 0.06
	return v


func get_wind_speed() -> float:
	return wind_speed


func is_in_bush(pos: Vector3) -> float:
	var best := 0.0
	for b in bush_points:
		var bp: Vector3 = b["pos"]
		var dx := pos.x - bp.x
		var dz := pos.z - bp.z
		var d2 := dx * dx + dz * dz
		var r: float = b["r"]
		if d2 < r * r:
			var f := 1.0 - sqrt(d2) / r
			if f > best:
				best = f
	return best


static func is_in_grass(pos: Vector3) -> bool:
	_ensure_noise()
	if absf(pos.x) > WORLD_SIZE * 0.5 - 6.0 or absf(pos.z) > WORLD_SIZE * 0.5 - 6.0:
		return false
	var h := height_at(pos.x, pos.z)
	if h < WATER_LEVEL + 0.45 or h > 28.0:
		return false
	if _clearing.get_noise_2d(pos.x, pos.z) > 0.55:
		return false
	return true


static func is_clearing_edge(x: float, z: float) -> bool:
	_ensure_noise()
	var c: float = _clearing.get_noise_2d(x, z)
	return c > 0.22 and c < 0.62


static func grass_cover(pos: Vector3) -> float:
	_ensure_noise()
	if not is_in_grass(pos):
		return 0.0
	var cl := _clearing.get_noise_2d(pos.x, pos.z)
	return clampf((0.55 - cl) / 0.15, 0.0, 1.0)


func tree_hit_test(pos: Vector3) -> Dictionary:
	var cx := int(floor(pos.x / 8.0))
	var cz := int(floor(pos.z / 8.0))
	for ix in range(cx - 1, cx + 2):
		for iz in range(cz - 1, cz + 2):
			var key := Vector2i(ix, iz)
			if not tree_grid.has(key):
				continue
			for t in tree_grid[key]:
				var tp: Vector3 = t["pos"]
				var dx := pos.x - tp.x
				var dz := pos.z - tp.z
				var d := sqrt(dx * dx + dz * dz)
				var rr: float = t["trunk_r"]
				if d < rr:
					return {"kind": "wood", "pos": tp}
				var top: float = t["top"]
				if pos.y > tp.y + 0.35 and pos.y < tp.y + top and d < t["crown_r"]:
					return {"kind": "leaves", "pos": Vector3(tp.x, pos.y, tp.z)}
	return {}


# ---------------------------------------------------------------- окружение
func _build_environment() -> void:
	env_node = WorldEnvironment.new()
	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	_sky_mat = ShaderMaterial.new()
	var sky_sh := Shader.new()
	sky_sh.code = """
shader_type sky;

uniform vec3 day_top : source_color = vec3(0.14, 0.31, 0.62);
uniform vec3 day_horizon : source_color = vec3(0.62, 0.74, 0.86);
uniform vec3 dawn_top : source_color = vec3(0.10, 0.16, 0.38);
uniform vec3 dawn_horizon : source_color = vec3(0.98, 0.58, 0.34);
uniform vec3 dusk_top : source_color = vec3(0.09, 0.10, 0.28);
uniform vec3 dusk_horizon : source_color = vec3(0.92, 0.36, 0.22);
uniform vec3 night_top : source_color = vec3(0.012, 0.018, 0.05);
uniform vec3 night_horizon : source_color = vec3(0.05, 0.07, 0.13);
uniform float sun_height : hint_range(-1.0, 1.0) = 0.55;
uniform float sun_amount : hint_range(0.0, 1.0) = 1.0;
uniform vec3 sun_dir = vec3(0.4, 0.55, -0.5);
uniform float cloud_cover : hint_range(0.0, 1.0) = 0.45;
uniform float cloud_speed : hint_range(0.0, 2.0) = 0.35;
uniform float time_offset = 0.0;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 5; i++) {
		v += a * vnoise(p);
		p = p * 2.03 + vec2(17.1, 9.7);
		a *= 0.5;
	}
	return v;
}

void sky() {
	vec3 dir = normalize(EYEDIR);
	float h = clamp(dir.y, -1.0, 1.0);
	float day_f = smoothstep(-0.12, 0.25, sun_height);
	float dawn_f = (1.0 - abs(sun_height - 0.06) * 5.0);
	dawn_f = clamp(dawn_f, 0.0, 1.0) * step(-0.2, sun_height);
	float dusk_f = dawn_f;

	vec3 top = mix(night_top, day_top, day_f);
	vec3 hor = mix(night_horizon, day_horizon, day_f);
	top = mix(top, dawn_top, dawn_f * 0.85);
	hor = mix(hor, dawn_horizon, dawn_f * 0.92);
	top = mix(top, dusk_top, dusk_f * 0.45);
	hor = mix(hor, dusk_horizon, dusk_f * 0.55);

	float grad = pow(1.0 - clamp(h, 0.0, 1.0), 1.4);
	vec3 col = mix(top, hor, grad);

	// солнечный диск и ореол
	float sd = max(dot(dir, normalize(sun_dir)), 0.0);
	float disc = smoothstep(0.9992, 0.9997, sd);
	float halo = pow(sd, 180.0) * 0.55 + pow(sd, 12.0) * 0.14;
	vec3 sun_col = mix(vec3(1.0, 0.72, 0.42), vec3(1.0, 0.96, 0.88), clamp(sun_height * 2.0, 0.0, 1.0));
	col += sun_col * (disc * 3.2 + halo) * sun_amount * step(-0.08, sun_height);

	// многослойные облака: медленно плывущие перистые + кучевые
	if (dir.y > 0.015) {
		vec2 cuv = dir.xz / max(dir.y, 0.03);
		float t = TIME * cloud_speed + time_offset;
		// перистые — высоко, быстро-медленный сдвиг
		float cir = fbm(cuv * 0.55 + vec2(t * 0.14, t * 0.05));
		cir = smoothstep(0.58, 0.78, cir) * 0.55;
		// кучевые — ниже, крупнее и плотнее
		float cum = fbm(cuv * 1.15 + vec2(t * 0.3, t * 0.11));
		float dens = smoothstep(1.0 - cloud_cover * 0.85, 1.0 - cloud_cover * 0.25, cum);
		// затенение снизу и подсветка солнцем
		float lit = 0.55 + 0.45 * max(dot(normalize(vec3(cum, 0.35, cir)), normalize(sun_dir)), 0.0);
		vec3 cloud_col = mix(vec3(0.52, 0.55, 0.60), vec3(1.0, 0.99, 0.96), lit);
		float warm = clamp(1.0 - abs(sun_height) * 3.0, 0.0, 1.0);
		cloud_col = mix(cloud_col, vec3(1.0, 0.66, 0.46), warm * 0.45);
		float night_c = smoothstep(0.2, -0.1, sun_height);
		cloud_col = mix(cloud_col, vec3(0.05, 0.06, 0.10), night_c * 0.9);
		float alpha = clamp(cir * 0.7 + dens * 0.92, 0.0, 1.0) * smoothstep(0.015, 0.12, dir.y);
		col = mix(col, cloud_col, alpha);
	}

	// звёзды ночью
	if (sun_height < -0.05 && dir.y > 0.0) {
		vec2 sp = dir.xz * 180.0 / max(dir.y, 0.05);
		float st = hash21(floor(sp));
		float star = step(0.9975, st) * smoothstep(-0.05, -0.25, sun_height);
		col += vec3(0.9, 0.93, 1.0) * star * 0.85;
	}

	COLOR = col;
}
"""
	_sky_mat.shader = sky_sh
	sky.sky_material = _sky_mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	# тени не глухие чёрные дыры (п.2 ТЗ): небесный ambient + подпорка
	env.ambient_light_energy = 1.35
	env.ambient_light_sky_contribution = 1.0
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY

	# SSAO среднего качества — контактные тени у оснований без убийцы FPS
	env.ssao_enabled = true
	env.ssao_radius = 0.85
	env.ssao_intensity = 1.45
	env.ssao_power = 1.6
	env.ssao_detail = 0.5
	env.ssao_horizon = 0.08

	# лёгкий низинный туман (воздушная перспектива), без SDFGI/SSIL/объёмного тумана
	env.fog_enabled = true
	env.fog_light_color = Color(0.60, 0.68, 0.76)
	env.fog_light_energy = 1.05
	env.fog_density = 0.0042
	env.fog_sky_affect = 0.32
	env.fog_height_density = 0.018
	env.fog_aerial_perspective = 0.35
	env.fog_sky_affect = 0.3

	# пожиратели GPU выключены (п.23): SDFGI и SSIL
	env.sdfgi_enabled = false
	env.ssil_enabled = false
	env.ssr_enabled = false
	env.volumetric_fog_enabled = false

	# киношный ACES: глубокие тены, тёплый свет, чистые природные оттенки
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.18
	env.tonemap_white = 1.2

	env.glow_enabled = true
	env.glow_intensity = 0.42
	env.glow_strength = 0.85
	env.glow_bloom = 0.04
	env.glow_hdr_threshold = 1.12
	env.glow_hdr_scale = 2.0

	env.adjustment_enabled = true
	env.adjustment_brightness = 1.06
	env.adjustment_contrast = 1.12
	env.adjustment_saturation = 1.15
	env.adjustment_color_correction = null

	env_node.environment = env
	add_child(env_node)


func _build_light() -> void:
	sun = DirectionalLight3D.new()
	sun.name = "SunMoon"
	sun.light_color = Color(1.0, 0.97, 0.91)
	# яркое дневное/рассветное солнце (п.2 ТЗ)
	sun.light_energy = 2.1
	sun.shadow_enabled = true
	#2 каскада2048 — чёткие контактные тены камней/лап/винтовки без просадки FPS
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.directional_shadow_max_distance = 170.0
	sun.directional_shadow_split_1 = 0.09
	sun.directional_shadow_split_2 = 0.28
	sun.directional_shadow_blend_splits = true
	sun.light_angular_distance = 1.1
	sun.shadow_blur = 1.6
	sun.shadow_opacity = 0.85
	sun.shadow_bias = 0.045
	sun.shadow_normal_bias = 0.7
	add_child(sun)
	sun.rotation_degrees = Vector3(-38.0, 32.0, 0.0)


# ---------------------------------------------------------------- террейн
func _build_terrain() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var res := TERRAIN_RES
	var step := WORLD_SIZE / float(res - 1)
	var half := WORLD_SIZE * 0.5
	for iy in res:
		var z := -half + float(iy) * step
		for ix in res:
			var x := -half + float(ix) * step
			var y := height_at(x, z)
			st.set_normal(Vector3.UP)
			st.set_uv(Vector2(x, z) * 0.05)
			st.add_vertex(Vector3(x, y, z))
	for iy in res - 1:
		for ix in res - 1:
			var a := iy * res + ix
			var b := a + 1
			var c := a + res
			var d := c + 1
			st.add_index(a)
			st.add_index(b)
			st.add_index(c)
			st.add_index(b)
			st.add_index(d)
			st.add_index(c)
	st.generate_normals()
	var mesh := st.commit()

	terrain_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx, diffuse_burley;

uniform sampler2D grass_alb : source_color, repeat_enable;
uniform sampler2D grass_nrm : repeat_enable;
uniform sampler2D soil_alb : source_color, repeat_enable;
uniform sampler2D soil_nrm : repeat_enable;
uniform sampler2D litter_alb : source_color, repeat_enable;
uniform sampler2D litter_nrm : repeat_enable;
uniform sampler2D rock_alb : source_color, repeat_enable;
uniform sampler2D rock_nrm : repeat_enable;
uniform sampler2D grass_rough : repeat_enable;
uniform sampler2D soil_rough : repeat_enable;
uniform sampler2D litter_rough : repeat_enable;
uniform sampler2D rock_rough : repeat_enable;
uniform float tri_scale = 0.11;
uniform float wetline = -1.2;
uniform float wetness = 0.0;
varying vec3 wpos;
varying vec3 wnormal;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnormal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

vec3 tri_albedo(sampler2D tex, vec3 p, vec3 n, float s) {
	vec3 bw = abs(n);
	bw = bw * bw * bw * bw;
	bw /= max(bw.x + bw.y + bw.z, 0.0001);
	vec3 cx = texture(tex, p.zy * s).rgb;
	vec3 cy = texture(tex, p.xz * s).rgb;
	vec3 cz = texture(tex, p.xy * s).rgb;
	return cx * bw.x + cy * bw.y + cz * bw.z;
}

vec3 tri_normal(sampler2D tex, vec3 p, vec3 n, float s) {
	vec3 bw = abs(n);
	bw = bw * bw * bw * bw;
	bw /= max(bw.x + bw.y + bw.z, 0.0001);
	vec4 cx = texture(tex, p.zy * s);
	vec4 cy = texture(tex, p.xz * s);
	vec4 cz = texture(tex, p.xy * s);
	vec3 nx = vec3(cx.z, cx.y, cx.x) * 2.0 - 1.0;
	vec3 ny = vec3(cy.x, cy.z, cy.y) * 2.0 - 1.0;
	vec3 nz = vec3(cz.x, cz.y, cz.z) * 2.0 - 1.0;
	return normalize(nx * bw.x + ny * bw.y + nz * bw.z + n * (bw.x + bw.y + bw.z));
}

void fragment() {
	vec3 n = normalize(wnormal);
	float slope = 1.0 - clamp(n.y, 0.0, 1.0);
	float h = wpos.y;

	float rock_m = smoothstep(0.42, 0.66, slope) + smoothstep(20.0, 32.0, h) * 0.65;
	rock_m = clamp(rock_m, 0.0, 1.0);
	float soil_m = smoothstep(0.17, 0.36, slope) * (1.0 - rock_m);
	float litter_m = (1.0 - smoothstep(0.10, 0.26, slope)) * smoothstep(0.2, 0.7, tri_albedo(litter_alb, wpos, n, tri_scale * 0.55).r) * (1.0 - rock_m) * 0.85;
	float grass_m = clamp(1.0 - rock_m - soil_m - litter_m, 0.0, 1.0);

	vec3 alb =
		tri_albedo(grass_alb, wpos, n, tri_scale) * grass_m +
		tri_albedo(soil_alb, wpos, n, tri_scale * 1.3) * soil_m +
		tri_albedo(litter_alb, wpos, n, tri_scale * 1.6) * litter_m +
		tri_albedo(rock_alb, wpos, n, tri_scale * 0.8) * rock_m;

	vec3 dn =
		tri_normal(grass_nrm, wpos, n, tri_scale) * grass_m +
		tri_normal(soil_nrm, wpos, n, tri_scale * 1.3) * soil_m +
		tri_normal(litter_nrm, wpos, n, tri_scale * 1.6) * litter_m +
		tri_normal(rock_nrm, wpos, n, tri_scale * 0.8) * rock_m;
	vec3 det = normalize(mix(n, dn, 0.65));

	// лесные тропинки, колеи и мох по маске хвои/склона (высотный бленд по шуму)
	float lit_r = tri_albedo(litter_alb, wpos, n, tri_scale * 1.6).r;
	float hb = tri_albedo(grass_alb, wpos, n, tri_scale * 2.4).g;
	float path_m = smoothstep(0.60, 0.80, lit_r) * (1.0 - smoothstep(0.05, 0.15, slope)) * (1.0 - rock_m);
	path_m *= smoothstep(0.28, 0.52, hb + lit_r * 0.3);
	float moss_m = smoothstep(0.30, 0.46, lit_r) * smoothstep(0.10, 0.28, slope) * (1.0 - rock_m) * (1.0 - path_m);
	// грунтовая дорога с колеями: два параллельных пропашных следа
	float road_band = smoothstep(0.55, 0.75, lit_r) * (1.0 - smoothstep(0.04, 0.11, slope)) * (1.0 - rock_m);
	float rut = sin(wpos.x * 1.9 + wpos.z * 0.35) * sin(wpos.z * 0.9);
	float rut_m = road_band * smoothstep(0.15, 0.75, rut);
	vec3 path_col = vec3(0.225, 0.175, 0.125) * (0.75 + 0.5 * lit_r);
	path_col = mix(path_col, vec3(0.14, 0.10, 0.07), rut_m * 0.65);
	vec3 moss_col = vec3(0.105, 0.16, 0.07);
	alb = mix(alb, path_col, path_m * 0.85);
	alb = mix(alb, moss_col, moss_m * 0.7);

	// береговая линия + дождевое намокание (wetness из WeatherSystem)
	float wet = 1.0 - smoothstep(0.0, 1.8, h - wetline);
	float wetm = clamp(wet + wetness * 0.9, 0.0, 1.0);
	ALBEDO = alb * mix(1.0, 0.52, wetm);
	float rough_base =
		tri_albedo(grass_rough, wpos, n, tri_scale).r * grass_m +
		tri_albedo(soil_rough, wpos, n, tri_scale * 1.3).r * soil_m +
		tri_albedo(litter_rough, wpos, n, tri_scale * 1.6).r * litter_m +
		tri_albedo(rock_rough, wpos, n, tri_scale * 0.8).r * rock_m;
	ROUGHNESS = mix(clamp(rough_base, 0.35, 0.98), 0.12, wetm);
	METALLIC = 0.0;
	SPECULAR = mix(0.3, 1.0, wetm);
	NORMAL = (INV_VIEW_MATRIX * vec4(det, 0.0)).xyz;
}
"""
	terrain_mat.shader = sh
	terrain_mat.set_shader_parameter("grass_alb", _tex_grass_albedo())
	terrain_mat.set_shader_parameter("grass_nrm", _tex_grass_normal())
	terrain_mat.set_shader_parameter("soil_alb", _tex_soil_albedo())
	terrain_mat.set_shader_parameter("soil_nrm", _tex_soil_normal())
	terrain_mat.set_shader_parameter("litter_alb", _tex_litter_albedo())
	terrain_mat.set_shader_parameter("litter_nrm", _tex_litter_normal())
	terrain_mat.set_shader_parameter("rock_alb", _tex_rock_albedo())
	terrain_mat.set_shader_parameter("rock_nrm", _tex_rock_normal())
	terrain_mat.set_shader_parameter("grass_rough", _tex_grass_rough())
	terrain_mat.set_shader_parameter("soil_rough", _tex_soil_rough())
	terrain_mat.set_shader_parameter("litter_rough", _tex_litter_rough())
	terrain_mat.set_shader_parameter("rock_rough", _tex_rock_rough())

	terrain_mi = MeshInstance3D.new()
	terrain_mi.name = "Terrain"
	terrain_mi.mesh = mesh
	terrain_mi.material_override = terrain_mat
	terrain_mi.create_trimesh_collision()
	var body := terrain_mi.get_child(0) as StaticBody3D
	if body != null:
		body.collision_layer = 1
		body.collision_mask = 0
	add_child(terrain_mi)


# ---------------------------------------------------------------- вода
func _build_water() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var res := 48
	var size := WORLD_SIZE + 64.0
	var half := size * 0.5
	for iy in res:
		var z := -half + size * float(iy) / float(res - 1)
		for ix in res:
			var x := -half + size * float(ix) / float(res - 1)
			st.set_normal(Vector3.UP)
			st.set_uv(Vector2(x, z) * 0.04)
			st.add_vertex(Vector3(x, WATER_LEVEL, z))
	for iy in res - 1:
		for ix in res - 1:
			var a := iy * res + ix
			var b := a + 1
			var c := a + res
			var d := c + 1
			st.add_index(a)
			st.add_index(b)
			st.add_index(c)
			st.add_index(b)
			st.add_index(d)
			st.add_index(c)
	st.generate_normals()
	var mesh := st.commit()

	water_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx, diffuse_burley;

uniform sampler2D ripple_nrm : repeat_enable;
uniform sampler2D depth_tex : hint_depth_texture, filter_linear_mipmap;
uniform float time = 0.0;
uniform float rain_amount = 0.0;
uniform float wetness = 0.0;
uniform vec3 shallow_col : source_color = vec3(0.22, 0.4, 0.38);
uniform vec3 deep_col : source_color = vec3(0.03, 0.11, 0.15);
uniform vec3 sky_ref : source_color = vec3(0.45, 0.6, 0.75);
varying vec3 wpos;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float w1 = sin(wpos.x * 0.11 + time * 1.1) * cos(wpos.z * 0.08 - time * 0.8);
	float w2 = sin(wpos.x * 0.043 - time * 0.6) * sin(wpos.z * 0.05 + time * 0.5);
	// ветровые волны усиливаются дождём: мелкая рябь по всей глади
	float w3 = sin(wpos.x * 1.7 + time * 6.0) * cos(wpos.z * 1.4 - time * 5.2) * rain_amount * 0.02;
	VERTEX.y += (w1 * 0.05 + w2 * 0.07 + w3);
}

void fragment() {
	vec2 uv1 = wpos.xz * 0.055 + vec2(time * 0.03, time * 0.021);
	vec2 uv2 = wpos.xz * 0.101 - vec2(time * 0.023, time * 0.036);
	// дождевая рябь: третий быстрый слой нормалей
	vec2 uv3 = wpos.xz * 0.42 + vec2(time * 0.21, -time * 0.17);
	vec3 n1 = texture(ripple_nrm, uv1).rgb * 2.0 - 1.0;
	vec3 n2 = texture(ripple_nrm, uv2).rgb * 2.0 - 1.0;
	vec3 n3 = texture(ripple_nrm, uv3).rgb * 2.0 - 1.0;
	float ra = rain_amount * 0.85;
	vec3 wn = normalize(vec3(n1.x + n2.x + n3.x * ra, 1.7, n1.y + n2.y + n3.y * ra));
	NORMAL = (INV_VIEW_MATRIX * vec4(wn, 0.0)).xyz;

	float raw = texture(depth_tex, SCREEN_UV).r;
	vec4 vpos = INV_PROJECTION_MATRIX * vec4(vec3(SCREEN_UV * 2.0 - 1.0, raw), 1.0);
	vpos.xyz /= vpos.w;
	float scene_d = max(-vpos.z, 0.0);
	float water_d = max(-VERTEX.z, 0.0);
	float depth = max(scene_d - water_d, 0.0);

	float sh = clamp(depth / 3.5, 0.0, 1.0);
	ALBEDO = mix(shallow_col, deep_col, sh * sh);
	float foam = 1.0 - smoothstep(0.0, 0.6, depth);
	foam += (1.0 - smoothstep(0.6, 2.2, depth)) * 0.35;
	// белая пена вокруг валунов/мелководья: высокочастотный кант глубины
	float boulder = smoothstep(1.1, 0.35, depth) * step(0.15, depth);
	foam += boulder * (0.35 + 0.35 * sin(TIME * 3.1 + wpos.x * 2.3 + wpos.z * 1.9));
	// круги-всплески от ливня
	float rings = rain_amount * (0.5 + 0.5 * sin(TIME * 9.0 + wpos.x * 3.7 + wpos.z * 2.9));
	foam += rings * 0.45;
	foam *= 0.5 + 0.5 * sin(TIME * 2.4 + wpos.x * 0.6 + wpos.z * 0.5);
	foam = clamp(foam, 0.0, 1.0);
	ALBEDO = mix(ALBEDO, vec3(0.86, 0.90, 0.89), foam * 0.78);

	vec3 vdir = normalize(VIEW);
	float fres = pow(1.0 - clamp(dot(vdir, normalize(NORMAL)), 0.0, 1.0), 3.0);
	ALBEDO = mix(ALBEDO, sky_ref, fres * 0.55);
	ROUGHNESS = mix(0.05, 0.22, sh) - fres * 0.03;
	SPECULAR = 1.1;
	ALPHA = clamp(mix(0.72, 0.97, sh) + fres * 0.2 + foam * 0.2, 0.0, 1.0);
}
"""
	water_mat.shader = sh
	water_mat.set_shader_parameter("ripple_nrm", _tex_ripple_normal())

	var mi := MeshInstance3D.new()
	mi.name = "Water"
	mi.mesh = mesh
	mi.material_override = water_mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	time_mats.append(water_mat)


func _tree_grid_add(x: float, z: float, h: float, s: float, crown_r: float, top: float) -> void:
	var key := Vector2i(int(floor(x / 8.0)), int(floor(z / 8.0)))
	if not tree_grid.has(key):
		tree_grid[key] = []
	tree_grid[key].append({
		"pos": Vector3(x, h, z),
		"trunk_r": 0.2 * s,
		"crown_r": crown_r * s + 0.6,
		"top": top * s,
	})


func _make_multimesh(mesh: Mesh, transforms: Array, colors: Array, use_colors: bool,
		vis_range: float = 0.0) -> void:
	if transforms.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.use_colors = use_colors
	mm.instance_count = transforms.size()
	for i in transforms.size():
		mm.set_instance_transform(i, transforms[i])
		if use_colors and i < colors.size():
			mm.set_instance_color(i, colors[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	# мелкие объекты (кусты/папоротники/камыши) не отбрасывают теней — пункт24
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if vis_range > 0.0:
		mmi.visibility_range_end = vis_range
		mmi.visibility_range_end_margin = 10.0
		mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
		mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	add_child(mmi)


func _build_grass() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var r := RandomNumberGenerator.new()
	r.seed = 31337
	for bi in 40:
		var cx := r.randf_range(-0.22, 0.22)
		var cz := r.randf_range(-0.22, 0.22)
		var h := r.randf_range(0.34, 0.72)
		var w := r.randf_range(0.016, 0.034)
		var lean := Vector3(r.randf_range(-0.2, 0.2), 0.0, r.randf_range(-0.2, 0.2))
		#1 сегмент =4 вершины /2 треугольника на травинку (п.24:3-5 вершин)
		var segs := 1
		var base := Vector3(cx, 0.0, cz)
		var side := Vector3(cos(r.randf_range(0.0, TAU)), 0.0, sin(r.randf_range(0.0, TAU))) * w
		var prev_a := base - side
		var prev_b := base + side
		var prev_idx_a := -1
		var prev_idx_b := -1
		for s in segs + 1:
			var t := float(s) / float(segs)
			var bendv := lean * (t * t)
			var wob := sin(t * 3.14159) * 0.02
			var center := base + Vector3(0, h * t, 0) + bendv + Vector3(wob, 0, wob * 0.5)
			var taper := side * (1.0 - t * 0.92)
			var a := center - taper
			var b := center + taper
			var flex := t
			var col := Color(1, 1, 1, flex)
			st.set_color(col)
			st.set_uv(Vector2(0.0, t))
			st.add_vertex(a)
			st.set_color(col)
			st.set_uv(Vector2(1.0, t))
			st.add_vertex(b)
			var ia := s * 2
			var ib := ia + 1
			if s > 0:
				st.add_index(prev_idx_a)
				st.add_index(ia)
				st.add_index(prev_idx_b)
				st.add_index(prev_idx_b)
				st.add_index(ia)
				st.add_index(ib)
			prev_idx_a = ia
			prev_idx_b = ib
			prev_a = a
			prev_b = b
	st.index()
	st.generate_normals()
	return st.commit()


func _collect_tree_candidates() -> Array:
	"""1500-1800 деревьев: плотная сетка + добор, дедуп через пространственную сетку."""
	var cand: Array = []
	var cells: Dictionary = {}
	var half := WORLD_SIZE * 0.5 - 14.0
	var z := -half
	while z <= half:
		var x := -half
		while x <= half:
			var fx := x + _grass_rng.randf_range(-5.0, 5.0)
			var fz := z + _grass_rng.randf_range(-5.0, 5.0)
			var f: float = _forest.get_noise_2d(fx, fz)
			var cl: float = _clearing.get_noise_2d(fx, fz)
			if f > -0.16 and cl < 0.46:
				var h := height_at(fx, fz)
				var n := normal_at(fx, fz)
				if h > WATER_LEVEL + 0.7 and h < 30.0 and n.y > 0.74 and sqrt(fx * fx + fz * fz) > 14.0:
					var key := Vector2i(int(floor(fx / 7.0)), int(floor(fz / 7.0)))
					var dup := false
					for cx2 in range(key.x - 1, key.x + 2):
						for cz2 in range(key.y - 1, key.y + 2):
							if cells.has(Vector2i(cx2, cz2)):
								dup = true
								break
						if dup:
							break
					if not dup:
						cand.append([fx, fz, h, f])
						cells[key] = true
			x += 10.0
		z += 10.0
	if cand.size() < 1500:
		var z2 := -half
		while z2 <= half and cand.size() < 1800:
			var x2 := -half
			while x2 <= half and cand.size() < 1800:
				var fx2 := x2 + _grass_rng.randf_range(-4.0, 4.0)
				var fz2 := z2 + _grass_rng.randf_range(-4.0, 4.0)
				var f2: float = _forest.get_noise_2d(fx2, fz2)
				var cl2: float = _clearing.get_noise_2d(fx2, fz2)
				if f2 > -0.26 and cl2 < 0.52:
					var h2 := height_at(fx2, fz2)
					var n2 := normal_at(fx2, fz2)
					if h2 > WATER_LEVEL + 0.7 and h2 < 30.0 and n2.y > 0.74 and sqrt(fx2 * fx2 + fz2 * fz2) > 14.0:
						var key2 := Vector2i(int(floor(fx2 / 7.0)), int(floor(fz2 / 7.0)))
						var dup2 := false
						for cx3 in range(key2.x - 1, key2.x + 2):
							for cz3 in range(key2.y - 1, key2.y + 2):
								if cells.has(Vector2i(cx3, cz3)):
									dup2 = true
									break
							if dup2:
								break
						if not dup2:
							cand.append([fx2, fz2, h2, f2])
							cells[key2] = true
				x2 += 7.0
			z2 += 7.0
	while cand.size() > 1500:
		var rm: Array = cand.pop_back()
		cells.erase(Vector2i(int(floor(rm[0] / 7.0)), int(floor(rm[1] / 7.0))))
	return cand


func _collect_bush_candidates() -> Array:
	"""2400-2600 кустов подлеска (дедуп по сетке)."""
	var cand: Array = []
	var cells: Dictionary = {}
	var half := WORLD_SIZE * 0.5 - 18.0
	var z := -half
	while z <= half:
		var x := -half
		while x <= half:
			var bx := x + _grass_rng.randf_range(-3.0, 3.0)
			var bz := z + _grass_rng.randf_range(-3.0, 3.0)
			var bf: float = _forest.get_noise_2d(bx, bz)
			var bcl: float = _clearing.get_noise_2d(bx, bz)
			if bf > -0.30 and bcl < 0.52:
				var bh := height_at(bx, bz)
				var bn := normal_at(bx, bz)
				if bh > WATER_LEVEL + 0.5 and bn.y > 0.66 and sqrt(bx * bx + bz * bz) > 11.0:
					var key := Vector2i(int(floor(bx / 5.0)), int(floor(bz / 5.0)))
					var dup := false
					for cx2 in range(key.x - 1, key.x + 2):
						for cz2 in range(key.y - 1, key.y + 2):
							if cells.has(Vector2i(cx2, cz2)):
								dup = true
								break
						if dup:
							break
					if not dup:
						cand.append([bx, bz, bh])
						cells[key] = true
			x += 5.0
		z += 5.0
	if cand.size() < 2400:
		var z2 := -half
		while z2 <= half and cand.size() < 2600:
			var x2 := -half
			while x2 <= half and cand.size() < 2600:
				var bx2 := x2 + _grass_rng.randf_range(-2.5, 2.5)
				var bz2 := z2 + _grass_rng.randf_range(-2.5, 2.5)
				var bf2: float = _forest.get_noise_2d(bx2, bz2)
				var bcl2: float = _clearing.get_noise_2d(bx2, bz2)
				if bf2 > -0.38 and bcl2 < 0.58:
					var bh2 := height_at(bx2, bz2)
					var bn2 := normal_at(bx2, bz2)
					if bh2 > WATER_LEVEL + 0.5 and bn2.y > 0.66 and sqrt(bx2 * bx2 + bz2 * bz2) > 11.0:
						var key2 := Vector2i(int(floor(bx2 / 5.0)), int(floor(bz2 / 5.0)))
						var dup2 := false
						for cx3 in range(key2.x - 1, key2.x + 2):
							for cz3 in range(key2.y - 1, key2.y + 2):
								if cells.has(Vector2i(cx3, cz3)):
									dup2 = true
									break
							if dup2:
								break
						if not dup2:
							cand.append([bx2, bz2, bh2])
							cells[key2] = true
				x2 += 5.0
			z2 += 5.0
	while cand.size() > 1300:
		var rm: Array = cand.pop_back()
		cells.erase(Vector2i(int(floor(rm[0] / 5.0)), int(floor(rm[1] / 5.0))))
	return cand


func _collect_fern_candidates() -> Array:
	"""800-900 папоротников: мелкий подлесок в тени леса."""
	var cand: Array = []
	var cells: Dictionary = {}
	var half := WORLD_SIZE * 0.5 - 20.0
	var z := -half
	while z <= half and cand.size() < 900:
		var x := -half
		while x <= half and cand.size() < 900:
			var fx := x + _grass_rng.randf_range(-4.0, 4.0)
			var fz := z + _grass_rng.randf_range(-4.0, 4.0)
			var f: float = _forest.get_noise_2d(fx, fz)
			var cl: float = _clearing.get_noise_2d(fx, fz)
			if f > -0.10 and cl < 0.50:
				var h := height_at(fx, fz)
				var n := normal_at(fx, fz)
				if h > WATER_LEVEL + 0.5 and h < 28.0 and n.y > 0.72 and sqrt(fx * fx + fz * fz) > 12.0:
					var key := Vector2i(int(floor(fx / 4.0)), int(floor(fz / 4.0)))
					var dup := false
					for cx2 in range(key.x - 1, key.x + 2):
						for cz2 in range(key.y - 1, key.y + 2):
							if cells.has(Vector2i(cx2, cz2)):
								dup = true
								break
						if dup:
							break
					if not dup:
						cand.append([fx, fz, h])
						cells[key] = true
			x += 9.0
		z += 9.0
	return cand


func _build_vegetation() -> void:
	_grass_rng.seed = 0xF00D_5EED
	# CC0-деревья: хвойные (Quaternius), лиственные (Quaternius), кусты, камни
	var pine_mesh := _glb_mesh(PineScene, "NormalTree_1")
	var pine2_mesh := _glb_mesh(Pine2Scene, "NormalTree_2")
	var birch_mesh := _glb_mesh(BirchScene, "BirchTree_1")
	var birch2_mesh := _glb_mesh(Birch2Scene, "BirchTree_3")
	var oak_mesh := _glb_mesh(OakScene, "NormalTree_4")
	var maple_mesh := _glb_mesh(MapleScene, "MapleTree_2")
	var bush_mesh := _glb_mesh(BushScene, "Bush_Large")
	var bush2_mesh := _glb_mesh(Bush2Scene, "Bush")
	var rock_mesh := _glb_mesh(RockScene, "Rock_1")
	var rock2_mesh := _glb_mesh(Rock2Scene, "Rock_2")
	var pine_tf: Array = []
	var pine2_tf: Array = []
	var birch_tf: Array = []
	var birch2_tf: Array = []
	var oak_tf: Array = []
	var maple_tf: Array = []
	for cand in _collect_tree_candidates():
		var fx: float = cand[0]
		var fz: float = cand[1]
		var h: float = cand[2]
		var f: float = cand[3]
		var yaw := _grass_rng.randf_range(0.0, TAU)
		var s := _grass_rng.randf_range(0.72, 1.32)
		var sy := _grass_rng.randf_range(0.8, 1.25)
		var b := Basis(Vector3.UP, yaw) * Basis.from_scale(Vector3(s, sy, s))
		var xf := Transform3D(b, Vector3(fx, h - 0.1, fz))
		var roll := _grass_rng.randf()
		if f > -0.01:
			# хвойные
			if roll < 0.55:
				pine_tf.append(xf)
			else:
				pine2_tf.append(xf)
			_tree_grid_add(fx, fz, h, s, 1.6, 4.2)
		else:
			# лиственные: берёза/дуб/клён
			if roll < 0.40:
				birch_tf.append(xf)
			elif roll < 0.70:
				birch2_tf.append(xf)
			elif roll < 0.88:
				oak_tf.append(xf)
			else:
				maple_tf.append(xf)
			_tree_grid_add(fx, fz, h, s, 1.5, 4.2)
		_add_tree_collider(xf, s, sy)
	_make_multimesh(pine_mesh, pine_tf, [], false, 260.0)
	_make_multimesh(pine2_mesh, pine2_tf, [], false, 260.0)
	_make_multimesh(birch_mesh, birch_tf, [], false, 240.0)
	_make_multimesh(birch2_mesh, birch2_tf, [], false, 240.0)
	_make_multimesh(oak_mesh, oak_tf, [], false, 240.0)
	_make_multimesh(maple_mesh, maple_tf, [], false, 240.0)
	# деревья обязаны отбрасывать тени (крупные силуэты крон)
	for c in get_children():
		if c is MultiMeshInstance3D:
			var mmi_t := c as MultiMeshInstance3D
			if mmi_t.multimesh != null and mmi_t.multimesh.mesh != null:
				mmi_t.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	var bush_tf: Array = []
	var bush2_tf: Array = []
	for cand in _collect_bush_candidates():
		var bx: float = cand[0]
		var bz: float = cand[1]
		var bh: float = cand[2]
		var byaw := _grass_rng.randf_range(0.0, TAU)
		var bs := _grass_rng.randf_range(0.7, 1.45)
		var bb := Basis(Vector3.UP, byaw) * Basis.from_scale(Vector3(bs, _grass_rng.randf_range(0.75, 1.35), bs))
		var bxf := Transform3D(bb, Vector3(bx, bh - 0.05, bz))
		if _grass_rng.randf() < 0.55:
			bush_tf.append(bxf)
		else:
			bush2_tf.append(bxf)
	_make_multimesh(bush_mesh, bush_tf, [], false, 140.0)
	_make_multimesh(bush2_mesh, bush2_tf, [], false, 140.0)

	# папоротники: мелкий зелёный подлесок с тинтом через instance color
	var fern_tf: Array = []
	var fern_col: Array = []
	for cand in _collect_fern_candidates():
		var fx3: float = cand[0]
		var fz3: float = cand[1]
		var fh: float = cand[2]
		var fs := _grass_rng.randf_range(0.3, 0.58)
		var fyaw := _grass_rng.randf_range(0.0, TAU)
		var fb := Basis(Vector3.UP, fyaw) * Basis.from_scale(
			Vector3(fs, _grass_rng.randf_range(0.5, 0.85), fs))
		fern_tf.append(Transform3D(fb, Vector3(fx3, fh - 0.03, fz3)))
		fern_col.append(Color(_grass_rng.randf_range(0.45, 0.7),
				_grass_rng.randf_range(0.75, 1.05), _grass_rng.randf_range(0.3, 0.55), 1.0))
	_make_multimesh(bush_mesh, fern_tf, fern_col, true, 90.0)

	var rock_tf: Array = []
	var tries := 0
	while rock_tf.size() < 140 and tries < 4000:
		tries += 1
		var rx := _grass_rng.randf_range(-460.0, 460.0)
		var rz := _grass_rng.randf_range(-460.0, 460.0)
		var rh := height_at(rx, rz)
		if rh < WATER_LEVEL + 0.4 or rh > 30.0:
			continue
		var rn := normal_at(rx, rz)
		if rn.y < 0.62:
			continue
		if _clearing.get_noise_2d(rx, rz) > 0.6:
			continue
		if sqrt(rx * rx + rz * rz) < 12.0:
			continue
		var rs := _grass_rng.randf_range(0.6, 2.1)
		var ryaw := _grass_rng.randf_range(0.0, TAU)
		var rb := Basis(Vector3.UP, ryaw) * Basis.from_scale(Vector3(rs, rs * _grass_rng.randf_range(0.6, 1.0), rs))
		var rxf := Transform3D(rb, Vector3(rx, rh - 0.12 * rs, rz))
		rock_tf.append(rxf)
		_add_rock_collider(rxf, rs)
	_make_multimesh(rock_mesh, rock_tf, [], false)

	# поваленные мшистые стволы в тени леса
	var log_mesh := _glb_mesh(FallenLogScene, "fallen_log")
	var log_tf: Array = []
	var log_tries := 0
	while log_tf.size() < 42 and log_tries < 6000:
		log_tries += 1
		var lx := _grass_rng.randf_range(-460.0, 460.0)
		var lz := _grass_rng.randf_range(-460.0, 460.0)
		var lf: float = _forest.get_noise_2d(lx, lz)
		if lf < -0.05:
			continue
		var lh := height_at(lx, lz)
		if lh < WATER_LEVEL + 0.8 or lh > 26.0:
			continue
		var ln := normal_at(lx, lz)
		if ln.y < 0.8:
			continue
		if sqrt(lx * lx + lz * lz) < 16.0:
			continue
		var ls := _grass_rng.randf_range(0.8, 1.5)
		var lyaw := _grass_rng.randf_range(0.0, TAU)
		var lb := Basis(Vector3.UP, lyaw) * Basis.from_scale(Vector3(ls, ls, ls))
		log_tf.append(Transform3D(lb, Vector3(lx, lh - 0.05, lz)))
	_make_multimesh(log_mesh, log_tf, [], false, 60.0)

	_build_grass_carpet()


func _glb_mesh(scene: PackedScene, want: String) -> Mesh:
	var inst: Node = scene.instantiate()
	var mi := _find_mesh(inst, want)
	var mesh: Mesh = mi.mesh if mi != null else null
	if mesh == null:
		push_error("%s.glb: MeshInstance3D не найден" % want)
	inst.free()
	return mesh


func _find_mesh(n: Node, want: String) -> MeshInstance3D:
	if n is MeshInstance3D and String(n.name) == want:
		return n as MeshInstance3D
	for c in n.get_children():
		var r := _find_mesh(c, want)
		if r != null:
			return r
	return null


func _add_tree_collider(xf: Transform3D, s: float, sy: float) -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	var h := 3.6 * s * sy
	box.size = Vector3(0.34 * s, h, 0.34 * s)
	cs.shape = box
	cs.position = Vector3(0.0, h * 0.5 - 0.1, 0.0)
	body.add_child(cs)
	body.position = xf.origin
	add_child(body)


func _add_rock_collider(xf: Transform3D, s: float) -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	var bh := 0.6 * s
	box.size = Vector3(0.95 * s, bh, 0.85 * s)
	cs.shape = box
	cs.position = Vector3(0.0, bh * 0.35, 0.0)
	body.add_child(cs)
	body.position = xf.origin
	add_child(body)


func _build_grass_carpet() -> void:
	grass_mat = ShaderMaterial.new()
	var gsh := Shader.new()
	gsh.code = """
shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx, diffuse_burley;
uniform float wind_time = 0.0;
uniform vec3 wind_dir = vec3(1.0, 0.0, 0.0);
uniform float wind_strength = 1.0;
uniform vec3 flatten_pos = vec3(0.0, -9999.0, 0.0);
uniform float flatten_radius = 0.0;
uniform float flatten_strength = 0.0;
uniform vec3 trample_pos[12];
uniform float trample_r[12];
void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float flex = COLOR.a;
	float phase = wp.x * 0.55 + wp.z * 0.48;
	float gust = sin(wind_time * 2.0 + phase) * 0.6 + sin(wind_time * 3.7 + phase * 1.6) * 0.4;
	vec3 flat_w = vec3(wind_dir.x, 0.0, wind_dir.z);
	if (length(flat_w) < 0.0001) { flat_w = vec3(1.0, 0.0, 0.0); }
	flat_w = normalize(flat_w);
	wp += flat_w * (wind_strength * flex * 0.3 * (0.35 + 0.65 * gust))
		+ vec3(0.0, 1.0, 0.0) * (wind_strength * flex * 0.12 * gust);
	vec3 iorigin = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float d = length(iorigin.xz - flatten_pos.xz);
	float w = (1.0 - smoothstep(flatten_radius * 0.4, max(flatten_radius, 0.01), d)) * flatten_strength;
	if (w > 0.003) {
		float rel = max(wp.y - iorigin.y, 0.0);
		wp.y = iorigin.y + rel * mix(1.0, 0.05, w);
		vec2 away = iorigin.xz - flatten_pos.xz;
		float al = length(away);
		if (al > 0.0001) {
			wp.xz += (away / al) * w * rel * 0.6;
		}
	}
	for (int i = 0; i < 12; i++) {
		float rr = trample_r[i];
		if (rr > 0.01) {
			float td = length(iorigin.xz - trample_pos[i].xz);
			float tw = 1.0 - smoothstep(rr * 0.4, max(rr, 0.01), td);
			if (tw > 0.003) {
				float rel2 = max(wp.y - iorigin.y, 0.0);
				wp.y = iorigin.y + rel2 * mix(1.0, 0.05, tw);
				vec2 taway = iorigin.xz - trample_pos[i].xz;
				float tal = length(taway);
				if (tal > 0.0001) {
					wp.xz += (taway / tal) * tw * rel2 * 0.55;
				}
			}
		}
	}
	VERTEX = (inverse(MODEL_MATRIX) * vec4(wp, 1.0)).xyz;
}
void fragment() {
	float t = UV.y;
	vec3 base = mix(vec3(0.075, 0.10, 0.04), vec3(0.33, 0.32, 0.13), t);
	ALBEDO = base * COLOR.rgb;
	ROUGHNESS = 0.9;
	SPECULAR = 0.3;
}
"""
	grass_mat.shader = gsh
	for ti in 12:
		trample_pos.append(Vector3(0.0, -9999.0, 0.0))
		trample_r.append(0.0)
	grass_mat.set_shader_parameter("trample_pos", trample_pos)
	grass_mat.set_shader_parameter("trample_r", trample_r)
	wind_mats.append(grass_mat)
	grass_mesh = _build_grass()
	grass_mesh.surface_set_material(0, grass_mat)
	grass_mm = MultiMeshInstance3D.new()
	grass_mm.name = "GrassCarpet"
	grass_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	grass_mm.visibility_range_end = 55.0
	grass_mm.visibility_range_end_margin = 10.0
	grass_mm.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	add_child(grass_mm)
	grass_ready = true
	refill_grass(Vector3.ZERO)


func refill_grass(center: Vector3) -> void:
	if grass_mm == null or grass_mesh == null:
		return
	grass_center = center
	var tf: Array = []
	var tint: Array = []
	var radius := 52.0
	var attempts := 0
	while tf.size() < 16000 and attempts < 70000:
		attempts += 1
		var ang := _grass_rng.randf_range(0.0, TAU)
		var dist := sqrt(_grass_rng.randf_range(0.0, 1.0)) * radius
		var gx := center.x + cos(ang) * dist
		var gz := center.z + sin(ang) * dist
		if absf(gx) > WORLD_SIZE * 0.5 - 4.0 or absf(gz) > WORLD_SIZE * 0.5 - 4.0:
			continue
		var gh := height_at(gx, gz)
		if gh < WATER_LEVEL + 0.45 or gh > 28.0:
			continue
		if _clearing.get_noise_2d(gx, gz) > 0.55:
			continue
		var gyaw := _grass_rng.randf_range(0.0, TAU)
		var gs := _grass_rng.randf_range(0.7, 1.5)
		var gb := Basis(Vector3.UP, gyaw) * Basis.from_scale(Vector3(gs, _grass_rng.randf_range(0.65, 1.4), gs))
		tf.append(Transform3D(gb, Vector3(gx, gh - 0.03, gz)))
		tint.append(Color(_grass_rng.randf_range(0.75, 1.2), _grass_rng.randf_range(0.8, 1.15), _grass_rng.randf_range(0.6, 1.0), 1.0))
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = grass_mesh
	mm.use_colors = true
	mm.instance_count = tf.size()
	for i in tf.size():
		mm.set_instance_transform(i, tf[i])
		mm.set_instance_color(i, tint[i])
	grass_mm.multimesh = mm


var trample_pos := PackedVector3Array()
var trample_r := PackedFloat32Array()
var trample_cursor := 0


func add_trample(pos: Vector3, radius: float) -> void:
	"""Топот зверя:12-точечный кольцевой буфер примятой травы."""
	if grass_mat == null or trample_pos.size() < 12:
		return
	trample_pos[trample_cursor] = pos
	trample_r[trample_cursor] = radius
	trample_cursor = (trample_cursor + 1) % 12
	grass_mat.set_shader_parameter("trample_pos", trample_pos)
	grass_mat.set_shader_parameter("trample_r", trample_r)


func set_grass_flatten(pos: Vector3, radius: float, strength: float) -> void:
	if grass_mat == null:
		return
	grass_mat.set_shader_parameter("flatten_pos", pos)
	grass_mat.set_shader_parameter("flatten_radius", radius)
	grass_mat.set_shader_parameter("flatten_strength", strength)


func _update_grass_carpet() -> void:
	if not grass_ready or follow_target == null or not is_instance_valid(follow_target):
		return
	var flat := follow_target.global_position - grass_center
	flat.y = 0.0
	if flat.length_squared() > 81.0:
		refill_grass(follow_target.global_position)


# ---------------------------------------------------------------- пыльца-ветер
func _build_pollen() -> void:
	pollen = GPUParticles3D.new()
	pollen.name = "Pollen"
	pollen.amount = 420
	pollen.lifetime = 7.0
	pollen.local_coords = false
	pollen.visibility_aabb = AABB(Vector3(-45, -18, -45), Vector3(90, 40, 90))
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(34, 14, 34)
	pm.direction = Vector3(0, 0.08, 0)
	pm.spread = 40.0
	pm.initial_velocity_min = 0.3
	pm.initial_velocity_max = 1.4
	pm.gravity = Vector3(0, -0.05, 0)
	pm.scale_min = 0.35
	pm.scale_max = 1.6
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.7, 1.0])
	grad.colors = PackedColorArray([
		Color(1, 0.95, 0.6, 0.0),
		Color(1, 0.93, 0.55, 0.75),
		Color(0.95, 0.9, 0.6, 0.0),
	])
	var grad_tex := GradientTexture1D.new()
	grad_tex.gradient = grad
	pm.color_ramp = grad_tex
	pollen.process_material = pm

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(0, 0))
	st.add_vertex(Vector3(-0.03, -0.03, 0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(1, 0))
	st.add_vertex(Vector3(0.03, -0.03, 0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(1, 1))
	st.add_vertex(Vector3(0.03, 0.03, 0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(0, 0))
	st.add_vertex(Vector3(-0.03, -0.03, 0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(1, 1))
	st.add_vertex(Vector3(0.03, 0.03, 0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(0, 1))
	st.add_vertex(Vector3(-0.03, 0.03, 0))
	var quad := st.commit()
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	ALBEDO = vec3(1.0, 0.94, 0.62);
	ALPHA = (1.0 - smoothstep(0.1, 1.0, d)) * 0.85;
}
"""
	m.shader = sh
	quad.surface_set_material(0, m)
	pollen.draw_pass_1 = quad
	add_child(pollen)
	pollen.emitting = true


# ---------------------------------------------------------------- навигация
func _build_navigation() -> void:
	var region := NavigationRegion3D.new()
	region.name = "NavRegion"
	var nav := NavigationMesh.new()
	nav.cell_size = 0.5
	nav.cell_height = 0.25
	nav.agent_height = 2.2
	nav.agent_radius = 0.6
	nav.agent_max_climb = 0.5
	nav.agent_max_slope = 42.0
	nav.edge_max_length = 12.0
	nav.edge_max_error = 1.6
	region.navigation_mesh = nav
	add_child(region)
	terrain_mi.get_parent().remove_child(terrain_mi)
	region.add_child(terrain_mi)
	region.bake_navigation_mesh(false)


# ---------------------------------------------------------------- треки выслеживания
func _blood_track_material(region: String = "body") -> ShaderMaterial:
	"""Кровь по органу: лёгкие/сердце — ярко-розовая пенистая, корпус — тёмная."""
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	var pink := region == "heart" or region == "lungs"
	var tint := "vec3(0.95, 0.22, 0.42)" if pink else "vec3(0.30, 0.015, 0.010)"
	var foam := "0.9" if pink else "0.35"
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
uniform float sense : hint_range(0.0, 1.0) = 0.0;
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	float body = 1.0 - smoothstep(0.35, 1.0, d);
	float pulse = 0.55 + 0.45 * sin(TIME * 3.2);
	vec3 tint = %s;
	float grain = fract(sin(dot(floor(UV * 16.0), vec2(12.9898, 78.233))) * 43758.5453);
	vec3 col = tint * (0.7 + 0.6 * pulse);
	col = mix(col, tint * (1.0 + grain * %s), 0.55);
	col += vec3(0.35, 0.06, 0.12) * pow(body, 3.0) * pulse;
	col *= 1.0 + sense * 2.4;
	ALBEDO = col;
	ALPHA = body * 0.95;
}
""" % [tint, foam]
	m.shader = sh
	return m


func _hoof_track_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
uniform vec4 tint : source_color = vec4(0.1, 0.08, 0.05, 0.85);
uniform float sense : hint_range(0.0, 1.0) = 0.0;
void fragment() {
	float d = length((UV - vec2(0.5)) * vec2(1.4, 1.0)) * 2.0;
	float body = 1.0 - smoothstep(0.4, 1.0, d);
	vec3 col = tint.rgb * (0.7 + 0.5 * (1.0 - d)) * (1.0 + sense * 2.4);
	ALBEDO = col;
	ALPHA = tint.a * body;
}
"""
	m.shader = sh
	return m


var hunter_sense := false


func set_hunter_sense(on: bool) -> void:
	"""Q — Охотничье чутьё: подсветка следов крови и копыт."""
	hunter_sense = on
	var v := 1.0 if on else 0.0
	for t in tracks:
		if not is_instance_valid(t):
			continue
		var mi := t.get_child(0) as MeshInstance3D
		if mi != null and mi.material_override is ShaderMaterial:
			(mi.material_override as ShaderMaterial).set_shader_parameter("sense", v)


func add_blood_track(pos: Vector3, severity: String, region: String = "body") -> Node3D:
	var x := pos.x + rng.randf_range(-0.5, 0.5)
	var z := pos.z + rng.randf_range(-0.5, 0.5)
	var y := height_at(x, z)
	var n := normal_at(x, z)
	var node := Node3D.new()
	node.name = "BloodTrack"
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var w := rng.randf_range(0.28, 0.5)
	var h := w * rng.randf_range(0.7, 1.3)
	var pts := [
		Vector3(-w, -h, 0), Vector3(w, -h, 0), Vector3(w, h, 0), Vector3(-w, h, 0),
	]
	var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
	var order_a := [0, 2, 1]
	var order_b := [0, 3, 2]
	for i in 3:
		st.set_uv(uvs[order_a[i]])
		st.add_vertex(pts[order_a[i]])
	for i in 3:
		st.set_uv(uvs[order_b[i]])
		st.add_vertex(pts[order_b[i]])
	var mesh := st.commit()
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	var bmat := _blood_track_material(region)
	bmat.set_shader_parameter("sense", 1.0 if hunter_sense else 0.0)
	mi.material_override = bmat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.add_child(mi)
	var basis := Basis(n, rng.randf_range(0.0, TAU)) * Basis(Quaternion(Vector3(0, 0, 1), n))
	node.global_transform = Transform3D(basis, Vector3(x, y, z) + n * 0.035)
	var area := Area3D.new()
	area.collision_layer = 16
	area.collision_mask = 0
	area.monitoring = false
	area.monitorable = true
	var shape := CollisionShape3D.new()
	var sph := SphereShape3D.new()
	sph.radius = 0.85
	shape.shape = sph
	area.add_child(shape)
	area.set_meta("track_info", "След крови · %s" % severity)
	area.set_meta("track_kind", "blood")
	node.add_child(area)
	add_child(node)
	tracks.append(node)
	while tracks.size() > 220:
		var old: Node3D = tracks.pop_front()
		if is_instance_valid(old):
			old.queue_free()
	return node


func add_hoof_track(pos: Vector3, dir: Vector3, severity: String) -> Node3D:
	var x := pos.x + rng.randf_range(-0.35, 0.35)
	var z := pos.z + rng.randf_range(-0.35, 0.35)
	var y := height_at(x, z)
	var n := normal_at(x, z)
	var node := Node3D.new()
	node.name = "HoofTrack"
	var mat := _hoof_track_material()
	var yaw := atan2(-dir.x, -dir.z)
	var right := Vector3(cos(yaw), 0, -sin(yaw))
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for side in [-1.0, 1.0]:
		var c: Vector3 = Vector3(right.x, 0, right.z) * 0.11 * side
		var w := 0.075
		var h := 0.13
		var pts := [
			c + Vector3(-w, -h, 0), c + Vector3(w, -h, 0),
			c + Vector3(w, h, 0), c + Vector3(-w, h, 0),
		]
		var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
		var oa := [0, 2, 1]
		var ob := [0, 3, 2]
		for i in 3:
			st.set_uv(uvs[oa[i]])
			st.add_vertex(pts[oa[i]])
		for i in 3:
			st.set_uv(uvs[ob[i]])
			st.add_vertex(pts[ob[i]])
	var mesh := st.commit()
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mat.set_shader_parameter("sense", 1.0 if hunter_sense else 0.0)
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.add_child(mi)
	var basis := Basis(n, yaw) * Basis(Quaternion(Vector3(0, 0, 1), n))
	node.global_transform = Transform3D(basis, Vector3(x, y, z) + n * 0.03)
	var area := Area3D.new()
	area.collision_layer = 16
	area.collision_mask = 0
	area.monitoring = false
	area.monitorable = true
	var shape := CollisionShape3D.new()
	var sph := SphereShape3D.new()
	sph.radius = 0.7
	shape.shape = sph
	area.add_child(shape)
	area.set_meta("track_info", "Копытный след · %s" % severity)
	area.set_meta("track_kind", "hoof")
	node.add_child(area)
	add_child(node)
	tracks.append(node)
	while tracks.size() > 220:
		var old: Node3D = tracks.pop_front()
		if is_instance_valid(old):
			old.queue_free()
	return node


# ---------------------------------------------------------------- PBR-шейдер-фабрика
func _nz(freq: float, seed_v: int, octaves: int = 4, type: int = FastNoiseLite.TYPE_SIMPLEX) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = type
	n.seed = seed_v
	n.frequency = freq
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = octaves
	return n


func _img_from_func(size: int, fn: Callable) -> Image:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	for y in size:
		for x in size:
			var c: Color = fn.call(x, y, size)
			img.set_pixel(x, y, c)
	return img


func _tex_grass_albedo() -> ImageTexture:
	var n1 := _nz(0.045, 21, 5)
	var n2 := _nz(0.28, 22, 4)
	var n3 := _nz(1.1, 23, 3)
	var img := _img_from_func(1024, func(x: int, y: int, sz: int) -> Color:
		var v := n1.get_noise_2d(x, y) * 0.5 + 0.5
		var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
		var v3 := n3.get_noise_2d(x, y) * 0.5 + 0.5
		var blade := 0.5 + 0.5 * sin(float(x) * 1.7 + v * 11.0 + v3 * 4.0)
		var blade2 := 0.5 + 0.5 * sin(float(y) * 2.3 + v2 * 8.0)
		var dry := maxf(0.0, v2 - 0.64) * 1.8
		# лесная земля с густой травой: насыщенный зелёный + чернозём + сухие проплешини
		var g := 0.14 + v * 0.16 + v2 * 0.05 + blade * 0.07 + blade2 * 0.04 + dry * 0.10
		var r := 0.10 + v * 0.09 + v2 * 0.045 + blade * 0.02 + dry * 0.19
		var b := 0.05 + v * 0.05 + v2 * 0.02 + dry * 0.03
		# мелкие тёмные пятна — глубина покрова
		if v3 < 0.32:
			g *= 0.72
			r *= 0.78
		return Color(clampf(r, 0, 1), clampf(g, 0, 1), clampf(b, 0, 1), 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_grass_normal() -> ImageTexture:
	var n := _nz(0.07, 31, 5, FastNoiseLite.TYPE_PERLIN)
	var n2 := _nz(0.35, 32, 4, FastNoiseLite.TYPE_PERLIN)
	var hmap := PackedFloat32Array()
	hmap.resize(1024 * 1024)
	for y in 1024:
		for x in 1024:
			var blade := sin(float(x) * 1.7 + n.get_noise_2d(x, y) * 9.0) * 0.5 + 0.5
			hmap[y * 1024 + x] = (n.get_noise_2d(x, y) * 0.5 + 0.5) * 0.55 \
				+ (n2.get_noise_2d(x, y) * 0.5 + 0.5) * 0.25 + blade * 0.2
	return ImageTexture.create_from_image(_normal_from_height(hmap, 1024, 3.2))


func _tex_grass_rough() -> ImageTexture:
	var n := _nz(0.09, 33, 4)
	var img := _img_from_func(1024, func(x: int, y: int, sz: int) -> Color:
		var v := n.get_noise_2d(x, y) * 0.5 + 0.5
		var r := 0.82 + v * 0.16
		return Color(r, r, r, 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_soil_albedo() -> ImageTexture:
	var n1 := _nz(0.06, 41, 5)
	var n2 := _nz(0.4, 42, 4)
	var n3 := _nz(1.4, 43, 3)
	var img := _img_from_func(1024, func(x: int, y: int, sz: int) -> Color:
		var v := n1.get_noise_2d(x, y) * 0.5 + 0.5
		var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
		var v3 := n3.get_noise_2d(x, y) * 0.5 + 0.5
		# влажный чернозём с камешками и корешками
		var base := 0.12 + v * 0.14 + v2 * 0.08
		var pebble := 0.0
		if v3 > 0.78:
			pebble = (v3 - 0.78) * 3.5
		var r := base * 1.05 + pebble * 0.28
		var g := base * 0.82 + pebble * 0.26
		var b := base * 0.58 + pebble * 0.24
		if v2 < 0.3:
			r *= 0.7
			g *= 0.7
			b *= 0.75
		return Color(clampf(r, 0, 1), clampf(g, 0, 1), clampf(b, 0, 1), 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_soil_normal() -> ImageTexture:
	var n := _nz(0.1, 51, 5, FastNoiseLite.TYPE_PERLIN)
	var n2 := _nz(0.45, 52, 4, FastNoiseLite.TYPE_PERLIN)
	var hmap := PackedFloat32Array()
	hmap.resize(1024 * 1024)
	for y in 1024:
		for x in 1024:
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
			var bump := 0.0
			if v2 > 0.76:
				bump = (v2 - 0.76) * 3.0
			hmap[y * 1024 + x] = v * 0.7 + bump * 0.3
	return ImageTexture.create_from_image(_normal_from_height(hmap, 1024, 4.0))


func _tex_soil_rough() -> ImageTexture:
	var n := _nz(0.12, 53, 4)
	var img := _img_from_func(1024, func(x: int, y: int, sz: int) -> Color:
		var v := n.get_noise_2d(x, y) * 0.5 + 0.5
		var r := 0.88 + v * 0.1
		return Color(r, r, r, 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_litter_albedo() -> ImageTexture:
	var n1 := _nz(0.04, 61, 5)
	var n2 := _nz(0.32, 62, 4)
	var n3 := _nz(1.2, 63, 3)
	var img := _img_from_func(1024, func(x: int, y: int, sz: int) -> Color:
		var v := n1.get_noise_2d(x, y) * 0.5 + 0.5
		var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
		var v3 := n3.get_noise_2d(x, y) * 0.5 + 0.5
		# хвоя: иголки + шишки + прелая листва
		var needle := 0.0
		if v3 > 0.55:
			needle = (v3 - 0.55) * 2.0
		var leaf := 0.0
		if v2 > 0.60:
			leaf = (v2 - 0.60) * 2.4
		var r := 0.16 + v * 0.15 + leaf * 0.36 + needle * 0.10
		var g := 0.115 + v * 0.095 + leaf * 0.20 + needle * 0.07
		var b := 0.05 + v * 0.055 + leaf * 0.06 + needle * 0.03
		# тёмные игольчатые пятна
		if v3 < 0.28:
			r *= 0.65
			g *= 0.68
			b *= 0.7
		return Color(clampf(r, 0, 1), clampf(g, 0, 1), clampf(b, 0, 1), 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_litter_normal() -> ImageTexture:
	var n := _nz(0.09, 71, 5, FastNoiseLite.TYPE_PERLIN)
	var n2 := _nz(0.5, 72, 4, FastNoiseLite.TYPE_PERLIN)
	var hmap := PackedFloat32Array()
	hmap.resize(1024 * 1024)
	for y in 1024:
		for x in 1024:
			# направленные «иголки»
			var needle := sin(float(x) * 2.1 + n.get_noise_2d(x * 0.5, y) * 14.0) * 0.5 + 0.5
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
			hmap[y * 1024 + x] = v * 0.45 + v2 * 0.25 + needle * 0.3
	return ImageTexture.create_from_image(_normal_from_height(hmap, 1024, 3.6))


func _tex_litter_rough() -> ImageTexture:
	var n := _nz(0.1, 73, 4)
	var img := _img_from_func(1024, func(x: int, y: int, sz: int) -> Color:
		var v := n.get_noise_2d(x, y) * 0.5 + 0.5
		var r := 0.9 + v * 0.08
		return Color(r, r, r, 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_rock_albedo() -> ImageTexture:
	var n1 := _nz(0.05, 81, 5)
	var n2 := _nz(0.25, 82, 5)
	var n3 := _nz(1.0, 83, 3)
	var img := _img_from_func(1024, func(x: int, y: int, sz: int) -> Color:
		var v := n1.get_noise_2d(x, y) * 0.5 + 0.5
		var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
		var v3 := n3.get_noise_2d(x, y) * 0.5 + 0.5
		# трещины + минеральные прожилки + лишайник
		var crack := 0.0
		if absf(v - 0.5) < 0.03:
			crack = 0.55
		var vein := 0.0
		if absf(v2 - 0.5) < 0.045:
			vein = 0.35
		var lichen := 0.0
		if v3 > 0.72 and v > 0.4:
			lichen = (v3 - 0.72) * 2.5
		var base := 0.30 + v * 0.22 + v2 * 0.14 - crack * 0.24 + vein * 0.12
		var r := base + lichen * 0.05
		var g := base * 0.98 + lichen * 0.14
		var b := base * 0.95 + lichen * 0.04
		return Color(clampf(r, 0, 1), clampf(g, 0, 1), clampf(b, 0, 1), 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_rock_normal() -> ImageTexture:
	var n := _nz(0.07, 91, 6, FastNoiseLite.TYPE_PERLIN)
	var n2 := _nz(0.38, 92, 4, FastNoiseLite.TYPE_PERLIN)
	var hmap := PackedFloat32Array()
	hmap.resize(1024 * 1024)
	for y in 1024:
		for x in 1024:
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
			var crack := 0.0
			if absf(v - 0.5) < 0.03:
				crack = 0.6
			hmap[y * 1024 + x] = v * 0.55 + v2 * 0.3 - crack * 0.45
	return ImageTexture.create_from_image(_normal_from_height(hmap, 1024, 5.0))


func _tex_rock_rough() -> ImageTexture:
	var n := _nz(0.08, 93, 4)
	var img := _img_from_func(1024, func(x: int, y: int, sz: int) -> Color:
		var v := n.get_noise_2d(x, y) * 0.5 + 0.5
		var r := 0.72 + v * 0.24
		return Color(r, r, r, 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_ripple_normal() -> ImageTexture:
	var n1 := _nz(0.05, 111, 4, FastNoiseLite.TYPE_PERLIN)
	var n2 := _nz(0.12, 112, 3, FastNoiseLite.TYPE_PERLIN)
	var size := 256
	var hmap := PackedFloat32Array()
	hmap.resize(size * size)
	for y in size:
		for x in size:
			hmap[y * size + x] = (n1.get_noise_2d(x, y) * 0.5 + 0.5) * 0.7 + (n2.get_noise_2d(x * 1.7, y * 1.7) * 0.5 + 0.5) * 0.3
	return ImageTexture.create_from_image(_normal_from_height(hmap, size, 2.2))


func _normal_from_height(hmap: PackedFloat32Array, size: int, strength: float) -> Image:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	for y in size:
		for x in size:
			var xl := (x - 1 + size) % size
			var xr := (x + 1) % size
			var yu := (y - 1 + size) % size
			var yd := (y + 1) % size
			var h_l: float = hmap[y * size + xl]
			var h_r: float = hmap[y * size + xr]
			var h_u: float = hmap[yu * size + x]
			var h_d: float = hmap[yd * size + x]
			var dx := (h_r - h_l) * strength
			var dy := (h_d - h_u) * strength
			var n := Vector3(-dx, -dy, 1.0).normalized()
			img.set_pixel(x, y, Color(n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5, 1.0))
	return img


# ---------------------------------------------------------------- цикл суток и ветер
func _process(delta: float) -> void:
	_update_wind(delta)
	_update_time(delta)
	_update_shader_globals()
	_update_pollen()
	_update_grass_carpet()


func _update_wind(delta: float) -> void:
	_wind_phase += delta
	var drift := _detail.get_noise_2d(_wind_phase * 6.0, 313.0)
	wind_heading += drift * delta * 0.42
	var gust := _clearing.get_noise_2d(_wind_phase * 8.0, 77.0) * 0.5 + 0.5
	# редкие штормовые порывы: база0.5-5.5 + порывы до12.0 м/с
	var storm_raw := _forest.get_noise_2d(_wind_phase * 1.6, 55.0) * 0.5 + 0.5
	var storm := maxf(0.0, storm_raw - 0.60) * 2.5
	var target_speed := clampf(0.5 + gust * 5.0 + storm * 7.5, 0.5, 12.0)
	wind_speed = lerpf(wind_speed, target_speed, 1.0 - exp(-0.7 * delta))
	wind_dir = Vector3(cos(wind_heading), 0.0, sin(wind_heading)).normalized()


func _update_time(delta: float) -> void:
	day_time = fposmod(day_time + delta / DAY_LENGTH, 1.0)
	var theta := (day_time - 0.25) * TAU
	var sun_dir := Vector3(cos(theta), sin(theta), -0.45).normalized()
	var s := sin(theta)
	var day_f := smoothstep(-0.03, 0.3, s)
	var warmth := (1.0 - smoothstep(0.0, 0.4, absf(s))) * day_f

	if s > -0.08:
		sun.look_at(sun.global_position - sun_dir)
		var col := Color(1.0, 0.97, 0.9).lerp(Color(1.0, 0.55, 0.26), warmth)
		sun.light_color = col
		sun.light_energy = 0.08 + 1.5 * day_f
		sun.light_specular = 0.6
	else:
		var moon_dir := Vector3(cos(theta + PI), sin(theta + PI), 0.35).normalized()
		sun.look_at(sun.global_position - moon_dir)
		sun.light_color = Color(0.5, 0.62, 0.95)
		sun.light_energy = 0.22
		sun.light_specular = 0.15

	# живое небо: шейдер многослойных облаков получает высоту/направление солнца
	if _sky_mat != null:
		_sky_mat.set_shader_parameter("sun_height", s)
		_sky_mat.set_shader_parameter("sun_amount", 1.0 if s > -0.08 else 0.15)
		var sdir: Vector3 = sun_dir if s > -0.08 else -sun_dir
		_sky_mat.set_shader_parameter("sun_dir", sdir)
		_sky_mat.set_shader_parameter("time_offset", day_time * 600.0)
		var cover := 0.35 + weather_state * 0.16 + (1.0 - day_f) * 0.08
		if weather_state == 3:
			cover = 0.75
		_sky_mat.set_shader_parameter("cloud_cover", clampf(cover, 0.15, 0.92))
		_sky_mat.set_shader_parameter("cloud_speed", 0.25 + wind_speed * 0.06)

	env.fog_density = 0.005 + warmth * 0.004 + (1.0 - day_f) * 0.002
	env.fog_light_color = Color(0.5, 0.56, 0.64).lerp(Color(0.7, 0.74, 0.78), day_f)
	env.fog_light_color = env.fog_light_color.lerp(Color(0.85, 0.6, 0.42), warmth * 0.5)

	env.adjustment_saturation = 1.06 + warmth * 0.08
	env.glow_intensity = 0.45 + (1.0 - day_f) * 0.5
	time_changed.emit(day_time * 24.0)


func _update_shader_globals() -> void:
	var wd := wind_dir
	var ws := clampf(wind_speed / 5.5, 0.15, 1.25)
	for m in wind_mats:
		m.set_shader_parameter("wind_time", _wind_phase)
		m.set_shader_parameter("wind_dir", wd)
		m.set_shader_parameter("wind_strength", ws)
	for m in time_mats:
		m.set_shader_parameter("time", _wind_phase)
	if terrain_mat != null:
		terrain_mat.set_shader_parameter("tri_scale", 0.11)
	wind_changed.emit(wind_dir, wind_speed)


func _update_pollen() -> void:
	if pollen == null:
		return
	var pm := pollen.process_material as ParticleProcessMaterial
	if pm == null:
		return
	pm.direction = Vector3(wind_dir.x * 0.8, 0.1, wind_dir.z * 0.8).normalized()
	pm.initial_velocity_min = wind_speed * 0.3
	pm.initial_velocity_max = wind_speed * 1.1
	if follow_target != null and is_instance_valid(follow_target):
		var tgt := follow_target.global_position
		pollen.global_position = Vector3(tgt.x, maxf(tgt.y + 1.0, 0.0) + 2.0, tgt.z)
