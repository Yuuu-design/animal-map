// Port of three's MeshBasicMaterial (unlit / self-lit): colour * map * vertex colour,
// with three's emissive() using colour*intensity which can exceed 1.0 (blooms in post).
shader_type spatial;
//RENDER_MODE

uniform vec4 u_color : source_color = vec4(1.0);
uniform sampler2D u_map : source_color, filter_linear_mipmap, repeat_enable;
uniform bool u_has_map = false;
uniform vec2 u_uv_repeat = vec2(1.0, 1.0);
uniform vec2 u_uv_offset = vec2(0.0, 0.0);
uniform float u_opacity : hint_range(0.0, 1.0) = 1.0;
uniform float u_alpha_test : hint_range(0.0, 1.0) = 0.0;
uniform bool u_vertex_color = false;

varying vec2 v_uv;
varying vec3 v_col;

void vertex() {
	v_col = COLOR.rgb;
	v_uv = UV * u_uv_repeat + u_uv_offset;
}

void fragment() {
	vec4 c = u_color;
	if (u_has_map) { c *= texture(u_map, v_uv); }
	if (u_vertex_color) { c.rgb *= v_col; }
	ALBEDO = c.rgb;
	ALPHA = c.a * u_opacity;
	if (u_alpha_test > 0.0) { ALPHA_SCISSOR_THRESHOLD = u_alpha_test; }
}
