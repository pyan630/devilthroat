shader_type canvas_item;
render_mode unshaded;

// Full-screen vignette used by darkness.gd.
// darkness 0 = untouched screen, 1 = fully black.
uniform sampler2D screen_tex : hint_screen_texture, repeat_disable, filter_linear;
uniform float darkness : hint_range(0.0, 1.0) = 0.0;
uniform float desaturation : hint_range(0.0, 1.0) = 0.0;
uniform float pulse : hint_range(0.0, 1.0) = 0.0;
uniform float stumble_pulse : hint_range(0.0, 1.0) = 0.0;
// Corrupted veins growing in from the edges (0 = none, 1 = at the catch).
uniform float corruption : hint_range(0.0, 1.0) = 0.0;
uniform float corruption_time = 0.0;
uniform vec3 vein_color : source_color = vec3(0.38, 0.03, 0.20);
uniform vec3 vein_glow_color : source_color = vec3(0.48, 0.10, 0.62);

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p, int octaves) {
	float total = 0.0;
	float amp = 1.0;
	float norm = 0.0;
	for (int o = 0; o < octaves; o++) {
		total += amp * value_noise(p);
		norm += amp;
		amp *= 0.55;
		p = p * 2.03 + vec2(17.1, 9.7);
	}
	return total / norm;
}

// Veins: thin ridges along the noise contours, only near the edges.
vec3 apply_veins(vec3 scene, vec2 uv, float level, float aspect) {
	vec2 centered = uv * 2.0 - 1.0;
	float r = length(centered);
	vec2 p = vec2(uv.x * aspect, uv.y);
	float t = corruption_time;
	float n1 = fbm(p * 4.0 + vec2(t * 0.03, -t * 0.02), 4);
	float n2 = fbm(p * 3.0 + vec2(-t * 0.015, t * 0.01) + 7.3, 6);
	float n3 = fbm(p * 6.0 + vec2(t * 0.02, t * 0.025) + 3.1, 5);
	// The veins breathe a little so they feel alive.
	float reach = 1.55 - level * (1.0 + 0.04 * sin(t * 1.3));
	float field = r + (n1 - 0.5) * 0.35;
	float band = smoothstep(reach, reach + 0.25, field);
	float ridge = smoothstep(0.93, 0.99, 1.0 - abs(2.0 * n2 - 1.0));
	float fine = smoothstep(0.95, 0.995, 1.0 - abs(2.0 * n3 - 1.0));
	float v = clamp((ridge + 0.7 * fine) * band, 0.0, 1.0);
	// A soft glow around the veins (a wider band of the same ridges).
	float glow = smoothstep(0.86, 0.99, 1.0 - abs(2.0 * n2 - 1.0)) * band * 0.5;
	float dark = smoothstep(reach + 0.1, reach + 0.6, field) * (0.45 + 0.5 * level);
	scene *= 1.0 - dark;
	scene = scene * (1.0 - v * 0.9) + vein_color * v * 0.9;
	scene += vein_glow_color * glow * 0.22;
	return scene;
}

void fragment() {
	vec3 scene = texture(screen_tex, SCREEN_UV).rgb;

	// Slight desaturation as the darkness closes in.
	float gray = dot(scene, vec3(0.299, 0.587, 0.114));
	scene = mix(scene, vec3(gray), desaturation);

	// Vignette: a soft ring that closes toward the centre with darkness.
	vec2 centered = UV * 2.0 - 1.0;
	float dist = length(centered * vec2(1.0, 0.82));
	float inner = mix(1.5, 0.06, darkness);
	float edge = smoothstep(inner, inner + 0.55, dist);

	float vig = edge * (0.35 + 0.65 * darkness);
	vig += pulse * edge * 0.25;
	scene *= 1.0 - clamp(vig, 0.0, 1.0);

	// A faint red heartbeat at the edge at high darkness.
	scene += vec3(0.10, 0.0, 0.0) * pulse * edge;

	// Corrupted veins creep in from the edges as the darkness gets close.
	if (corruption > 0.001) {
		float aspect = SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x;
		scene = apply_veins(scene, UV, corruption, aspect);
	}

	// Short stumble pulse: a brief dark-red wash, strongest at the edge.
	float stumble = clamp(stumble_pulse, 0.0, 1.0);
	scene = mix(scene, vec3(0.0), stumble * 0.22);
	scene += vec3(0.32, 0.0, 0.0) * stumble * (0.20 + edge * 0.55);

	// Force a fully black screen at darkness 1 (the caught state).
	scene = mix(scene, vec3(0.0), smoothstep(0.92, 1.0, darkness));

	COLOR = vec4(scene, 1.0);
}
