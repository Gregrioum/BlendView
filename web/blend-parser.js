/**
 * Blend View — Pure Client-Side Blender (.blend) SDNA Parser & Scene Extractor
 * Supports Blender 2.80 through 5.0 (uncompressed, zstd, and gzip) + 4 GB / > 4 GB RAM Tiers.
 * UMD module: works in both browser (window.BlendParser) and Node.js tests.
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) {
    module.exports = factory(require('./fzstd.min.js'));
  } else {
    root.BlendParser = factory(root.fzstd);
  }
})(typeof self !== 'undefined' ? self : this, function (fzstd) {
  'use strict';

  const RAM_TIERS = {
    fourGB: {
      id: 'fourGB',
      displayName: '4 GB RAM Tier',
      shortBadge: '4 GB Tier',
      safeMemoryCapMB: 1800,
      softTriangleWarning: 500000,
      maxTriangles: 1500000,
      defaultMaxTextureSize: 1024,
      geometryOnlyThresholdMB: 250,
      maxDPR: 1.5,
      antialias: false,
      defaultShading: 'solid'
    },
    overFourGB: {
      id: 'overFourGB',
      displayName: '> 4 GB RAM Tier',
      shortBadge: '> 4 GB Tier',
      safeMemoryCapMB: 4800,
      softTriangleWarning: 5000000,
      maxTriangles: 10000000,
      defaultMaxTextureSize: 2048,
      geometryOnlyThresholdMB: 1500,
      maxDPR: 2.0,
      antialias: true,
      defaultShading: 'material'
    }
  };

  function detectDefaultRAMTier() {
    if (typeof navigator === 'undefined') return 'overFourGB';
    if (typeof navigator.deviceMemory === 'number') {
      return navigator.deviceMemory <= 4 ? 'fourGB' : 'overFourGB';
    }
    // iPadOS Safari hides deviceMemory; check compact iPad mini viewport heuristic safely
    const isIPad = /iPad|Macintosh/.test(navigator.userAgent) && (navigator.maxTouchPoints || 0) > 1;
    if (isIPad && typeof screen !== 'undefined') {
      const minDim = Math.min(screen.width, screen.height);
      const maxDim = Math.max(screen.width, screen.height);
      // iPad mini 6 (A15, 4 GB) & iPad 10th gen (A14, 4 GB) have logical sizes <= 744x1133 or 820x1180
      if (minDim <= 768 && maxDim <= 1140) return 'fourGB';
    }
    return 'overFourGB';
  }

  // MARK: - Decompression (raw / zstd / gzip)

  async function decompressBlendBytes(rawBytes) {
    const u8 = rawBytes instanceof Uint8Array ? rawBytes : new Uint8Array(rawBytes);
    if (u8.length < 12) {
      throw new Error('File is too small to be a valid .blend file.');
    }

    // 1) Raw uncompressed BLENDER
    if (asciiAt(u8, 0, 7) === 'BLENDER') {
      return { bytes: u8, compression: 'Uncompressed' };
    }

    // 2) Zstandard (Blender 3.0 - 5.0 default): 28 B5 2F FD
    if (u8[0] === 0x28 && u8[1] === 0xB5 && u8[2] === 0x2F && u8[3] === 0xFD) {
      if (!fzstd || typeof fzstd.decompress !== 'function') {
        throw new Error('Zstandard decoder (fzstd) is not loaded.');
      }
      const out = fzstd.decompress(u8);
      if (asciiAt(out, 0, 7) !== 'BLENDER') {
        throw new Error('Decompressed zstd stream is not a valid .blend file.');
      }
      return { bytes: out, compression: 'Zstandard (zstd)' };
    }

    // 3) Gzip (Blender 2.8 - 2.9x): 1F 8B
    if (u8[0] === 0x1F && u8[1] === 0x8B) {
      let out;
      if (typeof DecompressionStream !== 'undefined') {
        const ds = new DecompressionStream('gzip');
        const stream = new Blob([u8]).stream().pipeThrough(ds);
        const ab = await new Response(stream).arrayBuffer();
        out = new Uint8Array(ab);
      } else if (typeof require === 'function') {
        const zlib = require('zlib');
        out = new Uint8Array(zlib.gunzipSync(u8));
      } else {
        throw new Error('Gzip decompression is not supported by this browser.');
      }
      if (asciiAt(out, 0, 7) !== 'BLENDER') {
        throw new Error('Decompressed gzip stream is not a valid .blend file.');
      }
      return { bytes: out, compression: 'Gzip (zlib)' };
    }

    throw new Error('Unrecognized file header. Please select a valid Blender (.blend) file.');
  }

  // MARK: - Binary & SDNA Reader

  function asciiAt(u8, offset, len) {
    let s = '';
    const end = Math.min(u8.length, offset + len);
    for (let i = offset; i < end; i++) {
      if (u8[i] === 0) break;
      s += String.fromCharCode(u8[i]);
    }
    return s;
  }

  function readCStringRaw(u8, offset, maxLen) {
    const end = Math.min(u8.length, offset + maxLen);
    let len = 0;
    while (offset + len < end && u8[offset + len] !== 0) len++;
    if (typeof TextDecoder !== 'undefined') {
      return new TextDecoder('utf-8').decode(u8.subarray(offset, offset + len));
    }
    return asciiAt(u8, offset, len);
  }

  function parseFieldDeclarator(raw) {
    const isPointer = raw.includes('*') || raw.includes('(');
    let arrayElements = 1;
    const bracketRe = /\[(\d+)\]/g;
    let m;
    while ((m = bracketRe.exec(raw)) !== null) {
      const dim = parseInt(m[1], 10);
      if (dim > 0) arrayElements *= dim;
    }
    let cleanName = raw.split('[')[0].replace(/[*()]/g, '').trim();
    return { cleanName, isPointer, arrayElements };
  }

  class BlendFileReader {
    constructor(u8) {
      this.u8 = u8;
      this.dv = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);

      if (u8.length < 16 || asciiAt(u8, 0, 7) !== 'BLENDER') {
        throw new Error('Invalid .blend header.');
      }

      const b7 = u8[7];
      let cursor = 12;
      if (b7 === 0x5F || b7 === 0x2D) { // '_' or '-'
        this.isLargeFormat50 = false;
        this.pointerSize = b7 === 0x2D ? 8 : 4;
        this.le = u8[8] === 0x76; // 'v'
        const vStr = asciiAt(u8, 9, 3);
        this.blenderVersion = vStr.length === 3
          ? `${vStr[0]}.${parseInt(vStr.slice(1), 10) || 0}`
          : vStr;
        cursor = 12;
      } else {
        // Blender 5.0+ large header: "BLENDER17-01v0500"
        if (u8.length < 17) throw new Error('Truncated Blender 5.0 header.');
        const headerSize = parseInt(asciiAt(u8, 7, 2), 10) || 17;
        this.isLargeFormat50 = true;
        this.pointerSize = u8[9] === 0x2D ? 8 : 4;
        this.le = u8[12] === 0x76;
        const vStr = asciiAt(u8, 13, 4);
        const major = parseInt(vStr.slice(0, 2), 10) || 5;
        const minor = parseInt(vStr.slice(2, 4), 10) || 0;
        this.blenderVersion = `${major}.${minor}`;
        cursor = headerSize;
      }

      this.blocks = [];
      this.blocksByPtr = new Map();
      this.blocksByCode = new Map();
      let dnaBlock = null;

      const headerLen = this.isLargeFormat50 ? 48 : (16 + this.pointerSize);
      while (cursor + headerLen <= u8.length) {
        const code = asciiAt(u8, cursor, 4);
        if (code === 'ENDB') break;

        let size, oldPtr, sdnaIdx, count;
        if (this.isLargeFormat50) {
          sdnaIdx = this.dv.getInt32(cursor + 4, this.le);
          oldPtr = this.readU64BigInt(cursor + 8);
          size = Number(this.readI64BigInt(cursor + 16));
          count = Number(this.readI64BigInt(cursor + 24));
        } else if (this.pointerSize === 8) {
          size = this.dv.getInt32(cursor + 4, this.le);
          oldPtr = this.readU64BigInt(cursor + 8);
          sdnaIdx = this.dv.getInt32(cursor + 16, this.le);
          count = this.dv.getInt32(cursor + 20, this.le);
        } else {
          size = this.dv.getInt32(cursor + 4, this.le);
          oldPtr = BigInt(this.dv.getUint32(cursor + 8, this.le));
          sdnaIdx = this.dv.getInt32(cursor + 12, this.le);
          count = this.dv.getInt32(cursor + 16, this.le);
        }

        const dataOffset = cursor + headerLen;
        if (size < 0 || dataOffset + size > u8.length) break;

        const block = {
          code,
          dataOffset,
          size,
          oldPtr,
          sdnaIndex: sdnaIdx,
          count: Math.max(1, count)
        };
        this.blocks.push(block);
        if (oldPtr !== 0n) this.blocksByPtr.set(oldPtr, block);
        if (!this.blocksByCode.has(code)) this.blocksByCode.set(code, []);
        this.blocksByCode.get(code).push(block);
        if (code === 'DNA1') dnaBlock = block;

        cursor = dataOffset + size;
      }

      if (!dnaBlock) throw new Error('Missing DNA1 schema block inside .blend file.');
      this.structsByIndex = [];
      this.structsByName = new Map();
      this._parseDNA1(dnaBlock);
    }

    readU64BigInt(offset) {
      if (offset < 0 || offset + 8 > this.u8.length) return 0n;
      const lo = BigInt(this.dv.getUint32(offset, this.le));
      const hi = BigInt(this.dv.getUint32(offset + 4, this.le));
      return this.le ? (lo | (hi << 32n)) : ((lo << 32n) | hi);
    }

    readI64BigInt(offset) {
      const u = this.readU64BigInt(offset);
      return u >= (1n << 63n) ? u - (1n << 64n) : u;
    }

    _parseDNA1(block) {
      const base0 = block.dataOffset;
      let pos = base0;
      const end = base0 + block.size;
      const align4 = () => { pos = base0 + (((pos - base0) + 3) & ~3); };
      const readStrings = (count) => {
        const arr = [];
        for (let i = 0; i < count; i++) {
          const start = pos;
          while (pos < end && this.u8[pos] !== 0) pos++;
          arr.push(asciiAt(this.u8, start, pos - start));
          if (pos < end) pos++;
        }
        return arr;
      };

      if (asciiAt(this.u8, pos, 4) !== 'SDNA') throw new Error('Malformed DNA1: missing SDNA.');
      pos += 4;

      if (asciiAt(this.u8, pos, 4) !== 'NAME') throw new Error('Malformed DNA1: missing NAME.');
      pos += 4;
      const nameCount = this.dv.getInt32(pos, this.le); pos += 4;
      const names = readStrings(nameCount);
      align4();

      if (asciiAt(this.u8, pos, 4) !== 'TYPE') throw new Error('Malformed DNA1: missing TYPE.');
      pos += 4;
      const typeCount = this.dv.getInt32(pos, this.le); pos += 4;
      const types = readStrings(typeCount);
      align4();

      if (asciiAt(this.u8, pos, 4) !== 'TLEN') throw new Error('Malformed DNA1: missing TLEN.');
      pos += 4;
      const typeLengths = [];
      for (let i = 0; i < typeCount; i++) {
        typeLengths.push(this.dv.getUint16(pos, this.le));
        pos += 2;
      }
      align4();

      if (asciiAt(this.u8, pos, 4) !== 'STRC') throw new Error('Malformed DNA1: missing STRC.');
      pos += 4;
      const structCount = this.dv.getInt32(pos, this.le); pos += 4;

      for (let si = 0; si < structCount; si++) {
        if (pos + 4 > end) break;
        const typeIdx = this.dv.getUint16(pos, this.le);
        const fieldCount = this.dv.getUint16(pos + 2, this.le);
        pos += 4;

        const name = types[typeIdx] || `Unknown_${typeIdx}`;
        const declaredSize = typeLengths[typeIdx] || 0;
        const fields = [];
        const fieldsByName = new Map();
        let fieldOffset = 0;

        for (let fi = 0; fi < fieldCount; fi++) {
          const fTypeIdx = this.dv.getUint16(pos, this.le);
          const fNameIdx = this.dv.getUint16(pos + 2, this.le);
          pos += 4;

          const typeName = types[fTypeIdx] || 'void';
          const typeLen = typeLengths[fTypeIdx] || 0;
          const rawName = names[fNameIdx] || '';
          const parsed = parseFieldDeclarator(rawName);
          const elemSize = parsed.isPointer ? this.pointerSize : typeLen;
          const totalSize = elemSize * parsed.arrayElements;

          const field = {
            rawName,
            cleanName: parsed.cleanName,
            typeName,
            offset: fieldOffset,
            size: totalSize,
            isPointer: parsed.isPointer,
            arrayElements: parsed.arrayElements
          };
          fields.push(field);
          fieldsByName.set(field.cleanName, field);
          fieldOffset += totalSize;
        }

        const st = { name, size: Math.max(declaredSize, fieldOffset), fields, fieldsByName };
        this.structsByIndex.push(st);
        this.structsByName.set(name, st);
      }
    }

    fieldOffset(structName, path) {
      let st = this.structsByName.get(structName);
      if (!st) return null;
      let total = 0;
      for (let i = 0; i < path.length; i++) {
        const f = st.fieldsByName.get(path[i]);
        if (!f) return null;
        total += f.offset;
        if (i === path.length - 1) return { offset: total, field: f };
        if (f.isPointer) return null;
        st = this.structsByName.get(f.typeName);
        if (!st) return null;
      }
      return null;
    }

    readPtr(base, structName, path) {
      const info = this.fieldOffset(structName, path);
      if (!info) return 0n;
      const off = base + info.offset;
      if (this.pointerSize === 8) return this.readU64BigInt(off);
      return BigInt(this.dv.getUint32(off, this.le));
    }

    readI32(base, structName, path) {
      const info = this.fieldOffset(structName, path);
      if (!info || base + info.offset + 4 > this.u8.length) return null;
      return this.dv.getInt32(base + info.offset, this.le);
    }

    readI16(base, structName, path) {
      const info = this.fieldOffset(structName, path);
      if (!info || base + info.offset + 2 > this.u8.length) return null;
      return this.dv.getInt16(base + info.offset, this.le);
    }

    readU8(base, structName, path) {
      const info = this.fieldOffset(structName, path);
      if (!info || base + info.offset >= this.u8.length) return null;
      return this.u8[base + info.offset];
    }

    readF32(base, structName, path) {
      const info = this.fieldOffset(structName, path);
      if (!info || base + info.offset + 4 > this.u8.length) return null;
      return this.dv.getFloat32(base + info.offset, this.le);
    }

    readF32Array(base, structName, path, count) {
      const info = this.fieldOffset(structName, path);
      if (!info || base + info.offset + count * 4 > this.u8.length) return null;
      const out = new Float32Array(count);
      for (let i = 0; i < count; i++) {
        out[i] = this.dv.getFloat32(base + info.offset + i * 4, this.le);
      }
      return out;
    }

    readCString(base, structName, path) {
      const info = this.fieldOffset(structName, path);
      if (!info) return null;
      return readCStringRaw(this.u8, base + info.offset, info.field.size);
    }
  }

  // MARK: - Scene Extraction

  function stripIDPrefix(raw) {
    if (!raw) return 'Unnamed';
    return raw.length > 2 ? raw.slice(2) : raw;
  }

  function clamp01(v) {
    return Math.min(1, Math.max(0, Number.isFinite(v) ? v : 0));
  }

  function findCustomDataLayer(reader, meshBase, cdField, targetName, targetType) {
    const totLayer = reader.readI32(meshBase, 'Mesh', [cdField, 'totlayer']) || 0;
    if (totLayer <= 0) return null;
    const layersPtr = reader.readPtr(meshBase, 'Mesh', [cdField, 'layers']);
    if (layersPtr === 0n) return null;
    const layersBlock = reader.blocksByPtr.get(layersPtr);
    const layerStruct = reader.structsByName.get('CustomDataLayer');
    if (!layersBlock || !layerStruct) return null;

    const count = Math.min(totLayer, Math.floor(layersBlock.size / Math.max(1, layerStruct.size)));
    for (let i = 0; i < count; i++) {
      const base = layersBlock.dataOffset + i * layerStruct.size;
      const lType = reader.readI32(base, 'CustomDataLayer', ['type']);
      if (lType !== targetType) continue;
      if (targetName !== null) {
        const name = reader.readCString(base, 'CustomDataLayer', ['name']) || '';
        if (name !== targetName) continue;
      }
      const dataPtr = reader.readPtr(base, 'CustomDataLayer', ['data']);
      if (dataPtr !== 0n && reader.blocksByPtr.has(dataPtr)) {
        return reader.blocksByPtr.get(dataPtr);
      }
    }
    return null;
  }

  function triangulatePolygon(start, count, corners, positions, fastFan, outIndices) {
    const vertCount = positions.length / 3;
    if (count < 3 || start < 0 || start + count > corners.length) return;

    if (count === 3) {
      const a = corners[start], b = corners[start + 1], c = corners[start + 2];
      if (a >= 0 && b >= 0 && c >= 0 && a < vertCount && b < vertCount && c < vertCount) {
        outIndices.push(a, b, c);
      }
      return;
    }

    if (count === 4 || fastFan) {
      const v0 = corners[start];
      if (v0 < 0 || v0 >= vertCount) return;
      for (let k = 1; k < count - 1; k++) {
        const v1 = corners[start + k], v2 = corners[start + k + 1];
        if (v1 >= 0 && v2 >= 0 && v1 < vertCount && v2 < vertCount) {
          outIndices.push(v0, v1, v2);
        }
      }
      return;
    }

    // Ear-clipping for n-gons
    const poly = [];
    for (let k = 0; k < count; k++) {
      const vi = corners[start + k];
      if (vi >= 0 && vi < vertCount) poly.push(vi);
    }
    if (poly.length < 3) return;

    let nx = 0, ny = 0, nz = 0;
    for (let k = 0; k < poly.length; k++) {
      const i0 = poly[k] * 3;
      const i1 = poly[(k + 1) % poly.length] * 3;
      nx += (positions[i0 + 1] - positions[i1 + 1]) * (positions[i0 + 2] + positions[i1 + 2]);
      ny += (positions[i0 + 2] - positions[i1 + 2]) * (positions[i0] + positions[i1]);
      nz += (positions[i0] - positions[i1]) * (positions[i0 + 1] + positions[i1 + 1]);
    }
    const nl = Math.hypot(nx, ny, nz);
    if (nl < 1e-7) {
      for (let k = 1; k < poly.length - 1; k++) outIndices.push(poly[0], poly[k], poly[k + 1]);
      return;
    }
    nx /= nl; ny /= nl; nz /= nl;

    let guard = poly.length * 2;
    while (poly.length > 3 && guard-- > 0) {
      let clipped = false;
      for (let k = 0; k < poly.length; k++) {
        const p = poly[(k + poly.length - 1) % poly.length];
        const c = poly[k];
        const n = poly[(k + 1) % poly.length];
        const ax = positions[p * 3], ay = positions[p * 3 + 1], az = positions[p * 3 + 2];
        const bx = positions[c * 3] - ax, by = positions[c * 3 + 1] - ay, bz = positions[c * 3 + 2] - az;
        const cx = positions[n * 3] - ax, cy = positions[n * 3 + 1] - ay, cz = positions[n * 3 + 2] - az;
        const crx = by * cz - bz * cy, cry = bz * cx - bx * cz, crz = bx * cy - by * cx;
        if (crx * nx + cry * ny + crz * nz > 1e-7) {
          outIndices.push(p, c, n);
          poly.splice(k, 1);
          clipped = true;
          break;
        }
      }
      if (!clipped) break;
    }
    for (let k = 1; k < poly.length - 1; k++) outIndices.push(poly[0], poly[k], poly[k + 1]);
  }

  // MARK: - Live Client-Side Modifiers (Catmull-Clark Subsurf, Solidify, Smooth by Angle)

  function catmullClarkSubdivideOnce(positions, uvs, polygons, simpleMode) {
    const vCount = positions.length / 3;
    const fCount = polygons.length;
    if (fCount === 0) return { positions, uvs, polygons };

    // 1) Face points (centroid of each polygon)
    const facePos = new Float32Array(fCount * 3);
    const faceUv = new Float32Array(fCount * 2);
    for (let f = 0; f < fCount; f++) {
      const poly = polygons[f];
      const n = poly.length;
      let sx = 0, sy = 0, sz = 0, su = 0, sv = 0;
      for (let i = 0; i < n; i++) {
        const vi = poly[i];
        sx += positions[vi * 3]; sy += positions[vi * 3 + 1]; sz += positions[vi * 3 + 2];
        su += uvs[vi * 2]; sv += uvs[vi * 2 + 1];
      }
      facePos[f * 3] = sx / n; facePos[f * 3 + 1] = sy / n; facePos[f * 3 + 2] = sz / n;
      faceUv[f * 2] = su / n; faceUv[f * 2 + 1] = sv / n;
    }

    // 2) Edge map: key -> { a, b, faces: [], idx }
    const edgeMap = new Map();
    const edges = [];
    const vertFaces = Array.from({ length: vCount }, () => []);
    const vertEdges = Array.from({ length: vCount }, () => []);

    for (let f = 0; f < fCount; f++) {
      const poly = polygons[f];
      const n = poly.length;
      for (let i = 0; i < n; i++) {
        const a = poly[i];
        const b = poly[(i + 1) % n];
        vertFaces[a].push(f);
        const lo = a < b ? a : b;
        const hi = a < b ? b : a;
        const key = lo * 4294967296 + hi;
        let e = edgeMap.get(key);
        if (!e) {
          e = { a: lo, b: hi, faces: [f], idx: edges.length };
          edgeMap.set(key, e);
          edges.push(e);
          vertEdges[lo].push(e);
          vertEdges[hi].push(e);
        } else {
          e.faces.push(f);
        }
      }
    }

    const eCount = edges.length;
    const totalVerts = vCount + fCount + eCount;
    const newPos = new Float32Array(totalVerts * 3);
    const newUv = new Float32Array(totalVerts * 2);

    // Copy face points at [vCount .. vCount + fCount)
    newPos.set(facePos, vCount * 3);
    newUv.set(faceUv, vCount * 2);

    // 3) Compute edge points at [vCount + fCount .. totalVerts)
    const edgeStart = vCount + fCount;
    for (let ei = 0; ei < eCount; ei++) {
      const e = edges[ei];
      const ax = positions[e.a * 3], ay = positions[e.a * 3 + 1], az = positions[e.a * 3 + 2];
      const bx = positions[e.b * 3], by = positions[e.b * 3 + 1], bz = positions[e.b * 3 + 2];
      const dst = (edgeStart + ei) * 3;
      const dstUv = (edgeStart + ei) * 2;

      newUv[dstUv] = (uvs[e.a * 2] + uvs[e.b * 2]) * 0.5;
      newUv[dstUv + 1] = (uvs[e.a * 2 + 1] + uvs[e.b * 2 + 1]) * 0.5;

      if (simpleMode || e.faces.length !== 2) {
        // Simple subdiv or boundary/non-manifold edge -> midpoint (preserves X=0 mirror boundary!)
        newPos[dst]     = (ax + bx) * 0.5;
        newPos[dst + 1] = (ay + by) * 0.5;
        newPos[dst + 2] = (az + bz) * 0.5;
      } else {
        const f0 = e.faces[0] * 3, f1 = e.faces[1] * 3;
        newPos[dst]     = (ax + bx + facePos[f0]     + facePos[f1])     * 0.25;
        newPos[dst + 1] = (ay + by + facePos[f0 + 1] + facePos[f1 + 1]) * 0.25;
        newPos[dst + 2] = (az + bz + facePos[f0 + 2] + facePos[f1 + 2]) * 0.25;
      }
    }

    // 4) Update original vertices at [0 .. vCount)
    for (let vi = 0; vi < vCount; vi++) {
      const vo = vi * 3;
      newUv[vi * 2] = uvs[vi * 2];
      newUv[vi * 2 + 1] = uvs[vi * 2 + 1];

      if (simpleMode) {
        newPos[vo] = positions[vo]; newPos[vo + 1] = positions[vo + 1]; newPos[vo + 2] = positions[vo + 2];
        continue;
      }

      const incEdges = vertEdges[vi];
      const incFaces = vertFaces[vi];
      const n = incEdges.length;
      if (n === 0 || incFaces.length === 0) {
        newPos[vo] = positions[vo]; newPos[vo + 1] = positions[vo + 1]; newPos[vo + 2] = positions[vo + 2];
        continue;
      }

      // Check boundary edges incident to vi
      const bNeighbors = [];
      for (let i = 0; i < n; i++) {
        const e = incEdges[i];
        if (e.faces.length === 1) bNeighbors.push(e.a === vi ? e.b : e.a);
      }

      if (bNeighbors.length > 0) {
        if (bNeighbors.length === 2) {
          const n0 = bNeighbors[0] * 3, n1 = bNeighbors[1] * 3;
          newPos[vo]     = (positions[n0]     + 6 * positions[vo]     + positions[n1])     * 0.125;
          newPos[vo + 1] = (positions[n0 + 1] + 6 * positions[vo + 1] + positions[n1 + 1]) * 0.125;
          newPos[vo + 2] = (positions[n0 + 2] + 6 * positions[vo + 2] + positions[n1 + 2]) * 0.125;
        } else {
          // Corner vertex on boundary -> pin sharp
          newPos[vo] = positions[vo]; newPos[vo + 1] = positions[vo + 1]; newPos[vo + 2] = positions[vo + 2];
        }
      } else {
        // Interior Catmull-Clark rule: (Q + 2R + (n - 3)V) / n
        let qx = 0, qy = 0, qz = 0;
        const fn = incFaces.length;
        for (let i = 0; i < fn; i++) {
          const fo = incFaces[i] * 3;
          qx += facePos[fo]; qy += facePos[fo + 1]; qz += facePos[fo + 2];
        }
        qx /= fn; qy /= fn; qz /= fn;

        let rx = 0, ry = 0, rz = 0;
        for (let i = 0; i < n; i++) {
          const e = incEdges[i];
          rx += (positions[e.a * 3]     + positions[e.b * 3])     * 0.5;
          ry += (positions[e.a * 3 + 1] + positions[e.b * 3 + 1]) * 0.5;
          rz += (positions[e.a * 3 + 2] + positions[e.b * 3 + 2]) * 0.5;
        }
        rx /= n; ry /= n; rz /= n;

        newPos[vo]     = (qx + 2 * rx + (n - 3) * positions[vo])     / n;
        newPos[vo + 1] = (qy + 2 * ry + (n - 3) * positions[vo + 1]) / n;
        newPos[vo + 2] = (qz + 2 * rz + (n - 3) * positions[vo + 2]) / n;
      }
    }

    // 5) Build subdivided quads
    const newPolys = [];
    for (let f = 0; f < fCount; f++) {
      const poly = polygons[f];
      const n = poly.length;
      const fpIdx = vCount + f;
      for (let i = 0; i < n; i++) {
        const cur = poly[i];
        const nxt = poly[(i + 1) % n];
        const prv = poly[(i + n - 1) % n];
        const k1 = (cur < nxt ? cur : nxt) * 4294967296 + (cur < nxt ? nxt : cur);
        const k0 = (prv < cur ? prv : cur) * 4294967296 + (prv < cur ? cur : prv);
        const eNext = edgeStart + edgeMap.get(k1).idx;
        const ePrev = edgeStart + edgeMap.get(k0).idx;
        newPolys.push([cur, eNext, fpIdx, ePrev]);
      }
    }

    return { positions: newPos, uvs: newUv, polygons: newPolys };
  }

  function applySolidify(positions, uvs, polygons, thickness, offsetFactor) {
    if (!thickness || Math.abs(thickness) < 1e-5 || polygons.length === 0) {
      return { positions, uvs, polygons };
    }
    const vCount = positions.length / 3;
    const vNorms = new Float32Array(vCount * 3);
    const edgeCount = new Map();

    for (const poly of polygons) {
      if (poly.length < 3) continue;
      const a = poly[0] * 3, b = poly[1] * 3, c = poly[2] * 3;
      const e1x = positions[b] - positions[a], e1y = positions[b + 1] - positions[a + 1], e1z = positions[b + 2] - positions[a + 2];
      const e2x = positions[c] - positions[a], e2y = positions[c + 1] - positions[a + 1], e2z = positions[c + 2] - positions[a + 2];
      const nx = e1y * e2z - e1z * e2y, ny = e1z * e2x - e1x * e2z, nz = e1x * e2y - e1y * e2x;
      for (let i = 0; i < poly.length; i++) {
        const vi = poly[i];
        vNorms[vi * 3] += nx; vNorms[vi * 3 + 1] += ny; vNorms[vi * 3 + 2] += nz;
        const vj = poly[(i + 1) % poly.length];
        const lo = vi < vj ? vi : vj, hi = vi < vj ? vj : vi;
        const k = lo * 4294967296 + hi;
        const entry = edgeCount.get(k);
        if (!entry) edgeCount.set(k, { a: vi, b: vj, count: 1 });
        else entry.count++;
      }
    }

    const newPos = new Float32Array(vCount * 6);
    const newUv = new Float32Array(vCount * 4);
    newPos.set(positions, 0);
    newUv.set(uvs, 0);
    newUv.set(uvs, vCount * 2);

    const shift = -thickness * (1 - (offsetFactor ?? -1)) * 0.5;
    for (let i = 0; i < vCount; i++) {
      const o = i * 3;
      const l = Math.hypot(vNorms[o], vNorms[o + 1], vNorms[o + 2]) || 1;
      const d = (shift === 0 ? -thickness : shift);
      newPos[(vCount + i) * 3]     = positions[o]     + (vNorms[o] / l)     * d;
      newPos[(vCount + i) * 3 + 1] = positions[o + 1] + (vNorms[o + 1] / l) * d;
      newPos[(vCount + i) * 3 + 2] = positions[o + 2] + (vNorms[o + 2] / l) * d;
    }

    const newPolys = polygons.slice();
    for (const poly of polygons) {
      const rev = [];
      for (let i = poly.length - 1; i >= 0; i--) rev.push(vCount + poly[i]);
      newPolys.push(rev);
    }
    for (const e of edgeCount.values()) {
      if (e.count === 1) {
        newPolys.push([e.a, vCount + e.a, vCount + e.b, e.b]);
      }
    }
    return { positions: newPos, uvs: newUv, polygons: newPolys };
  }

  function computeAngleSplitGeometry(positions, uvs, triList, angleDeg) {
    const triCount = triList.length / 3;
    const cosThresh = Math.cos((angleDeg * Math.PI) / 180);
    const faceNormals = new Float32Array(triCount * 3);
    const vCount = positions.length / 3;
    const vertTris = Array.from({ length: vCount }, () => []);

    for (let t = 0; t < triCount; t++) {
      const a = triList[t * 3], b = triList[t * 3 + 1], c = triList[t * 3 + 2];
      const e1x = positions[b * 3] - positions[a * 3], e1y = positions[b * 3 + 1] - positions[a * 3 + 1], e1z = positions[b * 3 + 2] - positions[a * 3 + 2];
      const e2x = positions[c * 3] - positions[a * 3], e2y = positions[c * 3 + 1] - positions[a * 3 + 1], e2z = positions[c * 3 + 2] - positions[a * 3 + 2];
      let nx = e1y * e2z - e1z * e2y, ny = e1z * e2x - e1x * e2z, nz = e1x * e2y - e1y * e2x;
      const l = Math.hypot(nx, ny, nz) || 1;
      faceNormals[t * 3] = nx / l; faceNormals[t * 3 + 1] = ny / l; faceNormals[t * 3 + 2] = nz / l;
      vertTris[a].push(t); vertTris[b].push(t); vertTris[c].push(t);
    }

    const outVertCount = triList.length;
    const outPos = new Float32Array(outVertCount * 3);
    const outNorm = new Float32Array(outVertCount * 3);
    const outUv = new Float32Array(outVertCount * 2);
    const outIdx = outVertCount <= 65535 ? new Uint16Array(outVertCount) : new Uint32Array(outVertCount);

    for (let t = 0; t < triCount; t++) {
      const fnx = faceNormals[t * 3], fny = faceNormals[t * 3 + 1], fnz = faceNormals[t * 3 + 2];
      for (let k = 0; k < 3; k++) {
        const idx = t * 3 + k;
        const vi = triList[idx];
        outPos[idx * 3] = positions[vi * 3];
        outPos[idx * 3 + 1] = positions[vi * 3 + 1];
        outPos[idx * 3 + 2] = positions[vi * 3 + 2];
        outUv[idx * 2] = uvs[vi * 2];
        outUv[idx * 2 + 1] = uvs[vi * 2 + 1];

        let sx = 0, sy = 0, sz = 0;
        const list = vertTris[vi];
        for (let j = 0; j < list.length; j++) {
          const ot = list[j];
          const onx = faceNormals[ot * 3], ony = faceNormals[ot * 3 + 1], onz = faceNormals[ot * 3 + 2];
          if (fnx * onx + fny * ony + fnz * onz >= cosThresh) {
            sx += onx; sy += ony; sz += onz;
          }
        }
        const sl = Math.hypot(sx, sy, sz) || 1;
        outNorm[idx * 3] = sx / sl; outNorm[idx * 3 + 1] = sy / sl; outNorm[idx * 3 + 2] = sz / sl;
        outIdx[idx] = idx;
      }
    }
    return { positions: outPos, normals: outNorm, uvs: outUv, indices: outIdx };
  }

  function extractMesh(reader, meBlock, matIndexByPtr, fastFan, maxTriangles, modPlan, tier) {
    const name = stripIDPrefix(reader.readCString(meBlock.dataOffset, 'Mesh', ['id', 'name']) || 'Mesh');
    const totVert = reader.readI32(meBlock.dataOffset, 'Mesh', ['totvert']) || 0;
    const totPoly = reader.readI32(meBlock.dataOffset, 'Mesh', ['totpoly'])
      ?? reader.readI32(meBlock.dataOffset, 'Mesh', ['faces_num'])
      ?? 0;
    const totLoop = reader.readI32(meBlock.dataOffset, 'Mesh', ['totloop'])
      ?? reader.readI32(meBlock.dataOffset, 'Mesh', ['corners_num'])
      ?? 0;
    if (totVert <= 0) return null;

    // Default material slot
    let defaultMaterialIndex = 0;
    const matPtr = reader.readPtr(meBlock.dataOffset, 'Mesh', ['mat']);
    if (matPtr !== 0n && reader.blocksByPtr.has(matPtr)) {
      const slotBlock = reader.blocksByPtr.get(matPtr);
      const firstPtr = reader.pointerSize === 8
        ? reader.readU64BigInt(slotBlock.dataOffset)
        : BigInt(reader.dv.getUint32(slotBlock.dataOffset, reader.le));
      if (matIndexByPtr.has(firstPtr)) defaultMaterialIndex = matIndexByPtr.get(firstPtr);
    }

    // 1) Positions
    let positions = null;
    const posBlock = findCustomDataLayer(reader, meBlock.dataOffset, 'vdata', 'position', 48);
    if (posBlock) {
      const count = Math.min(totVert, Math.floor(posBlock.size / 12));
      positions = new Float32Array(count * 3);
      for (let i = 0; i < count; i++) {
        const o = posBlock.dataOffset + i * 12;
        positions[i * 3]     = reader.dv.getFloat32(o, reader.le);
        positions[i * 3 + 1] = reader.dv.getFloat32(o + 4, reader.le);
        positions[i * 3 + 2] = reader.dv.getFloat32(o + 8, reader.le);
      }
    } else {
      const mvertPtr = reader.readPtr(meBlock.dataOffset, 'Mesh', ['mvert']);
      const mvBlock = mvertPtr !== 0n ? reader.blocksByPtr.get(mvertPtr) : null;
      const mvStruct = reader.structsByName.get('MVert');
      const coField = mvStruct ? mvStruct.fieldsByName.get('co') : null;
      if (mvBlock && mvStruct && coField) {
        const count = Math.min(totVert, Math.floor(mvBlock.size / Math.max(1, mvStruct.size)));
        positions = new Float32Array(count * 3);
        for (let i = 0; i < count; i++) {
          const o = mvBlock.dataOffset + i * mvStruct.size + coField.offset;
          positions[i * 3]     = reader.dv.getFloat32(o, reader.le);
          positions[i * 3 + 1] = reader.dv.getFloat32(o + 4, reader.le);
          positions[i * 3 + 2] = reader.dv.getFloat32(o + 8, reader.le);
        }
      }
    }
    if (!positions || positions.length < 9) return null;

    // 2) Loop corners
    let corners = null;
    const cvBlock = findCustomDataLayer(reader, meBlock.dataOffset, 'ldata', '.corner_vert', 11);
    if (cvBlock) {
      const count = Math.min(totLoop, Math.floor(cvBlock.size / 4));
      corners = new Int32Array(count);
      for (let i = 0; i < count; i++) {
        corners[i] = reader.dv.getInt32(cvBlock.dataOffset + i * 4, reader.le);
      }
    } else {
      const mloopPtr = reader.readPtr(meBlock.dataOffset, 'Mesh', ['mloop']);
      const mlBlock = mloopPtr !== 0n ? reader.blocksByPtr.get(mloopPtr) : null;
      const mlStruct = reader.structsByName.get('MLoop');
      const vField = mlStruct ? mlStruct.fieldsByName.get('v') : null;
      if (mlBlock && mlStruct && vField) {
        const count = Math.min(totLoop, Math.floor(mlBlock.size / Math.max(1, mlStruct.size)));
        corners = new Int32Array(count);
        for (let i = 0; i < count; i++) {
          corners[i] = reader.dv.getUint32(mlBlock.dataOffset + i * mlStruct.size + vField.offset, reader.le);
        }
      }
    }
    if (!corners || corners.length < 3) return null;

    // 3) Optional UV map
    const baseVertCount = positions.length / 3;
    let uvs = new Float32Array(baseVertCount * 2);
    const uvBlock = findCustomDataLayer(reader, meBlock.dataOffset, 'ldata', null, 49)
      || findCustomDataLayer(reader, meBlock.dataOffset, 'ldata', null, 16);
    if (uvBlock) {
      const mlUV = reader.structsByName.get('MLoopUV');
      const stride = (mlUV && uvBlock.size >= totLoop * mlUV.size) ? mlUV.size : 8;
      const count = Math.min(corners.length, Math.floor(uvBlock.size / Math.max(8, stride)));
      for (let i = 0; i < count; i++) {
        const vi = corners[i];
        if (vi >= 0 && vi < baseVertCount) {
          const o = uvBlock.dataOffset + i * stride;
          uvs[vi * 2] = reader.dv.getFloat32(o, reader.le);
          uvs[vi * 2 + 1] = 1.0 - reader.dv.getFloat32(o + 4, reader.le);
        }
      }
    }

    // 4) Collect raw polygons (needed for genuine quad-based Catmull-Clark Subdivision!)
    let polygons = [];
    let foPtr = reader.readPtr(meBlock.dataOffset, 'Mesh', ['face_offset_indices']);
    if (foPtr === 0n) foPtr = reader.readPtr(meBlock.dataOffset, 'Mesh', ['poly_offset_indices']);
    if (foPtr !== 0n && reader.blocksByPtr.has(foPtr)) {
      const foBlock = reader.blocksByPtr.get(foPtr);
      const polyCount = Math.min(totPoly, Math.max(0, Math.floor(foBlock.size / 4) - 1));
      for (let p = 0; p < polyCount; p++) {
        const s = reader.dv.getInt32(foBlock.dataOffset + p * 4, reader.le);
        const e = reader.dv.getInt32(foBlock.dataOffset + (p + 1) * 4, reader.le);
        if (e - s >= 3 && s >= 0 && e <= corners.length) {
          const poly = [];
          for (let k = s; k < e; k++) {
            const vi = corners[k];
            if (vi >= 0 && vi < baseVertCount) poly.push(vi);
          }
          if (poly.length >= 3) polygons.push(poly);
        }
      }
    } else {
      const mpPtr = reader.readPtr(meBlock.dataOffset, 'Mesh', ['mpoly']);
      const mpBlock = mpPtr !== 0n ? reader.blocksByPtr.get(mpPtr) : null;
      const mpStruct = reader.structsByName.get('MPoly');
      const startF = mpStruct ? mpStruct.fieldsByName.get('loopstart') : null;
      const totF = mpStruct ? mpStruct.fieldsByName.get('totloop') : null;
      if (mpBlock && mpStruct && startF && totF) {
        const polyCount = Math.min(totPoly, Math.floor(mpBlock.size / Math.max(1, mpStruct.size)));
        for (let p = 0; p < polyCount; p++) {
          const base = mpBlock.dataOffset + p * mpStruct.size;
          const s = reader.dv.getInt32(base + startF.offset, reader.le);
          const c = reader.dv.getInt32(base + totF.offset, reader.le);
          if (c >= 3 && s >= 0 && s + c <= corners.length) {
            const poly = [];
            for (let k = s; k < s + c; k++) {
              const vi = corners[k];
              if (vi >= 0 && vi < baseVertCount) poly.push(vi);
            }
            if (poly.length >= 3) polygons.push(poly);
          }
        }
      }
    }
    if (polygons.length === 0) return null;

    // 4b) Evaluate Live Mesh Modifiers in stack order (Subsurf & Solidify)
    if (modPlan && modPlan.meshOps && modPlan.meshOps.length > 0) {
      const maxSubdivLevel = (tier && tier.id === 'fourGB') ? 2 : 3;
      const maxSubdivPolys = (tier && tier.id === 'fourGB') ? 120000 : 350000;
      for (const op of modPlan.meshOps) {
        if (op.kind === 'subsurf') {
          const iters = Math.min(Math.max(0, op.levels), maxSubdivLevel);
          for (let s = 0; s < iters; s++) {
            if (polygons.length * 4 > maxSubdivPolys) break;
            const res = catmullClarkSubdivideOnce(positions, uvs, polygons, op.simple);
            positions = res.positions; uvs = res.uvs; polygons = res.polygons;
          }
        } else if (op.kind === 'solidify') {
          if (polygons.length * 2 <= maxSubdivPolys) {
            const res = applySolidify(positions, uvs, polygons, op.thickness, op.offset);
            positions = res.positions; uvs = res.uvs; polygons = res.polygons;
          }
        }
      }
    }

    // 5) Triangulate resulting polygons
    const triList = [];
    for (let p = 0; p < polygons.length; p++) {
      if (triList.length / 3 >= maxTriangles) break;
      const poly = polygons[p];
      if (poly.length === 3) {
        triList.push(poly[0], poly[1], poly[2]);
      } else if (poly.length === 4 || fastFan) {
        for (let k = 1; k < poly.length - 1; k++) triList.push(poly[0], poly[k], poly[k + 1]);
      } else {
        triangulatePolygon(0, poly.length, poly, positions, false, triList);
      }
    }
    if (triList.length < 3) return null;

    let finalPos = positions;
    let finalUv = uvs;
    let finalNorm;
    let indices;

    // 6) Compute normals (Smooth by Angle split normals OR smooth vertex normals)
    if (modPlan && modPlan.smoothByAngleDeg && triList.length <= 360000) {
      const split = computeAngleSplitGeometry(positions, uvs, triList, modPlan.smoothByAngleDeg);
      finalPos = split.positions;
      finalNorm = split.normals;
      finalUv = split.uvs;
      indices = split.indices;
    } else {
      const vertCount = positions.length / 3;
      indices = vertCount <= 65535 ? new Uint16Array(triList) : new Uint32Array(triList);
      finalNorm = new Float32Array(positions.length);
      for (let i = 0; i < indices.length; i += 3) {
        const a = indices[i] * 3, b = indices[i + 1] * 3, c = indices[i + 2] * 3;
        const e1x = positions[b] - positions[a], e1y = positions[b + 1] - positions[a + 1], e1z = positions[b + 2] - positions[a + 2];
        const e2x = positions[c] - positions[a], e2y = positions[c + 1] - positions[a + 1], e2z = positions[c + 2] - positions[a + 2];
        const nx = e1y * e2z - e1z * e2y;
        const ny = e1z * e2x - e1x * e2z;
        const nz = e1x * e2y - e1y * e2x;
        finalNorm[a] += nx; finalNorm[a + 1] += ny; finalNorm[a + 2] += nz;
        finalNorm[b] += nx; finalNorm[b + 1] += ny; finalNorm[b + 2] += nz;
        finalNorm[c] += nx; finalNorm[c + 1] += ny; finalNorm[c + 2] += nz;
      }
      for (let i = 0; i < vertCount; i++) {
        const o = i * 3;
        const nl = Math.hypot(finalNorm[o], finalNorm[o + 1], finalNorm[o + 2]);
        if (nl > 1e-6) { finalNorm[o] /= nl; finalNorm[o + 1] /= nl; finalNorm[o + 2] /= nl; }
        else { finalNorm[o] = 0; finalNorm[o + 1] = 0; finalNorm[o + 2] = 1; }
      }
    }

    const finalVertCount = finalPos.length / 3;
    const bMin = [Infinity, Infinity, Infinity];
    const bMax = [-Infinity, -Infinity, -Infinity];
    for (let i = 0; i < finalVertCount; i++) {
      const o = i * 3;
      const x = finalPos[o], y = finalPos[o + 1], z = finalPos[o + 2];
      if (x < bMin[0]) bMin[0] = x; if (x > bMax[0]) bMax[0] = x;
      if (y < bMin[1]) bMin[1] = y; if (y > bMax[1]) bMax[1] = y;
      if (z < bMin[2]) bMin[2] = z; if (z > bMax[2]) bMax[2] = z;
    }

    return {
      name,
      positions: finalPos,
      normals: finalNorm,
      uvs: finalUv,
      indices,
      boundsMin: bMin,
      boundsMax: bMax,
      defaultMaterialIndex,
      vertexCount: finalVertCount,
      triangleCount: indices.length / 3
    };
  }

  function extractModifiers(reader, obBlock, objectName, evaluateLive) {
    const unsupported = [];
    const evaluated = [];
    const mirrorAxes = [];
    const arrayMods = [];
    const meshOps = [];
    let smoothByAngleDeg = 0;

    let modPtr = reader.readPtr(obBlock.dataOffset, 'Object', ['modifiers', 'first']);
    let guard = 0;
    while (modPtr !== 0n && guard++ < 32) {
      const modBlock = reader.blocksByPtr.get(modPtr);
      if (!modBlock) break;
      const modStruct = reader.structsByIndex[modBlock.sdnaIndex];
      const structName = modStruct ? modStruct.name : 'Modifier';
      const modName = reader.readCString(modBlock.dataOffset, structName, ['modifier', 'name'])
        || reader.readCString(modBlock.dataOffset, structName, ['name'])
        || reader.readCString(modBlock.dataOffset, 'ModifierData', ['name'])
        || 'Modifier';
      const mode = reader.readI32(modBlock.dataOffset, structName, ['modifier', 'mode'])
        ?? reader.readI32(modBlock.dataOffset, 'ModifierData', ['mode'])
        ?? 1;
      const realtimeEnabled = (mode & 1) !== 0;

      if (realtimeEnabled) {
        if (evaluateLive && structName === 'MirrorModifierData') {
          const flag = reader.readI16(modBlock.dataOffset, 'MirrorModifierData', ['flag']) || 0;
          const mirrorObPtr = reader.readPtr(modBlock.dataOffset, 'MirrorModifierData', ['mirror_ob']);
          mirrorAxes.push({
            x: (flag & 8) !== 0,
            y: (flag & 16) !== 0,
            z: (flag & 32) !== 0,
            mirrorObPtr
          });
          evaluated.push({ objectName, modifierName: modName, modifierType: 'Mirror' });
        } else if (evaluateLive && structName === 'SubsurfModifierData') {
          const levels = reader.readI16(modBlock.dataOffset, 'SubsurfModifierData', ['levels']) ?? 1;
          const subdivType = reader.readI16(modBlock.dataOffset, 'SubsurfModifierData', ['subdivType']) ?? 0;
          if (levels > 0) {
            meshOps.push({ kind: 'subsurf', levels, simple: subdivType === 1 });
            evaluated.push({ objectName, modifierName: modName, modifierType: `Subsurf L${levels}` });
          }
        } else if (evaluateLive && structName === 'SolidifyModifierData') {
          const thickness = reader.readF32(modBlock.dataOffset, 'SolidifyModifierData', ['offset']) ?? 0.02;
          const offsetFac = reader.readF32(modBlock.dataOffset, 'SolidifyModifierData', ['offset_fac']) ?? -1.0;
          meshOps.push({ kind: 'solidify', thickness, offset: offsetFac });
          evaluated.push({ objectName, modifierName: modName, modifierType: 'Solidify' });
        } else if (evaluateLive && structName === 'ArrayModifierData') {
          const count = reader.readI32(modBlock.dataOffset, 'ArrayModifierData', ['count']) ?? 1;
          const offsetType = reader.readI32(modBlock.dataOffset, 'ArrayModifierData', ['offset_type']) ?? 2;
          const scale = reader.readF32Array(modBlock.dataOffset, 'ArrayModifierData', ['scale'], 3) || new Float32Array([1, 0, 0]);
          const constant = reader.readF32Array(modBlock.dataOffset, 'ArrayModifierData', ['offset'], 3) || new Float32Array([0, 0, 0]);
          if (count > 1) {
            arrayMods.push({ count: Math.min(count, 32), offsetType, scale, constant });
            evaluated.push({ objectName, modifierName: modName, modifierType: `Array ×${count}` });
          }
        } else if (evaluateLive && structName === 'NodesModifierData') {
          const ngPtr = reader.readPtr(modBlock.dataOffset, 'NodesModifierData', ['node_group']);
          const ngName = (ngPtr !== 0n && reader.blocksByPtr.has(ngPtr))
            ? (reader.readCString(reader.blocksByPtr.get(ngPtr).dataOffset, 'bNodeTree', ['id', 'name']) || '')
            : '';
          if (/Smooth by Angle/i.test(ngName) || /Smooth by Angle/i.test(modName)) {
            smoothByAngleDeg = 30;
            evaluated.push({ objectName, modifierName: modName, modifierType: 'Smooth by Angle' });
          } else {
            unsupported.push({
              objectName,
              modifierName: modName,
              modifierType: ngName ? `GeoNodes (${stripIDPrefix(ngName)})` : 'GeoNodes'
            });
          }
        } else {
          unsupported.push({
            objectName,
            modifierName: modName,
            modifierType: structName.replace(/ModifierData$/, '') || 'Modifier'
          });
        }
      }

      modPtr = reader.readPtr(modBlock.dataOffset, structName, ['modifier', 'next'])
        || reader.readPtr(modBlock.dataOffset, structName, ['next'])
        || reader.readPtr(modBlock.dataOffset, 'ModifierData', ['next']);
    }

    const sig = meshOps.map(o => `${o.kind}:${o.levels || o.thickness}:${o.simple ? 1 : 0}`).join('|') + `|sba:${smoothByAngleDeg}`;
    return {
      diagnostics: unsupported,
      evaluatedModifiers: evaluated,
      mirrorAxes,
      arrayMods,
      modPlan: { meshOps, smoothByAngleDeg, sig }
    };
  }

  function extractSceneHierarchies(reader) {
    const scBlocks = reader.blocksByCode.get('SC') || [];
    if (scBlocks.length === 0) return null;

    // Detect active Scene pointer from WindowManager -> windows -> scene (if saved)
    let activeScenePtr = scBlocks[0].oldPtr;
    for (const wm of (reader.blocksByCode.get('WM') || [])) {
      const winPtr = reader.readPtr(wm.dataOffset, 'wmWindowManager', ['windows', 'first']);
      if (winPtr !== 0n && reader.blocksByPtr.has(winPtr)) {
        const scPtr = reader.readPtr(reader.blocksByPtr.get(winPtr).dataOffset, 'wmWindow', ['scene']);
        if (scPtr !== 0n) { activeScenePtr = scPtr; break; }
      }
    }

    const scenes = [];
    let activeSceneIndex = 0;

    for (let si = 0; si < scBlocks.length; si++) {
      const sc = scBlocks[si];
      if (sc.oldPtr === activeScenePtr) activeSceneIndex = si;
      const scName = stripIDPrefix(reader.readCString(sc.dataOffset, 'Scene', ['id', 'name']) || `Scene_${si + 1}`);

      const baseFlagByObjPtr = new Map();
      const collections = [];
      const linkedObjPtrs = new Set();
      const objToCollId = new Map();
      const objToCollName = new Map();

      const vlPtr = reader.readPtr(sc.dataOffset, 'Scene', ['view_layers', 'first']);
      const vl = (vlPtr !== 0n) ? reader.blocksByPtr.get(vlPtr) : null;

      if (vl) {
        // 1) Read ViewLayer.object_bases -> exact Blender Eye icon visibility (Base.flag & 256 = BASE_HIDDEN)
        let bPtr = reader.readPtr(vl.dataOffset, 'ViewLayer', ['object_bases', 'first']);
        let bGuard = 0;
        while (bPtr !== 0n && bGuard++ < 10000) {
          const b = reader.blocksByPtr.get(bPtr);
          if (!b) break;
          const obPtr = reader.readPtr(b.dataOffset, 'Base', ['object']);
          const bFlag = reader.readI16(b.dataOffset, 'Base', ['flag']) ?? 0;
          if (obPtr !== 0n) baseFlagByObjPtr.set(obPtr, bFlag);
          bPtr = reader.readPtr(b.dataOffset, 'Base', ['next']);
        }

        // 2) Walk ViewLayer.layer_collections recursively (exact Outliner Collection tree + visibility!)
        let collSeq = 0;
        const walkLC = (lcPtr, parentId, depth) => {
          let cur = lcPtr;
          let guard = 0;
          while (cur !== 0n && guard++ < 500 && depth < 24) {
            const b = reader.blocksByPtr.get(cur);
            if (!b) break;
            const cPtr = reader.readPtr(b.dataOffset, 'LayerCollection', ['collection']);
            const lcFlag = reader.readI16(b.dataOffset, 'LayerCollection', ['flag']) || 0;
            const lcExcluded = (lcFlag & 1) !== 0; // LAYER_COLLECTION_EXCLUDE
            const lcHidden = (lcFlag & 16) !== 0;  // LAYER_COLLECTION_HIDE (Eye icon)

            const cBlock = (cPtr !== 0n) ? reader.blocksByPtr.get(cPtr) : null;
            const collFlag = cBlock ? (reader.readI16(cBlock.dataOffset, 'Collection', ['flag']) || 0) : 0;
            const collDisabled = (collFlag & 1) !== 0; // COLLECTION_HIDE_VIEWPORT (Monitor icon)
            const rawCName = cBlock ? (reader.readCString(cBlock.dataOffset, 'Collection', ['id', 'name']) || '') : '';
            const cName = rawCName ? stripIDPrefix(rawCName) : (depth === 0 ? 'Scene Collection' : `Collection_${collSeq}`);

            const cid = `sc${si}_c${collSeq++}`;
            const isVisible = !lcExcluded && !lcHidden && !collDisabled;
            const memberPtrs = [];

            if (cBlock) {
              let itemPtr = reader.readPtr(cBlock.dataOffset, 'Collection', ['gobject', 'first']);
              let oGuard = 0;
              while (itemPtr !== 0n && oGuard++ < 4000) {
                const ib = reader.blocksByPtr.get(itemPtr);
                if (!ib) break;
                const obPtr = reader.readPtr(ib.dataOffset, 'CollectionObject', ['ob']);
                if (obPtr !== 0n) {
                  memberPtrs.push(obPtr);
                  linkedObjPtrs.add(obPtr);
                  if (!objToCollId.has(obPtr)) {
                    objToCollId.set(obPtr, cid);
                    objToCollName.set(obPtr, cName);
                  }
                }
                itemPtr = reader.readPtr(ib.dataOffset, 'CollectionObject', ['next']);
              }
            }

            collections.push({
              id: cid,
              name: cName,
              parentId,
              depth,
              isVisible,
              isExcluded: lcExcluded,
              isCollapsed: !isVisible && depth > 0,
              memberPtrs
            });

            walkLC(reader.readPtr(b.dataOffset, 'LayerCollection', ['layer_collections', 'first']), cid, depth + 1);
            cur = reader.readPtr(b.dataOffset, 'LayerCollection', ['next']);
          }
        };

        walkLC(reader.readPtr(vl.dataOffset, 'ViewLayer', ['layer_collections', 'first']), null, 0);
      }

      scenes.push({
        id: `scene_${si}`,
        name: scName,
        collections,
        baseFlagByObjPtr,
        linkedObjPtrs,
        objToCollId,
        objToCollName
      });
    }

    return { scenes, activeSceneIndex };
  }

  function mat4MulCol(a, b) {
    const out = new Float32Array(16);
    for (let c = 0; c < 4; c++) {
      for (let r = 0; r < 4; r++) {
        out[c * 4 + r] = a[r] * b[c * 4] + a[4 + r] * b[c * 4 + 1] + a[8 + r] * b[c * 4 + 2] + a[12 + r] * b[c * 4 + 3];
      }
    }
    return out;
  }

  function buildObjectLocalMatrix(reader, obBlock) {
    // Blender <= 4.1 serialized obmat[4][4] directly
    const obmat = reader.readF32Array(obBlock.dataOffset, 'Object', ['obmat'], 16);
    if (obmat) return obmat;

    // Blender 4.2+ serializes loc[3], rot[3]/quat[4], size[3] (scale)
    const loc = reader.readF32Array(obBlock.dataOffset, 'Object', ['loc'], 3) || new Float32Array([0, 0, 0]);
    const rot = reader.readF32Array(obBlock.dataOffset, 'Object', ['rot'], 3) || new Float32Array([0, 0, 0]);
    const scl = reader.readF32Array(obBlock.dataOffset, 'Object', ['size'], 3)
      || reader.readF32Array(obBlock.dataOffset, 'Object', ['scale'], 3)
      || new Float32Array([1, 1, 1]);
    const rotmode = reader.readI16(obBlock.dataOffset, 'Object', ['rotmode']) ?? 1;

    let r00, r01, r02, r10, r11, r12, r20, r21, r22;
    if (rotmode === 0) {
      // Quaternion (Blender order: w, x, y, z)
      const q = reader.readF32Array(obBlock.dataOffset, 'Object', ['quat'], 4) || new Float32Array([1, 0, 0, 0]);
      const ql = Math.hypot(q[0], q[1], q[2], q[3]) || 1;
      const w = q[0] / ql, x = q[1] / ql, y = q[2] / ql, z = q[3] / ql;
      r00 = 1 - 2 * (y * y + z * z); r01 = 2 * (x * y - z * w);     r02 = 2 * (x * z + y * w);
      r10 = 2 * (x * y + z * w);     r11 = 1 - 2 * (x * x + z * z); r12 = 2 * (y * z - x * w);
      r20 = 2 * (x * z - y * w);     r21 = 2 * (y * z + x * w);     r22 = 1 - 2 * (x * x + y * y);
    } else {
      // XYZ Euler (standard Blender default rotmode == 1)
      const cx = Math.cos(rot[0]), sx = Math.sin(rot[0]);
      const cy = Math.cos(rot[1]), sy = Math.sin(rot[1]);
      const cz = Math.cos(rot[2]), sz = Math.sin(rot[2]);
      r00 = cy * cz;                 r01 = sx * sy * cz - cx * sz; r02 = cx * sy * cz + sx * sz;
      r10 = cy * sz;                 r11 = sx * sy * sz + cx * cz; r12 = cx * sy * sz - sx * cz;
      r20 = -sy;                     r21 = sx * cy;                r22 = cx * cy;
    }

    // Column-major TRS matrix
    return new Float32Array([
      r00 * scl[0], r10 * scl[0], r20 * scl[0], 0,
      r01 * scl[1], r11 * scl[1], r21 * scl[1], 0,
      r02 * scl[2], r12 * scl[2], r22 * scl[2], 0,
      loc[0],       loc[1],       loc[2],       1
    ]);
  }

  function resolveWorldMatrices(reader) {
    const obBlocks = reader.blocksByCode.get('OB') || [];
    const localMap = new Map();
    const obByPtr = new Map();
    for (const b of obBlocks) {
      obByPtr.set(b.oldPtr, b);
      localMap.set(b.oldPtr, buildObjectLocalMatrix(reader, b));
    }

    const hasLegacyObmat = reader.fieldOffset('Object', ['obmat']) !== null;
    if (hasLegacyObmat) return localMap;

    const worldMap = new Map();
    const computeWorld = (ptr, depth) => {
      if (worldMap.has(ptr)) return worldMap.get(ptr);
      const b = obByPtr.get(ptr);
      if (!b) return new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
      const local = localMap.get(ptr);
      const parentPtr = reader.readPtr(b.dataOffset, 'Object', ['parent']);
      if (parentPtr === 0n || !obByPtr.has(parentPtr) || depth > 24) {
        worldMap.set(ptr, local);
        return local;
      }
      const pWorld = computeWorld(parentPtr, depth + 1);
      const parentInv = reader.readF32Array(b.dataOffset, 'Object', ['parentinv'], 16)
        || new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
      const w = mat4MulCol(mat4MulCol(pWorld, parentInv), local);
      worldMap.set(ptr, w);
      return w;
    };

    for (const b of obBlocks) computeWorld(b.oldPtr, 0);
    return worldMap;
  }

  function extractPackedImages(reader) {
    const map = new Map();
    for (const imBlock of (reader.blocksByCode.get('IM') || [])) {
      let packedPtr = reader.readPtr(imBlock.dataOffset, 'Image', ['packedfile']);
      if (packedPtr === 0n) {
        const firstItem = reader.readPtr(imBlock.dataOffset, 'Image', ['packedfiles', 'first']);
        if (firstItem !== 0n && reader.blocksByPtr.has(firstItem)) {
          packedPtr = reader.readPtr(reader.blocksByPtr.get(firstItem).dataOffset, 'ImagePackedFile', ['packedfile']);
        }
      }
      if (packedPtr === 0n) continue;
      const pfBlock = reader.blocksByPtr.get(packedPtr);
      if (!pfBlock) continue;
      const byteSize = reader.readI32(pfBlock.dataOffset, 'PackedFile', ['size']) || 0;
      const dataPtr = reader.readPtr(pfBlock.dataOffset, 'PackedFile', ['data']);
      if (byteSize > 0 && byteSize <= 32 * 1024 * 1024 && dataPtr !== 0n && reader.blocksByPtr.has(dataPtr)) {
        const rawBlock = reader.blocksByPtr.get(dataPtr);
        const end = Math.min(rawBlock.dataOffset + byteSize, reader.u8.length);
        if (end > rawBlock.dataOffset) {
          map.set(imBlock.oldPtr, reader.u8.slice(rawBlock.dataOffset, end));
        }
      }
    }
    return map;
  }

  function findFirstImageInNodeTree(reader, ntPtr) {
    const ntBlock = reader.blocksByPtr.get(ntPtr);
    if (!ntBlock) return 0n;
    let nodePtr = reader.readPtr(ntBlock.dataOffset, 'bNodeTree', ['nodes', 'first']);
    let guard = 0;
    while (nodePtr !== 0n && guard++ < 128) {
      const nb = reader.blocksByPtr.get(nodePtr);
      if (!nb) break;
      const idPtr = reader.readPtr(nb.dataOffset, 'bNode', ['id']);
      if (idPtr !== 0n) {
        const target = reader.blocksByPtr.get(idPtr);
        if (target && target.code === 'IM') return idPtr;
      }
      nodePtr = reader.readPtr(nb.dataOffset, 'bNode', ['next']);
    }
    return 0n;
  }

  async function parseBlendBuffer(rawBytes, fileName, options = {}) {
    const tier = RAM_TIERS[options.ramTier] || RAM_TIERS.overFourGB;
    const fileSizeBytes = rawBytes.byteLength || rawBytes.length || 0;
    const fileSizeMB = fileSizeBytes / (1024 * 1024);
    const skipTextures = tier.id === 'fourGB' && options.strictGeometryOnlyOnLargeFiles !== false && fileSizeMB >= tier.geometryOnlyThresholdMB;

    const { bytes, compression } = await decompressBlendBytes(rawBytes);
    const reader = new BlendFileReader(bytes);

    // Materials
    const materials = [{
      name: 'Default_Clay',
      baseColor: [0.78, 0.78, 0.80, 1.0],
      metallic: 0.12,
      roughness: 0.45,
      emissive: [0, 0, 0],
      packedTextureBytes: null
    }];
    const matIndexByPtr = new Map();
    const packedImages = skipTextures ? new Map() : extractPackedImages(reader);

    for (const maBlock of (reader.blocksByCode.get('MA') || [])) {
      const name = stripIDPrefix(reader.readCString(maBlock.dataOffset, 'Material', ['id', 'name']) || 'Material');
      const r = reader.readF32(maBlock.dataOffset, 'Material', ['r']);
      const g = reader.readF32(maBlock.dataOffset, 'Material', ['g']);
      const b = reader.readF32(maBlock.dataOffset, 'Material', ['b']);
      const metallic = reader.readF32(maBlock.dataOffset, 'Material', ['metallic']);
      const roughness = reader.readF32(maBlock.dataOffset, 'Material', ['roughness']);

      let texBytes = null;
      if (!skipTextures) {
        const ntPtr = reader.readPtr(maBlock.dataOffset, 'Material', ['nodetree']);
        if (ntPtr !== 0n) {
          const imPtr = findFirstImageInNodeTree(reader, ntPtr);
          if (imPtr !== 0n && packedImages.has(imPtr)) texBytes = packedImages.get(imPtr);
        }
      }

      matIndexByPtr.set(maBlock.oldPtr, materials.length);
      materials.push({
        name,
        baseColor: [clamp01(r ?? 0.78), clamp01(g ?? 0.78), clamp01(b ?? 0.80), 1.0],
        metallic: clamp01(metallic ?? 0.1),
        roughness: Math.max(0.06, clamp01(roughness ?? 0.45)),
        emissive: [0, 0, 0],
        packedTextureBytes: texBytes
      });
    }

    const hierarchy = extractSceneHierarchies(reader);
    const worldMatrices = resolveWorldMatrices(reader);
    const meshes = [];
    const meshIndexByPtr = new Map();
    const objects = [];
    const objIdByPtr = new Map();
    const cameras = [];

    let accTris = 0;
    let cappedByRAMTier = false;
    const respectVis = options.respectViewportVisibility !== false;
    const fastFan = !!options.fastFanTriangulation;
    const evaluateModifiers = options.evaluateModifiers !== false;

    const activeSceneDef = hierarchy ? hierarchy.scenes[hierarchy.activeSceneIndex] : null;

    for (const obBlock of (reader.blocksByCode.get('OB') || [])) {
      const objName = stripIDPrefix(reader.readCString(obBlock.dataOffset, 'Object', ['id', 'name']) || 'Object');
      const obType = reader.readI16(obBlock.dataOffset, 'Object', ['type']) || 0;
      const dataPtr = reader.readPtr(obBlock.dataOffset, 'Object', ['data']);
      const restrictFlag = reader.readU8(obBlock.dataOffset, 'Object', ['visibility_flag'])
        ?? reader.readU8(obBlock.dataOffset, 'Object', ['restrictflag'])
        ?? 0;
      const monitorVisible = (restrictFlag & 1) === 0;
      const collName = activeSceneDef ? (activeSceneDef.objToCollName.get(obBlock.oldPtr) || 'Unlinked') : 'Scene Collection';
      const obmat = worldMatrices.get(obBlock.oldPtr)
        || new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
      const {
        diagnostics: mods,
        evaluatedModifiers: evalMods,
        mirrorAxes,
        arrayMods,
        modPlan
      } = extractModifiers(reader, obBlock, objName, evaluateModifiers);

      let objMatIdx = 0;
      const matSlotPtr = reader.readPtr(obBlock.dataOffset, 'Object', ['mat']);
      if (matSlotPtr !== 0n && reader.blocksByPtr.has(matSlotPtr)) {
        const sb = reader.blocksByPtr.get(matSlotPtr);
        const firstMat = reader.pointerSize === 8
          ? reader.readU64BigInt(sb.dataOffset)
          : BigInt(reader.dv.getUint32(sb.dataOffset, reader.le));
        if (matIndexByPtr.has(firstMat)) objMatIdx = matIndexByPtr.get(firstMat);
      }

      const objId = `obj_${objects.length}`;
      if (obType === 1) { // Mesh
        let meshIdx = null;
        if (dataPtr !== 0n) {
          const meshKey = `${dataPtr}_${modPlan.sig}`;
          if (meshIndexByPtr.has(meshKey)) {
            meshIdx = meshIndexByPtr.get(meshKey);
          } else if (reader.blocksByPtr.has(dataPtr)) {
            if (accTris < tier.maxTriangles) {
              const mesh = extractMesh(reader, reader.blocksByPtr.get(dataPtr), matIndexByPtr, fastFan, tier.maxTriangles - accTris, modPlan, tier);
              if (mesh) {
                accTris += mesh.triangleCount;
                meshIdx = meshes.length;
                meshes.push(mesh);
                meshIndexByPtr.set(meshKey, meshIdx);
              }
            } else {
              cappedByRAMTier = true;
            }
          }
        }

        // Build primary + zero-cost Mirror & Array modifier instances (sharing the same meshIdx!)
        const instanceTransforms = [obmat];
        for (const mir of mirrorAxes) {
          const axes = [];
          if (mir.x) axes.push([-1, 1, 1]);
          if (mir.y) axes.push([1, -1, 1]);
          if (mir.z) axes.push([1, 1, -1]);
          for (const [sx, sy, sz] of axes) {
            const curLen = instanceTransforms.length;
            const scaleM = new Float32Array([sx, 0, 0, 0, 0, sy, 0, 0, 0, 0, sz, 0, 0, 0, 0, 1]);
            for (let k = 0; k < curLen && instanceTransforms.length < 8; k++) {
              if (mir.mirrorObPtr && mir.mirrorObPtr !== 0n && worldMatrices.has(mir.mirrorObPtr)) {
                const mw = worldMatrices.get(mir.mirrorObPtr);
                const tx = mw[12], ty = mw[13], tz = mw[14];
                const tPos = new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, tx, ty, tz, 1]);
                const tNeg = new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -tx, -ty, -tz, 1]);
                const mirMat = mat4MulCol(tPos, mat4MulCol(scaleM, tNeg));
                instanceTransforms.push(mat4MulCol(mirMat, instanceTransforms[k]));
              } else {
                instanceTransforms.push(mat4MulCol(instanceTransforms[k], scaleM));
              }
            }
          }
        }

        if (arrayMods.length > 0 && meshIdx !== null) {
          const m = meshes[meshIdx];
          const dimX = m.boundsMax[0] - m.boundsMin[0];
          const dimY = m.boundsMax[1] - m.boundsMin[1];
          const dimZ = m.boundsMax[2] - m.boundsMin[2];
          for (const arr of arrayMods) {
            const dx = ((arr.offsetType & 2) ? dimX * arr.scale[0] : 0) + ((arr.offsetType & 1) ? arr.constant[0] : 0);
            const dy = ((arr.offsetType & 2) ? dimY * arr.scale[1] : 0) + ((arr.offsetType & 1) ? arr.constant[1] : 0);
            const dz = ((arr.offsetType & 2) ? dimZ * arr.scale[2] : 0) + ((arr.offsetType & 1) ? arr.constant[2] : 0);
            const curLen = instanceTransforms.length;
            for (let step = 1; step < arr.count && instanceTransforms.length < 64; step++) {
              const tMat = new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, dx * step, dy * step, dz * step, 1]);
              for (let k = 0; k < curLen && instanceTransforms.length < 64; k++) {
                instanceTransforms.push(mat4MulCol(instanceTransforms[k], tMat));
              }
            }
          }
        }

        if (meshIdx !== null && objMatIdx === 0) {
          objMatIdx = meshes[meshIdx].defaultMaterialIndex;
        }

        objIdByPtr.set(obBlock.oldPtr, objId);
        objects.push({
          id: objId,
          name: objName,
          collectionName: collName,
          kind: 'mesh',
          transform: obmat,
          instanceTransforms,
          meshIndex: meshIdx,
          materialIndex: objMatIdx,
          monitorVisible,
          selfVisible: monitorVisible,
          isVisible: monitorVisible,
          modifiers: mods,
          evaluatedModifiers: evalMods
        });
      } else if (obType === 11) { // Camera
        const px = obmat[12], py = obmat[13], pz = obmat[14];
        const fx = -obmat[8], fy = -obmat[9], fz = -obmat[10];
        const fl = Math.hypot(fx, fy, fz) || 1;
        cameras.push({
          name: objName,
          position: [px, py, pz],
          target: [px + (fx / fl) * 4, py + (fy / fl) * 4, pz + (fz / fl) * 4]
        });
        objIdByPtr.set(obBlock.oldPtr, objId);
        objects.push({
          id: objId,
          name: objName,
          collectionName: collName,
          kind: 'camera',
          transform: obmat,
          instanceTransforms: [obmat],
          meshIndex: null,
          materialIndex: 0,
          monitorVisible,
          selfVisible: monitorVisible,
          isVisible: monitorVisible,
          modifiers: [],
          evaluatedModifiers: []
        });
      } else if (obType === 10) { // Light
        objIdByPtr.set(obBlock.oldPtr, objId);
        objects.push({
          id: objId,
          name: objName,
          collectionName: collName,
          kind: 'light',
          transform: obmat,
          instanceTransforms: [obmat],
          meshIndex: null,
          materialIndex: 0,
          monitorVisible,
          selfVisible: monitorVisible,
          isVisible: monitorVisible,
          modifiers: [],
          evaluatedModifiers: []
        });
      }
    }

    // Build clean Scenes + Collection Trees with per-Scene ViewLayer Eye visibility
    let sceneDefs;
    let activeSceneIndex = 0;
    if (hierarchy && hierarchy.scenes.length > 0) {
      activeSceneIndex = hierarchy.activeSceneIndex;
      sceneDefs = hierarchy.scenes.map((sc) => {
        const selfVisByObjId = {};
        for (const obj of objects) selfVisByObjId[obj.id] = obj.monitorVisible;

        for (const [obPtr, bFlag] of sc.baseFlagByObjPtr.entries()) {
          const oid = objIdByPtr.get(obPtr);
          if (!oid) continue;
          // BASE_HIDDEN = 256 (Outliner Eye icon); BASE_VISIBLE_DEPSGRAPH = 4
          const eyeHidden = (bFlag & 256) !== 0;
          const objRef = objects.find(o => o.id === oid);
          const monOk = objRef ? objRef.monitorVisible : true;
          selfVisByObjId[oid] = respectVis ? (monOk && !eyeHidden) : true;
        }

        const collections = sc.collections.map((c) => {
          const memberIds = [];
          for (const ptr of c.memberPtrs) {
            const oid = objIdByPtr.get(ptr);
            if (oid && !memberIds.includes(oid)) memberIds.push(oid);
          }
          return {
            id: c.id,
            name: c.name,
            parentId: c.parentId,
            depth: c.depth,
            isVisible: respectVis ? c.isVisible : true,
            isExcluded: c.isExcluded,
            isCollapsed: c.isCollapsed,
            objectIds: memberIds
          };
        });

        return {
          id: sc.id,
          name: sc.name,
          collections,
          selfVisByObjId
        };
      });
    } else {
      // Minimal synthetic .blend without SC blocks (e.g. sample_test.blend)
      const selfVisByObjId = {};
      for (const o of objects) selfVisByObjId[o.id] = o.monitorVisible;
      sceneDefs = [{
        id: 'scene_0',
        name: 'Scene',
        collections: [{
          id: 'sc0_c0',
          name: 'Scene Collection',
          parentId: null,
          depth: 0,
          isVisible: true,
          isExcluded: false,
          isCollapsed: false,
          objectIds: objects.map(o => o.id)
        }],
        selfVisByObjId
      }];
    }

    const parsed = {
      metadata: {
        fileName: fileName || 'scene.blend',
        fileSizeBytes,
        blenderVersion: reader.blenderVersion,
        compressionKind: compression,
        pointerSize: reader.pointerSize,
        isLargeFormat50: reader.isLargeFormat50,
        cappedByRAMTier,
        texturesSkippedFor4GB: skipTextures
      },
      meshes,
      materials,
      objects,
      cameras,
      scenes: sceneDefs,
      activeSceneIndex,
      unappliedModifiers: [],
      evaluatedModifiers: [],
      sceneBoundsMin: [-1.5, -1.5, -1.5],
      sceneBoundsMax: [ 1.5,  1.5,  1.5]
    };

    applyHierarchyVisibility(parsed);
    return parsed;
  }

  /**
   * Computes exact effective visibility (`obj.isVisible`) for every object from:
   *  1) Active Scene membership (excludes unlinked orphan objects)
   *  2) Ancestor Collection chain Eye/Monitor/Exclude visibility
   *  3) Object's own Eye/Monitor state (`selfVisByObjId[obj.id]`)
   * Also refreshes active scene bounds and modifier diagnostics!
   */
  function applyHierarchyVisibility(parsed) {
    const sc = parsed.scenes && parsed.scenes[parsed.activeSceneIndex];
    if (!sc) return;

    const collById = new Map();
    for (const c of sc.collections) collById.set(c.id, c);

    const collEffectiveVis = new Map();
    function isCollChainVisible(cid) {
      if (collEffectiveVis.has(cid)) return collEffectiveVis.get(cid);
      const c = collById.get(cid);
      if (!c) return false;
      const ok = c.isVisible && (c.parentId ? isCollChainVisible(c.parentId) : true);
      collEffectiveVis.set(cid, ok);
      return ok;
    }

    // Object can be linked into one or more collections: visible if ANY containing collection chain is visible AND object itself is visible
    const objInVisibleCollection = new Set();
    const objLinkedInScene = new Set();
    const objPrimaryCollName = new Map();
    for (const c of sc.collections) {
      const cVis = isCollChainVisible(c.id);
      for (const oid of c.objectIds) {
        objLinkedInScene.add(oid);
        if (!objPrimaryCollName.has(oid)) objPrimaryCollName.set(oid, c.name);
        if (cVis) objInVisibleCollection.add(oid);
      }
    }

    const visMin = [Infinity, Infinity, Infinity];
    const visMax = [-Infinity, -Infinity, -Infinity];
    const allMin = [Infinity, Infinity, Infinity];
    const allMax = [-Infinity, -Infinity, -Infinity];
    const unappliedModifiers = [];
    const evaluatedModifiers = [];

    function expand(lo, hi, mat, tMin, tMax) {
      for (let cx = 0; cx < 2; cx++) for (let cy = 0; cy < 2; cy++) for (let cz = 0; cz < 2; cz++) {
        const x = cx ? hi[0] : lo[0], y = cy ? hi[1] : lo[1], z = cz ? hi[2] : lo[2];
        const wx = mat[0] * x + mat[4] * y + mat[8] * z + mat[12];
        const wy = mat[1] * x + mat[5] * y + mat[9] * z + mat[13];
        const wz = mat[2] * x + mat[6] * y + mat[10] * z + mat[14];
        if (wx < tMin[0]) tMin[0] = wx; if (wx > tMax[0]) tMax[0] = wx;
        if (wy < tMin[1]) tMin[1] = wy; if (wy > tMax[1]) tMax[1] = wy;
        if (wz < tMin[2]) tMin[2] = wz; if (wz > tMax[2]) tMax[2] = wz;
      }
    }

    for (const obj of parsed.objects) {
      const linked = objLinkedInScene.has(obj.id);
      const selfVis = sc.selfVisByObjId[obj.id] !== false;
      obj.selfVisible = selfVis;
      obj.inActiveScene = linked;
      if (objPrimaryCollName.has(obj.id)) obj.collectionName = objPrimaryCollName.get(obj.id);
      obj.isVisible = linked && objInVisibleCollection.has(obj.id) && selfVis;

      if (obj.isVisible) {
        if (obj.modifiers) unappliedModifiers.push(...obj.modifiers);
        if (obj.evaluatedModifiers) evaluatedModifiers.push(...obj.evaluatedModifiers);
      }

      if (obj.meshIndex !== null && parsed.meshes[obj.meshIndex]) {
        const m = parsed.meshes[obj.meshIndex];
        const xforms = obj.instanceTransforms || [obj.transform];
        for (const mat of xforms) {
          if (linked) expand(m.boundsMin, m.boundsMax, mat, allMin, allMax);
          if (obj.isVisible) expand(m.boundsMin, m.boundsMax, mat, visMin, visMax);
        }
      }
    }

    parsed.unappliedModifiers = unappliedModifiers;
    parsed.evaluatedModifiers = evaluatedModifiers;
    parsed.sceneBoundsMin = Number.isFinite(visMin[0]) ? visMin : (Number.isFinite(allMin[0]) ? allMin : [-1.5, -1.5, -1.5]);
    parsed.sceneBoundsMax = Number.isFinite(visMax[0]) ? visMax : (Number.isFinite(allMax[0]) ? allMax : [ 1.5,  1.5,  1.5]);
  }

  // MARK: - Built-in Studio Demo Scene

  function buildParametricMesh(name, uSteps, vSteps, defaultMaterialIndex, surfaceFn) {
    const vertsPerRow = vSteps + 1;
    const vertCount = (uSteps + 1) * vertsPerRow;
    const positions = new Float32Array(vertCount * 3);
    const normals = new Float32Array(vertCount * 3);
    const uvs = new Float32Array(vertCount * 2);
    const grid = [];

    for (let iu = 0; iu <= uSteps; iu++) {
      const u = (iu / uSteps) * Math.PI * 2;
      const row = [];
      for (let iv = 0; iv <= vSteps; iv++) {
        const v = (iv / vSteps) * Math.PI * 2;
        row.push(surfaceFn(u, v));
      }
      grid.push(row);
    }

    const bMin = [Infinity, Infinity, Infinity];
    const bMax = [-Infinity, -Infinity, -Infinity];
    for (let iu = 0; iu <= uSteps; iu++) {
      for (let iv = 0; iv <= vSteps; iv++) {
        const idx = iu * vertsPerRow + iv;
        const p0 = grid[iu][iv];
        const pu = grid[(iu + 1) % uSteps][iv];
        const pv = grid[iu][(iv + 1) % vSteps];
        const dux = pu[0] - p0[0], duy = pu[1] - p0[1], duz = pu[2] - p0[2];
        const dvx = pv[0] - p0[0], dvy = pv[1] - p0[1], dvz = pv[2] - p0[2];
        let nx = duy * dvz - duz * dvy, ny = duz * dvx - dux * dvz, nz = dux * dvy - duy * dvx;
        const nl = Math.hypot(nx, ny, nz) || 1;
        nx /= nl; ny /= nl; nz /= nl;

        positions[idx * 3] = p0[0]; positions[idx * 3 + 1] = p0[1]; positions[idx * 3 + 2] = p0[2];
        normals[idx * 3] = nx; normals[idx * 3 + 1] = ny; normals[idx * 3 + 2] = nz;
        uvs[idx * 2] = iu / uSteps; uvs[idx * 2 + 1] = iv / vSteps;

        if (p0[0] < bMin[0]) bMin[0] = p0[0]; if (p0[0] > bMax[0]) bMax[0] = p0[0];
        if (p0[1] < bMin[1]) bMin[1] = p0[1]; if (p0[1] > bMax[1]) bMax[1] = p0[1];
        if (p0[2] < bMin[2]) bMin[2] = p0[2]; if (p0[2] > bMax[2]) bMax[2] = p0[2];
      }
    }

    const triIndices = new Uint16Array(uSteps * vSteps * 6);
    let ptr = 0;
    for (let iu = 0; iu < uSteps; iu++) {
      for (let iv = 0; iv < vSteps; iv++) {
        const a = iu * vertsPerRow + iv;
        const b = (iu + 1) * vertsPerRow + iv;
        const c = (iu + 1) * vertsPerRow + (iv + 1);
        const d = iu * vertsPerRow + (iv + 1);
        triIndices[ptr++] = a; triIndices[ptr++] = b; triIndices[ptr++] = c;
        triIndices[ptr++] = a; triIndices[ptr++] = c; triIndices[ptr++] = d;
      }
    }

    return {
      name,
      positions,
      normals,
      uvs,
      indices: triIndices,
      boundsMin: bMin,
      boundsMax: bMax,
      defaultMaterialIndex,
      vertexCount: vertCount,
      triangleCount: triIndices.length / 3
    };
  }

  function makeBuiltInStudioScene() {
    const knot = buildParametricMesh('Gyro_Knot_Core', 160, 28, 0, (u, v) => {
      const pu = 2 * u, qu = 3 * u;
      const r = 0.62 + 0.25 * Math.cos(qu);
      const x = r * Math.cos(pu), y = r * Math.sin(pu), z = 0.32 * Math.sin(qu) + 0.14;
      const du = 0.002;
      const pu2 = 2 * (u + du), qu2 = 3 * (u + du);
      const r2 = 0.62 + 0.25 * Math.cos(qu2);
      let tx = r2 * Math.cos(pu2) - x, ty = r2 * Math.sin(pu2) - y, tz = 0.32 * Math.sin(qu2) + 0.14 - z;
      const tl = Math.hypot(tx, ty, tz) || 1;
      tx /= tl; ty /= tl; tz /= tl;
      const rl = Math.hypot(x, y, z - 0.14) || 1;
      let rx = x / rl, ry = y / rl, rz = (z - 0.14) / rl;
      const dot = rx * tx + ry * ty + rz * tz;
      let nx = rx - dot * tx, ny = ry - dot * ty, nz = rz - dot * tz;
      const nl = Math.hypot(nx, ny, nz) || 1;
      nx /= nl; ny /= nl; nz /= nl;
      const bx = ty * nz - tz * ny, by = tz * nx - tx * nz, bz = tx * ny - ty * nx;
      const tr = 0.175 + 0.015 * Math.cos(v * 6);
      const cv = Math.cos(v), sv = Math.sin(v);
      return [x + tr * (cv * nx + sv * bx), y + tr * (cv * ny + sv * by), z + tr * (cv * nz + sv * bz)];
    });

    const gimbal = buildParametricMesh('Outer_Gimbal_Ring', 96, 20, 1, (u, v) => {
      const R = 1.26, r = 0.065;
      const x0 = (R + r * Math.cos(v)) * Math.cos(u);
      const y0 = (R + r * Math.cos(v)) * Math.sin(u);
      const z0 = r * Math.sin(v) * 1.45;
      const a = 0.48, b = 0.32;
      const y1 = y0 * Math.cos(a) - z0 * Math.sin(a);
      const z1 = y0 * Math.sin(a) + z0 * Math.cos(a);
      return [x0 * Math.cos(b) + z1 * Math.sin(b), y1, -x0 * Math.sin(b) + z1 * Math.cos(b) + 0.12];
    });

    const orb = buildParametricMesh('Blender_Core_Orb', 48, 26, 2, (u, v) => {
      const th = v * 0.5, R = 0.33;
      return [R * Math.sin(th) * Math.cos(u), R * Math.sin(th) * Math.sin(u), R * Math.cos(th) + 0.14];
    });

    const pedestal = buildParametricMesh('Pedestal_Ring', 72, 14, 3, (u, v) => {
      const R = 0.84, r = 0.042;
      return [(R + r * Math.cos(v)) * Math.cos(u), (R + r * Math.cos(v)) * Math.sin(u), -0.96 + r * Math.sin(v) * 0.7];
    });

    const ident = () => new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
    const sampleMods = [
      { objectName: 'Gyro_Knot_Core', modifierName: 'Subdivision', modifierType: 'Subsurf' },
      { objectName: 'Gyro_Knot_Core', modifierName: 'WeightedNormal', modifierType: 'WeightedNormal' }
    ];

    return {
      metadata: {
        fileName: 'studio_gyro_demo.blend',
        fileSizeBytes: 1420000,
        blenderVersion: '4.3',
        compressionKind: 'Built-In Studio Demo',
        pointerSize: 8,
        isLargeFormat50: false,
        cappedByRAMTier: false,
        texturesSkippedFor4GB: false
      },
      meshes: [knot, gimbal, orb, pedestal],
      materials: [
        { name: 'Brushed_Silver_PBR', baseColor: [0.84, 0.84, 0.86, 1], metallic: 0.85, roughness: 0.22, emissive: [0, 0, 0], packedTextureBytes: null },
        { name: 'Anodized_Obsidian', baseColor: [0.20, 0.20, 0.22, 1], metallic: 0.78, roughness: 0.30, emissive: [0, 0, 0], packedTextureBytes: null },
        { name: 'Blender_Orange_Core', baseColor: [0.918, 0.463, 0.0, 1], metallic: 0.25, roughness: 0.18, emissive: [0.20, 0.07, 0.0], packedTextureBytes: null },
        { name: 'Matte_Steel', baseColor: [0.42, 0.42, 0.44, 1], metallic: 0.70, roughness: 0.36, emissive: [0, 0, 0], packedTextureBytes: null }
      ],
      objects: [
        { id: 'obj_0', name: 'Gyro_Knot_Core', collectionName: 'Hero_Asset', kind: 'mesh', transform: ident(), instanceTransforms: [ident()], meshIndex: 0, materialIndex: 0, selfVisible: true, isVisible: true, inActiveScene: true, modifiers: sampleMods, evaluatedModifiers: [] },
        { id: 'obj_1', name: 'Outer_Gimbal_Ring', collectionName: 'Hero_Asset', kind: 'mesh', transform: ident(), instanceTransforms: [ident()], meshIndex: 1, materialIndex: 1, selfVisible: true, isVisible: true, inActiveScene: true, modifiers: [], evaluatedModifiers: [] },
        { id: 'obj_2', name: 'Blender_Core_Orb', collectionName: 'Hero_Asset', kind: 'mesh', transform: ident(), instanceTransforms: [ident()], meshIndex: 2, materialIndex: 2, selfVisible: true, isVisible: true, inActiveScene: true, modifiers: [], evaluatedModifiers: [] },
        { id: 'obj_3', name: 'Pedestal_Ring', collectionName: 'Hero_Asset', kind: 'mesh', transform: ident(), instanceTransforms: [ident()], meshIndex: 3, materialIndex: 3, selfVisible: true, isVisible: true, inActiveScene: true, modifiers: [], evaluatedModifiers: [] },
        { id: 'obj_4', name: 'Studio_Cam_01', collectionName: 'Studio_Rig', kind: 'camera', transform: ident(), instanceTransforms: [ident()], meshIndex: null, materialIndex: 0, selfVisible: true, isVisible: true, inActiveScene: true, modifiers: [], evaluatedModifiers: [] }
      ],
      cameras: [
        { name: 'Studio_Cam_01', position: [3.0, -3.4, 1.6], target: [0, 0, 0.05] }
      ],
      scenes: [{
        id: 'scene_0',
        name: 'Studio Scene',
        collections: [
          { id: 'sc0_c0', name: 'Scene Collection', parentId: null, depth: 0, isVisible: true, isExcluded: false, isCollapsed: false, objectIds: [] },
          { id: 'sc0_c1', name: 'Hero_Asset', parentId: 'sc0_c0', depth: 1, isVisible: true, isExcluded: false, isCollapsed: false, objectIds: ['obj_0', 'obj_1', 'obj_2', 'obj_3'] },
          { id: 'sc0_c2', name: 'Studio_Rig', parentId: 'sc0_c0', depth: 1, isVisible: true, isExcluded: false, isCollapsed: false, objectIds: ['obj_4'] }
        ],
        selfVisByObjId: { obj_0: true, obj_1: true, obj_2: true, obj_3: true, obj_4: true }
      }],
      activeSceneIndex: 0,
      unappliedModifiers: sampleMods,
      evaluatedModifiers: [],
      sceneBoundsMin: [-1.35, -1.35, -1.0],
      sceneBoundsMax: [1.35, 1.35, 1.0]
    };
  }

  // MARK: - Client-Side Binary glTF (.glb) Exporter (for sharing / AR / Nomad Sculpt)

  function exportSceneToGLB(scene) {
    const chunks = [];
    let byteOffset = 0;
    const bufferViews = [];
    const accessors = [];
    const gltfMeshes = [];
    const gltfNodes = [];
    const gltfMaterials = scene.materials.map(m => ({
      name: m.name,
      pbrMetallicRoughness: {
        baseColorFactor: m.baseColor,
        metallicFactor: m.metallic,
        roughnessFactor: m.roughness
      },
      emissiveFactor: m.emissive
    }));

    function pushBuffer(typedArr, target) {
      const pad = (4 - (byteOffset % 4)) % 4;
      if (pad > 0) {
        chunks.push(new Uint8Array(pad));
        byteOffset += pad;
      }
      const bytes = new Uint8Array(typedArr.buffer, typedArr.byteOffset, typedArr.byteLength);
      const viewIdx = bufferViews.length;
      bufferViews.push({ buffer: 0, byteOffset, byteLength: bytes.byteLength, target });
      chunks.push(bytes);
      byteOffset += bytes.byteLength;
      return viewIdx;
    }

    // Blender Z-up -> glTF Y-up conversion root node (-90 deg around X)
    const childNodeIndices = [];
    for (const obj of scene.objects) {
      if (!obj.isVisible || obj.meshIndex === null) continue;
      const m = scene.meshes[obj.meshIndex];
      if (!m) continue;

      const posView = pushBuffer(m.positions, 34962);
      const posAcc = accessors.length;
      accessors.push({
        bufferView: posView, componentType: 5126, count: m.vertexCount, type: 'VEC3',
        min: m.boundsMin, max: m.boundsMax
      });

      const normView = pushBuffer(m.normals, 34962);
      const normAcc = accessors.length;
      accessors.push({ bufferView: normView, componentType: 5126, count: m.vertexCount, type: 'VEC3' });

      const idxView = pushBuffer(m.indices, 34963);
      const idxAcc = accessors.length;
      accessors.push({
        bufferView: idxView,
        componentType: m.indices instanceof Uint16Array ? 5123 : 5125,
        count: m.indices.length,
        type: 'SCALAR'
      });

      const meshIdx = gltfMeshes.length;
      gltfMeshes.push({
        name: m.name,
        primitives: [{
          attributes: { POSITION: posAcc, NORMAL: normAcc },
          indices: idxAcc,
          material: Math.min(obj.materialIndex, gltfMaterials.length - 1)
        }]
      });

      const nodeIdx = gltfNodes.length;
      gltfNodes.push({ name: obj.name, mesh: meshIdx, matrix: Array.from(obj.transform) });
      childNodeIndices.push(nodeIdx);
    }

    const rootIdx = gltfNodes.length;
    gltfNodes.push({
      name: 'Blender_ZUp_Root',
      rotation: [-Math.SQRT1_2, 0, 0, Math.SQRT1_2],
      children: childNodeIndices
    });

    const binPad = (4 - (byteOffset % 4)) % 4;
    if (binPad > 0) { chunks.push(new Uint8Array(binPad)); byteOffset += binPad; }

    const gltf = {
      asset: { version: '2.0', generator: 'Blend View Web' },
      scene: 0,
      scenes: [{ nodes: [rootIdx] }],
      nodes: gltfNodes,
      meshes: gltfMeshes,
      materials: gltfMaterials,
      buffers: [{ byteLength: byteOffset }],
      bufferViews,
      accessors
    };

    const enc = new TextEncoder();
    let jsonBytes = enc.encode(JSON.stringify(gltf));
    const jsonPad = (4 - (jsonBytes.length % 4)) % 4;
    if (jsonPad > 0) {
      const padded = new Uint8Array(jsonBytes.length + jsonPad);
      padded.set(jsonBytes);
      padded.fill(0x20, jsonBytes.length); // space padding per GLB spec
      jsonBytes = padded;
    }

    const totalLen = 12 + 8 + jsonBytes.length + 8 + byteOffset;
    const out = new Uint8Array(totalLen);
    const dv = new DataView(out.buffer);
    dv.setUint32(0, 0x46546C67, true); // 'glTF'
    dv.setUint32(4, 2, true);
    dv.setUint32(8, totalLen, true);
    dv.setUint32(12, jsonBytes.length, true);
    dv.setUint32(16, 0x4E4F534A, true); // 'JSON'
    out.set(jsonBytes, 20);
    const binHeaderOff = 20 + jsonBytes.length;
    dv.setUint32(binHeaderOff, byteOffset, true);
    dv.setUint32(binHeaderOff + 4, 0x004E4942, true); // 'BIN\0'
    let cursor = binHeaderOff + 8;
    for (const c of chunks) { out.set(c, cursor); cursor += c.length; }
    return out;
  }

  return {
    RAM_TIERS,
    detectDefaultRAMTier,
    decompressBlendBytes,
    BlendFileReader,
    parseBlendBuffer,
    applyHierarchyVisibility,
    makeBuiltInStudioScene,
    exportSceneToGLB
  };
});
