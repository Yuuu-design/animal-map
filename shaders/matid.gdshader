shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_opaque, fog_disabled;

uniform vec3 u_col : source_color = vec3(1.0);

void fragment() {
	ALBEDO = u_col;
}
