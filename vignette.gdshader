shader_type canvas_item;
render_mode unshaded;

// Full-screen vignette used by darkness.gd.
// darkness 0 = untouched screen, 1 = fully black.
uniform sampler2D screen_tex : hint_screen_texture, repeat_disable, filter_linear;
uniform float darkness : hint_range(0.0, 1.0) = 0.0;
uniform float desaturation : hint_range(0.0, 1.0) = 0.0;
uniform float pulse : hint_range(0.0, 1.0) = 0.0;
uniform float stumble_pulse : hint_range(0.0, 1.0) = 0.0;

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

	// Short stumble pulse: a brief dark-red wash, strongest at the edge.
	float stumble = clamp(stumble_pulse, 0.0, 1.0);
	scene = mix(scene, vec3(0.0), stumble * 0.22);
	scene += vec3(0.32, 0.0, 0.0) * stumble * (0.20 + edge * 0.55);

	// Force a fully black screen at darkness 1 (the caught state).
	scene = mix(scene, vec3(0.0), smoothstep(0.92, 1.0, darkness));

	COLOR = vec4(scene, 1.0);
}
