// Fallen petals on the ground: flat quads lying on the pavement, single petal silhouette.
// Opaque (alpha scissor only) for the same reason as petal_air: the composite pass samples
// hint_screen_texture, so blended surfaces behind it would be painted over.
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;

uniform vec3 u_col_a : source_color = vec3(0.973, 0.878, 0.902);
uniform vec3 u_col_b : source_color = vec3(0.914, 0.663, 0.741);
uniform float u_depth_bias = 0.0;

varying vec2 v_uv;
varying float v_tint;

void vertex() {
	v_uv = UV * 2.0 - 1.0;
	v_tint = INSTANCE_CUSTOM.x;
	VERTEX.y -= u_depth_bias;
}

void fragment() {
	// petal silhouette: an ellipse with a notch at the tip, cheap and reads at 10-20 cm
	vec2 q = v_uv;
	q.y *= 1.35;
	float r = dot(q, q);
	float notch = 1.0 + 0.35 * max(0.0, q.y) * smoothstep(0.1, 0.9, abs(q.x));
	if (r * notch > 0.72) {
		discard;
	}
	ALBEDO = mix(u_col_a, u_col_b, v_tint);
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	ALPHA = 1.0;
}
