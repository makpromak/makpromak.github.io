---
name: "threejs-r3f-shader-perf"
description: "Use when building Three.js, React Three Fiber (@react-three/fiber), or custom GLSL shader scenes. Enforces zero-React-re-render useFrame mutations, InstancedMesh batching, DPR clamping, explicit VRAM disposal, and anti-aliased shaders."
version: "1.0.0"
category: "09-media-video-graphics"
tags: ["threejs", "react-three-fiber", "webgl", "glsl-shaders", "60fps", "gpu-performance"]
globs: ["**/*.tsx", "**/*.ts", "**/*.glsl", "**/*.vert", "**/*.frag"]
---

# Smooth 60fps Three.js, React Three Fiber & GLSL Shaders

## When to Activate
Activate this skill when creating interactive 3D scenes, hero WebGL backgrounds, particle fields, 3D device showcases, or custom GLSL fragment/vertex shaders using `three`, `@react-three/fiber`, or `@react-three/drei`.

## Why Default LLM Output Fails
1. **Calling React `setState` inside `useFrame`:** LLMs store rotation, mouse coordinates, or elapsed time in `useState` and update it at 60–120Hz, forcing React component reconciliation every 8–16ms and tanking frame pacing.
2. **Draw-call explosion from `.map(<mesh>)`:** Rendering 1,500 individual `<mesh>` components issues 1,500 CPU-to-GPU WebGL draw calls per frame instead of a single batched `<instancedMesh>`.
3. **Unclamped mobile Retina DPR melts fragment shaders:** Leaving `dpr={window.devicePixelRatio}` renders at `3x`–`4x` on phones (9x–16x pixel fill cost), overheating mobile GPUs within seconds.
4. **GC thrashing & VRAM leaks:** Allocating `new THREE.Vector3()` inside `useFrame` triggers garbage-collection pauses, while unmounting custom textures, render targets, or imperative geometries without `.dispose()` triggers `THREE.WebGLRenderer: Context Lost`.

## Production Patterns

### 1. Zero-Allocation `useFrame` Ref Mutation & `InstancedMesh` Batching
Pre-allocate reusable math objects at module scope, clamp `<Canvas dpr={[1, 2]}>`, batch repeated geometry into `<instancedMesh>`, and mutate matrices/uniforms strictly via refs using frame-rate-independent `delta`.

```tsx
import React, { useEffect, useMemo, useRef } from 'react';
import * as THREE from 'three';
import { Canvas, useFrame } from '@react-three/fiber';

const DUMMY = new THREE.Object3D();
const COUNT = 2000;

function ParticleField() {
  const meshRef = useRef<THREE.InstancedMesh>(null);
  const seeds = useMemo(
    () =>
      Float32Array.from({ length: COUNT * 3 }, (_, i) =>
        ((Math.sin(i * 12.9898) * 43758.5453) % 1) * 14 - 7,
      ),
    [],
  );

  // Explicit VRAM cleanup for imperative GPU allocations on unmount
  useEffect(() => {
    const mesh = meshRef.current;
    return () => {
      mesh?.geometry.dispose();
      if (Array.isArray(mesh?.material)) mesh.material.forEach((m) => m.dispose());
      else mesh?.material.dispose();
    };
  }, []);

  useFrame((state, delta) => {
    const mesh = meshRef.current;
    if (!mesh) return;
    const t = state.clock.elapsedTime;

    for (let i = 0; i < COUNT; i++) {
      const base = i * 3;
      const x = seeds[base]!;
      const y = seeds[base + 1]! + Math.sin(t * 0.8 + i * 0.13) * 0.35;
      const z = seeds[base + 2]!;
      DUMMY.position.set(x, y, z);
      DUMMY.rotation.y += delta * 0.4;
      DUMMY.scale.setScalar(0.06 + Math.sin(t + i) * 0.015);
      DUMMY.updateMatrix();
      mesh.setMatrixAt(i, DUMMY.matrix);
    }
    mesh.instanceMatrix.needsUpdate = true;
  });

  return (
    <instancedMesh ref={meshRef} args={[undefined, undefined, COUNT]} frustumCulled={false}>
      <icosahedronGeometry args={[1, 1]} />
      <meshStandardMaterial color="#7DD3FC" roughness={0.25} metalness={0.6} />
    </instancedMesh>
  );
}

export function HeroStage3D() {
  return (
    <Canvas
      dpr={[1, 2]}
      gl={{ antialias: true, powerPreference: 'high-performance', alpha: false }}
      camera={{ position: [0, 0, 9], fov: 45 }}
    >
      <color attach="background" args={['#090B10']} />
      <ambientLight intensity={0.6} />
      <directionalLight position={[5, 8, 5]} intensity={1.4} />
      <ParticleField />
    </Canvas>
  );
}
```

### 2. Resolution-Independent, Derivative-Anti-Aliased Custom GLSL Shader
Pass physical buffer resolution (`size.width * viewport.dpr`) into `uResolution`, correct aspect ratio around `(0, 0)`, and use `fwidth()` + `smoothstep()` so procedural SDF edges stay razor-sharp across 1080p, 4K, and mobile viewports.

```tsx
import React, { useMemo, useRef } from 'react';
import * as THREE from 'three';
import { useFrame, useThree } from '@react-three/fiber';

const VERT = /* glsl */ `
  varying vec2 vUv;
  void main() {
    vUv = uv;
    gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
  }
`;

const FRAG = /* glsl */ `
  precision highp float;
  uniform float uTime;
  uniform vec2 uResolution;
  varying vec2 vUv;

  void main() {
    vec2 p = (vUv - 0.5) * 2.0;
    p.x *= uResolution.x / max(uResolution.y, 1.0);

    float dist = length(p) - (0.52 + 0.04 * sin(uTime * 1.6 + p.x * 4.0));
    float aa = fwidth(dist);
    float ring = 1.0 - smoothstep(0.0, aa * 1.5, abs(dist) - 0.012);

    vec3 bg = vec3(0.043, 0.051, 0.075);
    vec3 glow = vec3(0.431, 0.906, 0.718);
    gl_FragColor = vec4(mix(bg, glow, ring), 1.0);
  }
`;

export function CrispRingShaderQuad() {
  const matRef = useRef<THREE.ShaderMaterial>(null);
  const { size, viewport } = useThree();

  const uniforms = useMemo(
    () => ({ uTime: { value: 0 }, uResolution: { value: new THREE.Vector2(1, 1) } }),
    [],
  );

  useFrame((state) => {
    if (!matRef.current) return;
    matRef.current.uniforms.uTime!.value = state.clock.elapsedTime;
    matRef.current.uniforms.uResolution!.value.set(size.width * viewport.dpr, size.height * viewport.dpr);
  });

  return (
    <mesh>
      <planeGeometry args={[viewport.width, viewport.height]} />
      <shaderMaterial ref={matRef} vertexShader={VERT} fragmentShader={FRAG} uniforms={uniforms} />
    </mesh>
  );
}
```

## Hard Rules (NEVER)
- **NEVER** call React `setState` inside `useFrame`, `onPointerMove`, or `requestAnimationFrame` loops; mutate Three.js objects, materials, and uniform `.value` properties directly via `useRef`.
- **NEVER** instantiate `new THREE.Vector3()`, `new THREE.Matrix4()`, `new THREE.Quaternion()`, or `new THREE.Color()` inside `useFrame`; hoist scratch instances outside the render loop.
- **NEVER** leave `<Canvas>` without an upper DPR cap (`dpr={[1, 2]}` or `dpr={[1, 1.5]}` for heavy raymarching shaders).
- **NEVER** render `> 100` identical meshes via `.map(() => <mesh />)` when `<instancedMesh>` or merged buffer geometry applies.
- **NEVER** recreate `uniforms` objects inline (`uniforms={{ uTime: { value: t } }}`) on React re-renders; memoize `uniforms` once with `useMemo` so Three.js retains stable uniform pointers.

## Verification Gate
1. Check `gl.info.render.calls` and `gl.info.memory` after 30 seconds of interaction and route transitions: draw calls must remain bounded (`< 100` for typical web scenes) and `geometries` / `textures` counts must return to baseline after unmount.
2. Confirm zero React component re-renders occur during steady-state 60fps animation in React DevTools Profiler.
3. Test on both `16:9` desktop and `9:16` narrow mobile viewports at `dpr=2` to verify aspect-corrected shader geometry and sustained 60fps frame times (`< 16.6ms`).

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
