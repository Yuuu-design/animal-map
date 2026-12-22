// Port of src/world/sakura/materials.js M.blob ("sakura:blob"): the blossom-mass canopy surface.
// Geometry packs semantic data: COLOR = (tone, peach + 2*palette, shading-normal y), UV = (nx, nz).
// Albedo comes from the 4 band pinks + peach, the shading normal is rebuilt from (uv.x, color.b, uv.y),
// plus the backlit rim glow, the lavender shadow desaturation and the painted band edges.
shader_type spatial;
//RENDER_MODE

uniform float u_paint = 0.05;
uniform float u_depth_bias = 0.0;
uniform bool u_vertex_color = true;

uniform vec3 u_hemi_sky = vec3(0.663, 0.702, 0.933);
uniform vec3 u_hemi_ground = vec3(0.851, 0.776, 0.784);
uniform float u_hemi_intensity = 1.62;
uniform vec3 u_sun_dir = vec3(-0.7758, 0.5169, 0.3619);

// BANDS.normal / BANDS.weeping / BANDS.peach, sRGB -> linear
const vec3 BN0 = vec3(0.786, 0.309, 0.445);
const vec3 BN1 = vec3(0.899, 0.500, 0.613);
const vec3 BN2 = vec3(0.949, 0.686, 0.760);
const vec3 BN3 = vec3(0.973, 0.815, 0.863);
const vec3 BW0 = vec3(0.714, 0.219, 0.355);
const vec3 BW1 = vec3(0.815, 0.337, 0.474);
const vec3 BW2 = vec3(0.888, 0.526, 0.633);
const vec3 BW3 = vec3(0.940, 0.723, 0.792);
const vec3 BPEACH = vec3(0.922, 0.569, 0.480);

varying vec3 v_world;
varying vec3 v_col;
varying vec2 v_uv;
varying vec3 v_env_n;

float pn_hash(vec3 p) { p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3)); p *= 17.0; return fract(p.x * p.y * p.z * (p.x + p.y + p.z)); }
float pn_noise(vec3 x) {
	vec3 i = floor(x); vec3 f = fract(x); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(pn_hash(i), pn_hash(i + vec3(1.0, 0.0, 0.0)), f.x),
	               mix(pn_hash(i + vec3(0.0, 1.0, 0.0)), pn_hash(i + vec3(1.0, 1.0, 0.0)), f.x), f.y),
	           mix(mix(pn_hash(i + vec3(0.0, 0.0, 1.0)), pn_hash(i + vec3(1.0, 0.0, 1.0)), f.x),
	               mix(pn_hash(i + vec3(0.0, 1.0, 1.0)), pn_hash(i + vec3(1.0, 1.0, 1.0)), f.x), f.y), f.z);
}

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_col = COLOR.rgb;
	v_uv = UV;
	v_env_n = normalize(mat3(MODEL_MATRIX) * NORMAL);
	if (u_depth_bias != 0.0) { VERTEX.y -= u_depth_bias * 0.012; }
}

void fragment() {
	// ---- shading normal rebuilt from the packed attribute
	vec3 nS = normalize(vec3(v_uv.x, v_col.b, v_uv.y) + vec3(0.0, 1e-4, 0.0));
	NORMAL = normalize(mat3(MODEL_MATRIX) * nS);

	// ---- banded blossom colour with painted, wobbling edges
	float tn = v_col.r + (pn_noise(v_world * 2.3) - 0.5) * 0.09 + (pn_noise(v_world * 6.1 + 3.7) - 0.5) * 0.05;
	float bw = max(fwidth(tn) * 0.8, 0.012);
	float pal = step(1.5, v_col.g);
	float pch = v_col.g - 2.0 * pal;
	vec3 bA = mix(BN0, BW0, pal);
	vec3 bB = mix(BN1, BW1, pal);
	vec3 bC = mix(BN2, BW2, pal);
	vec3 bD = mix(BN3, BW3, pal);
	vec3 bc = mix(bA, bB, smoothstep(0.25 - bw, 0.25 + bw, tn));
	bc = mix(bc, bC, smoothstep(0.5 - bw, 0.5 + bw, tn));
	bc = mix(bc, bD, smoothstep(0.75 - bw, 0.75 + bw, tn));
	bc = mix(bc, BPEACH, pch);
	float pn = (pn_noise(v_world * 0.45) * 0.6 + pn_noise(v_world * 1.9 + 11.0) * 0.4) * 2.0 - 1.0;
	bc *= 1.0 + u_paint * pn;

	// ---- backlit rim + light passing through the petal mass
	vec3 nW = normalize(mat3(MODEL_MATRIX) * nS);
	vec3 vW = normalize(CAMERA_POSITION_WORLD - v_world);
	vec3 sW = normalize(u_sun_dir);
	float back = clamp(dot(-vW, sW) * 1.15, 0.0, 1.0);
	back *= back;
	float ndv = clamp(abs(dot(v_env_n, vW)), 0.0, 1.0);
	float rim = pow(1.0 - ndv, 2.2);
	float trans = clamp(0.45 - dot(nW, sW) * 0.55, 0.0, 1.0);
	vec3 glow = vec3(1.0, 0.64, 0.75) * (0.62 * rim + 0.26 * trans) * back;
	vec3 fall = bc * vec3(0.13, 0.12, 0.17) * (0.75 + 0.25 * trans)
		+ bc * vec3(0.11, 0.055, 0.075) * clamp(-dot(nW, sW) + 0.2, 0.0, 1.0);

	// ---- shadow side desaturation toward lavender-grey (SHADE 0.28)
	float ndl = dot(nW, sW);
	float ramp = ndl < 0.0 ? 0.0 : (ndl < 0.12 ? 0.42 : (ndl < 0.42 ? 0.8 : 1.0));
	vec3 lav = dot(bc, vec3(0.3, 0.52, 0.18)) * vec3(0.97, 0.9, 1.1);
	vec3 alb = mix(bc, lav, (1.0 - ramp) * 0.28);

	ALBEDO = alb;
	ALPHA = 1.0;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	vec3 hemis = mix(u_hemi_ground, u_hemi_sky, NORMAL.y * 0.5 + 0.5) * u_hemi_intensity;
	EMISSION = ALBEDO * hemis / PI + glow * bc * 0.7 + fall;
}

void light() {
	float ndl = dot(NORMAL, LIGHT);
	float ramp = ndl < 0.0 ? 0.0 : (ndl < 0.12 ? 0.42 : (ndl < 0.42 ? 0.8 : 1.0));
	DIFFUSE_LIGHT += ALBEDO * LIGHT_COLOR * ramp * ATTENUATION / PI;
}
