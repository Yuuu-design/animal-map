// Port of src/core/renderer.js composite pass: colour-aware anime outlines (inverse-depth laplacian +
// normal discontinuity), exp2 fog, soft clip, cool-shadow/warm-highlight grade, saturation lift,
// sun-side light leak, vignette and dither. Bloom/glow use the engine's glow (approximation).
// The quad is a child of the camera, drawn last in the transparent queue.
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never, depth_test_disabled, shadows_disabled, fog_disabled;

uniform sampler2D screen_tex : hint_screen_texture, repeat_disable, filter_linear;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform sampler2D normal_tex : hint_normal_roughness_texture, repeat_disable, filter_nearest;

uniform float u_outline = 1.0;
uniform float u_px = 1.0;
uniform vec3 u_line = vec3(0.0296, 0.0203, 0.0537); // #2e2740 linear
uniform float u_exposure = 1.0;
uniform float u_leak = 1.0;
uniform float u_vignette = 0.22;
uniform float u_time = 0.0;
uniform vec3 u_sun_screen = vec3(0.2, 0.9, 0.0);
uniform vec3 u_fog_color = vec3(0.624, 0.7157, 0.8388);
uniform float u_fog_density = 0.0026;
uniform float u_near = 0.1;
uniform float u_far = 2500.0;
uniform bool u_outline_enabled = true;


float lum(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }
vec3 soft_clip(vec3 c) {
	vec3 k = vec3(0.78);
	vec3 over = max(c - k, 0.0);
	return min(c, k) + (1.0 - k) * (1.0 - exp(-over / (1.0 - k)));
}
float hash(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }

float view_depth(vec2 uv) {
	// Godot's depth buffer is reversed-Z: 1 at the near plane, 0 at the far plane
	float d = texture(depth_tex, uv).r;
	return u_near * u_far / (u_far - d * (u_far - u_near));
}

void vertex() {
	POSITION = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
}

void fragment() {
	vec2 res = VIEWPORT_SIZE;
	vec2 px = u_px / res;
	vec3 col = texture(screen_tex, SCREEN_UV).rgb;

	float d0 = view_depth(SCREEN_UV);
	float dl = view_depth(SCREEN_UV - vec2(px.x, 0.0));
	float dr = view_depth(SCREEN_UV + vec2(px.x, 0.0));
	float du = view_depth(SCREEN_UV + vec2(0.0, px.y));
	float dd = view_depth(SCREEN_UV - vec2(0.0, px.y));

	if (u_outline_enabled && d0 < u_far * 0.98) {
		float i0 = 1.0 / max(d0, 0.05);
		float il = 1.0 / max(dl, 0.05);
		float ir = 1.0 / max(dr, 0.05);
		float iu = 1.0 / max(du, 0.05);
		float idn = 1.0 / max(dd, 0.05);
		float lap_x = abs(il + ir - 2.0 * i0) / i0;
		float lap_y = abs(iu + idn - 2.0 * i0) / i0;
		float d_edge = smoothstep(0.06, 0.18, max(lap_x, lap_y));
		float dmin = min(min(dl, dr), min(du, dd));
		d_edge = max(d_edge, smoothstep(0.10, 0.25, (d0 - dmin) / max(dmin, 0.05)));

		vec3 n0 = texture(normal_tex, SCREEN_UV).xyz * 2.0 - 1.0;
		float n_edge = 0.0;
		n_edge = max(n_edge, 1.0 - dot(n0, texture(normal_tex, SCREEN_UV - vec2(px.x, 0.0)).xyz * 2.0 - 1.0));
		n_edge = max(n_edge, 1.0 - dot(n0, texture(normal_tex, SCREEN_UV + vec2(px.x, 0.0)).xyz * 2.0 - 1.0));
		n_edge = max(n_edge, 1.0 - dot(n0, texture(normal_tex, SCREEN_UV + vec2(0.0, px.y)).xyz * 2.0 - 1.0));
		n_edge = max(n_edge, 1.0 - dot(n0, texture(normal_tex, SCREEN_UV - vec2(0.0, px.y)).xyz * 2.0 - 1.0));
		n_edge = smoothstep(0.30, 0.65, n_edge);

		float d_near = min(d0, dmin);
		float fade = 1.0 - smoothstep(35.0, 190.0, d_near);
		float edge = max(d_edge, n_edge * 0.85) * fade * u_outline;
		vec3 line_col = mix(col * vec3(0.42, 0.38, 0.5), u_line, 0.35);
		col = mix(col, line_col, edge * 0.82);
	}

	// FogExp2, geometry only (the sky dome is skipped so it keeps its gradient)
	if (d0 < u_far * 0.98) {
		float f = 1.0 - exp(-pow(u_fog_density * d0, 2.0));
		col = mix(col, u_fog_color, clamp(f, 0.0, 1.0));
	}

	col *= u_exposure;
	col = soft_clip(col);
	float L = lum(col);
	col = mix(col, col * vec3(0.9, 0.92, 1.1), (1.0 - smoothstep(0.08, 0.55, L)) * 0.55);
	col += vec3(0.022, 0.012, -0.012) * smoothstep(0.55, 1.0, L);
	col = mix(vec3(L), col, 1.07);

	vec2 asp = vec2(res.x / res.y, 1.0);
	vec2 sp = u_sun_screen.xy;
	float ds = length((SCREEN_UV - sp) * asp);
	float leak = exp(-ds * ds * 1.8) * 0.10 + exp(-ds * ds * 10.0) * 0.09 * u_sun_screen.z;
	col += vec3(1.0, 0.86, 0.68) * leak * u_leak * (0.55 + 0.45 * u_sun_screen.z);

	vec2 q = (SCREEN_UV - 0.5) * asp * 0.9;
	col *= 1.0 - u_vignette * smoothstep(0.35, 1.05, length(q));

	col += (hash(SCREEN_UV * res + fract(u_time)) - 0.5) / 255.0;
	ALBEDO = col;
	ALPHA = 1.0;
}
