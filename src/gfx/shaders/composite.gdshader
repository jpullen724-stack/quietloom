shader_type canvas_item;
render_mode blend_mul, unshaded;

// Multiply lightmap overlay: sits above the world texture in the root viewport and
// brightens the already-direct-lit scene with bounced light only (never darkens).
uniform sampler2D irr_tex : filter_linear, repeat_disable;
uniform sampler2D occ_tex : filter_linear, repeat_disable;
uniform vec2 view_size;      // world viewport pixels
uniform vec2 probe;          // level-0 probe spacing (view px)
uniform vec2 irr_size;       // irradiance texture size (probe grid)
uniform float strength = 0.38;
uniform float max_boost = 1.9;
uniform float occ_mask = 0.9;
// High-FPS intermediate-frame reprojection from the last GI tick to this frame, expressed as a
// UV-space affine (old_uv = uv * uv_scale + uv_offset). uv_scale handles the angled 2.5D camera's
// non-uniform / easing zoom component-wise; identity on GI tick frames.
uniform vec2 uv_scale = vec2(1.0);
uniform vec2 uv_offset = vec2(0.0);

void fragment() {
	vec2 u = clamp(UV * uv_scale + uv_offset, vec2(0.0), vec2(1.0));
	vec2 grid = u * view_size / probe;
	vec3 e = texture(irr_tex, clamp(grid / irr_size, vec2(0.0), vec2(1.0))).rgb;
	float occ = texture(occ_tex, u).r;
	e *= 1.0 - occ_mask * smoothstep(0.15, 0.85, occ);
	vec3 boost = vec3(1.0) + e * strength;
	boost = clamp(boost, vec3(1.0), vec3(max_boost));
	COLOR = vec4(boost, 1.0);
}
