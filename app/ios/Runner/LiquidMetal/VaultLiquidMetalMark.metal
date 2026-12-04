// Metal translation of app/shaders/liquid_metal.frag (Apache-2.0).
// Original material: Paper Shaders liquid-metal, image mode.
// https://github.com/paper-design/shaders
// Keep the material math and finite-difference antialiasing aligned with Flutter.
#include <metal_stdlib>
using namespace metal;

struct VaultLiquidMetalUniforms {
  float2 size, imageBox, texel, pixel;
  float4 colorBack, colorTint;
  float minResolution, time, softness, repetition, shiftRed, shiftBlue;
  float distortion, contour, angle, tone, pixelRatio;
};

struct VaultLiquidMetalVertex { float4 position [[position]]; };

vertex VaultLiquidMetalVertex vaultLiquidMetalVertex(uint index [[vertex_id]]) {
  constexpr float2 positions[3] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
  return {float4(positions[index], 0, 1)};
}

float2 glslMod(float2 x, float y) { return x - y * floor(x / y); }
float3 glslMod(float3 x, float y) { return x - y * floor(x / y); }

#define PI 3.14159265358979323846

float2 rotate(float2 uv, float th) {
  return float2(cos(th) * uv.x - sin(th) * uv.y, sin(th) * uv.x + cos(th) * uv.y);
}

float3 permute(float3 x) { return glslMod(((x * 34.0) + 1.0) * x, 289.0); }

float snoise(float2 v) {
  const float4 C = float4(0.211324865405187, 0.366025403784439,
    -0.577350269189626, 0.024390243902439);
  float2 i = floor(v + dot(v, C.yy));
  float2 x0 = v - i + dot(i, C.xx);
  float2 i1;
  i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
  float4 x12 = x0.xyxy + C.xxzz;
  x12.xy -= i1;
  i = glslMod(i, 289.0);
  float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0))
    + i.x + float3(0.0, i1.x, 1.0));
  float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy),
      dot(x12.zw, x12.zw)), 0.0);
  m = m * m;
  m = m * m;
  float3 x = 2.0 * fract(p * C.www) - 1.0;
  float3 h = abs(x) - 0.5;
  float3 ox = floor(x + 0.5);
  float3 a0 = x - ox;
  m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
  float3 g;
  g.x = a0.x * x0.x + h.x * x0.y;
  g.yz = a0.yz * x12.xz + h.yz * x12.yw;
  return 130.0 * dot(m, g);
}

float getColorChanges(float c1, float c2, float stripe_p, float3 w, float blur, float bump, float tint, constant VaultLiquidMetalUniforms& u) {
  float ch = mix(c2, c1, smoothstep(.0, 2. * blur, stripe_p));

  float border = w[0];
  ch = mix(ch, c2, smoothstep(border, border + 2. * blur, stripe_p));

  bump = smoothstep(.2, .8, bump);
  border = w[0] + .4 * (1. - bump) * w[1];
  ch = mix(ch, c1, smoothstep(border, border + 2. * blur, stripe_p));

  border = w[0] + .5 * (1. - bump) * w[1];
  ch = mix(ch, c2, smoothstep(border, border + 2. * blur, stripe_p));

  border = w[0] + w[1];
  ch = mix(ch, c1, smoothstep(border, border + 2. * blur, stripe_p));

  float gradient_t = (stripe_p - w[0] - w[1]) / w[2];
  float gradient = mix(c1, c2, smoothstep(0., 1., gradient_t));
  ch = mix(ch, gradient, smoothstep(border, border + .5 * blur, stripe_p));

  // Tint color is applied with color burn blending
  ch = mix(ch, 1. - min(1., (1. - ch) / max(tint, 0.0001)), u.colorTint.a);
  return ch;
}

float4 sampleImage(texture2d<float> image, float2 uv) {
  constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::none);
  return image.sample(linearSampler, clamp(uv, float2(0.), float2(1.)));
}

// Stripe phases for r, g, b before the time offset. Split out of main so it
// can be evaluated one pixel over in x and y: Flutter's web and Skia backends
// have no fwidth(), so the anti-aliasing width is a finite difference instead.
float3 phases(float2 uv, float edge, float t, constant VaultLiquidMetalUniforms& u,
            thread float& edgeOut, thread float& bumpOut, thread float& bump0Out, thread float& diagOut, thread float& diag2Out) {
  float cycleWidth = u.repetition;
  uv.y = max(uv.y, 0.);

  float2 rotatedUV = uv - float2(.5);
  float angle = (-u.angle + 70.) * PI / 180.;
  float cosA = cos(angle);
  float sinA = sin(angle);
  rotatedUV = float2(
    rotatedUV.x * cosA - rotatedUV.y * sinA,
    rotatedUV.x * sinA + rotatedUV.y * cosA
  ) + float2(.5);

  float diagBLtoTR = rotatedUV.x - rotatedUV.y;
  float diagTLtoBR = rotatedUV.x + rotatedUV.y;

  float2 grad_uv = uv - .5;
  float dist = length(grad_uv + float2(0., .2 * diagBLtoTR));
  grad_uv = rotate(grad_uv, (.25 - .2 * diagBLtoTR) * PI);
  float direction = grad_uv.x;

  float bump = pow(1.8 * dist, 1.2);
  bump = 1. - bump;
  bump *= pow(uv.y, .3);
  bump0Out = bump;

  float noise = snoise(uv - t);

  edge += (1. - edge) * u.distortion * noise;

  direction += diagBLtoTR;
  direction -= 2. * noise * diagBLtoTR * (smoothstep(0., 1., edge) * (1.0 - smoothstep(0., 1., edge)));
  // u_contour range 2
  direction *= mix(1., 1. - edge, smoothstep(.5, 1., u.contour));
  direction -= 1.7 * edge * smoothstep(.5, 1., u.contour);
  direction += .2 * pow(u.contour, 4.) * (1.0 - smoothstep(0., 1., edge));

  bump *= clamp(pow(uv.y, .1), .3, 1.);
  direction *= (.1 + (1.1 - edge) * bump);

  direction *= (.4 + .6 * (1.0 - smoothstep(.5, 1., edge)));
  direction += .18 * (smoothstep(.1, .2, uv.y) * (1.0 - smoothstep(.2, .4, uv.y)));
  direction += .03 * (smoothstep(.1, .2, 1. - uv.y) * (1.0 - smoothstep(.2, .4, 1. - uv.y)));

  direction *= (.5 + .5 * pow(uv.y, 2.));
  direction *= cycleWidth;

  float colorDispersion = clamp(1. - bump, 0., 1.);
  float dispersionRed = colorDispersion;
  dispersionRed += .03 * bump * noise;
  dispersionRed += 5. * (smoothstep(-.1, .2, uv.y) * (1.0 - smoothstep(.1, .5, uv.y))) * (smoothstep(.4, .6, bump) * (1.0 - smoothstep(.4, 1., bump)));
  dispersionRed -= diagBLtoTR;

  float dispersionBlue = colorDispersion;
  dispersionBlue *= 1.3;
  dispersionBlue += (smoothstep(0., .4, uv.y) * (1.0 - smoothstep(.1, .8, uv.y))) * (smoothstep(.4, .6, bump) * (1.0 - smoothstep(.4, .8, bump)));
  dispersionBlue -= .2 * edge;

  dispersionRed *= (u.shiftRed / 20.);
  dispersionBlue *= (u.shiftBlue / 20.);

  edgeOut = edge;
  bumpOut = bump;
  diagOut = diagBLtoTR;
  diag2Out = diagTLtoBR;
  return float3(direction + dispersionRed, direction, direction - dispersionBlue);
}

float4 liquidMetal(float2 fragCoord, texture2d<float> image, constant VaultLiquidMetalUniforms& u) {
  float2 uv = (fragCoord - .5 * u.size) / u.imageBox + .5;
  float4 img = sampleImage(image, uv);

  float opacity = img.g * step(0., uv.x) * step(0., uv.y) * step(uv.x, 1.) * step(uv.y, 1.);
  float3 bgColor = u.colorBack.rgb * u.colorBack.a;
  float banding = 1. / 256. * (fract(sin(dot(.014 * fragCoord, float2(12.9898, 78.233))) * 43758.5453123) - .5);
  if (opacity == 0.) {
    return float4(bgColor + banding, u.colorBack.a);
  }

  float t = .3 * (u.time + 2.8);

  // Edge: 3x3 blur of R, plus its gradient (Sobel) for the anti-aliasing pass.
  float2 r = 6. * u.texel;
  float tl = sampleImage(image, uv + float2(-r.x, -r.y)).r;
  float tc = sampleImage(image, uv + float2(0., -r.y)).r;
  float tr = sampleImage(image, uv + float2(r.x, -r.y)).r;
  float ml = sampleImage(image, uv + float2(-r.x, 0.)).r;
  float mr = sampleImage(image, uv + float2(r.x, 0.)).r;
  float bl = sampleImage(image, uv + float2(-r.x, r.y)).r;
  float bc = sampleImage(image, uv + float2(0., r.y)).r;
  float br = sampleImage(image, uv + float2(r.x, r.y)).r;
  float blurred = (4. * img.r + 2. * (tc + ml + mr + bc) + tl + tr + bl + br) / 16.;
  float2 blurredGrad = float2((tr + 2. * mr + br) - (tl + 2. * ml + bl),
                          (bl + 2. * bc + br) - (tl + 2. * tc + tr)) / (8. * r);
  float contourK = smoothstep(0.0, 0.4, u.contour);
  float edge0 = pow(blurred, 1.6) * contourK;
  float2 edgeGrad = 1.6 * pow(blurred, .6) * contourK * blurredGrad;

  float edge, bump, bump0, diagBLtoTR, diagTLtoBR;
  float e, b, b0, d, d2;
  float3 phase = phases(uv, edge0, t, u, edge, bump, bump0, diagBLtoTR, diagTLtoBR);
  float3 fw = abs(phases(uv + float2(u.pixel.x, 0.), edge0 + edgeGrad.x * u.pixel.x, t, u, e, b, b0, d, d2) - phase)
          + abs(phases(uv + float2(0., u.pixel.y), edge0 + edgeGrad.y * u.pixel.y, t, u, e, b, b0, d, d2) - phase);

  float cycleWidth = u.repetition;
  float thin_strip_1_ratio = .12 / cycleWidth * (1. - .4 * bump0);
  float thin_strip_2_ratio = .07 / cycleWidth * (1. + .4 * bump0);
  float wide_strip_ratio = (1. - thin_strip_1_ratio - thin_strip_2_ratio);
  float3 w = float3(cycleWidth * thin_strip_1_ratio, cycleWidth * thin_strip_2_ratio, wide_strip_ratio);
  w[1] -= .02 * smoothstep(.0, 1., edge + bump);

  float softness = 0.05 * u.softness;
  float blur = softness + .5 * smoothstep(1., 10., u.repetition) * smoothstep(.0, 1., edge);
  float smallCanvasT = 1.0 - smoothstep(100., 500., u.minResolution);
  blur += smallCanvasT * smoothstep(.0, 1., edge);
  float rExtraBlur = softness * (0.05 + .1 * (u.shiftRed / 20.) * bump);
  float gExtraBlur = softness * 0.05 / max(0.001, abs(1. - diagBLtoTR));

  float3 color1 = float3(.98, 0.98, 1.);
  float3 color2 = float3(.1, .1, .1 + .1 * smoothstep(.7, 1.3, diagTLtoBR));

  float3 stripe = fract(phase - t);
  float red = getColorChanges(color1.r, color2.r, stripe.r, w, blur + fw.r + rExtraBlur, bump, u.colorTint.r, u);
  float green = getColorChanges(color1.g, color2.g, stripe.g, w, blur + fw.g + gExtraBlur, bump, u.colorTint.g, u);
  float blue = getColorChanges(color1.b, color2.b, stripe.b, w, blur + fw.b, bump, u.colorTint.b, u);

  float3 color = float3(red, green, blue) * opacity;
  color = color + bgColor * (1. - opacity);
  opacity = opacity + u.colorBack.a * (1. - opacity);

  return float4(color + banding, opacity);
}

fragment float4 vaultLiquidMetalFragment(VaultLiquidMetalVertex in [[stage_in]],
    constant VaultLiquidMetalUniforms& u [[buffer(0)]], texture2d<float> image [[texture(0)]]) {
  float4 color = liquidMetal(in.position.xy / u.pixelRatio, image, u);
  // Flutter's theme ColorFilter operates on straight RGB, then premultiplies.
  // Keep the outside fully transparent, including the source shader's dither.
  if (color.a <= 0) return float4(0);
  color.rgb = 0.88 * color.rgb + 0.12 * u.tone * color.a;
  return color;
}
