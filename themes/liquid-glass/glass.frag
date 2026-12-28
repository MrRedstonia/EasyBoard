#version 440
// Clear "liquid" glass: the background bent along the rim of a rounded rectangle, split a little into
// colors there, with a thin bright edge that is brightest where it faces the light. See Glass.qml.
// Compile with Qt's qsb tool:  qsb --qt6 -o glass.frag.qsb glass.frag
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;          // the glass's size in pixels
    vec2 pieceSize;     // the picture's size (the glass plus `pad` on every side)
    float pad;
    float radius;
    float band;         // how far in from the edge the bending reaches (px)
    float bend;         // how far it pulls in from outside at the very edge (px)
    float aberration;   // 0..1: how much the colors split along the edge
    float specular;     // 0..1: the bright rim
    float edgeBrightness;
    float edgeSaturation;
    float brightness;
    float saturation;
    float rimOnly;      // 1: the background is see-through and already drawn under this: only add the rim's light (2: a clear drop)
    float minAlpha;     // > 0: a flyout over the page, over a see-through window: this solid, on top of baseColor
    vec4 baseColor;     // what the picture is laid on for such a flyout
    float bulge;        // > 0: a lens: the middle is magnified (by 1 / (1 - bulge)), smoothly, so everything inside warps and nothing repeats
    float sharpEdge;    // > 0: `src` is a blurred picture (a flyout over the page); along the edge `srcSharp`, the same picture
                        // sharp, takes over, so the page behind is seen bent there while the middle stays frosted
};
layout(binding = 1) uniform sampler2D src;
layout(binding = 2) uniform sampler2D srcSharp;

vec3 grade(vec3 c, float sat, float bri) {
    float l = dot(c, vec3(0.299, 0.587, 0.114));
    c = mix(vec3(l), c, 1.0 + sat);
    return c + bri;
}

void main() {
    vec2 p = qt_TexCoord0 * pieceSize - vec2(pad);      // pixel inside the glass (0..size)
    vec2 q = p - size * 0.5;
    float r = min(radius, min(size.x, size.y) * 0.5);
    vec2 b = size * 0.5 - vec2(r);
    vec2 dq = abs(q) - b;
    float sdf = length(max(dq, 0.0)) + min(max(dq.x, dq.y), 0.0) - r;   // < 0 inside
    float cover = clamp(0.5 - sdf, 0.0, 1.0);
    if (cover <= 0.0) { fragColor = vec4(0.0); return; }

    // outward direction at the nearest edge
    vec2 s = vec2(q.x < 0.0 ? -1.0 : 1.0, q.y < 0.0 ? -1.0 : 1.0);
    vec2 n;
    if (dq.x > 0.0 && dq.y > 0.0) n = normalize(dq) * s;
    else if (dq.x > dq.y) n = vec2(s.x, 0.0);
    else n = vec2(0.0, s.y);

    float d = -sdf;                                      // distance in from the edge
    float t = clamp(1.0 - d / max(band, 1.0), 0.0, 1.0);
    // where the picture is read for this pixel: for a lens, pulled toward the middle the deeper in it is (a bulge)
    vec2 pp = p;
    if (bulge > 0.0) {
        // a lens: what is in the middle (the icons and names) is magnified evenly, and toward the rim the magnification fades out, so it
        // warps like liquid only there, as things pass under the rim. Near the top and bottom it has faded out, so the dock's edge stays flat.
        float rx = abs(q.x) / (0.5 * size.x);
        float k = 1.0 - smoothstep(0.72, 1.0, rx);       // (even all across the middle; it only bends in the last stretch at each end)
        // ... and there what is behind is stretched out sideways (read from nearer the middle the closer to the end it is)
        float e = smoothstep(0.65, 1.0, rx);
        pp = size * 0.5 + vec2(q.x * (1.0 - bulge * k - 0.38 * e), q.y * (1.0 - bulge * k));
    }
    float bendHere = bend * t * t;
    vec2 nb = n;                                         // the direction it reads from
    if (bulge > 0.0) {
        // a lens over a row of buttons: only straight up and down, by how far in from the lens's top or bottom a pixel is (not from
        // its outline), so what lies behind (the dock's edge) stays a straight line across the middle and only the ends bend with
        // the lens's round outline. Reading from further out than the pixel is, most at `b1` in, fading to nothing at `band`.
        float dv = 0.5 * size.y - abs(q.y);
        float b1 = band * 0.62;
        bendHere = bend * (dv < b1 ? smoothstep(0.0, b1, max(dv, 0.0)) : 1.0 - smoothstep(b1, band, dv));
        // fading out toward both ends, so the dock's edge meets the lens's outline where it enters and curves smoothly into the straight run
        bendHere *= smoothstep(0.0, 0.2 * size.y, 0.5 * size.x - abs(q.x));
        nb = vec2(0.0, q.y < 0.0 ? -1.0 : 1.0);
    }
    // each color is read from a slightly different place: the split
    float k = aberration * 0.6;
    vec2 uvR = (pp + nb * bendHere * (1.0 + k) + vec2(pad)) / pieceSize;
    vec2 uvG = (pp + nb * bendHere + vec2(pad)) / pieceSize;
    vec2 uvB = (pp + nb * bendHere * (1.0 - k) + vec2(pad)) / pieceSize;
    // the background may be see-through (the system blurs what is behind the window): the pieces are
    // premultiplied, so the colors are taken apart from their alpha and put back together at the end
    vec4 sR = texture(src, uvR);
    vec4 sG = texture(src, uvG);
    vec4 sB = texture(src, uvB);
    if (sharpEdge > 0.0) {
        float w = sharpEdge * pow(t, 1.3);
        sR = mix(sR, texture(srcSharp, uvR), w);
        sG = mix(sG, texture(srcSharp, uvG), w);
        sB = mix(sB, texture(srcSharp, uvB), w);
    }
    float a = sG.a;
    vec3 col;
    if (minAlpha > 0.0) {
        // the picture is nearly clear here: lay it on a plain color first (taking it apart by its alpha would
        // only make noise), and make the result as solid as asked
        col = vec3(sR.r, sG.g, sB.b) + (1.0 - a) * baseColor.rgb;
        a = minAlpha;
    } else {
        col = a > 0.001 ? vec3(sR.r, sG.g, sB.b) / a : vec3(0.0);
    }
    col = grade(col, saturation + edgeSaturation * t, brightness + edgeBrightness * t);
    if (bulge > 0.0) {
        // a lens: a little green and blue along the rim where it catches the light (the same places the bright rim is: toward the
        // light, and weaker on the opposite side); green on one side of that spot, blue on the other. Thin; the middle stays clear.
        vec2 Lc = normalize(vec2(-0.55, -0.83));
        float ring = 1.0 - smoothstep(0.0, 5.0, d);
        ring *= ring;
        float lit = smoothstep(0.3, 1.0, dot(n, Lc)) + 0.5 * smoothstep(0.3, 1.0, dot(n, -Lc));
        vec3 tint = mix(vec3(0.25, 0.85, 0.45), vec3(0.3, 0.45, 1.0), smoothstep(-0.7, 0.7, dot(n, vec2(Lc.y, -Lc.x))));
        col = mix(col, tint, 0.34 * ring * min(lit, 1.0));
    }

    // the rim: a thin bright line right at the edge plus a soft glow inwards, both brightest where the
    // edge faces the light (up and to the left, and a weaker one from the opposite side)
    vec2 L = normalize(vec2(-0.55, -0.83));
    float facing = max(dot(n, L), 0.0) + 0.5 * max(dot(n, -L), 0.0);
    float line = 1.0 - smoothstep(0.4, 1.7, d);
    float glow = pow(t, 4.0);
    float spec = specular * (line * (0.08 + 0.92 * facing) + glow * 0.3 * facing);
    if (rimOnly > 1.5) {
        // a clear drop: the whole edge is a visible line, brightest toward the light
        float lineD = 1.0 - smoothstep(0.5, 2.0, d);
        spec = specular * 2.2 * (lineD * (0.3 + 0.7 * facing) + glow * 0.35 * facing);
    }
    col = clamp(col, 0.0, 1.0);
    vec3 rim = mix(col * 1.3, vec3(1.0), 0.4);
    if (rimOnly > 0.5) {
        // clear glass over a see-through window: what is behind shows through by itself (the system blurs it), so
        // drawing it again would only make the window solid. The light along the edge is added to it.
        float s = min(spec, 1.0);
        // (rimOnly 2: a clear drop. The edge away from the light gets a soft shade, and a hair of shade rings it all
        // round, so it reads as a drop and not as a bright outline.)
        float shade = rimOnly > 1.5 ? 0.40 * pow(t, 2.0) * max(dot(n, -L), 0.0) + 0.14 * line : 0.0;
        fragColor = vec4(min(rim, vec3(1.0)) * s, s + shade * (1.0 - s)) * cover * qt_Opacity;
        return;
    }
    // the light adds to what is there; where nothing is (see-through) it still shows
    float aSolid = a;
    float alpha = clamp(aSolid + (1.0 - aSolid) * min(spec, 1.0), 0.0, 1.0);
    vec3 rgb = min(col * aSolid + spec * rim, vec3(alpha));
    fragColor = vec4(rgb, alpha) * cover * qt_Opacity;
}
