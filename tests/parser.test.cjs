'use strict';
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

const BlendParser = require('../web/blend-parser.js');

async function run() {
  const samplePath = path.resolve(__dirname, '..', 'sample_test.blend');
  assert(fs.existsSync(samplePath), 'sample_test.blend must exist (run scripts/generate_sample_blend.py)');
  const rawBytes = fs.readFileSync(samplePath);

  // 1) Uncompressed Blender 4.3 CustomData .blend (base cage without modifiers)
  const sceneBase = await BlendParser.parseBlendBuffer(rawBytes, 'sample_test.blend', { ramTier: 'overFourGB', evaluateModifiers: false });
  assert.strictEqual(sceneBase.metadata.blenderVersion, '4.3');
  assert.strictEqual(sceneBase.metadata.compressionKind, 'Uncompressed');
  assert.strictEqual(sceneBase.meshes.length, 1);
  assert.strictEqual(sceneBase.meshes[0].vertexCount, 8);
  assert.strictEqual(sceneBase.meshes[0].triangleCount, 12); // 6 quads -> 12 triangles
  assert.strictEqual(sceneBase.objects.length, 1);
  assert.strictEqual(sceneBase.objects[0].name, 'Sample_Cube');
  assert.strictEqual(sceneBase.unappliedModifiers.length, 1);
  assert.strictEqual(sceneBase.unappliedModifiers[0].modifierType, 'Subsurf');
  // Material baseColor should be Blender Orange (~0.918, 0.463, 0)
  const mat = sceneBase.materials[sceneBase.objects[0].materialIndex];
  assert(Math.abs(mat.baseColor[0] - 0.918) < 0.01, 'Expected Blender Orange R');
  assert(Math.abs(mat.baseColor[1] - 0.463) < 0.01, 'Expected Blender Orange G');
  console.log('✓ Test 1: Uncompressed Blender 4.3 CustomData + Base Cage + Material OK');

  // 1b) Live Catmull-Clark Subdivision Surface evaluation (6 quads -> 24 quads -> 48 triangles)
  const sceneSubdiv = await BlendParser.parseBlendBuffer(rawBytes, 'sample_test.blend', { ramTier: 'overFourGB', evaluateModifiers: true });
  assert.strictEqual(sceneSubdiv.meshes[0].triangleCount, 48, 'Expected L1 Catmull-Clark Subsurf = 48 triangles');
  assert.strictEqual(sceneSubdiv.evaluatedModifiers.length, 1);
  console.log('✓ Test 1b: Live Catmull-Clark Subsurf Modifier Evaluation (12 -> 48 tris) OK');

  // 2) Gzip-compressed .blend
  const gzBytes = zlib.gzipSync(rawBytes);
  const sceneGz = await BlendParser.parseBlendBuffer(gzBytes, 'sample_gz.blend', { ramTier: 'fourGB', evaluateModifiers: false });
  assert.strictEqual(sceneGz.metadata.compressionKind, 'Gzip (zlib)');
  assert.strictEqual(sceneGz.meshes[0].triangleCount, 12);
  console.log('✓ Test 2: Gzip-compressed .blend decompression & parsing OK');

  // 3) Built-in studio demo scene + GLB export verification
  const demo = BlendParser.makeBuiltInStudioScene();
  assert(demo.meshes.length === 4);
  const glb = BlendParser.exportSceneToGLB(demo);
  const dv = new DataView(glb.buffer, glb.byteOffset, glb.byteLength);
  assert.strictEqual(dv.getUint32(0, true), 0x46546C67, 'GLB magic must be glTF');
  assert.strictEqual(dv.getUint32(4, true), 2, 'GLB version must be 2');
  assert.strictEqual(dv.getUint32(8, true), glb.byteLength, 'GLB total length header mismatch');
  console.log(`✓ Test 3: Built-in Studio Scene & GLB Export (${glb.byteLength} bytes) OK`);

  // 4) RAM Tier definitions (<= 4 GB vs > 4 GB)
  assert.strictEqual(BlendParser.RAM_TIERS.fourGB.safeMemoryCapMB, 1800);
  assert(BlendParser.RAM_TIERS.fourGB.maxTriangles < BlendParser.RAM_TIERS.overFourGB.maxTriangles);
  console.log('✓ Test 4: 4 GB vs > 4 GB RAM Tier budgets verified');

  console.log('\nAll Blend View Web Parser regression tests PASSED!');
}

run().catch((err) => {
  console.error(err);
  process.exit(1);
});
