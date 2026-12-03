(function () {
  'use strict';

  const { RAM_TIERS, detectDefaultRAMTier, parseBlendBuffer, applyHierarchyVisibility, makeBuiltInStudioScene, exportSceneToGLB } = window.BlendParser;

  const MATCAP_NAMES = ['Matte Clay', 'Studio Silver', 'Obsidian', 'Zebra Check'];

  const detectedTier = detectDefaultRAMTier();
  const initialTierCfg = RAM_TIERS[detectedTier];

  const settings = {
    ramTier: detectedTier,
    strictGeometryOnlyOnLargeFiles: detectedTier === 'fourGB',
    maxTextureResolution: initialTierCfg.defaultMaxTextureSize,
    shadingMode: 'material',
    matCapPreset: 1,
    environmentIntensity: 1.0,
    wireframeOverlay: false,
    backfaceCulling: false,
    showGridAndAxes: true,
    evaluateModifiers: true,
    orbitStyle: 'turntable',
    orbitSensitivity: 1.0,
    invertZoom: false
  };

  let currentScene = makeBuiltInStudioScene();
  let lastRawFileBuffer = null;
  let lastRawFileName = null;
  let cameraCycleIndex = 0;
  let showSceneCard = false;
  let showSettings = false;
  let isZenMode = false;

  const $ = (id) => document.getElementById(id);
  const canvas = $('viewport');

  const renderer = new window.BlendWebGLRenderer(canvas, settings, ({ fps, gpuMB }) => {
    const triStr = formatCount(countVisibleTriangles(currentScene));
    $('fileMeta').textContent = `Blender ${currentScene.metadata.blenderVersion} · ${triStr} Tris · ${fps} fps`;
    updateMemoryUI(gpuMB);
  });

  renderer.uploadScene(currentScene);
  renderer.start();

  // MARK: - Formatting & Memory UI

  function formatCount(n) {
    if (n >= 1e6) return (n / 1e6).toFixed(2) + 'M';
    if (n >= 1e3) return (n / 1e3).toFixed(1) + 'K';
    return String(n);
  }

  function countVisibleTriangles(scene) {
    let total = 0;
    for (const o of scene.objects) {
      if (o.isVisible && o.meshIndex !== null && scene.meshes[o.meshIndex]) {
        const instCount = (o.instanceTransforms && o.instanceTransforms.length) || 1;
        total += scene.meshes[o.meshIndex].triangleCount * instCount;
      }
    }
    return total;
  }

  function updateMemoryUI(gpuMB) {
    const tier = RAM_TIERS[settings.ramTier];
    const capMB = tier.safeMemoryCapMB;
    const jsHeapMB = (performance && performance.memory)
      ? Math.round(performance.memory.usedJSHeapSize / (1024 * 1024))
      : 0;
    const usedMB = Math.max(1, gpuMB + jsHeapMB);
    const pct = Math.min(100, Math.max(4, (usedMB / capMB) * 100));

    $('ramTierLabel').textContent = `RAM Guard (${tier.shortBadge})`;
    $('ramFootprintPill').textContent = `${usedMB} MB / ${(capMB / 1024).toFixed(1)} GB`;
    $('memBarLabel').textContent = `${usedMB} MB / ${capMB.toLocaleString()} MB Cap`;
    $('memBarFill').style.width = `${pct}%`;
  }

  function showToast(msg) {
    $('toastText').textContent = msg;
    $('toast').classList.remove('hidden');
  }

  // MARK: - Scene UI Sync

  function syncSceneUI() {
    $('fileName').textContent = currentScene.metadata.fileName;
    const triStr = formatCount(countVisibleTriangles(currentScene));
    $('fileMeta').textContent = `Blender ${currentScene.metadata.blenderVersion} · ${triStr} Tris · ${renderer.currentFPS} fps`;

    // Cameras
    $('camLabel').textContent = currentScene.cameras.length > 0
      ? currentScene.cameras[cameraCycleIndex % currentScene.cameras.length].name
      : 'Default';

    // Warning dot
    const hasWarn = currentScene.unappliedModifiers.length > 0 || currentScene.metadata.cappedByRAMTier;
    $('warnDot').classList.toggle('hidden', !hasWarn);

    // Multi-Scene Selector (shown whenever .blend contains > 1 Scene)
    const scenes = currentScene.scenes || [];
    const activeSc = scenes[currentScene.activeSceneIndex] || null;
    const scRow = $('sceneSelectorRow');
    if (scenes.length > 1) {
      scRow.classList.remove('hidden');
      const sel = $('selActiveScene');
      sel.innerHTML = scenes.map((s, i) => `<option value="${i}" ${i === currentScene.activeSceneIndex ? 'selected' : ''}>${escapeHtml(s.name)}</option>`).join('');
    } else {
      scRow.classList.add('hidden');
    }

    // Hierarchical Collection & Object Outliner (matches Blender Eye + Collection visibility)
    const visibleObjs = currentScene.objects.filter(o => o.isVisible).length;
    const linkedObjs = currentScene.objects.filter(o => o.inActiveScene !== false).length;
    $('sceneCount').textContent = `${visibleObjs}/${linkedObjs} visible`;

    const listEl = $('layerList');
    listEl.innerHTML = '';

    const objById = new Map(currentScene.objects.map(o => [o.id, o]));
    if (activeSc && activeSc.collections.length > 0) {
      const collById = new Map(activeSc.collections.map(c => [c.id, c]));
      const isCollChainVisible = (cid) => {
        const c = collById.get(cid);
        if (!c) return true;
        return c.isVisible && (c.parentId ? isCollChainVisible(c.parentId) : true);
      };
      const isParentCollapsed = (cid) => {
        let cur = collById.get(cid);
        while (cur && cur.parentId) {
          const p = collById.get(cur.parentId);
          if (p && p.isCollapsed) return true;
          cur = p;
        }
        return false;
      };

      for (const coll of activeSc.collections) {
        if (isParentCollapsed(coll.id)) continue;
        // Skip empty root Scene Collection header if it has child collections and no direct objects
        const hasChildColls = activeSc.collections.some(c => c.parentId === coll.id);
        if (coll.depth === 0 && coll.objectIds.length === 0 && hasChildColls) continue;

        const chainVis = isCollChainVisible(coll.id);
        const displayDepth = Math.max(0, coll.depth - (activeSc.collections[0].depth === 0 && activeSc.collections[0].objectIds.length === 0 ? 1 : 0));

        const cRow = document.createElement('div');
        cRow.className = 'coll-row' + (chainVis ? '' : ' dimmed');
        cRow.style.marginLeft = `${displayDepth * 12}px`;
        cRow.innerHTML = `
          <div class="coll-left">
            <span class="coll-chev">${coll.isCollapsed ? '&#9656;' : '&#9662;'}</span>
            <span style="color:${chainVis ? 'var(--accent)' : 'var(--text-muted)'};">&#9707;</span>
            <span class="coll-name" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap;"></span>
          </div>
          <button class="eye-btn ${coll.isVisible ? '' : 'off'}" title="Toggle Collection visibility">${coll.isVisible ? '&#128065;' : '&#10005;'}</button>
        `;
        cRow.querySelector('.coll-name').textContent = coll.name;
        cRow.addEventListener('click', (e) => {
          if (e.target.closest('.eye-btn')) return;
          coll.isCollapsed = !coll.isCollapsed;
          syncSceneUI();
        });
        cRow.querySelector('.eye-btn').addEventListener('click', (e) => {
          e.stopPropagation();
          coll.isVisible = !coll.isVisible;
          applyHierarchyVisibility(currentScene);
          syncSceneUI();
        });
        listEl.appendChild(cRow);

        if (!coll.isCollapsed) {
          for (const oid of coll.objectIds) {
            const obj = objById.get(oid);
            if (!obj) continue;
            const row = document.createElement('div');
            row.className = 'layer-row'
              + (renderer.selectedObjectId === obj.id ? ' selected' : '')
              + (obj.isVisible ? '' : ' dimmed');
            row.style.marginLeft = `${(displayDepth + 1) * 12}px`;
            const icon = obj.kind === 'camera' ? '&#9673;' : obj.kind === 'light' ? '&#9728;' : '&#9651;';

            row.innerHTML = `
              <div class="layer-left">
                <div class="layer-badge">${icon}</div>
                <div class="layer-name"></div>
              </div>
              <button class="eye-btn ${obj.selfVisible ? '' : 'off'}" title="Toggle Object visibility">${obj.selfVisible ? '&#128065;' : '&#10005;'}</button>
            `;
            row.querySelector('.layer-name').textContent = obj.name;

            row.addEventListener('click', (e) => {
              if (e.target.closest('.eye-btn')) return;
              renderer.selectedObjectId = (renderer.selectedObjectId === obj.id) ? null : obj.id;
              syncSceneUI();
            });
            row.querySelector('.eye-btn').addEventListener('click', (e) => {
              e.stopPropagation();
              activeSc.selfVisByObjId[obj.id] = !obj.selfVisible;
              applyHierarchyVisibility(currentScene);
              syncSceneUI();
            });
            listEl.appendChild(row);
          }
        }
      }
    }

    // Modifiers summary in Scene Card (Live Evaluated vs Blender-only GeoNodes)
    const evalList = currentScene.evaluatedModifiers || [];
    const unsupList = currentScene.unappliedModifiers || [];
    if (evalList.length > 0 || unsupList.length > 0) {
      const parts = [];
      if (evalList.length > 0) {
        const types = [...new Set(evalList.map(m => m.modifierType.replace(/ L\d+| ×\d+/, '')))].slice(0, 4).join(', ');
        parts.push(`<b>Live Modifiers (${evalList.length}):</b> ${types}`);
      }
      if (unsupList.length > 0) {
        const types = [...new Set(unsupList.map(m => m.modifierType))].slice(0, 3).join(', ');
        parts.push(`<b>Skipped (${unsupList.length}):</b> ${types}`);
      }
      $('modNotice').innerHTML = parts.join('<br/>');
      $('modNotice').classList.remove('hidden');
    } else {
      $('modNotice').classList.add('hidden');
    }

    // Diagnostics tab
    const m = currentScene.metadata;
    const sizeMB = (m.fileSizeBytes / (1024 * 1024)).toFixed(2);
    $('diagRows').innerHTML = `
      <div style="display:flex;justify-content:space-between;"><span style="color:var(--text-muted)">File</span><b>${escapeHtml(m.fileName)} (${sizeMB} MB)</b></div>
      <div style="display:flex;justify-content:space-between;"><span style="color:var(--text-muted)">Blender Version</span><b>Blender ${escapeHtml(m.blenderVersion)}${m.isLargeFormat50 ? ' (5.0 Large)' : ''}</b></div>
      <div style="display:flex;justify-content:space-between;"><span style="color:var(--text-muted)">Compression</span><b>${escapeHtml(m.compressionKind)}</b></div>
      <div style="display:flex;justify-content:space-between;"><span style="color:var(--text-muted)">Visible Geometry</span><b>${countVisibleTriangles(currentScene).toLocaleString()} tris</b></div>
      <div style="display:flex;justify-content:space-between;"><span style="color:var(--text-muted)">Shared Meshes / Materials</span><b>${currentScene.meshes.length} meshes · ${currentScene.materials.length} mats</b></div>
    `;

    if (currentScene.unappliedModifiers.length > 0) {
      const lines = currentScene.unappliedModifiers.slice(0, 6)
        .map(x => `· ${escapeHtml(x.objectName)}: ${escapeHtml(x.modifierName)} (${escapeHtml(x.modifierType)})`)
        .join('<br/>');
      $('diagMods').innerHTML = `<b>${currentScene.unappliedModifiers.length} Unapplied Modifiers (Base Mesh Shown):</b><br/>${lines}`;
      $('diagMods').classList.remove('hidden');
    } else {
      $('diagMods').classList.add('hidden');
    }
  }

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  }

  function syncSettingsUI() {
    $('tier4GB').classList.toggle('active', settings.ramTier === 'fourGB');
    $('tierOver4GB').classList.toggle('active', settings.ramTier === 'overFourGB');
    $('tier4GB').querySelector('.tier-tag').textContent = settings.ramTier === 'fourGB' ? 'ACTIVE' : '4 GB';
    $('tierOver4GB').querySelector('.tier-tag').textContent = settings.ramTier === 'overFourGB' ? 'ACTIVE' : '6–16 GB';

    $('chkStrictGeo').checked = settings.strictGeometryOnlyOnLargeFiles;
    $('selMaxTex').value = String(settings.maxTextureResolution);
    $('rngEnv').value = String(settings.environmentIntensity);
    $('envLabel').textContent = `${Math.round(settings.environmentIntensity * 100)}%`;
    $('chkWireOverlay').checked = settings.wireframeOverlay;
    $('chkCull').checked = settings.backfaceCulling;
    $('chkGrid').checked = settings.showGridAndAxes;
    $('selOrbit').value = settings.orbitStyle;
    $('rngSens').value = String(settings.orbitSensitivity);
    $('sensLabel').textContent = `${settings.orbitSensitivity.toFixed(1)}×`;
    $('chkInvertZoom').checked = settings.invertZoom;

    document.querySelectorAll('.dock-opt').forEach(btn => {
      btn.classList.toggle('active', btn.dataset.shade === settings.shadingMode);
    });
    document.querySelectorAll('.mc-btn').forEach(btn => {
      btn.classList.toggle('active', Number(btn.dataset.mc) === settings.matCapPreset);
    });
    $('btnCycleMatCap').textContent = MATCAP_NAMES[settings.matCapPreset];
    $('btnToggleGrid').classList.toggle('active', settings.showGridAndAxes);
    updateMemoryUI(Math.round(renderer.estimatedGpuBytes / (1024 * 1024)));
  }

  function syncPanels() {
    $('topBar').classList.toggle('hidden', isZenMode || showSettings);
    $('livePill').classList.toggle('hidden', isZenMode || !showSettings);
    $('sceneCard').classList.toggle('hidden', isZenMode || !showSceneCard);
    $('settingsSheet').classList.toggle('hidden', isZenMode || !showSettings);
    $('bottomDock').classList.toggle('hidden', isZenMode || showSettings);
    $('axisOrb').classList.toggle('hidden', isZenMode || showSettings);
    $('btnExitZen').classList.toggle('hidden', !isZenMode);
    $('btnScene').classList.toggle('active', showSceneCard);
    $('btnSettings').classList.toggle('active', showSettings);
  }

  // MARK: - Live Rotating 3D Axis Orb

  function renderAxisOrb() {
    const yaw = renderer.cameraYaw, pitch = renderer.cameraPitch;
    const cosY = Math.cos(yaw), sinY = Math.sin(yaw);
    const cosP = Math.cos(pitch), sinP = Math.sin(pitch);
    const r = 25;

    const fwd = [cosP * cosY, cosP * sinY, sinP];
    const right = [-sinY, cosY, 0];
    const up = [-cosY * sinP, -sinY * sinP, cosP];

    function proj(v, label, fill, text) {
      const px = (v[0] * right[0] + v[1] * right[1] + v[2] * right[2]) * r;
      const py = -(v[0] * up[0] + v[1] * up[1] + v[2] * up[2]) * r;
      const depth = -(v[0] * fwd[0] + v[1] * fwd[1] + v[2] * fwd[2]);
      return { label, px, py, depth, fill, text };
    }

    const pts = [
      proj([1, 0, 0], 'X', '#EA7600', '#FFFFFF'),
      proj([0, 1, 0], 'Y', '#71717A', '#FFFFFF'),
      proj([0, 0, 1], 'Z', '#FFFFFF', '#111112')
    ].sort((a, b) => b.depth - a.depth);

    const svg = $('axisSvg');
    svg.innerHTML = pts.map(p => `
      <line x1="0" y1="0" x2="${p.px.toFixed(1)}" y2="${p.py.toFixed(1)}" stroke="${p.fill}" stroke-opacity="0.72" stroke-width="2" />
      <g class="axis-node" data-axis="${p.label}" transform="translate(${p.px.toFixed(1)},${p.py.toFixed(1)})">
        <circle r="9.5" fill="${p.fill}" />
        <text y="3.5" text-anchor="middle" fill="${p.text}" font-size="9.5" font-weight="800">${p.label}</text>
      </g>
    `).join('');
  }

  $('axisSvg').addEventListener('click', (e) => {
    const node = e.target.closest('.axis-node');
    if (node) {
      renderer.snapToAxis(node.dataset.axis);
      renderAxisOrb();
    }
  });

  // MARK: - File Loading (.blend local parser)

  async function loadBlendBytes(arrayBuffer, fileName) {
    lastRawFileBuffer = arrayBuffer;
    lastRawFileName = fileName;
    $('loaderText').textContent = `Parsing ${fileName}…`;
    $('loaderPill').classList.remove('hidden');

    await new Promise(r => setTimeout(r, 30)); // allow loader paint
    try {
      const parsed = await parseBlendBuffer(new Uint8Array(arrayBuffer), fileName, {
        ramTier: settings.ramTier,
        strictGeometryOnlyOnLargeFiles: settings.strictGeometryOnlyOnLargeFiles,
        evaluateModifiers: settings.evaluateModifiers
      });
      currentScene = parsed;
      renderer.selectedObjectId = null;
      await renderer.uploadScene(parsed);
      syncSceneUI();
      renderAxisOrb();

      if (parsed.metadata.cappedByRAMTier) {
        const tier = RAM_TIERS[settings.ramTier];
        showToast(`Large scene capped at ${(tier.maxTriangles / 1e6).toFixed(1)}M tris for ${tier.displayName} safety.`);
      } else if (parsed.metadata.texturesSkippedFor4GB) {
        showToast('4 GB Tier Safety: Packed textures skipped on large file. Showing geometry.');
      } else if (parsed.meshes.length === 0) {
        showToast('Opened .blend file, but no displayable mesh geometry was found.');
      }
    } catch (err) {
      showToast(err && err.message ? err.message : 'Failed to parse .blend file.');
    } finally {
      $('loaderPill').classList.add('hidden');
    }
  }

  async function handleFileObject(file) {
    if (!file) return;
    const buf = await file.arrayBuffer();
    await loadBlendBytes(buf, file.name);
  }

  // File picker & Drag-and-Drop
  $('btnOpen').addEventListener('click', () => $('fileInput').click());
  $('btnOpenInFileTab').addEventListener('click', () => $('fileInput').click());
  $('fileInput').addEventListener('change', (e) => {
    const f = e.target.files && e.target.files[0];
    if (f) handleFileObject(f);
    e.target.value = '';
  });

  let dragDepth = 0;
  window.addEventListener('dragenter', (e) => { e.preventDefault(); dragDepth++; $('dropOverlay').classList.remove('hidden'); });
  window.addEventListener('dragover', (e) => { e.preventDefault(); });
  window.addEventListener('dragleave', () => { dragDepth = Math.max(0, dragDepth - 1); if (dragDepth === 0) $('dropOverlay').classList.add('hidden'); });
  window.addEventListener('drop', (e) => {
    e.preventDefault(); dragDepth = 0; $('dropOverlay').classList.add('hidden');
    const f = e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0];
    if (f) handleFileObject(f);
  });

  // MARK: - Pointer & Multi-Touch Viewport Controls

  const activePointers = new Map();
  let lastPinchDist = 0;
  let lastMid = null;
  let lastTapTime = 0;

  canvas.addEventListener('pointerdown', (e) => {
    canvas.setPointerCapture(e.pointerId);
    activePointers.set(e.pointerId, { x: e.clientX, y: e.clientY, button: e.button });

    if (activePointers.size === 3) {
      isZenMode = !isZenMode;
      syncPanels();
      return;
    }

    if (activePointers.size === 1 && e.button === 0) {
      const now = performance.now();
      if (now - lastTapTime < 280) {
        renderer.frameEntireScene();
        renderAxisOrb();
      }
      lastTapTime = now;
    }

    if (activePointers.size === 2) {
      const pts = Array.from(activePointers.values());
      lastPinchDist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y);
      lastMid = { x: (pts[0].x + pts[1].x) * 0.5, y: (pts[0].y + pts[1].y) * 0.5 };
    }
  });

  canvas.addEventListener('pointermove', (e) => {
    const prev = activePointers.get(e.pointerId);
    if (!prev) return;
    const dx = e.clientX - prev.x;
    const dy = e.clientY - prev.y;
    prev.x = e.clientX; prev.y = e.clientY;

    if (activePointers.size === 1) {
      if (prev.button === 2 || prev.button === 1 || e.shiftKey) {
        renderer.pan(dx, dy);
      } else {
        renderer.orbit(dx, dy);
        renderAxisOrb();
      }
    } else if (activePointers.size === 2) {
      const pts = Array.from(activePointers.values());
      const dist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y);
      const mid = { x: (pts[0].x + pts[1].x) * 0.5, y: (pts[0].y + pts[1].y) * 0.5 };
      if (lastPinchDist > 5) renderer.zoom(lastPinchDist / Math.max(5, dist));
      if (lastMid) renderer.pan(mid.x - lastMid.x, mid.y - lastMid.y);
      lastPinchDist = dist;
      lastMid = mid;
    }
  });

  function releasePointer(e) {
    activePointers.delete(e.pointerId);
    if (activePointers.size < 2) { lastPinchDist = 0; lastMid = null; }
  }
  canvas.addEventListener('pointerup', releasePointer);
  canvas.addEventListener('pointercancel', releasePointer);
  canvas.addEventListener('contextmenu', (e) => e.preventDefault());
  canvas.addEventListener('wheel', (e) => {
    e.preventDefault();
    renderer.zoom(e.deltaY > 0 ? 1.10 : 0.91);
  }, { passive: false });

  // MARK: - Button & Settings Bindings

  $('btnCam').addEventListener('click', () => {
    if (currentScene.cameras.length > 0) {
      const cam = currentScene.cameras[cameraCycleIndex % currentScene.cameras.length];
      cameraCycleIndex++;
      renderer.applyCamera(cam);
      $('camLabel').textContent = cam.name;
    } else {
      renderer.frameEntireScene();
    }
    renderAxisOrb();
  });

  $('btnScene').addEventListener('click', () => {
    showSceneCard = !showSceneCard;
    if (showSceneCard) showSettings = false;
    syncPanels();
  });

  $('btnSettings').addEventListener('click', () => {
    showSettings = !showSettings;
    if (showSettings) showSceneCard = false;
    syncPanels();
  });

  $('btnDoneSettings').addEventListener('click', () => { showSettings = false; syncPanels(); });
  $('btnExitZen').addEventListener('click', () => { isZenMode = false; syncPanels(); });
  $('toastClose').addEventListener('click', () => $('toast').classList.add('hidden'));
  $('selActiveScene').addEventListener('change', (e) => {
    currentScene.activeSceneIndex = Number(e.target.value) || 0;
    applyHierarchyVisibility(currentScene);
    renderer.frameEntireScene();
    syncSceneUI();
    renderAxisOrb();
  });

  // Settings Tabs
  document.querySelectorAll('.ptab').forEach(tabBtn => {
    tabBtn.addEventListener('click', () => {
      document.querySelectorAll('.ptab').forEach(b => b.classList.remove('active'));
      tabBtn.classList.add('active');
      document.querySelectorAll('.tab-panel').forEach(p => p.classList.add('hidden'));
      $(`tab-${tabBtn.dataset.tab}`).classList.remove('hidden');
    });
  });

  // 2-Tier RAM Switcher
  function selectRAMTier(tierKey) {
    settings.ramTier = tierKey;
    const cfg = RAM_TIERS[tierKey];
    settings.maxTextureResolution = cfg.defaultMaxTextureSize;
    settings.strictGeometryOnlyOnLargeFiles = (tierKey === 'fourGB');
    if (tierKey === 'fourGB' && settings.shadingMode === 'material' && lastRawFileBuffer) {
      settings.shadingMode = 'solid';
    }
    syncSettingsUI();
    if (lastRawFileBuffer) loadBlendBytes(lastRawFileBuffer, lastRawFileName);
  }
  $('tier4GB').addEventListener('click', () => selectRAMTier('fourGB'));
  $('tierOver4GB').addEventListener('click', () => selectRAMTier('overFourGB'));

  $('chkStrictGeo').addEventListener('change', (e) => { settings.strictGeometryOnlyOnLargeFiles = e.target.checked; });
  $('selMaxTex').addEventListener('change', (e) => {
    settings.maxTextureResolution = Number(e.target.value);
    if (lastRawFileBuffer) loadBlendBytes(lastRawFileBuffer, lastRawFileName);
  });
  $('btnEvictTex').addEventListener('click', () => {
    renderer.evictTextures();
    settings.shadingMode = 'solid';
    syncSettingsUI();
    showToast('Evicted GPU textures and switched to Solid MatCap.');
  });

  // Shading & MatCap Controls
  document.querySelectorAll('.dock-opt').forEach(btn => {
    btn.addEventListener('click', () => {
      settings.shadingMode = btn.dataset.shade;
      syncSettingsUI();
    });
  });
  document.querySelectorAll('.mc-btn').forEach(btn => {
    btn.addEventListener('click', () => {
      settings.matCapPreset = Number(btn.dataset.mc);
      settings.shadingMode = 'solid';
      syncSettingsUI();
    });
  });
  $('btnCycleMatCap').addEventListener('click', () => {
    settings.matCapPreset = (settings.matCapPreset + 1) % 4;
    settings.shadingMode = 'solid';
    syncSettingsUI();
  });
  $('btnToggleGrid').addEventListener('click', () => {
    settings.showGridAndAxes = !settings.showGridAndAxes;
    syncSettingsUI();
  });
  $('btnResetView').addEventListener('click', () => { renderer.frameEntireScene(); renderAxisOrb(); });

  $('rngEnv').addEventListener('input', (e) => { settings.environmentIntensity = Number(e.target.value); syncSettingsUI(); });
  $('chkWireOverlay').addEventListener('change', (e) => { settings.wireframeOverlay = e.target.checked; });
  $('chkCull').addEventListener('change', (e) => { settings.backfaceCulling = e.target.checked; });
  $('chkGrid').addEventListener('change', (e) => { settings.showGridAndAxes = e.target.checked; syncSettingsUI(); });
  $('chkEvalMods').addEventListener('change', (e) => {
    settings.evaluateModifiers = e.target.checked;
    if (lastRawFileBuffer) loadBlendBytes(lastRawFileBuffer, lastRawFileName);
  });
  $('selOrbit').addEventListener('change', (e) => { settings.orbitStyle = e.target.value; });
  $('rngSens').addEventListener('input', (e) => { settings.orbitSensitivity = Number(e.target.value); syncSettingsUI(); });
  $('chkInvertZoom').addEventListener('change', (e) => { settings.invertZoom = e.target.checked; });

  // Export PNG & GLB
  $('btnExportPNG').addEventListener('click', () => {
    const a = document.createElement('a');
    a.href = renderer.capturePNGDataURL();
    a.download = currentScene.metadata.fileName.replace(/\.blend1?$/i, '') + '_view.png';
    a.click();
  });

  $('btnExportGLB').addEventListener('click', () => {
    try {
      const glb = exportSceneToGLB(currentScene);
      const blob = new Blob([glb], { type: 'model/gltf-binary' });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = currentScene.metadata.fileName.replace(/\.blend1?$/i, '') + '.glb';
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 4000);
    } catch (err) {
      showToast('Failed to export .glb: ' + err.message);
    }
  });

  // Initial sync
  syncSceneUI();
  syncSettingsUI();
  syncPanels();
  renderAxisOrb();
})();
