// Which glass bubble a tap meant (map3d.html; tested in HexHoundTests through JavaScriptCore).
// drawn: [key, x, y, z, r, key, x, y, z, r, ...]: each bubble's foot and radius as drawn, in
// the units the column-major matrix M takes to clip space; w, h: the view in points.
// Wherever the camera is, a tap on the bubble, on its foot or up to `slack` points beside its
// outline picks it. Among several, the closest outline wins, then the one nearer the camera.
globalThis.HHPick = {
  bubble(drawn, M, w, h, px, py, slack) {
    const scr = (X, Y, Z) => {
      const cw = M[3] * X + M[7] * Y + M[11] * Z + M[15];
      if (cw <= 0) return null;     // behind the camera
      return [((M[0] * X + M[4] * Y + M[8] * Z + M[12]) / cw + 1) / 2 * w,
              (1 - (M[1] * X + M[5] * Y + M[9] * Z + M[13]) / cw) / 2 * h, cw];
    };
    let best = null, bestD = Infinity, bestW = Infinity;
    for (let i = 0; i + 4 < drawn.length; i += 5) {
      const X = drawn[i + 1], Y = drawn[i + 2], Z = drawn[i + 3], r = drawn[i + 4];
      const a = scr(X, Y, Z), t = scr(X, Y, Z + r);
      if (!a || !t) continue;
      const s1 = scr(X + r, Y, Z), s2 = scr(X, Y + r, Z);
      // its size on screen: the larger of its height and its width there
      const rs = Math.max(Math.hypot(t[0] - a[0], t[1] - a[1]),
                          s1 ? Math.hypot(s1[0] - a[0], s1[1] - a[1]) : 0,
                          s2 ? Math.hypot(s2[0] - a[0], s2[1] - a[1]) : 0);
      // distance to the line from the foot to the top, less the bubble's own half width
      const dx = t[0] - a[0], dy = t[1] - a[1], L2 = dx * dx + dy * dy;
      const u = L2 > 0 ? Math.max(0, Math.min(1, ((px - a[0]) * dx + (py - a[1]) * dy) / L2)) : 0;
      const d = Math.max(0, Math.hypot(px - (a[0] + u * dx), py - (a[1] + u * dy)) - rs * 0.6);
      if (d > slack) continue;
      if (d < bestD - 2 || (Math.abs(d - bestD) <= 2 && a[2] < bestW)) { best = drawn[i]; bestD = d; bestW = a[2]; }
    }
    return best == null ? null : String(best);
  },
};

// When the 3D page gives up the real map (map3d.html's 'error' handler; tested like HHPick).
globalThis.HHNet = {
  // The plain page only when the style itself could not be fetched (before it loaded). A
  // tile failing later must not cost the base map and the terrain.
  fallBack(msg, styled, offline) { return !offline && !styled && /style|fetch|network|load/i.test(msg); },
  // A terrain tile fetched again only when the network failed it (not a missing tile).
  retryTerrain(msg) { return /fetch|network|timed out|offline|connection/i.test(msg); },
};

// Turning and tilting with the mouse on the 3D page (map3d.html nativeMouse; the same rates
// as MouseControls.swift): a right drag, or a left drag with ⌥ or ⌃ held.
globalThis.HHMouse = {
  turns(button, alt, ctrl) { return button === 2 || (button === 0 && (alt || ctrl)); },
  // Degrees to turn (clockwise) and tilt for a move of dx, dy points: up tilts towards the horizon.
  step(dx, dy) { return [dx * 0.8, -dy * 0.5]; },
};
