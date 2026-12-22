// Ambient falling cherry petals: camera-facing quads, alpha-scissored soft edge, tinted per instance.
// NOTE: this has to be opaque. shaders/composite.gdshader samples hint_screen_texture, and Godot
// takes that copy before the transparent queue, so every blend_mix surface behind the composite quad
// gets painted over and disappears. Alpha scissor keeps the petal silhouette without blending.
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;

uniform vec3 u_col_a : source_color = vec3(0.953, 0.867, 0.898);
uniform vec3 u_col_b : source_color = vec3(0.933, 0.706, 0.776);

varying vec2 v_uv;
varying vec4 v_cust;

void vertex() {
	// billboard: keep the quad facing the camera, keep the instance scale
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	MODELVIEW_MATRIX = MODELVIEW_MATRIX * mat4(
		vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
		vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0),
		vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0),
		vec4(0.0, 0.0, 0.0, 1.0));
	v_uv = UV * 2.0 - 1.0;
	v_cust = INSTANCE_CUSTOM;
}

void fragment() {
	float r = length(v_uv);
	if (r > 0.92) { discard; }
	vec3 c = mix(u_col_a, u_col_b, v_cust.y);
	ALBEDO = c;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	ALPHA = 1.0;
}
