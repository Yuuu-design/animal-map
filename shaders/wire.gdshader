// Port of src/core/geo.js wire material.
// The ribbon quads are rebuilt on the CPU in bundle.gd (crossed pair per segment) because the
// original geometry is degenerate and depends on a vertex-shader displacement that Godot does
// not reproduce. Here we only need vertex colour + the scene fog.
// The composite pass (shaders/composite.gdshader) samples SCREEN_TEXTURE, which in Godot only
// contains the opaque pass, so anything drawn in the transparent queue is painted over. Wires are
// therefore opaque here (three drew them transparent + depthWrite:false, visually identical for
// hair-thin dark lines).
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;

uniform vec3 u_fog_color = vec3(0.624, 0.7157, 0.8388);
uniform float u_fog_density = 0.0026;

varying float v_dist;

void vertex() {
	v_dist = length((MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz - CAMERA_POSITION_WORLD);
}

void fragment() {
	float f = 1.0 - exp(-pow(u_fog_density * v_dist, 2.0));
	ALBEDO = mix(COLOR.rgb, u_fog_color, f);
}
