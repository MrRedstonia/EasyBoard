#version 440
// A picture cut to a rounded rectangle with smooth (anti-aliased) edges. Compiled to qml/rounded.frag.qsb with
//   qsb --qt6 -o qml/rounded.frag.qsb shaders/rounded.frag
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;          // the item's size in pixels
    float radius;
};
layout(binding = 1) uniform sampler2D src;

void main() {
    vec2 q = qt_TexCoord0 * size - size * 0.5;
    float r = min(radius, min(size.x, size.y) * 0.5);
    vec2 dq = abs(q) - (size * 0.5 - vec2(r));
    float sdf = length(max(dq, 0.0)) + min(max(dq.x, dq.y), 0.0) - r;   // < 0 inside
    float cover = clamp(0.5 - sdf, 0.0, 1.0);
    vec3 col = texture(src, qt_TexCoord0).rgb;
    fragColor = vec4(col * cover, cover) * qt_Opacity;
}
