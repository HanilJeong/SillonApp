/// Les dessins du visualiseur, en langage Metal, exécutés par la carte graphique.
/// Les coordonnées vont de 0 à 1, l'origine en haut à gauche, comme dans le reste de l'app.
let visualizerShaders = """
#include <metal_stdlib>
using namespace metal;

struct Fragment {
    float4 position [[position]];
    float2 uv;
};

// Teinte, saturation et luminosité vers rouge, vert et bleu.
float3 hsb(float h, float s, float v) {
    float3 rgb = clamp(abs(fmod(fract(h) * 6 + float3(0, 4, 2), 6) - 3) - 1, 0.0, 1.0);
    return clamp(v, 0.0, 1.0) * mix(float3(1), rgb, clamp(s, 0.0, 1.0));
}

// Combien un trait d'une demi-épaisseur donnée couvre le pixel, avec un bord adouci.
float cover(float distance, float halfWidth, float pixel) {
    return clamp((halfWidth - distance) / pixel + 0.5, 0.0, 1.0);
}

// La distance d'un point au segment ab.
float segment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
    return length(pa - ba * h);
}

// Un triangle qui couvre toute la vue.
vertex Fragment fullscreen(uint id [[vertex_id]]) {
    float2 corner = float2(float((id << 1) & 2), float(id & 2));
    Fragment f;
    f.position = float4(corner * 2 - 1, 0, 1);
    f.uv = float2(corner.x, 1 - corner.y);
    return f;
}

// Plasma : des vagues de couleur que les graves, les médiums et les aigus déforment.
struct Plasma {
    float phase;
    float bass;
};

fragment float4 plasma(Fragment f [[stage_in]], constant Plasma &u [[buffer(0)]], constant float *bands [[buffer(1)]]) {
    float2 q = f.uv;
    float low = (bands[2] + bands[5]) / 2, mid = (bands[20] + bands[26]) / 2, high = (bands[38] + bands[44]) / 2;
    float wave = sin(q.x * (6 + 6 * low) + u.phase)
        + sin(q.y * (5 + 8 * mid) - u.phase * 1.3)
        + sin((q.x + q.y) * (4 + 10 * high) + u.phase * 0.7)
        + sin(length(q - 0.5) * 14 - u.phase * 2);
    return float4(hsb(wave / 8 + 0.5 + u.phase * 0.02, 0.75, 0.35 + 0.45 * (wave + 4) / 8 + 0.2 * u.bass), 1);
}

// Le spectre de l'égaliseur : une barre par bande de fréquences, avec son reflet et sa crête qui retombe lentement.
// Les tailles sont en points.
constant int bandCount = 48;

struct Bars {
    float2 size;
};

fragment float4 spectrum(Fragment f [[stage_in]], constant Bars &u [[buffer(0)]], constant float *bands [[buffer(1)]],
                         constant float *peaks [[buffer(2)]]) {
    float2 p = f.uv * u.size;
    float gap = u.size.x > 300 ? 3 : 1;
    float width = (u.size.x - gap * (bandCount + 1)) / bandCount;
    float floorY = u.size.y * 0.78;
    float slot = (p.x - gap) / (width + gap);
    int i = int(floor(slot));
    if (i < 0 || i >= bandCount || fract(slot) * (width + gap) > width) return float4(0, 0, 0, 1);
    float hue = 0.5 + 0.45 * float(i) / bandCount;
    float height = max(2.0, bands[i] * floorY * 0.95);
    float top = floorY - height;
    float3 c = float3(0);
    if (p.y >= top && p.y <= floorY) {
        c = mix(hsb(hue, 0.7, 1), hsb(hue, 0.9, 0.45), (p.y - top) / max(height, 1.0));
    } else if (p.y >= floorY + 2 && p.y <= floorY + 2 + height * 0.3) {
        c = hsb(hue, 0.8, 0.6) * 0.18;
    }
    float peak = floorY - peaks[i] * floorY * 0.95 - 4;
    if (p.y >= peak && p.y <= peak + 2) c = mix(c, float3(1), 0.85);
    return float4(c, 1);
}

// Les visuels à rétroaction, à la manière de MilkDrop : chaque image reprend la précédente, déplacée et un peu éteinte,
// puis l'onde du son est tracée par-dessus. Ce qui a été tracé s'étire en traînées qui tournent, plongent ou montent.

// Étape 1 : l'image précédente, zoomée, tournée, ondulée, glissée, assombrie.
struct Warp {
    float4 tint;        // la couleur qui reste d'une image à l'autre (moins de 1 : ça s'éteint)
    float2 center;      // le centre du zoom et de la rotation, de 0 à 1
    float2 shift;       // le glissement de l'image, de 0 à 1
    float2 stretch;     // l'étirement en largeur et en hauteur
    float aspect;       // largeur / hauteur
    float zoom;         // plus de 1 : l'image avance vers nous
    float zoomPower;    // le zoom appliqué autant de fois (les images sont plus longues à 30 par seconde qu'à 60)
    float zoomRadial;   // le zoom plus fort vers les bords
    float rotation;     // en radians
    float swirl;        // une rotation en plus, forte au centre, nulle aux coins
    float warp;         // l'ondulation
    float warpScale;    // la taille des ondulations (plus grand : plus serrées)
    float time;
    int wraps;          // ce qui sort d'un bord revient par l'autre ; sinon, du noir entre
};

fragment float4 warp(Fragment f [[stage_in]], constant Warp &w [[buffer(0)]], texture2d<float> previous [[texture(0)]]) {
    constexpr sampler wrapping(address::repeat, filter::linear);
    constexpr sampler fading(address::clamp_to_zero, filter::linear);
    float2 scale = float2(w.aspect, 1);
    float2 p = (f.uv - w.center) * scale;
    float rad = length(p) / length(scale * 0.5);
    float zoom = pow(w.zoom, w.zoomPower * (1 + w.zoomRadial * (2 * rad - 1)));
    float angle = w.rotation + w.swirl * (1 - min(rad, 1.0));
    float c = cos(angle), s = sin(angle);
    p = float2(c * p.x + s * p.y, c * p.y - s * p.x) / zoom / w.stretch;
    p += w.warp * 0.004 * float2(sin(p.y * w.warpScale + w.time * 1.13) + sin(p.x * w.warpScale * 0.71 - w.time * 0.83),
                                 cos(p.x * w.warpScale - w.time * 0.97) + cos(p.y * w.warpScale * 1.37 + w.time * 0.61));
    float2 uv = p / scale + w.center - w.shift;
    float3 color = w.wraps ? previous.sample(wrapping, uv).rgb : previous.sample(fading, uv).rgb;
    return float4(color * w.tint.rgb, 1);
}

// Étape 2 : les ondes et les formes, un segment à la fois. Pour chaque segment : a (x, y), b (x, y),
// couleur (r, g, b, a) et demi-épaisseur, en pixels de l'image.
struct LineFragment {
    float4 position [[position]];
    float2 point;
    float2 a;
    float2 b;
    float halfWidth;
    float4 color;
};

vertex LineFragment lineVertex(uint id [[vertex_id]], uint index [[instance_id]], constant float2 &size [[buffer(0)]],
                               constant float *lines [[buffer(1)]]) {
    constant float *l = lines + index * 9;
    float2 a = float2(l[0], l[1]), b = float2(l[2], l[3]);
    float halfWidth = l[8];
    float margin = halfWidth + 1;
    float2 along = b - a;
    float span = length(along);
    along = span > 1e-4 ? along / span : float2(1, 0);
    float2 across = float2(-along.y, along.x);
    // Un rectangle autour du segment, un peu plus large que lui.
    float2 corner = float2(float(id & 1), float(id >> 1));
    float2 point = mix(a - along * margin, b + along * margin, corner.x) + across * margin * (corner.y * 2 - 1);
    LineFragment f;
    f.position = float4(point / size * float2(2, -2) + float2(-1, 1), 0, 1);
    f.point = point;
    f.a = a;
    f.b = b;
    f.halfWidth = halfWidth;
    f.color = float4(l[4], l[5], l[6], l[7]);
    return f;
}

fragment float4 lineFragment(LineFragment f [[stage_in]]) {
    float alpha = f.color.a * cover(segment(f.point, f.a, f.b), f.halfWidth, 1);
    return float4(f.color.rgb * alpha, alpha);
}

// Étape 3 : l'image à l'écran, avec ses effets.
struct Composite {
    float aspect;
    float gamma;        // plus de 1 : les traînées pâles ressortent, le blanc reste blanc
    float echo;         // la force du reflet (0 : aucun)
    float echoZoom;     // la taille du reflet
    float hue;          // les couleurs tournent sur le cercle des teintes, en tours
    int echoFlip;       // le reflet est retourné : 1 de gauche à droite, 2 de haut en bas, 3 les deux
    int mirror;         // kaléidoscope : le nombre de pans (0 : aucun)
};

// Fait tourner une couleur autour de l'axe des gris : la teinte change, la luminosité reste.
float3 rotateHue(float3 color, float turns) {
    float angle = turns * 2 * M_PI_F;
    float3 k = float3(0.57735);
    float c = cos(angle);
    return color * c + cross(k, color) * sin(angle) + k * dot(k, color) * (1 - c);
}

fragment float4 composite(Fragment f [[stage_in]], constant Composite &c [[buffer(0)]], texture2d<float> image [[texture(0)]]) {
    constexpr sampler smooth(address::clamp_to_edge, filter::linear);
    float2 uv = f.uv;
    if (c.mirror > 0) {
        float2 scale = float2(c.aspect, 1);
        float2 p = (uv - 0.5) * scale;
        float wedge = 2 * M_PI_F / float(c.mirror);
        float angle = abs(fmod(atan2(p.y, p.x) + 2 * M_PI_F, wedge) - wedge / 2);
        uv = length(p) * float2(cos(angle), sin(angle)) / scale + 0.5;
    }
    float3 color = image.sample(smooth, uv).rgb;
    if (c.echo > 0) {
        float2 e = (uv - 0.5) / c.echoZoom;
        if (c.echoFlip & 1) e.x = -e.x;
        if (c.echoFlip & 2) e.y = -e.y;
        float3 echo = image.sample(smooth, e + 0.5).rgb;
        color = 1 - (1 - clamp(color, 0.0, 1.0)) * (1 - c.echo * clamp(echo, 0.0, 1.0));
    }
    color = max(rotateHue(color, c.hue), 0.0);
    color = (1 - exp(-color * c.gamma)) / (1 - exp(-c.gamma));
    return float4(color, 1);
}
"""
