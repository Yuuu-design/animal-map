// Placeholder for the GPU petal system (needs the aA/aB/aC per-petal attributes, phase 2).
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix, shadows_disabled;

uniform vec3 u_cola : source_color = vec3(1.0, 0.85, 0.9);
uniform vec3 u_colb : source_color = vec3(0.95, 0.72, 0.8);
uniform vec3 u_colbase : source_color = vec3(1.0);
uniform float u_opacity = 1.0;
uniform sampler2D u_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform bool u_has_tex = false;

void fragment() {
	ALBEDO = mix(u_cola, u_colb, 0.5);
	ALPHA = 0.0;
}
