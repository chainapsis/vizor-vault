// Quantum-Safe address seal: a plate whose hexagon is lit from behind.
// Driven by lib/features/account/widgets/quantum_safe_seal.dart. The hexagon
// stays still; only the light around it moves. uSpin turns the hexagon while
// the seal opens; uBoost brightens the light just before it does. In light
// mode the same light is drawn as a lavender glow on a white plate.
#version 460 core
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;    // widget size in logical pixels
uniform float uTime;   // seconds
uniform float uBoost;  // 0..1
uniform float uSpin;   // radians
uniform float uGlow;   // light strength
uniform float uFlow;   // how much the light moves
uniform float uLight;  // 0 dark, 1 light

out vec4 fragColor;

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }

float vnoise(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * (3. - 2. * f);
  return mix(mix(hash(i), hash(i + vec2(1., 0.)), u.x),
             mix(hash(i + vec2(0., 1.)), hash(i + vec2(1., 1.)), u.x), u.y);
}

float fbm(vec2 p) {
  float a = .5;
  float s = 0.;
  for (int i = 0; i < 4; i++) {
    s += a * vnoise(p);
    p = p * 2.03 + vec2(1.7, 9.2);
    a *= .5;
  }
  return s;
}

float sdRoundRect(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return length(max(q, 0.)) + min(max(q.x, q.y), 0.) - r;
}

// Flat top and bottom; r is the distance to an edge.
float sdHexagon(vec2 p, float r) {
  const vec3 k = vec3(-0.866025404, 0.5, 0.577350269);
  p = abs(p);
  p -= 2.0 * min(dot(k.xy, p), 0.0) * k.xy;
  p -= vec2(clamp(p.x, -k.z * r, k.z * r), r);
  return length(p) * sign(p.y);
}

void main() {
  vec2 q = FlutterFragCoord().xy - uSize * .5;
  // Fully covers the plate's own edge and fades out just past it, so the QR
  // plate under an opening seal cannot show through as a light line.
  float mask = clamp(1.5 - sdRoundRect(q, uSize * .5, 24.), 0., 1.);
  if (mask <= 0.) {
    fragColor = vec4(0.);
    return;
  }
  // Geometry is drawn in a 200-unit plate and scaled to the widget.
  vec2 p = q * (200. / uSize.x);
  float t = uTime;
  float cs = cos(uSpin);
  float sn = sin(uSpin);
  vec2 bp = mat2(cs, sn, -sn, cs) * p;
  float ang = atan(p.y, p.x);
  vec2 ring = vec2(cos(ang), sin(ang));
  float sd = sdHexagon(bp, 50.) - 14.;

  float lightAng = -1.5708 + .55 * sin(t * .33);
  float dirw = .55 + .45 * cos(ang - lightAng);
  float flow = fbm(ring * 1.6 + vec2(t * .15, -t * .11) * uFlow + max(sd, 0.) * .015);
  float reach = 18. * (.7 + .75 * flow * min(uFlow + .3, 1.));
  float pulse = .93 + .07 * sin(t * .85);
  float light = uGlow * dirw * (.72 + .56 * flow) * pulse * (1. + 2.4 * uBoost);
  float halo = exp(-max(sd, 0.) / reach) * light;
  halo *= 1. + .07 * uFlow * sin(max(sd, 0.) * .22 - t * 1.4);
  vec3 haloColor = mix(vec3(.40, .38, .53), vec3(1.), clamp(halo * halo * 1.15, 0., 1.));

  vec3 color = vec3(.059, .059, .067) + haloColor * halo * step(0., sd);
  float body = clamp(.5 - sd, 0., 1.);
  float rim = exp(min(sd, 0.) / 13.);
  vec3 bodyColor = mix(vec3(.074, .074, .078), vec3(.25, .25, .30), rim * .5 * min(light, 1.4));
  color = clamp(mix(color, bodyColor, body), 0., 1.);
  if (uLight > .5) {
    // Lavender on white shows far less of the light's motion than white on
    // black, so here the light swings further round the hexagon, the flow
    // varies its strength and reach more, and the breathing and ripple are
    // deeper. The strength is eased instead of saturated: a brighter light
    // deepens the lavender at the hexagon's edge but reaches no further, so
    // the glow keeps hugging the hexagon. The still seal's edge is about the
    // design's #BFBBE0. The extra motion gives way as uBoost rises, so the
    // turn keeps the calmer light it has without it.
    float idle = 1. - uBoost;
    float angL = -1.5708 + mix(.55, .9, idle) * sin(t * .33);
    float dirL = .55 + .45 * cos(ang - angL);
    float pulseL = mix(pulse, .88 + .12 * sin(t * .85), idle);
    float lightL = uGlow * dirL * mix(.72 + .56 * flow, .33 + 1.4 * flow, idle) *
        pulseL * (1. + 2.4 * uBoost);
    float reachL = mix(
        reach * .9, 16.2 * (.5 + 1.1 * flow * min(uFlow + .3, 1.)), idle);
    float ripple =
        1. + mix(.07, .15, idle) * uFlow * sin(max(sd, 0.) * .22 - t * 1.4);
    float glow = (1. - exp(-1.3 * lightL)) * exp(-max(sd, 0.) / reachL) *
        ripple * step(0., sd);
    glow = mix(glow, rim * .25 * min(lightL, 1.4), body);
    // Fade out before the plate's edge.
    glow *= clamp(-sdRoundRect(q, uSize * .5, 24.) / (uSize.x * .06), 0., 1.);
    color = mix(vec3(1.), vec3(.647, .624, .827), clamp(glow, 0., 1.));
  }
  fragColor = vec4(color * mask, mask);
}
