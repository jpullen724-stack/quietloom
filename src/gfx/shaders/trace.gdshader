shader_type canvas_item;
render_mode unshaded;

// One radiance-cascade level, rendered coarse-to-fine.
// Each output texel is (probe_x * n_angles + angle_index, probe_y).
// The shader sphere-traces this level's ray interval through the distance field,
// samples the lit scene (or explicit emitters) at the first occluder hit / interval
// end, and, when the ray is unblocked, adds the average of the two child angular
// bins from the next coarser cascade (which has already been rendered this frame).
uniform sampler2D scene_tex : filter_linear, repeat_disable;   // world viewport (HDR, no GI)
uniform sampler2D em_tex : filter_linear, repeat_disable;      // explicit emitter map
uniform sampler2D df_tex : filter_linear, repeat_disable;      // distance to nearest occluder (view px in R)
uniform sampler2D child_tex : filter_nearest, repeat_disable;  // merged coarser level

uniform vec2 view_size;      // world viewport size in pixels
uniform vec2 pass_size;      // this level's texture size
uniform vec2 child_size;     // coarser level's texture size
uniform float texel;         // probe spacing in view pixels (base * 2^k)
uniform int n_angles;        // angular bins at this level (N0 * 2^k)
uniform int n_child;         // angular bins of the coarser level
uniform float r_start;       // interval start in view pixels
uniform float r_end;         // interval end in view pixels
uniform float has_child;     // 1.0 when a coarser merge target exists
uniform float em_has;        // 1.0 when emitters were submitted this frame
uniform float hit_eps;       // sphere-trace hit threshold in view pixels
uniform float min_step;      // minimum march step in view pixels
uniform float end_falloff;   // view-pixel scale attenuating unblocked endpoint samples (0 = off)
uniform float endpoint_aa = 0.0;      // 1.0 = 4-tap screen-space AA on scene hit/endpoint samples
uniform float radiance_knee = 2.0;    // luminance below this is untouched by the firefly soft clamp
uniform float radiance_max = 6.0;     // asymptotic luminance cap for extreme HDR fireflies

const int MAX_STEPS = 20;

// Soft luminance clamp: preserves hue/chroma ratios, leaves normal radiance untouched and
// smoothly compresses extreme HDR pixels (single bright texels / flashes) towards radiance_max
// so one hit cannot spike a probe into a flickering firefly.
vec3 soft_clamp_rad(vec3 c) {
	c = max(c, vec3(0.0));
	float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
	if (lum <= radiance_knee) {
		return c;
	}
	float span = max(radiance_max - radiance_knee, 0.0001);
	float over = lum - radiance_knee;
	float mapped = radiance_knee + span * (1.0 - exp(-over / span));
	return c * (mapped / max(lum, 0.0001));
}

// Samples the lit scene at a ray endpoint. High-density RT/PATH probes use a 2x2 screen-pixel
// footprint (4 bilinear taps offset by half a view pixel) so sub-pixel camera motion / probe
// shifts average across neighbouring texels instead of jumping between sharp bright pixels.
vec3 sample_scene_rad(vec2 uv) {
	uv = clamp(uv, vec2(0.0), vec2(1.0));
	if (endpoint_aa > 0.5) {
		vec2 o = vec2(0.5) / view_size;
		vec3 s = texture(scene_tex, clamp(uv + vec2( o.x,  o.y), vec2(0.0), vec2(1.0))).rgb;
		s += texture(scene_tex, clamp(uv + vec2(-o.x,  o.y), vec2(0.0), vec2(1.0))).rgb;
		s += texture(scene_tex, clamp(uv + vec2( o.x, -o.y), vec2(0.0), vec2(1.0))).rgb;
		s += texture(scene_tex, clamp(uv + vec2(-o.x, -o.y), vec2(0.0), vec2(1.0))).rgb;
		return soft_clamp_rad(s * 0.25);
	}
	return soft_clamp_rad(texture(scene_tex, uv).rgb);
}

vec3 sample_em_rad(vec2 uv) {
	if (em_has > 0.5) {
		return soft_clamp_rad(texture(em_tex, clamp(uv, vec2(0.0), vec2(1.0))).rgb);
	}
	return vec3(0.0);
}

void fragment() {
	ivec2 ip = ivec2(floor(UV * pass_size));
	int px = ip.x / n_angles;
	int ai = ip.x - px * n_angles;
	int py = ip.y;
	vec2 probe = (vec2(float(px), float(py)) + 0.5) * texel;
	float ang = (float(ai) + 0.5) * 6.28318530718 / float(n_angles);
	vec2 dir = vec2(cos(ang), sin(ang));

	vec3 rad = vec3(0.0);
	float unblocked = 0.0;

	vec2 puv = clamp(probe / view_size, vec2(0.0), vec2(1.0));
	float self_d = texture(df_tex, puv).r;
	// self_d == 0 means the probe sits on / inside an occluder: no light gathered there.
	if (self_d > 0.001) {
		float t = r_start;
		bool hit = false;
		float hit_t = r_end;
		for (int i = 0; i < MAX_STEPS; i++) {
			vec2 pos = probe + dir * t;
			vec2 uv = clamp(pos / view_size, vec2(0.0), vec2(1.0));
			float d = texture(df_tex, uv).r;
			if (d <= hit_eps) {
				hit = true;
				hit_t = clamp(t + d * 0.5, 0.0, r_end);
				break;
			}
			t += max(d * 0.85, min_step);
			if (t >= r_end) {
				break;
			}
			if (i == MAX_STEPS - 1) {
				// Out of iterations while still inside the interval: stop conservatively.
				hit = true;
				hit_t = r_end;
			}
		}
		if (hit) {
			vec2 huv = (probe + dir * hit_t) / view_size;
			rad = sample_scene_rad(huv) + sample_em_rad(huv);
		} else {
			vec2 euv = (probe + dir * r_end) / view_size;
			float fall = 1.0;
			if (end_falloff > 0.0) {
				fall = 1.0 / (1.0 + r_end / end_falloff);
			}
			rad = sample_scene_rad(euv) * fall + sample_em_rad(euv) * fall;
			unblocked = 1.0;
			if (has_child > 0.5) {
				int cx = px >> 1;
				int cy = py >> 1;
				float fx = float(cx * n_child + ai * 2);
				float fy = float(cy);
				vec2 cuv0 = (vec2(fx, fy) + 0.5) / child_size;
				vec2 cuv1 = (vec2(fx + 1.0, fy) + 0.5) / child_size;
				vec3 far = 0.5 * (texture(child_tex, cuv0).rgb + texture(child_tex, cuv1).rgb);
				rad += far;
			}
		}
	}
	rad = soft_clamp_rad(rad);
	COLOR = vec4(rad, unblocked);
}
