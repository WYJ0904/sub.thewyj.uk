#version 460 core

#include <flutter/runtime_effect.glsl>

// TheWYJ Meridian 3D Flag Globe Shader
// Analytic ray-sphere projection with studio lighting,
// Fresnel rim light, neutral-state meridians,
// and seamless 360-degree dual-texture transition across the back hemisphere.

uniform vec2 uSize;
uniform float uYaw;       // Y-axis rotation in radians
uniform float uTilt;      // X-axis pitch tilt in radians
uniform float uMix;       // 0.0 -> 1.0 transition from uFromTex to uToTex
uniform float uIsDark;    // 0.0 light theme, 1.0 dark theme
uniform float uStateMode; // 0 connected, 1 idle, 2 connecting, 3 failed, 4 neutral/offline
uniform float uPhase;     // 0.0..1.0 sweep arc phase (connecting)
uniform float uGraticule; // 0.0..1.0 meridian/latitude grid intensity
uniform float uDesat;     // 0.0..1.0 desaturation factor

uniform sampler2D uFromTex;
uniform sampler2D uToTex;

out vec4 fragColor;

const float PI = 3.14159265359;

vec3 rotateX(vec3 v, float a) {
  float c = cos(a);
  float s = sin(a);
  return vec3(v.x, v.y * c - v.z * s, v.y * s + v.z * c);
}

vec3 rotateY(vec3 v, float a) {
  float c = cos(a);
  float s = sin(a);
  return vec3(v.x * c + v.z * s, v.y, -v.x * s + v.z * c);
}

vec2 sphereToFlagUV(vec3 rn) {
  // Front-facing equirectangular unwrap where (0,0,1) hits texture center (0.5, 0.5).
  float lon = abs(rn.x) + abs(rn.z) < 0.00001 ? 0.0 : atan(rn.x, rn.z);           // -PI .. +PI
  float lat = asin(clamp(rn.y, -1.0, 1.0)); // -PI/2 .. +PI/2
  // Slight comfortable horizontal span so flags look authentic across the curved front
  // and cleanly fill the backside meridian during full 360° spin.
  float u = lon / (2.0 * PI) + 0.5;
  float v = lat / PI + 0.5;
  return vec2(fract(u), clamp(v, 0.001, 0.999));
}

float graticuleMask(vec3 rn, float aa) {
  float lon = abs(rn.x) + abs(rn.z) < 0.00001 ? 0.0 : atan(rn.x, rn.z);
  float lat = asin(clamp(rn.y, -1.0, 1.0));
  // 12 meridians (every 30 deg) & 6 parallels (every 30 deg)
  float gLon = abs(sin(lon * 6.0)) * max(cos(lat), 0.12);
  float gLat = abs(sin(lat * 6.0));
  float lineLon = 1.0 - smoothstep(0.012, 0.012 + aa * 2.2, gLon);
  float lineLat = 1.0 - smoothstep(0.012, 0.012 + aa * 2.2, gLat);
  // Subtle equator highlight
  float equator = 1.0 - smoothstep(0.016, 0.016 + aa * 2.4, abs(lat));
  return max(max(lineLon, lineLat) * 0.72, equator);
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  float minDim = max(min(uSize.x, uSize.y), 1.0);
  vec2 p = (frag - 0.5 * uSize) / (0.5 * minDim);
  float dist = length(p);

  float aa = 2.6 / minDim;
  float sphereR = 0.89;

  // Crisp subtle orbital ring outside the sphere limb (zero neon glow!)
  vec4 outColor = vec4(0.0);

  if (uStateMode > 1.5 && uStateMode < 2.5) {
    // Connecting: clean 1.5px amber arc sweeping around sphere perimeter
    float ringR = sphereR + 0.048;
    float ringMask = 1.0 - smoothstep(0.009, 0.009 + aa * 1.4, abs(dist - ringR));
    float angle = atan(p.y, p.x); // -PI..PI
    float normAngle = fract((angle + PI) / (2.0 * PI) - uPhase);
    float arcMask = smoothstep(0.0, 0.06, normAngle) * (1.0 - smoothstep(0.28, 0.36, normAngle));
    float trackMask = ringMask * (uIsDark > 0.5 ? 0.12 : 0.10);
    float sweepAlpha = ringMask * arcMask * 0.92;
    vec3 trackCol = uIsDark > 0.5 ? vec3(0.45, 0.50, 0.58) : vec3(0.42, 0.46, 0.54);
    vec3 sweepCol = uIsDark > 0.5 ? vec3(0.90, 0.66, 0.24) : vec3(0.70, 0.42, 0.0);
    vec3 rCol = mix(trackCol, sweepCol, clamp(arcMask * 1.2, 0.0, 1.0));
    float rAlpha = clamp(trackMask + sweepAlpha, 0.0, 1.0);
    outColor = vec4(rCol * rAlpha, rAlpha);
  } else if (uStateMode > 2.5 && uStateMode < 3.5) {
    // Failed: restrained hairline muted-crimson ring
    float ringR = sphereR + 0.042;
    float ringMask = 1.0 - smoothstep(0.007, 0.007 + aa * 1.4, abs(dist - ringR));
    vec3 failCol = uIsDark > 0.5 ? vec3(0.93, 0.38, 0.33) : vec3(0.76, 0.21, 0.17);
    float fAlpha = ringMask * 0.58;
    outColor = vec4(failCol * fAlpha, fAlpha);
  }

  // Analytic sphere mask with smooth limb AA (single return path for Windows shader stability)
  float sphereMask = 1.0 - smoothstep(sphereR - aa, sphereR + aa, dist);
  vec4 finalColor = outColor;

  if (sphereMask > 0.001) {
    vec2 sp = clamp(p / sphereR, vec2(-1.0), vec2(1.0));
    float rr = dot(sp, sp);
    float nz = sqrt(max(0.0, 1.0 - rr));
    vec3 viewN = normalize(vec3(sp.x, sp.y, nz));

    // Rotate normal into globe texture space (tilt then yaw)
    vec3 rn = rotateX(viewN, uTilt);
    rn = rotateY(rn, -uYaw);

    vec2 uv = sphereToFlagUV(rn);

    // Seamless 360-degree dual-texture transition:
    // Exact swap curve is computed deterministically by GlobeMotionMath.sampleSpin
    // so the texture swap occurs strictly while both flags are occluded on the
    // back hemisphere (yaw ~162°..198°), or smoothly cross-fades under reduced motion.
    float swapT = clamp(uMix, 0.0, 1.0);
    vec3 colFrom = texture(uFromTex, uv).rgb;
    vec3 colTo = texture(uToTex, uv).rgb;
    vec3 albedo = mix(colFrom, colTo, swapT);

    // Light the actual cloth without a gray overlay or a decorative grid.
    float grid = graticuleMask(rn, aa);
    albedo = mix(albedo, vec3(0.82, 0.86, 0.92), grid * uGraticule);
    float luma = dot(albedo, vec3(0.299, 0.587, 0.114));
    albedo = mix(albedo, vec3(luma), uDesat);
    vec3 key = normalize(vec3(-0.48,-0.64,0.76));
    float diffuse = 0.78 + 0.27 * dot(viewN,key);
    float edge = pow(1.0-viewN.z, 2.2);
    vec3 halfDir = normalize(key + vec3(0.0,0.0,1.0));
    float spec = pow(max(dot(viewN,halfDir),0.0),24.0);
    vec3 lit = albedo * (diffuse - .13*edge);
    lit += vec3(.97,.98,1.0)*(.13*spec + .09*edge);
    lit = clamp(lit, 0.0, 1.0);

    // Premultiplied alpha composite over outer orbital ring
    vec4 spherePremul = vec4(lit * sphereMask, sphereMask);
    finalColor = spherePremul + outColor * (1.0 - sphereMask);
  }

  fragColor = finalColor;
}
