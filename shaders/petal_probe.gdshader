// Minimal probe: draw every petal as a plain 30 cm quad at its aA position, ignoring all motion.
// Used only when SAKURA_PETAL_PROBE=1 to isolate data-texture problems from the ported maths.
shader_type spatial;
render_mode skip_vertex_transform, cull_disabled, blend_mix, depth_draw_opaque, unshaded;

uniform sampler2D u_data_a : filter_nearest, repeat_disable;

void vertex() {
	int pidx = int(INSTANCE_CUSTOM.r + 0.5);
	ivec2 tc = ivec2(pidx % 4096, pidx / 4096);
	vec4 A4 = texelFetch(u_data_a, tc, 0);
	vec3 wp = A4.xyz + VERTEX * 0.3;
	VERTEX = (VIEW_MATRIX * vec4(wp, 1.0)).xyz;
	NORMAL = vec3(0.0, 0.0, 1.0);
}

void fragment() {
	ALBEDO = vec3(0.0, 1.0, 0.2);
	ALPHA = 1.0;
}
