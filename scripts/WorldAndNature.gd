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
var water_mat: ShaderMaterial
var terrain_mat: ShaderMaterial
var terrain_mi: MeshInstance3D

var bush_points: Array = []
var tree_grid: Dictionary = {}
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
	sky_mat = ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.16, 0.32, 0.6)
	sky_mat.sky_horizon_color = Color(0.55, 0.68, 0.8)
	sky_mat.ground_bottom_color = Color(0.1, 0.12, 0.09)
	sky_mat.ground_horizon_color = Color(0.42, 0.48, 0.44)
	sky.sky_material = sky_mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY

	env.sdfgi_enabled = true
	env.sdfgi_use_occlusion = true
	env.sdfgi_bounce_feedback = 0.55
	env.sdfgi_cascades = 4
	env.sdfgi_min_cell_size = 0.25
	env.sdfgi_energy = 1.15

	env.ssao_enabled = true
	env.ssao_radius = 1.4
	env.ssao_intensity = 2.4
	env.ssao_power = 1.6
	env.ssao_detail = 0.6
	env.ssao_horizon = 0.06

	env.ssil_enabled = true
	env.ssil_intensity = 0.85
	env.ssil_radius = 6.0
	env.ssil_sharpness = 0.95
	env.ssil_normal_rejection = 1.0

	env.ssr_enabled = true
	env.ssr_max_steps = 64
	env.ssr_depth_tolerance = 0.25
	env.ssr_fade_in = 0.15
	env.ssr_fade_out = 2.0

	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = 0.017
	env.volumetric_fog_albedo = Color(0.72, 0.79, 0.87)
	env.volumetric_fog_emission = Color(0.0, 0.0, 0.0)
	env.volumetric_fog_emission_energy = 0.0
	env.volumetric_fog_length = 110.0
	env.volumetric_fog_ambient_inject = 0.4
	env.volumetric_fog_anisotropy = 0.74
	env.volumetric_fog_gi_inject = 0.7
	env.volumetric_fog_temporal_reprojection_enabled = true
	env.volumetric_fog_temporal_reprojection_amount = 0.9

	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.0
	env.tonemap_white = 1.0

	env.glow_enabled = true
	env.glow_intensity = 0.55
	env.glow_strength = 0.9
	env.glow_bloom = 0.05
	env.glow_hdr_threshold = 1.05
	env.glow_hdr_scale = 2.0

	env.adjustment_enabled = true
	env.adjustment_brightness = 1.02
	env.adjustment_contrast = 1.07
	env.adjustment_saturation = 1.09

	env_node.environment = env
	add_child(env_node)


func _build_light() -> void:
	sun = DirectionalLight3D.new()
	sun.name = "SunMoon"
	sun.light_color = Color(1.0, 0.97, 0.9)
	sun.light_energy = 1.4
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 260.0
	sun.directional_shadow_split_1 = 0.06
	sun.directional_shadow_split_2 = 0.16
	sun.directional_shadow_split_3 = 0.42
	sun.directional_shadow_blend_splits = true
	sun.light_angular_distance = 1.4
	sun.shadow_bias = 0.05
	sun.shadow_normal_bias = 1.0
	sun.light_volumetric_fog_energy = 1.8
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
uniform float tri_scale = 0.11;
uniform float wetline = -1.2;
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

	float wet = 1.0 - smoothstep(0.0, 1.8, h - wetline);
	float wetm = clamp(wet, 0.0, 1.0);
	ALBEDO = alb * mix(1.0, 0.5, wetm);
	ROUGHNESS = mix(0.94, 0.24, wetm);
	METALLIC = 0.0;
	SPECULAR = mix(0.3, 0.85, wetm);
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
uniform vec3 shallow_col : source_color = vec3(0.22, 0.4, 0.38);
uniform vec3 deep_col : source_color = vec3(0.03, 0.11, 0.15);
uniform vec3 sky_ref : source_color = vec3(0.45, 0.6, 0.75);
varying vec3 wpos;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float w1 = sin(wpos.x * 0.11 + time * 1.1) * cos(wpos.z * 0.08 - time * 0.8);
	float w2 = sin(wpos.x * 0.043 - time * 0.6) * sin(wpos.z * 0.05 + time * 0.5);
	VERTEX.y += (w1 * 0.05 + w2 * 0.07);
}

void fragment() {
	vec2 uv1 = wpos.xz * 0.055 + vec2(time * 0.03, time * 0.021);
	vec2 uv2 = wpos.xz * 0.101 - vec2(time * 0.023, time * 0.036);
	vec3 n1 = texture(ripple_nrm, uv1).rgb * 2.0 - 1.0;
	vec3 n2 = texture(ripple_nrm, uv2).rgb * 2.0 - 1.0;
	vec3 wn = normalize(vec3(n1.x + n2.x, 1.7, n1.y + n2.y));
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
	foam *= 0.5 + 0.5 * sin(TIME * 2.4 + wpos.x * 0.6 + wpos.z * 0.5);
	foam = clamp(foam, 0.0, 1.0);
	ALBEDO = mix(ALBEDO, vec3(0.82, 0.87, 0.86), foam * 0.7);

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


func _tree_grid_add(x: float, z: float, h: float, s: float, arch: Dictionary) -> void:
	var key := Vector2i(int(floor(x / 8.0)), int(floor(z / 8.0)))
	if not tree_grid.has(key):
		tree_grid[key] = []
	tree_grid[key].append({
		"pos": Vector3(x, h, z),
		"trunk_r": 0.42 * s,
		"crown_r": arch["crown_r"] * s + 0.6,
		"top": arch["height"] * 1.25 * s,
	})


func _make_multimesh(mesh: Mesh, transforms: Array, colors: Array, use_colors: bool) -> void:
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
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(mmi)


func _build_tree_archetype(v: int) -> Dictionary:
	var height := [7.4, 9.6, 5.9][v]
	var bend := [0.85, 0.35, 1.25][v]
	var crown_r := [2.7, 3.2, 2.3][v]
	var cards := [80, 100, 66][v]
	var crown_y := [5.3, 7.1, 4.4][v]

	var trunks: Array = []
	var crowns: Array = []
	for c in 3:
		trunks.append(_build_tree_trunk(height, bend, c))
		crowns.append(_build_tree_crown(crown_r, crown_y, cards, c))
	return {"trunks": trunks, "crowns": crowns, "height": height, "crown_r": crown_r}


func _build_tree_trunk(height: float, bend: float, variant: int) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rings := 15
	var radial := 9
	var seed_f := float(variant) * 13.7
	for i in rings:
		var t := float(i) / float(rings - 1)
		var y := height * t
		var bx := bend * t * t + sin(t * 5.0 + seed_f) * 0.16 * t
		var bz := cos(t * 4.2 + seed_f) * 0.14 * t
		var r := lerpf(0.36, 0.05, pow(t, 0.75)) + 0.14 * exp(-t * 16.0)
		for j in radial:
			var a := TAU * float(j) / float(radial)
			var gnar := 1.0 + 0.1 * sin(a * 3.0 + t * 9.0 + seed_f) + 0.05 * sin(a * 7.0 - t * 14.0)
			var px := bx + cos(a) * r * gnar
			var pz := bz + sin(a) * r * gnar
			st.set_color(Color(1, 1, 1, 0.0))
			st.set_uv(Vector2(float(j) / float(radial) * 3.0, t * 5.0))
			st.add_vertex(Vector3(px, y, pz))
	for i in rings - 1:
		for j in radial:
			var j2 := (j + 1) % radial
			var a0 := i * radial + j
			var a1 := i * radial + j2
			var b0 := (i + 1) * radial + j
			var b1 := (i + 1) * radial + j2
			st.add_index(a0)
			st.add_index(a1)
			st.add_index(b0)
			st.add_index(b0)
			st.add_index(a1)
			st.add_index(b1)
	# ветви
	for b in 6:
		var t0 := 0.5 + float(b) * 0.072 + float(variant) * 0.02
		var y0 := height * t0
		var bx0 := bend * t0 * t0
		var ang := TAU * float(b) * 0.618 + float(variant)
		var dir := Vector3(cos(ang), 0.55 + 0.3 * sin(float(b)), sin(ang)).normalized()
		var p0 := Vector3(bx0, y0, 0.0) + dir * 0.15
		var p1 := p0 + dir * (1.1 + 0.5 * sin(float(b) * 2.3))
		_add_limb(st, p0, p1, 0.075, 0.02, 5, 6, 0.0, 0.45)
	st.index()
	st.generate_normals()
	return st.commit()


func _build_tree_crown(radius: float, cy: float, count: int, variant: int) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var r := RandomNumberGenerator.new()
	r.seed = 9001 + variant * 177 + int(radius * 10.0)
	for i in count:
		var th := r.randf_range(0.0, TAU)
		var ph := acos(r.randf_range(-0.85, 1.0))
		var rad := radius * pow(r.randf_range(0.35, 1.0), 0.55)
		var c := Vector3(
			sin(ph) * cos(th) * rad * 1.15,
			cy + cos(ph) * rad * 0.72,
			sin(ph) * sin(th) * rad * 1.15
		)
		var n := c - Vector3(0, cy, 0)
		if n.length() < 0.001:
			n = Vector3.UP
		n = (n + Vector3(r.randf_range(-0.4, 0.4), r.randf_range(-0.2, 0.5), r.randf_range(-0.4, 0.4))).normalized()
		var fwd := n.cross(Vector3.UP)
		if fwd.length_squared() < 0.01:
			fwd = n.cross(Vector3.RIGHT)
		fwd = fwd.normalized()
		var up := fwd.cross(n).normalized()
		var w := r.randf_range(0.55, 1.3)
		var hgt := r.randf_range(0.45, 1.0)
		var yaw := r.randf_range(0.0, TAU)
		var rot := Basis(n, yaw)
		var f2 := (rot * fwd) * w
		var u2 := (rot * up) * hgt
		var flex := 0.55 + 0.45 * (rad / maxf(radius, 0.001))
		_add_card(st, c, f2, u2, Color(1, 1, 1, flex))
	st.index()
	st.generate_normals()
	return st.commit()


func _build_bush(variant: int) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var r := RandomNumberGenerator.new()
	r.seed = 4400 + variant * 91
	var base_r := [1.15, 1.5][variant]
	var hgt := [0.95, 1.35][variant]
	var count := [46, 66][variant]
	# стебли
	for s in 5:
		var ang := TAU * float(s) / 5.0 + float(variant)
		var p0 := Vector3(cos(ang) * 0.1, 0.0, sin(ang) * 0.1)
		var p1 := Vector3(cos(ang) * base_r * 0.75, hgt * 0.8, sin(ang) * base_r * 0.75)
		_add_limb(st, p0, p1, 0.035, 0.012, 3, 5, 0.0, 0.25)
	for i in count:
		var th := r.randf_range(0.0, TAU)
		var ph := acos(r.randf_range(-0.6, 1.0))
		var rad := base_r * pow(r.randf_range(0.3, 1.0), 0.5)
		var c := Vector3(
			sin(ph) * cos(th) * rad,
			hgt * 0.55 + cos(ph) * rad * 0.75,
			sin(ph) * sin(th) * rad
		)
		if c.y < 0.12:
			c.y = 0.12
		var n := (c - Vector3(0, hgt * 0.5, 0)).normalized()
		if n.length_squared() < 0.01:
			n = Vector3.UP
		var fwd := n.cross(Vector3.UP)
		if fwd.length_squared() < 0.01:
			fwd = n.cross(Vector3.RIGHT)
		fwd = fwd.normalized()
		var up := fwd.cross(n).normalized()
		var w := r.randf_range(0.4, 0.95)
		var hh := r.randf_range(0.35, 0.8)
		var yaw := r.randf_range(0.0, TAU)
		var rot := Basis(n, yaw)
		var flex := 0.4 + 0.6 * (rad / maxf(base_r, 0.001))
		_add_card(st, c, (rot * fwd) * w, (rot * up) * hh, Color(1, 1, 1, flex))
	st.index()
	st.generate_normals()
	return st.commit()


func _build_grass() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var r := RandomNumberGenerator.new()
	r.seed = 31337
	for b in 130:
		var cx := r.randf_range(-0.22, 0.22)
		var cz := r.randf_range(-0.22, 0.22)
		var h := r.randf_range(0.28, 0.62)
		var w := r.randf_range(0.016, 0.034)
		var lean := Vector3(r.randf_range(-0.2, 0.2), 0.0, r.randf_range(-0.2, 0.2))
		var segs := 4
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


func _add_limb(st: SurfaceTool, p0: Vector3, p1: Vector3, r0: float, r1: float, segs: int, radial: int, flex0: float, flex1: float) -> void:
	var axis := p1 - p0
	if axis.length_squared() < 0.000001:
		return
	axis = axis.normalized()
	var up := Vector3.UP if absf(axis.y) < 0.95 else Vector3.RIGHT
	var side := axis.cross(up).normalized()
	var up2 := side.cross(axis).normalized()
	for i in segs + 1:
		var t := float(i) / float(segs)
		var c := p0.lerp(p1, t)
		var rr := lerpf(r0, r1, t)
		var flex := lerpf(flex0, flex1, t)
		for j in radial + 1:
			var a := TAU * float(j) / float(radial)
			var off := (side * cos(a) + up2 * sin(a)) * rr
			st.set_color(Color(1, 1, 1, flex))
			st.set_uv(Vector2(float(j) / float(radial), t))
			st.add_vertex(c + off)
	for i in segs:
		for j in radial:
			var row := radial + 1
			var a0 := i * row + j
			var a1 := i * row + j + 1
			var b0 := (i + 1) * row + j
			var b1 := (i + 1) * row + j + 1
			st.add_index(a0)
			st.add_index(a1)
			st.add_index(b0)
			st.add_index(b0)
			st.add_index(a1)
			st.add_index(b1)


func _add_card(st: SurfaceTool, center: Vector3, right: Vector3, up: Vector3, col: Color) -> void:
	var r0 := center - right * 0.5 - up * 0.5
	var r1 := center + right * 0.5 - up * 0.5
	var r2 := center + right * 0.5 + up * 0.5
	var r3 := center - right * 0.5 + up * 0.5
	st.set_color(col)
	st.set_uv(Vector2(0, 0))
	st.add_vertex(r0)
	st.set_color(col)
	st.set_uv(Vector2(1, 0))
	st.add_vertex(r1)
	st.set_color(col)
	st.set_uv(Vector2(1, 1))
	st.add_vertex(r2)
	st.set_color(col)
	st.set_uv(Vector2(0, 0))
	st.add_vertex(r0)
	st.set_color(col)
	st.set_uv(Vector2(1, 1))
	st.add_vertex(r2)
	st.set_color(col)
	st.set_uv(Vector2(0, 1))
	st.add_vertex(r3)


# ---------------------------------------------------------------- материалы флоры
func _make_foliage_material(tex: Texture2D, tint: Color, scale_v: float, alpha_cut: float) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx, diffuse_burley;
uniform sampler2D leaf_tex : source_color, repeat_enable;
uniform vec3 tint : source_color = vec3(1.0);
uniform float wind_time = 0.0;
uniform vec3 wind_dir = vec3(1.0, 0.0, 0.0);
uniform float wind_strength = 1.0;
uniform float tex_scale = 1.0;
uniform float cut = 0.4;
varying vec3 wpos;

void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float flex = COLOR.a;
	float phase = wp.x * 0.42 + wp.z * 0.37;
	float gust = sin(wind_time * 1.6 + phase) * 0.55 + sin(wind_time * 3.1 + phase * 1.9) * 0.45;
	vec3 flat_w = vec3(wind_dir.x, 0.0, wind_dir.z);
	if (length(flat_w) < 0.0001) { flat_w = vec3(1.0, 0.0, 0.0); }
	flat_w = normalize(flat_w);
	float amp = wind_strength * flex;
	vec3 delta = flat_w * (0.22 * amp * (0.4 + 0.6 * gust)) + vec3(0.0, 1.0, 0.0) * (0.1 * amp * gust);
	wp += delta;
	VERTEX = (inverse(MODEL_MATRIX) * vec4(wp, 1.0)).xyz;
	wpos = wp;
}

void fragment() {
	vec4 t = texture(leaf_tex, UV * tex_scale);
	if (t.a < cut) discard;
	vec3 base = t.rgb * tint * COLOR.rgb;
	ALBEDO = base;
	ROUGHNESS = 0.86;
	SPECULAR = 0.35;
}
"""
	m.shader = sh
	m.set_shader_parameter("leaf_tex", tex)
	m.set_shader_parameter("tint", tint)
	m.set_shader_parameter("tex_scale", scale_v)
	m.set_shader_parameter("cut", alpha_cut)
	wind_mats.append(m)
	return m


func _build_vegetation() -> void:
	var leaf_tex := _tex_leaf()
	var foliage_a := _make_foliage_material(leaf_tex, Color(0.62, 0.86, 0.5), 1.4, 0.42)
	var foliage_b := _make_foliage_material(leaf_tex, Color(0.5, 0.78, 0.44), 1.9, 0.42)
	var bush_a := _make_foliage_material(leaf_tex, Color(0.44, 0.7, 0.4), 1.6, 0.4)
	var bush_b := _make_foliage_material(leaf_tex, Color(0.36, 0.62, 0.36), 2.1, 0.4)

	var bark := _make_pbr_material({
		"albedo": Color(0.26, 0.2, 0.15),
		"metallic": 0.0,
		"roughness": 0.95,
		"detail": _tex_bark(),
		"detail_amount": 0.55,
		"detail_scale": Vector2(2.0, 0.5),
		"vertex_color_mix": 1.0,
	})
	var grass_blade := ShaderMaterial.new()
	var gsh := Shader.new()
	gsh.code = """
shader_type spatial;
render_mode cull_disabled, specular_schlick_ggx, diffuse_burley;
uniform float wind_time = 0.0;
uniform vec3 wind_dir = vec3(1.0, 0.0, 0.0);
uniform float wind_strength = 1.0;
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
	VERTEX = (inverse(MODEL_MATRIX) * vec4(wp, 1.0)).xyz;
}
void fragment() {
	float t = UV.y;
	vec3 base = mix(vec3(0.1, 0.19, 0.06), vec3(0.4, 0.52, 0.17), t);
	ALBEDO = base * COLOR.rgb;
	ROUGHNESS = 0.9;
	SPECULAR = 0.3;
}
"""
	grass_blade.shader = gsh
	wind_mats.append(grass_blade)

	var archetypes: Array = []
	for v in 3:
		archetypes.append(_build_tree_archetype(v))
	var crown_mats := [foliage_a, foliage_b, foliage_a]

	for vi in 3:
		var arch: Dictionary = archetypes[vi]
		for ci in 3:
			arch["trunks"][ci].surface_set_material(0, bark)
			arch["crowns"][ci].surface_set_material(0, crown_mats[vi])
		arch["crown_r"] = [2.7, 3.2, 2.3][vi]

	var forest_pts: Array = []
	var half := WORLD_SIZE * 0.5 - 14.0
	var step := 11.0
	var z := -half
	while z <= half:
		var x := -half
		while x <= half:
			var fx := x + rng.randf_range(-4.5, 4.5)
			var fz := z + rng.randf_range(-4.5, 4.5)
			var f: float = _forest.get_noise_2d(fx, fz)
			var cl: float = _clearing.get_noise_2d(fx, fz)
			if f > -0.08 and cl < 0.42:
				var h := height_at(fx, fz)
				var n := normal_at(fx, fz)
				if h > WATER_LEVEL + 0.7 and h < 30.0 and n.y > 0.74:
					var ds := sqrt(fx * fx + fz * fz)
					if ds > 14.0:
						forest_pts.append({"x": fx, "z": fz, "h": h, "f": f})
			x += step
		z += step

	var per_arch: Array = [[], [], []]
	for p in forest_pts:
		var f2: float = p["f"]
		var idx := 0
		if f2 > 0.22:
			idx = 1
		elif f2 > 0.04:
			idx = 2
		per_arch[idx].append(p)

	for vi in 3:
		var pts: Array = per_arch[vi]
		var arch2: Dictionary = archetypes[vi]
		for ci in 3:
			var tr_list: Array = []
			var cr_list: Array = []
			var tf_list: Array = []
			for i in range(ci, pts.size(), 3):
				var p: Dictionary = pts[i]
				var px: float = p["x"]
				var pz: float = p["z"]
				var ph: float = p["h"]
				var yaw := rng.randf_range(0.0, TAU)
				var s := rng.randf_range(0.72, 1.32)
				var sy := rng.randf_range(0.8, 1.25)
				var tint := rng.randf_range(0.82, 1.14)
				var b := Basis(Vector3.UP, yaw) * Basis.from_scale(Vector3(s, sy, s))
				var xf := Transform3D(b, Vector3(px, ph - 0.12, pz))
				tr_list.append(xf)
				cr_list.append(xf)
				tf_list.append(Color(tint * rng.randf_range(0.94, 1.06), tint * rng.randf_range(0.9, 1.0), tint * rng.randf_range(0.82, 0.95), 1.0))
				_tree_grid_add(px, pz, ph, s, arch2)
			_make_multimesh(arch2["trunks"][ci], tr_list, tf_list, true)
			_make_multimesh(arch2["crowns"][ci], cr_list, tf_list, true)

	var bush_tr: Array = []
	var bush_variant: Array = []
	var bush_tint: Array = []
	var halfb := WORLD_SIZE * 0.5 - 18.0
	var zb := -halfb
	while zb <= halfb:
		var xb := -halfb
		while xb <= halfb:
			var bx := xb + rng.randf_range(-4.0, 4.0)
			var bz := zb + rng.randf_range(-4.0, 4.0)
			var bf: float = _forest.get_noise_2d(bx, bz)
			var bcl: float = _clearing.get_noise_2d(bx, bz)
			if bf > -0.16 and bcl < 0.5:
				var bh := height_at(bx, bz)
				var bn := normal_at(bx, bz)
				if bh > WATER_LEVEL + 0.5 and bn.y > 0.66:
					var bds := sqrt(bx * bx + bz * bz)
					if bds > 11.0:
						var r := rng.randf_range(1.35, 2.35)
						var s2 := rng.randf_range(0.75, 1.3)
						var yaw2 := rng.randf_range(0.0, TAU)
						var bb := Basis(Vector3.UP, yaw2) * Basis.from_scale(Vector3(s2, rng.randf_range(0.7, 1.1), s2))
						bush_tr.append(Transform3D(bb, Vector3(bx, bh - 0.06, bz)))
						bush_variant.append(rng.randi_range(0, 1))
						bush_tint.append(Color(rng.randf_range(0.8, 1.15), rng.randf_range(0.85, 1.1), rng.randf_range(0.75, 1.05), 1.0))
						bush_points.append({"pos": Vector3(bx, bh, bz), "r": r * s2})
			xb += 8.0
		zb += 8.0

	var bush_mats := [bush_a, bush_b]
	for variant in 2:
		var list: Array = []
		var tint: Array = []
		for i in bush_tr.size():
			if bush_variant[i] == variant:
				list.append(bush_tr[i])
				tint.append(bush_tint[i])
		var bm := _build_bush(variant)
		bm.surface_set_material(0, bush_mats[variant])
		_make_multimesh(bm, list, tint, true)

	var grass_list: Array = []
	var grass_tint: Array = []
	var halfg := WORLD_SIZE * 0.5 - 8.0
	var target := 26000
	var tries := 0
	while grass_list.size() < target and tries < target * 6:
		tries += 1
		var gx := rng.randf_range(-halfg, halfg)
		var gz := rng.randf_range(-halfg, halfg)
		var gh := height_at(gx, gz)
		if gh < WATER_LEVEL + 0.45 or gh > 28.0:
			continue
		var gn := normal_at(gx, gz)
		if gn.y < 0.66:
			continue
		var cl2: float = _clearing.get_noise_2d(gx, gz)
		if cl2 > 0.55:
			continue
		var gyaw := rng.randf_range(0.0, TAU)
		var gs := rng.randf_range(0.7, 1.5)
		var gb := Basis(Vector3.UP, gyaw) * Basis.from_scale(Vector3(gs, rng.randf_range(0.65, 1.4), gs))
		grass_list.append(Transform3D(gb, Vector3(gx, gh - 0.03, gz)))
		grass_tint.append(Color(rng.randf_range(0.75, 1.2), rng.randf_range(0.8, 1.15), rng.randf_range(0.6, 1.0), 1.0))
	var gmesh := _build_grass()
	gmesh.surface_set_material(0, grass_blade)
	_make_multimesh(gmesh, grass_list, grass_tint, true)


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
	pm.color_ramp = grad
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
func _blood_track_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	float body = 1.0 - smoothstep(0.35, 1.0, d);
	float pulse = 0.55 + 0.45 * sin(TIME * 3.2);
	ALBEDO = vec3(0.42, 0.02, 0.015) * (0.7 + 0.6 * pulse);
	ALBEDO += vec3(0.5, 0.05, 0.02) * pow(body, 3.0) * pulse;
	ALPHA = body * 0.95;
}
"""
	m.shader = sh
	return m


func _hoof_track_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
uniform vec4 tint : source_color = vec4(0.1, 0.08, 0.05, 0.85);
void fragment() {
	float d = length((UV - vec2(0.5)) * vec2(1.4, 1.0)) * 2.0;
	float body = 1.0 - smoothstep(0.4, 1.0, d);
	ALBEDO = tint.rgb * (0.7 + 0.5 * (1.0 - d));
	ALPHA = tint.a * body;
}
"""
	m.shader = sh
	return m


func add_blood_track(pos: Vector3, severity: String) -> Node3D:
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
	mi.material_override = _blood_track_material()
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
		var c := Vector3(right.x, 0, right.z) * 0.11 * side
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
func _make_pbr_material(cfg: Dictionary) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx, diffuse_burley;
uniform vec4 albedo : source_color = vec4(1.0);
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float roughness : hint_range(0.0, 1.0) = 0.8;
uniform sampler2D detail_tex : source_color, repeat_enable;
uniform vec2 detail_scale = vec2(1.0);
uniform float detail_amount : hint_range(0.0, 1.0) = 0.0;
uniform float vertex_color_mix : hint_range(0.0, 1.0) = 0.0;
void fragment() {
	vec3 base = albedo.rgb;
	if (vertex_color_mix > 0.0) {
		base = mix(base, base * COLOR.rgb, vertex_color_mix);
	}
	if (detail_amount > 0.0) {
		vec3 d = texture(detail_tex, UV * detail_scale).rgb;
		base = mix(base, base * (0.55 + d), detail_amount);
	}
	ALBEDO = base;
	METALLIC = metallic;
	ROUGHNESS = roughness;
	SPECULAR = 0.5;
}
"""
	m.shader = sh
	m.set_shader_parameter("albedo", cfg.get("albedo", Color.WHITE))
	m.set_shader_parameter("metallic", cfg.get("metallic", 0.0))
	m.set_shader_parameter("roughness", cfg.get("roughness", 0.8))
	m.set_shader_parameter("detail_tex", cfg.get("detail", _tex_white()))
	m.set_shader_parameter("detail_scale", cfg.get("detail_scale", Vector2(1, 1)))
	m.set_shader_parameter("detail_amount", cfg.get("detail_amount", 0.0))
	m.set_shader_parameter("vertex_color_mix", cfg.get("vertex_color_mix", 0.0))
	return m


# ---------------------------------------------------------------- тактильные текстуры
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
	var n1 := _nz(0.06, 21)
	var n2 := _nz(0.35, 22, 3)
	var img := _img_from_func(256, func(x: int, y: int, s: int) -> Color:
		var v := n1.get_noise_2d(x, y) * 0.5 + 0.5
		var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
		var blade := 0.5 + 0.5 * sin(float(x) * 1.9 + v * 9.0)
		var g := 0.36 + v * 0.34 + v2 * 0.12 + blade * 0.1
		var r := 0.17 + v * 0.14 + v2 * 0.05
		var b := 0.07 + v * 0.09
		return Color(clampf(r + blade * 0.03, 0, 1), clampf(g, 0, 1), clampf(b, 0, 1), 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_grass_normal() -> ImageTexture:
	var n := _nz(0.09, 31, 4, FastNoiseLite.TYPE_PERLIN)
	var hmap := PackedFloat32Array()
	hmap.resize(256 * 256)
	for y in 256:
		for x in 256:
			hmap[y * 256 + x] = n.get_noise_2d(x * 1.7, y * 0.6) * 0.5 + 0.5
	return ImageTexture.create_from_image(_normal_from_height(hmap, 256, 2.6))


func _tex_soil_albedo() -> ImageTexture:
	var n1 := _nz(0.08, 41)
	var n2 := _nz(0.5, 42, 3)
	var img := _img_from_func(256, func(x: int, y: int, s: int) -> Color:
		var v := n1.get_noise_2d(x, y) * 0.5 + 0.5
		var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
		var base := 0.24 + v * 0.2 + v2 * 0.1
		return Color(clampf(base * 1.12, 0, 1), clampf(base * 0.86, 0, 1), clampf(base * 0.58, 0, 1), 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_soil_normal() -> ImageTexture:
	var n := _nz(0.14, 51, 5, FastNoiseLite.TYPE_PERLIN)
	var hmap := PackedFloat32Array()
	hmap.resize(256 * 256)
	for y in 256:
		for x in 256:
			hmap[y * 256 + x] = n.get_noise_2d(x, y) * 0.5 + 0.5
	return ImageTexture.create_from_image(_normal_from_height(hmap, 256, 3.4))


func _tex_litter_albedo() -> ImageTexture:
	var n1 := _nz(0.05, 61)
	var n2 := _nz(0.4, 62, 4)
	var img := _img_from_func(256, func(x: int, y: int, s: int) -> Color:
		var v := n1.get_noise_2d(x, y) * 0.5 + 0.5
		var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
		var leaf := 0.0
		if v2 > 0.62:
			leaf = (v2 - 0.62) * 2.2
		var r := 0.18 + v * 0.16 + leaf * 0.34
		var g := 0.13 + v * 0.1 + leaf * 0.2
		var b := 0.06 + v * 0.06 + leaf * 0.07
		return Color(clampf(r, 0, 1), clampf(g, 0, 1), clampf(b, 0, 1), 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_litter_normal() -> ImageTexture:
	var n := _nz(0.12, 71, 5, FastNoiseLite.TYPE_PERLIN)
	var hmap := PackedFloat32Array()
	hmap.resize(256 * 256)
	for y in 256:
		for x in 256:
			hmap[y * 256 + x] = n.get_noise_2d(x, y) * 0.5 + 0.5
	return ImageTexture.create_from_image(_normal_from_height(hmap, 256, 3.0))


func _tex_rock_albedo() -> ImageTexture:
	var n1 := _nz(0.07, 81)
	var n2 := _nz(0.3, 82, 5)
	var img := _img_from_func(256, func(x: int, y: int, s: int) -> Color:
		var v := n1.get_noise_2d(x, y) * 0.5 + 0.5
		var v2 := n2.get_noise_2d(x, y) * 0.5 + 0.5
		var crack := 0.0
		if absf(v - 0.5) < 0.035:
			crack = 0.5
		var base := 0.3 + v * 0.24 + v2 * 0.16 - crack * 0.22
		return Color(clampf(base, 0, 1), clampf(base * 0.99, 0, 1), clampf(base * 0.96, 0, 1), 1.0)
	)
	return ImageTexture.create_from_image(img)


func _tex_rock_normal() -> ImageTexture:
	var n := _nz(0.1, 91, 6, FastNoiseLite.TYPE_PERLIN)
	var n2 := _nz(0.45, 92, 3, FastNoiseLite.TYPE_PERLIN)
	var hmap := PackedFloat32Array()
	hmap.resize(256 * 256)
	for y in 256:
		for x in 256:
			hmap[y * 256 + x] = (n.get_noise_2d(x, y) * 0.5 + 0.5) * 0.8 + (n2.get_noise_2d(x, y) * 0.5 + 0.5) * 0.2
	return ImageTexture.create_from_image(_normal_from_height(hmap, 256, 4.2))


func _tex_leaf() -> ImageTexture:
	var size := 128
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var r := RandomNumberGenerator.new()
	r.seed = 60613
	for i in 36:
		var cx := r.randf_range(20, size - 20)
		var cy := r.randf_range(20, size - 20)
		var rx := r.randf_range(7, 15)
		var ry := r.randf_range(4, 8)
		var ang := r.randf_range(0.0, TAU)
		var bright := r.randf_range(0.7, 1.3)
		var tint := Color(0.42 * bright, 0.66 * bright, 0.24 * bright, 1.0)
		var tint2 := Color(0.3 * bright, 0.5 * bright, 0.17 * bright, 1.0)
		var ca := cos(ang)
		var sa := sin(ang)
		var x0 := maxi(0, int(cx - rx - 2))
		var x1 := mini(size - 1, int(cx + rx + 2))
		var y0 := maxi(0, int(cy - ry - 2))
		var y1 := mini(size - 1, int(cy + ry + 2))
		for y in range(y0, y1 + 1):
			for x in range(x0, x1 + 1):
				var dx := float(x) - cx
				var dy := float(y) - cy
				var lx := dx * ca + dy * sa
				var ly := -dx * sa + dy * ca
				var d := (lx * lx) / (rx * rx) + (ly * ly) / (ry * ry)
				if d <= 1.0:
					var vein := 1.0 - smoothstep(0.0, 0.16, absf(ly) / maxf(ry, 0.001))
					var c := tint.lerp(tint2, vein * 0.6 + d * 0.35)
					img.set_pixel(x, y, c)
	return ImageTexture.create_from_image(img)


func _tex_bark() -> ImageTexture:
	var n1 := _nz(0.03, 101, 4, FastNoiseLite.TYPE_PERLIN)
	var img := Image.create(128, 128, false, Image.FORMAT_RGBA8)
	for y in 128:
		for x in 128:
			var v := n1.get_noise_2d(float(x) * 0.5, float(y) * 3.5) * 0.5 + 0.5
			var ridge := 1.0 - absf(v - 0.5) * 2.0
			var g := 0.4 + ridge * 0.6
			img.set_pixel(x, y, Color(g, g, g, 1.0))
	return ImageTexture.create_from_image(img)


func _tex_white() -> ImageTexture:
	var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.5, 0.5, 0.5, 1.0))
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


func _update_wind(delta: float) -> void:
	_wind_phase += delta
	var drift := _detail.get_noise_2d(_wind_phase * 6.0, 313.0)
	wind_heading += drift * delta * 0.42
	var gust := _clearing.get_noise_2d(_wind_phase * 8.0, 77.0) * 0.5 + 0.5
	var target_speed := 1.3 + gust * 4.6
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

	sky_mat.sky_top_color = Color(0.02, 0.03, 0.07).lerp(Color(0.15, 0.32, 0.62), day_f)
	var horizon := Color(0.05, 0.07, 0.1).lerp(Color(0.55, 0.68, 0.8), day_f)
	horizon = horizon.lerp(Color(1.0, 0.5, 0.26), warmth * 0.6)
	sky_mat.sky_horizon_color = horizon
	sky_mat.ground_bottom_color = Color(0.04, 0.05, 0.04).lerp(Color(0.11, 0.13, 0.1), day_f)
	sky_mat.ground_horizon_color = Color(0.05, 0.06, 0.06).lerp(Color(0.4, 0.46, 0.42), day_f)

	env.volumetric_fog_density = 0.011 + warmth * 0.02 + (1.0 - day_f) * 0.005
	env.volumetric_fog_albedo = Color(0.4, 0.46, 0.56).lerp(Color(0.75, 0.78, 0.82), day_f)
	env.volumetric_fog_albedo = env.volumetric_fog_albedo.lerp(Color(0.9, 0.62, 0.4), warmth * 0.5)
	env.volumetric_fog_emission_energy = (1.0 - day_f) * 0.06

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
