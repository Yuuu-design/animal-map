// Port of src/world/crossing/glow.js makeConeMesh: the faint additive light cone in front of each
// lamp head. Real cylinder geometry (not a billboard); aAlong rides on TANGENT.x.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

uniform vec3 u_color = vec3(1.0);
uniform float u_on = 1.0;
uniform float u_fog_density = 0.0026;

varying float v_along;
varying vec3 v_w;
varying vec3 v_n;

void vertex() {
	v_along = TANGENT.x;
	v_w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_n = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

void fragment() {
	vec3 V = normalize(CAMERA_POSITION_WORLD - v_w);
	float edge = abs(dot(normalize(v_n), V));
	float d = length(CAMERA_POSITION_WORLD - v_w);
	float a = (1.0 - v_along) * (1.0 - v_along) * edge * u_on * 0.13;
	a *= smoothstep(4.0, 14.0, d);
	a *= 1.0 - (1.0 - exp(-pow(u_fog_density * d, 2.0)));
	if (a < 0.002) { discard; }
	ALBEDO = u_color * a;
	ALPHA = 1.0;
}
