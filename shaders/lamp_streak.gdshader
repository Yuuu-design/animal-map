// Port of src/world/crossing/glow.js: additive camera-facing lamp halos (bright core + wide halo +
// anime flare streak), facing-faded and fogged.
// Channel mapping (bundle.gd rebuilds the degenerate exported quads for this):
//   VERTEX = halo centre, UV = corner (-1..1), UV2.x = size, NORMAL = lamp facing direction.
// The billboard is expanded by writing VERTEX (writing POSITION paints nothing in 4.7).
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

uniform vec3 u_color = vec3(1.0);
uniform float u_on = 1.0;
uniform float u_streak = 1.0;
uniform float u_fog_density = 0.0026;

varying vec2 v_uv;
varying float v_face;
varying float v_depth;

void vertex() {
	vec3 cW = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 dW = normalize(mat3(MODEL_MATRIX) * NORMAL);
	vec3 toCam = normalize(CAMERA_POSITION_WORLD - cW);
	float f = dot(toCam, dW);
	v_face = smoothstep(0.05, 0.75, f);
	// pull toward the camera so the lens housing never clips the glow
	vec3 c2 = cW + toCam * 0.16;
	float s = UV2.x * (0.55 + 0.45 * v_face);
	// keep a minimum on-screen size so distant lamps still read (anime sparkle)
	float dist = length(c2 - CAMERA_POSITION_WORLD);
	float px_world = 2.0 * dist / PROJECTION_MATRIX[1][1] / max(VIEWPORT_SIZE.y, 1.0);
	s = max(s, 7.0 * px_world);
	vec3 right = normalize(INV_VIEW_MATRIX[0].xyz);
	vec3 up = normalize(INV_VIEW_MATRIX[1].xyz);
	vec3 wp = c2 + right * UV.x * s * 1.35 + up * UV.y * s;
	VERTEX = (inverse(MODEL_MATRIX) * vec4(wp, 1.0)).xyz;
	v_uv = UV * vec2(1.35, 1.0);
	v_depth = dist;
}

void fragment() {
	float r2 = dot(v_uv, v_uv);
	float core = exp(-r2 * 22.0);
	float halo = exp(-r2 * 4.5) * 0.42;
	float streak = exp(-abs(v_uv.y) * 30.0) * exp(-abs(v_uv.x) * 2.2) * 0.55 * u_streak;
	float a = (core * 1.2 + halo + streak) * v_face * u_on;
	a *= 1.0 - (1.0 - exp(-pow(u_fog_density * v_depth, 2.0))) * 0.85;
	if (a < 0.002) { discard; }
	ALBEDO = u_color * a;
	ALPHA = 1.0;
}
