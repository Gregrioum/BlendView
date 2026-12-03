/**
 * Blend View — Zero-Dependency WebGL2 Studio Renderer
 * Neutral monochrome studio backdrop, 4 monochrome MatCaps, Metallic-Roughness PBR,
 * clean edge-index Wireframe pass, Blender Logo Orange (#EA7600) selection highlight,
 * and RAM-tier pixel-ratio & texture budgeting for 4 GB iPads (A15) through M4 & desktop.
 */
(function (root) {
  'use strict';

  const BACKDROP_VS = `#version 300 es
  out vec2 vUv;
  void main() {
    vec2 p[3] = vec2[3](vec2(-1.0,-1.0), vec2(3.0,-1.0), vec2(-1.0,3.0));
    gl_Position = vec4(p[gl_VertexID], 0.9999, 1.0);
    vUv = p[gl_VertexID] * 0.5 + 0.5;
  }`;

  const BACKDROP_FS = `#version 300 es
  precision highp float;
  in vec2 vUv;
  out vec4 fragColor;
  void main() {
    float d = length((vUv - vec2(0.46, 0.54)) * vec2(1.25, 1.0));
    vec3 innerC = vec3(0.168, 0.168, 0.174);
    vec3 midC   = vec3(0.098, 0.098, 0.103);
    vec3 outerC = vec3(0.052, 0.052, 0.056);
    vec3 col = mix(innerC, midC, smoothstep(0.0, 0.58, d));
    col = mix(col, outerC, smoothstep(0.50, 1.15, d));
    fragColor = vec4(col, 1.0);
  }`;

  const GRID_VS = `#version 300 es
  layout(location=0) in vec3 aPos;
  layout(location=1) in vec4 aCol;
  uniform mat4 uViewProj;
  out vec4 vCol;
  void main() {
    gl_Position = uViewProj * vec4(aPos, 1.0);
    vCol = aCol;
  }`;

  const GRID_FS = `#version 300 es
  precision mediump float;
  in vec4 vCol;
  out vec4 fragColor;
  void main() { fragColor = vCol; }`;

  const MESH_VS = `#version 300 es
  layout(location=0) in vec3 aPos;
  layout(location=1) in vec3 aNorm;
  layout(location=2) in vec2 aUv;
  uniform mat4 uViewProj;
  uniform mat4 uModel;
  uniform mat3 uNormalMat;
  out vec3 vWorldPos;
  out vec3 vNormal;
  out vec2 vUv;
  void main() {
    vec4 wp = uModel * vec4(aPos, 1.0);
    vWorldPos = wp.xyz;
    vNormal = normalize(uNormalMat * aNorm);
    vUv = aUv;
    gl_Position = uViewProj * wp;
  }`;

  const MESH_FS = `#version 300 es
  precision highp float;
  in vec3 vWorldPos;
  in vec3 vNormal;
  in vec2 vUv;
  uniform vec3 uCamPos;
  uniform float uEnvIntensity;
  uniform int uShadingMode;   // 0=wire, 1=solid, 2=material
  uniform int uMatCapPreset;  // 0=clay, 1=silver, 2=obsidian, 3=zebra
  uniform vec4 uBaseColor;
  uniform vec4 uPbrParams;    // x=metallic, y=roughness, z=hasTex, w=isSelected
  uniform vec3 uEmissive;
  uniform sampler2D uBaseTex;
  out vec4 fragColor;

  vec3 evalMatCap(int preset, vec3 N, vec3 V, float envI) {
    float ndv = clamp(dot(N, V), 0.0, 1.0);
    vec3 L1 = normalize(vec3(-0.55, -0.48, 0.68));
    vec3 L2 = normalize(vec3( 0.72, -0.58, 0.36));
    float ndl1 = max(0.0, dot(N, L1));
    float ndl2 = max(0.0, dot(N, L2));
    float ndh1 = max(0.0, dot(N, normalize(L1 + V)));
    float fresnel = pow(1.0 - ndv, 3.0);

    if (preset == 0) {
      vec3 base = vec3(0.58, 0.56, 0.55);
      return base * (0.24 + ndl1 * 0.72 + ndl2 * 0.22) * envI + vec3(pow(ndh1, 18.0) * 0.14 + fresnel * 0.12);
    } else if (preset == 1) {
      vec3 base = vec3(0.76, 0.76, 0.78);
      float envBand = pow(clamp(1.0 - abs(N.z * 0.5 + 0.5 - 0.72) * 3.0, 0.0, 1.0), 2.0) * 0.52;
      float spec = pow(ndh1, 64.0) * 0.85;
      return (base * (0.22 + ndl1 * 0.64 + ndl2 * 0.28 + envBand) + vec3(spec + fresnel * 0.45)) * envI;
    } else if (preset == 2) {
      vec3 base = vec3(0.14, 0.14, 0.15);
      float spec = pow(ndh1, 96.0) * 1.05;
      return (base * (0.18 + ndl1 * 0.55 + ndl2 * 0.22) + vec3(spec + fresnel * 0.52)) * envI;
    } else {
      vec3 R = reflect(-V, N);
      float band = smoothstep(-0.15, 0.15, sin((R.z * 14.0 + R.x * 6.0) * 3.14159));
      return mix(vec3(0.10, 0.10, 0.11), vec3(0.92, 0.92, 0.94), band) * (0.55 + 0.45 * ndv);
    }
  }

  void main() {
    vec3 N = normalize(vNormal);
    vec3 V = normalize(uCamPos - vWorldPos);
    if (dot(N, V) < 0.0) N = -N;

    vec3 color;
    if (uShadingMode == 1) {
      color = evalMatCap(uMatCapPreset, N, V, uEnvIntensity);
    } else {
      vec3 albedo = uBaseColor.rgb;
      if (uPbrParams.z > 0.5) albedo *= texture(uBaseTex, vUv).rgb;
      float metallic = clamp(uPbrParams.x, 0.0, 1.0);
      float rough = clamp(uPbrParams.y, 0.06, 1.0);
      vec3 L1 = normalize(vec3(-0.55, -0.48, 0.68));
      vec3 L2 = normalize(vec3( 0.75, -0.50, 0.35));
      vec3 L3 = normalize(vec3( 0.05,  0.65, -0.55));
      float ndv = clamp(dot(N, V), 0.0, 1.0);
      float ndl1 = max(0.0, dot(N, L1));
      float ndl2 = max(0.0, dot(N, L2));
      float ndl3 = max(0.0, dot(N, L3));
      float shininess = mix(128.0, 12.0, rough);
      float spec1 = pow(max(0.0, dot(N, normalize(L1 + V))), shininess) * mix(0.35, 1.25, metallic);
      float spec2 = pow(max(0.0, dot(N, normalize(L2 + V))), shininess * 0.6) * 0.35;
      float envBand = pow(clamp(1.0 - abs(N.z * 0.5 + 0.5 - 0.72) * 3.2, 0.0, 1.0), 2.0) * 0.55 * (1.0 - rough * 0.65);
      float fresnel = pow(1.0 - ndv, 3.2);
      vec3 F0 = mix(vec3(0.04), albedo, metallic);
      vec3 diff = albedo * (1.0 - metallic * 0.62) * (0.20 + ndl1 * 0.78 + ndl2 * 0.28 + ndl3 * 0.14);
      vec3 spec = F0 * (envBand + fresnel * 0.65) + mix(vec3(1.0), albedo, metallic) * (spec1 + spec2);
      color = (diff + spec) * uEnvIntensity + uEmissive;
    }

    if (uPbrParams.w > 0.5) {
      float rim = pow(1.0 - clamp(dot(N, V), 0.0, 1.0), 3.0);
      color = mix(color, vec3(0.918, 0.463, 0.0), rim * 0.62);
    }

    color = (color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14);
    fragColor = vec4(clamp(color, 0.0, 1.0), 1.0);
  }`;

  const WIRE_VS = `#version 300 es
  layout(location=0) in vec3 aPos;
  uniform mat4 uViewProj;
  uniform mat4 uModel;
  void main() {
    gl_Position = uViewProj * uModel * vec4(aPos, 1.0);
    gl_Position.z -= 0.0004 * gl_Position.w;
  }`;

  const WIRE_FS = `#version 300 es
  precision mediump float;
  uniform vec4 uWireColor;
  out vec4 fragColor;
  void main() { fragColor = uWireColor; }`;

  // Compact Matrix Helpers (column-major Float32Array[16])
  function mat4Mul(a, b) {
    const out = new Float32Array(16);
    for (let c = 0; c < 4; c++) {
      for (let r = 0; r < 4; r++) {
        out[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
      }
    }
    return out;
  }

  function mat4Perspective(fovRad, aspect, near, far) {
    const f = 1.0 / Math.tan(fovRad * 0.5);
    const nf = 1.0 / (near - far);
    return new Float32Array([
      f / aspect, 0, 0, 0,
      0, f, 0, 0,
      0, 0, (far + near) * nf, -1,
      0, 0, 2 * far * near * nf, 0
    ]);
  }

  function mat4LookAt(eye, target, up) {
    let zx = eye[0] - target[0], zy = eye[1] - target[1], zz = eye[2] - target[2];
    const zl = Math.hypot(zx, zy, zz) || 1; zx /= zl; zy /= zl; zz /= zl;
    let xx = up[1] * zz - up[2] * zy, xy = up[2] * zx - up[0] * zz, xz = up[0] * zy - up[1] * zx;
    const xl = Math.hypot(xx, xy, xz) || 1; xx /= xl; xy /= xl; xz /= xl;
    const yx = zy * xz - zz * xy, yy = zz * xx - zx * xz, yz = zx * xy - zy * xx;
    return new Float32Array([
      xx, yx, zx, 0,
      xy, yy, zy, 0,
      xz, yz, zz, 0,
      -(xx * eye[0] + xy * eye[1] + xz * eye[2]),
      -(yx * eye[0] + yy * eye[1] + yz * eye[2]),
      -(zx * eye[0] + zy * eye[1] + zz * eye[2]),
      1
    ]);
  }

  function mat3NormalFromMat4(m) {
    const a00 = m[0], a01 = m[1], a02 = m[2];
    const a10 = m[4], a11 = m[5], a12 = m[6];
    const a20 = m[8], a21 = m[9], a22 = m[10];
    const b01 = a22 * a11 - a12 * a21;
    const b11 = -a22 * a10 + a12 * a20;
    const b21 = a21 * a10 - a11 * a20;
    const det = a00 * b01 + a01 * b11 + a02 * b21;
    if (Math.abs(det) < 1e-8) return new Float32Array([1, 0, 0, 0, 1, 0, 0, 0, 1]);
    const id = 1.0 / det;
    return new Float32Array([
      b01 * id,
      (-a22 * a01 + a02 * a21) * id,
      (a12 * a01 - a02 * a11) * id,
      b11 * id,
      (a22 * a00 - a02 * a20) * id,
      (-a12 * a00 + a02 * a10) * id,
      b21 * id,
      (-a21 * a00 + a01 * a20) * id,
      (a11 * a00 - a01 * a10) * id
    ]);
  }

  function compileShader(gl, type, src) {
    const sh = gl.createShader(type);
    gl.shaderSource(sh, src);
    gl.compileShader(sh);
    if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
      throw new Error(gl.getShaderInfoLog(sh) || 'Shader compile failed');
    }
    return sh;
  }

  function createProgram(gl, vsSrc, fsSrc) {
    const prog = gl.createProgram();
    const vs = compileShader(gl, gl.VERTEX_SHADER, vsSrc);
    const fs = compileShader(gl, gl.FRAGMENT_SHADER, fsSrc);
    gl.attachShader(prog, vs);
    gl.attachShader(prog, fs);
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
      throw new Error(gl.getProgramInfoLog(prog) || 'Program link failed');
    }
    gl.deleteShader(vs);
    gl.deleteShader(fs);
    return prog;
  }

  class BlendWebGLRenderer {
    constructor(canvas, settings, onStats) {
      this.canvas = canvas;
      this.settings = settings;
      this.onStats = onStats || (() => {});
      this.scene = null;
      this.selectedObjectId = null;

      this.cameraYaw = -0.62;
      this.cameraPitch = 0.34;
      this.cameraDistance = 4.5;
      this.cameraTarget = [0, 0, 0.05];

      this.gpuMeshes = [];
      this.textures = new Map();
      this.estimatedGpuBytes = 0;

      const gl = canvas.getContext('webgl2', {
        antialias: settings.ramTier !== 'fourGB',
        alpha: false,
        preserveDrawingBuffer: true,
        powerPreference: 'high-performance'
      });
      if (!gl) throw new Error('WebGL2 is required to run Blend View.');
      this.gl = gl;

      this._initPipelines();
      this._buildGrid(-1.05);

      this.fpsFrames = 0;
      this.fpsLast = performance.now();
      this.currentFPS = 60;
      this._rafId = 0;

      canvas.addEventListener('webglcontextlost', (e) => {
        e.preventDefault();
        cancelAnimationFrame(this._rafId);
      });
      canvas.addEventListener('webglcontextrestored', () => {
        this._initPipelines();
        if (this.scene) this.uploadScene(this.scene);
        this.start();
      });
    }

    _initPipelines() {
      const gl = this.gl;
      this.bgProg = createProgram(gl, BACKDROP_VS, BACKDROP_FS);
      this.bgVao = gl.createVertexArray();

      this.gridProg = createProgram(gl, GRID_VS, GRID_FS);
      this.gridLocs = { viewProj: gl.getUniformLocation(this.gridProg, 'uViewProj') };

      this.meshProg = createProgram(gl, MESH_VS, MESH_FS);
      this.meshLocs = {
        viewProj: gl.getUniformLocation(this.meshProg, 'uViewProj'),
        model: gl.getUniformLocation(this.meshProg, 'uModel'),
        normalMat: gl.getUniformLocation(this.meshProg, 'uNormalMat'),
        camPos: gl.getUniformLocation(this.meshProg, 'uCamPos'),
        envIntensity: gl.getUniformLocation(this.meshProg, 'uEnvIntensity'),
        shadingMode: gl.getUniformLocation(this.meshProg, 'uShadingMode'),
        matCapPreset: gl.getUniformLocation(this.meshProg, 'uMatCapPreset'),
        baseColor: gl.getUniformLocation(this.meshProg, 'uBaseColor'),
        pbrParams: gl.getUniformLocation(this.meshProg, 'uPbrParams'),
        emissive: gl.getUniformLocation(this.meshProg, 'uEmissive'),
        baseTex: gl.getUniformLocation(this.meshProg, 'uBaseTex')
      };

      this.wireProg = createProgram(gl, WIRE_VS, WIRE_FS);
      this.wireLocs = {
        viewProj: gl.getUniformLocation(this.wireProg, 'uViewProj'),
        model: gl.getUniformLocation(this.wireProg, 'uModel'),
        wireColor: gl.getUniformLocation(this.wireProg, 'uWireColor')
      };

      // 1x1 white fallback texture
      this.fallbackTex = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, this.fallbackTex);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([255, 255, 255, 255]));
    }

    _buildGrid(floorZ) {
      const gl = this.gl;
      const range = 10, step = 0.65, half = range * step;
      const data = [];
      const pushLine = (x1, y1, z1, x2, y2, z2, c) => {
        data.push(x1, y1, z1, c[0], c[1], c[2], c[3], x2, y2, z2, c[0], c[1], c[2], c[3]);
      };
      const minor = [1, 1, 1, 0.075];
      const yAxis = [1, 1, 1, 0.24];
      const xAxis = [0.918, 0.463, 0.0, 0.62]; // Blender Orange X axis

      for (let i = -range; i <= range; i++) {
        const coord = i * step;
        pushLine(coord, -half, floorZ, coord, half, floorZ, i === 0 ? yAxis : minor);
        pushLine(-half, coord, floorZ, half, coord, floorZ, i === 0 ? xAxis : minor);
      }

      if (this.gridVao) gl.deleteVertexArray(this.gridVao);
      if (this.gridVbo) gl.deleteBuffer(this.gridVbo);
      this.gridVao = gl.createVertexArray();
      this.gridVbo = gl.createBuffer();
      gl.bindVertexArray(this.gridVao);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.gridVbo);
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(data), gl.STATIC_DRAW);
      gl.enableVertexAttribArray(0);
      gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 28, 0);
      gl.enableVertexAttribArray(1);
      gl.vertexAttribPointer(1, 4, gl.FLOAT, false, 28, 12);
      gl.bindVertexArray(null);
      this.gridVertCount = data.length / 7;
    }

    _disposeSceneResources() {
      const gl = this.gl;
      for (const gm of this.gpuMeshes) {
        if (!gm) continue;
        gl.deleteVertexArray(gm.vao);
        gl.deleteVertexArray(gm.wireVao);
        gl.deleteBuffer(gm.posBuf);
        gl.deleteBuffer(gm.normBuf);
        gl.deleteBuffer(gm.uvBuf);
        gl.deleteBuffer(gm.idxBuf);
        if (gm.wireIdxBuf) gl.deleteBuffer(gm.wireIdxBuf);
      }
      this.gpuMeshes = [];
      for (const tex of this.textures.values()) gl.deleteTexture(tex);
      this.textures.clear();
      this.estimatedGpuBytes = 0;
    }

    async uploadScene(scene) {
      this._disposeSceneResources();
      this.scene = scene;
      const gl = this.gl;
      let totalBytes = 0;

      for (const m of scene.meshes) {
        if (!m || !m.positions.length || !m.indices.length) {
          this.gpuMeshes.push(null);
          continue;
        }
        const vao = gl.createVertexArray();
        gl.bindVertexArray(vao);

        const posBuf = gl.createBuffer();
        gl.bindBuffer(gl.ARRAY_BUFFER, posBuf);
        gl.bufferData(gl.ARRAY_BUFFER, m.positions, gl.STATIC_DRAW);
        gl.enableVertexAttribArray(0);
        gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 0, 0);

        const normBuf = gl.createBuffer();
        gl.bindBuffer(gl.ARRAY_BUFFER, normBuf);
        gl.bufferData(gl.ARRAY_BUFFER, m.normals, gl.STATIC_DRAW);
        gl.enableVertexAttribArray(1);
        gl.vertexAttribPointer(1, 3, gl.FLOAT, false, 0, 0);

        const uvBuf = gl.createBuffer();
        gl.bindBuffer(gl.ARRAY_BUFFER, uvBuf);
        gl.bufferData(gl.ARRAY_BUFFER, m.uvs, gl.STATIC_DRAW);
        gl.enableVertexAttribArray(2);
        gl.vertexAttribPointer(2, 2, gl.FLOAT, false, 0, 0);

        const idxBuf = gl.createBuffer();
        gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, idxBuf);
        gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, m.indices, gl.STATIC_DRAW);
        gl.bindVertexArray(null);

        // Wireframe edge indices (skip wire cache on massive > 500K meshes on 4 GB tier to save VRAM)
        let wireVao = null, wireIdxBuf = null, wireCount = 0;
        const idxType = m.indices instanceof Uint16Array ? gl.UNSIGNED_SHORT : gl.UNSIGNED_INT;
        if (m.triangleCount <= 400000 || this.settings.ramTier !== 'fourGB') {
          const wArr = m.indices instanceof Uint16Array
            ? new Uint16Array(m.indices.length * 2)
            : new Uint32Array(m.indices.length * 2);
          let wp = 0;
          for (let i = 0; i < m.indices.length; i += 3) {
            const a = m.indices[i], b = m.indices[i + 1], c = m.indices[i + 2];
            wArr[wp++] = a; wArr[wp++] = b;
            wArr[wp++] = b; wArr[wp++] = c;
            wArr[wp++] = c; wArr[wp++] = a;
          }
          wireVao = gl.createVertexArray();
          gl.bindVertexArray(wireVao);
          gl.bindBuffer(gl.ARRAY_BUFFER, posBuf);
          gl.enableVertexAttribArray(0);
          gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 0, 0);
          wireIdxBuf = gl.createBuffer();
          gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, wireIdxBuf);
          gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, wArr, gl.STATIC_DRAW);
          gl.bindVertexArray(null);
          wireCount = wArr.length;
          totalBytes += wArr.byteLength;
        }

        totalBytes += m.positions.byteLength + m.normals.byteLength + m.uvs.byteLength + m.indices.byteLength;
        this.gpuMeshes.push({ vao, wireVao, posBuf, normBuf, uvBuf, idxBuf, wireIdxBuf, idxType, count: m.indices.length, wireCount });
      }

      // Decode packed textures respecting maxTextureResolution
      const maxDim = this.settings.maxTextureResolution;
      if (maxDim > 0) {
        for (let i = 0; i < scene.materials.length; i++) {
          const mat = scene.materials[i];
          if (!mat.packedTextureBytes) continue;
          try {
            const blob = new Blob([mat.packedTextureBytes]);
            const bmp = await createImageBitmap(blob);
            const scale = Math.min(1, maxDim / Math.max(bmp.width, bmp.height));
            const tw = Math.max(1, Math.round(bmp.width * scale));
            const th = Math.max(1, Math.round(bmp.height * scale));
            const off = document.createElement('canvas');
            off.width = tw; off.height = th;
            off.getContext('2d').drawImage(bmp, 0, 0, tw, th);
            bmp.close();

            const tex = gl.createTexture();
            gl.bindTexture(gl.TEXTURE_2D, tex);
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, off);
            gl.generateMipmap(gl.TEXTURE_2D);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
            this.textures.set(i, tex);
            totalBytes += tw * th * 4 * 1.33;
          } catch (_) {
            // Skip undecodable exotic image formats cleanly
          }
        }
      }

      this.estimatedGpuBytes = totalBytes;
      this._buildGrid(Math.min(-1.05, scene.sceneBoundsMin[2] - 0.05));
      this.frameEntireScene();
    }

    evictTextures() {
      const gl = this.gl;
      for (const tex of this.textures.values()) gl.deleteTexture(tex);
      this.textures.clear();
    }

    frameEntireScene() {
      if (!this.scene) return;
      const lo = this.scene.sceneBoundsMin, hi = this.scene.sceneBoundsMax;
      this.cameraTarget = [(lo[0] + hi[0]) * 0.5, (lo[1] + hi[1]) * 0.5, (lo[2] + hi[2]) * 0.5];
      const radius = Math.max(0.5, Math.hypot(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]) * 0.5);
      this.cameraDistance = Math.max(1.8, radius * 2.85);
      this.cameraYaw = -0.62;
      this.cameraPitch = 0.34;
    }

    applyCamera(cam) {
      this.cameraTarget = [...cam.target];
      const dx = cam.position[0] - cam.target[0];
      const dy = cam.position[1] - cam.target[1];
      const dz = cam.position[2] - cam.target[2];
      this.cameraDistance = Math.max(0.6, Math.hypot(dx, dy, dz));
      this.cameraYaw = Math.atan2(dy, dx);
      this.cameraPitch = Math.atan2(dz, Math.max(0.001, Math.hypot(dx, dy)));
    }

    snapToAxis(axis) {
      if (axis === 'X') { this.cameraYaw = 0; this.cameraPitch = 0.02; }
      else if (axis === 'Y') { this.cameraYaw = -Math.PI / 2; this.cameraPitch = 0.02; }
      else if (axis === 'Z') { this.cameraYaw = 0; this.cameraPitch = 1.48; }
      else this.frameEntireScene();
    }

    orbit(dx, dy) {
      const s = this.settings.orbitSensitivity * 0.0075;
      this.cameraYaw -= dx * s;
      this.cameraPitch += dy * s;
      if (this.settings.orbitStyle === 'turntable') {
        this.cameraPitch = Math.max(-1.48, Math.min(1.48, this.cameraPitch));
      }
    }

    pan(dx, dy) {
      const sp = this.cameraDistance * 0.0018;
      const rx = -Math.sin(this.cameraYaw), ry = Math.cos(this.cameraYaw);
      const ux = -Math.cos(this.cameraYaw) * Math.sin(this.cameraPitch);
      const uy = -Math.sin(this.cameraYaw) * Math.sin(this.cameraPitch);
      const uz = Math.cos(this.cameraPitch);
      this.cameraTarget[0] += -rx * dx * sp + ux * dy * sp;
      this.cameraTarget[1] += -ry * dx * sp + uy * dy * sp;
      this.cameraTarget[2] += uz * dy * sp;
    }

    zoom(factor) {
      const f = this.settings.invertZoom ? (1 / Math.max(0.05, factor)) : factor;
      this.cameraDistance = Math.max(0.35, Math.min(180, this.cameraDistance * f));
    }

    resize() {
      const tier = root.BlendParser.RAM_TIERS[this.settings.ramTier] || root.BlendParser.RAM_TIERS.overFourGB;
      const dpr = Math.min(window.devicePixelRatio || 1, tier.maxDPR);
      const w = Math.max(1, Math.floor(this.canvas.clientWidth * dpr));
      const h = Math.max(1, Math.floor(this.canvas.clientHeight * dpr));
      if (this.canvas.width !== w || this.canvas.height !== h) {
        this.canvas.width = w;
        this.canvas.height = h;
      }
    }

    start() {
      const loop = (now) => {
        this._rafId = requestAnimationFrame(loop);
        this.draw(now);
      };
      this._rafId = requestAnimationFrame(loop);
    }

    draw(now) {
      this.resize();
      const gl = this.gl;
      gl.viewport(0, 0, this.canvas.width, this.canvas.height);
      gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);

      // 1) Monochrome Studio Backdrop
      gl.disable(gl.DEPTH_TEST);
      gl.disable(gl.CULL_FACE);
      gl.useProgram(this.bgProg);
      gl.bindVertexArray(this.bgVao);
      gl.drawArrays(gl.TRIANGLES, 0, 3);

      // Camera matrices
      const aspect = Math.max(1, this.canvas.width) / Math.max(1, this.canvas.height);
      const eye = [
        this.cameraTarget[0] + this.cameraDistance * Math.cos(this.cameraPitch) * Math.cos(this.cameraYaw),
        this.cameraTarget[1] + this.cameraDistance * Math.cos(this.cameraPitch) * Math.sin(this.cameraYaw),
        this.cameraTarget[2] + this.cameraDistance * Math.sin(this.cameraPitch)
      ];
      const viewProj = mat4Mul(
        mat4Perspective(42 * Math.PI / 180, aspect, 0.05, 400),
        mat4LookAt(eye, this.cameraTarget, [0, 0, 1])
      );

      gl.enable(gl.DEPTH_TEST);
      gl.depthFunc(gl.LEQUAL);

      // 2) Floor Grid
      if (this.settings.showGridAndAxes && this.gridVao) {
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
        gl.useProgram(this.gridProg);
        gl.uniformMatrix4fv(this.gridLocs.viewProj, false, viewProj);
        gl.bindVertexArray(this.gridVao);
        gl.drawArrays(gl.LINES, 0, this.gridVertCount);
        gl.disable(gl.BLEND);
      }

      if (!this.scene) return;

      // 3) Draw Scene Meshes
      const mode = this.settings.shadingMode; // 'wire' | 'solid' | 'material'
      if (this.settings.backfaceCulling) {
        gl.enable(gl.CULL_FACE);
        gl.cullFace(gl.BACK);
      } else {
        gl.disable(gl.CULL_FACE);
      }

      if (mode !== 'wire') {
        gl.useProgram(this.meshProg);
        gl.uniformMatrix4fv(this.meshLocs.viewProj, false, viewProj);
        gl.uniform3fv(this.meshLocs.camPos, eye);
        gl.uniform1f(this.meshLocs.envIntensity, this.settings.environmentIntensity);
        gl.uniform1i(this.meshLocs.shadingMode, mode === 'solid' ? 1 : 2);
        gl.uniform1i(this.meshLocs.matCapPreset, this.settings.matCapPreset);
        gl.uniform1i(this.meshLocs.baseTex, 0);

        for (const obj of this.scene.objects) {
          if (!obj.isVisible || obj.meshIndex === null) continue;
          const gm = this.gpuMeshes[obj.meshIndex];
          if (!gm) continue;
          const mat = this.scene.materials[obj.materialIndex] || this.scene.materials[0];
          const tex = this.textures.get(obj.materialIndex);
          const isSel = this.selectedObjectId === obj.id ? 1.0 : 0.0;
          const xforms = obj.instanceTransforms || [obj.transform];

          gl.uniform4fv(this.meshLocs.baseColor, mat.baseColor);
          gl.uniform4f(this.meshLocs.pbrParams, mat.metallic, mat.roughness, tex ? 1.0 : 0.0, isSel);
          gl.uniform3fv(this.meshLocs.emissive, mat.emissive);
          gl.activeTexture(gl.TEXTURE0);
          gl.bindTexture(gl.TEXTURE_2D, tex || this.fallbackTex);
          gl.bindVertexArray(gm.vao);

          for (const xform of xforms) {
            gl.uniformMatrix4fv(this.meshLocs.model, false, xform);
            gl.uniformMatrix3fv(this.meshLocs.normalMat, false, mat3NormalFromMat4(xform));
            gl.drawElements(gl.TRIANGLES, gm.count, gm.idxType, 0);
          }
        }
      }

      // 4) Wireframe Mode OR Wireframe Overlay
      if (mode === 'wire' || this.settings.wireframeOverlay) {
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
        gl.useProgram(this.wireProg);
        gl.uniformMatrix4fv(this.wireLocs.viewProj, false, viewProj);
        const alpha = mode === 'wire' ? 0.90 : 0.42;

        for (const obj of this.scene.objects) {
          if (!obj.isVisible || obj.meshIndex === null) continue;
          const gm = this.gpuMeshes[obj.meshIndex];
          if (!gm || !gm.wireVao) continue;
          const isSel = this.selectedObjectId === obj.id;
          const xforms = obj.instanceTransforms || [obj.transform];
          gl.uniform4f(
            this.wireLocs.wireColor,
            isSel ? 0.918 : 0.86,
            isSel ? 0.463 : 0.86,
            isSel ? 0.0 : 0.88,
            alpha
          );
          gl.bindVertexArray(gm.wireVao);
          for (const xform of xforms) {
            gl.uniformMatrix4fv(this.wireLocs.model, false, xform);
            gl.drawElements(gl.LINES, gm.wireCount, gm.idxType, 0);
          }
        }
        gl.disable(gl.BLEND);
      }

      gl.bindVertexArray(null);

      // Update FPS & Gizmo callback
      this.fpsFrames++;
      if (now - this.fpsLast >= 650) {
        this.currentFPS = Math.round((this.fpsFrames * 1000) / (now - this.fpsLast));
        this.fpsFrames = 0;
        this.fpsLast = now;
        this.onStats({ fps: this.currentFPS, gpuMB: Math.round(this.estimatedGpuBytes / (1024 * 1024)) });
      }
    }

    capturePNGDataURL() {
      this.draw(performance.now());
      return this.canvas.toDataURL('image/png');
    }
  }

  root.BlendWebGLRenderer = BlendWebGLRenderer;
})(typeof self !== 'undefined' ? self : this);
