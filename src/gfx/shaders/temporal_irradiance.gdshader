shader_type canvas_item;
render_mode unshaded;

// Temporal resolve + light spatial denoise for the scalar GI irradiance map.
// Inputs: cur_tex = this tick's collapsed irradiance (probe grid), hist_tex = the previous
// resolved irradiance map (the other ping-pong SubViewport texture).
// Reprojection uses the previous tick's world-view canvas transform mapped as an axis-aligned
// current-view-pixel -> previous-view-pixel affine (reproj_scale * cur_px + reproj_offset), which
// handles the angled 2.5D camera's non-uniform zoom component-wise. History is clamped to the
// current 3x3 probe neighborhood; if it lies outside that neighborhood (disocclusion, moving
// emitter, toggled light, cut) the blend weight is reduced so ghosts clear immediately.
// history_valid = 0 (first tick / mode or quality rebuild / resize / re-enable / teleport)
// outputs the current frame unchanged.
uniform sampler2D cur_tex : filter_linear, repeat_disable;
uniform sampler2D hist_tex : filter_linear, repeat_disable;
uniform vec2 view_size;                          // world viewport pixels
uniform vec2 irr_size;                           // probe grid size
uniform vec2 probe;                              // level-0 probe spacing (view px, both axes)
uniform vec2 reproj_scale = vec2(1.0);           // current view px -> previous view px (xy scale)
uniform vec2 reproj_offset = vec2(0.0);          // current view px -> previous view px (px offset)
uniform float history_weight = 0.0;              // 0 = no temporal blend
uniform float spatial_mix = 0.0;                 // 0 = no spatial smoothing; 0.35 = mild 3x3 Gaussian
uniform float history_valid = 0.0;               // 1 = previous resolved map can be reprojected

void fragment() {
	ivec2 p = ivec2(floor(UV * irr_size));
	vec2 uv = (vec2(p) + 0.5) / irr_size;
	vec2 texel = 1.0 / irr_size;
	vec2 uv_lo = vec2(0.5) * texel;
	vec2 uv_hi = vec2(1.0) - uv_lo;

	vec3 raw_c = max(texture(cur_tex, uv).rgb, vec3(0.0));
	vec3 nmin = raw_c;
	vec3 nmax = raw_c;
	float sp = clamp(spatial_mix, 0.0, 1.0);
	vec3 blur = raw_c * 4.0;
	float wsum = 4.0;
	for (int dy = -1; dy <= 1; dy++) {
		for (int dx = -1; dx <= 1; dx++) {
			if (dx == 0 && dy == 0) {
				continue;
			}
			vec2 nuv = clamp(uv + vec2(float(dx), float(dy)) * texel, uv_lo, uv_hi);
			vec3 n = max(texture(cur_tex, nuv).rgb, vec3(0.0));
			nmin = min(nmin, n);
			nmax = max(nmax, n);
			if (sp > 0.0001) {
				float w = (dx == 0 || dy == 0) ? 2.0 : 1.0;
				blur += n * w;
				wsum += w;
			}
		}
	}
	vec3 cur = raw_c;
	if (sp > 0.0001) {
		cur = mix(raw_c, blur / wsum, sp);
	}

	vec3 resolved = cur;
	if (history_valid > 0.5 && history_weight > 0.0001) {
		// Current probe centre in view pixels (raw texel p maps to (p + 0.5) * probe).
		vec2 cur_px = (vec2(p) + 0.5) * probe;
		vec2 old_px = cur_px * reproj_scale + reproj_offset;
		if (old_px.x >= 0.0 && old_px.y >= 0.0 && old_px.x <= view_size.x && old_px.y <= view_size.y) {
			// History texel q centre sits at previous-view pixel (q + 0.5) * probe.
			vec2 hist_uv = old_px / (probe * irr_size);
			if (hist_uv.x >= 0.0 && hist_uv.y >= 0.0 && hist_uv.x <= 1.0 && hist_uv.y <= 1.0) {
				vec3 hist = max(texture(hist_tex, hist_uv).rgb, vec3(0.0));
				vec3 clamped_hist = clamp(hist, nmin, nmax);
				// Confidence: history far outside the current probe neighborhood is stale
				// (disocclusion, moving character/emitter, light toggled, cut); drop its weight
				// quickly so it does not stick at the clamp boundary.
				float span = max(length(nmax - nmin), 0.02);
				float err = length(hist - clamped_hist);
				float conf = clamp(1.0 - err / span, 0.0, 1.0);
				float w = clamp(history_weight, 0.0, 0.95) * conf * conf;
				resolved = mix(cur, clamped_hist, w);
			}
		}
	}
	COLOR = vec4(resolved, 1.0);
}
