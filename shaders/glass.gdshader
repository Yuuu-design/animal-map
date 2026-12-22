// Port of materials.js:glass() — anime glass with sky reflection, fresnel and two diagonal streaks.
// Blended, and drawn after the composite quad (render_priority 200 in bundle.gd), which is what makes
// real transparency possible: the screen-texture copy of the composite is taken before the transparent
// queue, so anything blended has to come later in the queue instead of earlier.
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never, shadows_disabled;

uniform vec3 u_tint : source_color = vec3(0.62, 0.71, 0.78);
uniform vec3 u_sky_top : source_color = vec3(0.56, 0.74, 0.914);
uniform vec3 u_sky_low : source_color = vec3(0.91, 0.93, 0.95);
uniform float u_opacity : hint_range(0.0, 1.0) = 0.42;
uniform float u_streaks = 1.0;
uniform float u_frost = 0.0;

varying vec3 v_w;
varying vec3 v_n;

void vertex() {
	v_w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_n = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 V = normalize(CAMERA_POSITION_WORLD - v_w);
	vec3 N = normalize(v_n);
	if (dot(N, V) < 0.0) { N = -N; }
	float fres = pow(1.0 - clamp(dot(N, V), 0.0, 1.0), 3.0);
	vec3 R = reflect(-V, N);
	vec3 sky = mix(u_sky_low, u_sky_top, smoothstep(-0.1, 0.6, R.y));
	vec3 col = mix(u_tint * 0.55, sky, 0.35 + 0.45 * fres);
	float s = dot(v_w, normalize(vec3(0.62, 0.78, 0.62))) * 0.9;
	float band = abs(fract(s * 0.5) - 0.5);
	float streak = (smoothstep(0.035, 0.0, abs(band - 0.18)) * 0.9 + smoothstep(0.012, 0.0, abs(band - 0.25)) * 0.6) * u_streaks;
	col += vec3(1.0) * streak * 0.55;
	float a = u_opacity + fres * 0.35 + streak * 0.35;
	col = mix(col, vec3(0.86, 0.9, 0.92), u_frost * 0.7);
	a = mix(a, 0.88, u_frost);
	ALBEDO = col;
	ALPHA = clamp(a, 0.0, 1.0);
}
