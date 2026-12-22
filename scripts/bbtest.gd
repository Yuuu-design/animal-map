extends Node3D

# Spike for stage 1: can a spatial vertex shader expand a camera-facing billboard by writing VERTEX
# (never POSITION, which produces no pixels in 4.7 for this project)? Each quad carries its centre in
# VERTEX, the corner in UV (-1..1) and the size in UV2. --bbtest draws three of them in front of the
# hero pose: one in view space expansion, one with a min-pixel floor, one additive glow disc.

const SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, depth_test_disabled, shadows_disabled, fog_disabled;
uniform vec3 u_color = vec3(1.0, 0.2, 0.1);
uniform int u_mode = 0;
void vertex() {
	vec3 c = VERTEX;
	vec2 corner = UV;
	float size = UV2.x;
	vec3 right = normalize(INV_VIEW_MATRIX[0].xyz);
	vec3 up = normalize(INV_VIEW_MATRIX[1].xyz);
	if (u_mode == 1) {
		// minimum on-screen size: scale so the quad is at least `UV2.y` pixels wide
		vec3 vp = (MODELVIEW_MATRIX * vec4(c, 1.0)).xyz;
		float dist = max(-vp.z, 0.001);
		float px_world = 2.0 * dist / PROJECTION_MATRIX[1][1] / VIEWPORT_SIZE.y;
		size = max(size, UV2.y * px_world);
	}
	VERTEX = c + right * corner.x * size + up * corner.y * size;
}
void fragment() {
	vec2 q = UV;
	float r2 = dot(q, q);
	float a = exp(-r2 * 22.0) * 1.2 + exp(-r2 * 4.5) * 0.42;
	if (a < 0.002) { discard; }
	ALBEDO = u_color * a;
	ALPHA = 1.0;
}
"""

func build(center: Vector3) -> void:
	var m := MeshInstance3D.new()
	m.name = "BBTest"
	m.mesh = _mesh(center)
	m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var sm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = SHADER
	sm.shader = sh
	sm.render_priority = 120
	sm.set_shader_parameter("u_color", Color(1.0, 0.24, 0.16))
	m.material_override = sm
	add_child(m)
	print("[bbtest] quad built at ", center)

func _mesh(center: Vector3) -> ArrayMesh:
	# one quad, corner in UV, size in UV2; a second record offset in +X exercises the min-px branch
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	var c0 := center
	var c1 := center + Vector3(2.4, 0.0, 0.0)
	for c in [c0, c1]:
		var base := verts.size()
		for k in 4:
			verts.append(c)
			uvs.append([Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)][k])
			uv2s.append(Vector2(0.45, 8.0) if k == 0 else Vector2(0.45, 8.0))
		idx.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	am.surface_set_material(0, null)
	return am
