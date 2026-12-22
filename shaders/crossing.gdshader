// Port of src/world/street/furniture.js mirrorMaterial(): the convex crossing traffic mirror face —
// a stylised fish-eye street reflection in toon bands with view parallax and a highlight streak.
shader_type spatial;
render_mode unshaded, depth_draw_opaque, cull_back;

uniform vec3 u_sky_top = vec3(0.525, 0.718, 0.902);
uniform vec3 u_sky_low = vec3(0.875, 0.914, 0.945);
uniform vec3 u_road = vec3(0.435, 0.443, 0.470);
uniform vec3 u_road_far = vec3(0.604, 0.604, 0.635);
uniform vec3 u_b1 = vec3(0.933, 0.878, 0.776);
uniform vec3 u_b2 = vec3(0.765, 0.824, 0.863);
uniform vec3 u_b3 = vec3(0.945, 0.757, 0.816);
uniform vec3 u_roof = vec3(0.345, 0.396, 0.478);
uniform vec3 u_line = vec3(0.925, 0.922, 0.898);
uniform vec3 u_fog_color = vec3(0.624, 0.7157, 0.8388);
uniform float u_fog_density = 0.0026;

varying vec3 v_w;
varying vec3 v_n;
varying vec2 v_uv;

float h1(float x) { return fract(sin(x * 127.1 + 3.7) * 43758.5453); }

void vertex() {
	v_uv = UV;
	v_w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_n = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

void fragment() {
	vec2 p = v_uv * 2.0 - 1.0;
	float r2 = dot(p, p);
	vec3 N = normalize(v_n);
	vec3 Rt = normalize(cross(vec3(0.0, 1.0, 0.0), N) + vec3(1e-4, 0.0, 1e-4));
	vec3 Up = cross(N, Rt);
	vec3 V = normalize(CAMERA_POSITION_WORLD - v_w);
	vec2 par = vec2(dot(V, Rt), dot(V, Up));
	vec2 q = p * (1.0 + 0.5 * r2) + par * 0.55;
	float hz = -0.18 + 0.28 * q.x * q.x;
	vec3 col;
	if (q.y > hz) {
		float t = clamp((q.y - hz) / 1.3, 0.0, 1.0);
		col = mix(u_sky_low, u_sky_top, smoothstep(0.05, 0.85, t));
		float cx = q.x * 3.0 + 11.0;
		float bx = floor(cx);
		float bh = hz + 0.16 + 0.42 * h1(bx);
		float side = step(0.22, abs(q.x));
		if (q.y < bh + 0.06 && side > 0.5 && q.y > bh) { col = u_roof; }
		if (q.y < bh && side > 0.5) {
			float k = h1(bx + 5.3);
			col = k < 0.4 ? u_b1 : (k < 0.75 ? u_b2 : u_b3);
			col *= 0.93 + 0.07 * step(0.5, fract(cx));
		}
	} else {
		float d = hz - q.y;
		col = mix(u_road_far, u_road, smoothstep(0.0, 0.7, d));
		float px = q.x / max(d, 0.03);
		float e = smoothstep(0.16, 0.05, abs(abs(px) - 1.9));
		float dash = step(0.5, fract(0.55 / max(d, 0.03))) * smoothstep(0.14, 0.04, abs(px));
		col = mix(col, u_line, max(e, dash) * 0.85);
	}
	col = mix(col, col * vec3(0.74, 0.77, 0.9), smoothstep(0.5, 1.0, r2));
	float s = dot(p, normalize(vec2(-0.72, 0.69)));
	col += vec3(1.0) * smoothstep(0.07, 0.0, abs(s - 0.5)) * 0.45 * (1.0 - smoothstep(0.75, 1.0, r2));
	col += vec3(1.0) * smoothstep(0.035, 0.0, abs(s - 0.64)) * 0.3 * (1.0 - smoothstep(0.75, 1.0, r2));
	col *= 0.86;
	float f = 1.0 - exp(-pow(u_fog_density * length(CAMERA_POSITION_WORLD - v_w), 2.0));
	ALBEDO = mix(col, u_fog_color, f);
	ALPHA = 1.0;
}
