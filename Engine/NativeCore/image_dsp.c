#include "image_dsp.h"
#include "k_mt.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t u8;
typedef uint32_t u32;
typedef int32_t i32;

static const double LC_PI = 3.14159265358979323846;

static inline i32 clamp_i32(i32 v, i32 lo, i32 hi) {
  return v < lo ? lo : (v > hi ? hi : v);
}

static inline float clamp_f32(float v, float lo, float hi) {
  return v < lo ? lo : (v > hi ? hi : v);
}

static inline u8 clamp_u8(float v) {
  if (v <= 0.0f) return 0;
  if (v >= 255.0f) return 255;
  return (u8)(v + 0.5f);
}

/* 2-pass fractional box blur (1:1 v35.html gb()) */
static void gb_f32(const float *a, float *o, float *t, double *col, i32 w, i32 h, double r) {
  if (r <= 0.05) {
    if (a != o) memcpy(o, a, (size_t)w * (size_t)h * sizeof(float));
    return;
  }
  lc_box_f32(a, o, t, col, w, h, r);
  lc_box_f32(o, o, t, col, w, h, r);
}

/* Bright-end paper peak (1:1 v35.html peak(H)): 5-bin sliding window over k = 100..255 */
static void hist_peak(const i32 hist[256], i32 *out_p, i32 *out_bm) {
  i32 P = 245, bm = -1;
  for (i32 k = 100; k <= 255; k++) {
    i32 s = 0;
    for (i32 j = -2; j <= 2; j++) {
      i32 idx = k + j;
      if (idx < 0) idx = 0;
      else if (idx > 255) idx = 255;
      s += hist[idx];
    }
    if (s > bm) {
      bm = s;
      P = k;
    }
  }
  if (out_p) *out_p = P;
  if (out_bm) *out_bm = bm;
}

u8 lc_paper_color_gray(const u8 *gray, i32 w, i32 h) {
  i32 hist[256];
  memset(hist, 0, sizeof(hist));
  i32 n = w * h;
  i32 step = (n > 200000) ? 7 : 1;
  for (i32 i = 0; i < n; i += step) {
    hist[gray[i]]++;
  }
  i32 P = 245;
  hist_peak(hist, &P, NULL);
  return (u8)P;
}

/* ============================================================================
 * 1:1 Port of v35.html skew(g, w, h)
 *   - Downsample stride k = max(1, floor(max(w, h) / 1000))
 *   - Threshold th = P * 0.7
 *   - est(NS): projection bin = round(Y * cos(a) - X * sin(a) + D/2), score = sum(bins^2)
 *   - Coarse [-8, +8] step 0.5, Fine [b-0.5, b+0.5] step 0.05
 *   - Cross-validate est(1) vs est(4): if (rf < 1.01 || |bf - bb| > 0.4) return 0
 * ============================================================================ */
typedef struct {
  float deg;
  double ratio;
} SkewEst;

static double skew_eval_angle(
  const float *X, const float *Y, i32 N, i32 st,
  float sw, i32 D, i32 NS, i32 *bins, float deg
) {
  double a = (double)deg * (LC_PI / 180.0);
  double co = cos(a), si = sin(a);
  double sw2 = (double)sw / (double)NS;
  double halfD = (double)D * 0.5;
  double halfW = (double)sw * 0.5;
  memset(bins, 0, (size_t)(NS * D) * sizeof(i32));

  for (i32 i = 0; i < N; i += st) {
    i32 s = (NS == 1) ? 0 : (i32)floor(((double)X[i] + halfW) / sw2);
    if (s < 0) s = 0;
    else if (s >= NS) s = NS - 1;
    i32 b = (i32)llround((double)Y[i] * co - (double)X[i] * si + halfD);
    if (b >= 0 && b < D) {
      bins[s * D + b]++;
    }
  }

  double sum = 0.0;
  i32 total = NS * D;
  for (i32 i = 0; i < total; i++) {
    double v = (double)bins[i];
    sum += v * v;
  }
  return sum;
}

static SkewEst skew_est(
  const float *X, const float *Y, i32 N, i32 st,
  float sw, i32 D, i32 NS
) {
  SkewEst res = { 0.0f, 1.0 };
  i32 *bins = (i32 *)malloc((size_t)(NS * D) * sizeof(i32));
  if (!bins) return res;

  double sc0 = skew_eval_angle(X, Y, N, st, sw, D, NS, bins, 0.0f);
  double bs = -1.0;
  float best = 0.0f;

  for (i32 k = -16; k <= 16; k++) {
    float d = (float)k * 0.5f;
    double sc = skew_eval_angle(X, Y, N, st, sw, D, NS, bins, d);
    if (sc > bs) { bs = sc; best = d; }
  }

  float b0 = best;
  for (i32 k = -10; k <= 10; k++) {
    float d = b0 + (float)k * 0.05f;
    double sc = skew_eval_angle(X, Y, N, st, sw, D, NS, bins, d);
    if (sc > bs) { bs = sc; best = d; }
  }

  free(bins);
  res.deg = best;
  res.ratio = (sc0 > 0.0) ? (bs / sc0) : 1.0;
  return res;
}

float lc_estimate_skew(const u8 *gray, i32 w, i32 h) {
  if (!gray || w < 32 || h < 32) return 0.0f;
  i32 maxDim = w > h ? w : h;
  i32 k = maxDim / 1000;
  if (k < 1) k = 1;
  i32 sw = w / k;
  i32 sh = h / k;
  if (sw < 16 || sh < 16) return 0.0f;

  i32 hist[256];
  memset(hist, 0, sizeof(hist));
  for (i32 y = 0; y < h; y += 3) {
    const u8 *row = gray + (long)y * w;
    for (i32 x = 0; x < w; x += 3) {
      hist[row[x]]++;
    }
  }
  i32 P = 245;
  hist_peak(hist, &P, NULL);
  float th = (float)P * 0.7f;

  i32 cap = sw * sh;
  float *X = (float *)malloc((size_t)cap * sizeof(float));
  float *Y = (float *)malloc((size_t)cap * sizeof(float));
  if (!X || !Y) { free(X); free(Y); return 0.0f; }

  i32 N = 0;
  float halfW = (float)sw * 0.5f;
  float halfH = (float)sh * 0.5f;
  for (i32 y = 0; y < sh; y++) {
    const u8 *row = gray + (long)(y * k) * w;
    for (i32 x = 0; x < sw; x++) {
      if ((float)row[x * k] < th) {
        X[N] = (float)x - halfW;
        Y[N] = (float)y - halfH;
        N++;
      }
    }
  }

  if (N < 200) {
    free(X); free(Y);
    return 0.0f;
  }

  i32 st = N / 150000;
  if (st < 1) st = 1;
  i32 D = (i32)ceil(hypot((double)sw, (double)sh)) + 4;

  SkewEst e1 = skew_est(X, Y, N, st, (float)sw, D, 1);
  SkewEst e4 = skew_est(X, Y, N, st, (float)sw, D, 4);

  free(X);
  free(Y);

  if (e1.ratio < 1.01 || fabsf(e1.deg - e4.deg) > 0.4f) {
    return 0.0f;
  }
  return roundf(e1.deg * 100.0f) / 100.0f;
}

/* ============================================================================
 * 1:1 Port of v35.html warp(s, o, w, h, deg, S, C, fill)
 *   a = deg * PI / 180; co = cos(a); si = sin(a);
 *   sx = cx + co*dx - si*dy; sy = cy + si*dx + co*dy;
 * ============================================================================ */
void lc_rotate_gray(const u8 *src, u8 *dst, i32 w, i32 h, float deg, u8 fill) {
  if (fabsf(deg) <= 0.02f) {
    if (src != dst) memcpy(dst, src, (size_t)w * (size_t)h);
    return;
  }
  double a = (double)deg * (LC_PI / 180.0);
  double co = cos(a), si = sin(a);
  double cx = (double)w * 0.5, cy = (double)h * 0.5;

  for (i32 y = 0; y < h; y++) {
    double dy = (double)y - cy;
    double sx_base = cx - cx * co - si * dy;
    double sy_base = cy - cx * si + co * dy;
    u8 *out_row = dst + (long)y * w;
    for (i32 x = 0; x < w; x++) {
      double sx = sx_base + (double)x * co;
      double sy = sy_base + (double)x * si;
      if (sx < 0.0 || sy < 0.0 || sx >= (double)(w - 1) || sy >= (double)(h - 1)) {
        out_row[x] = fill;
      } else {
        i32 ix = (i32)sx;
        i32 iy = (i32)sy;
        float fx = (float)(sx - (double)ix);
        float fy = (float)(sy - (double)iy);
        const u8 *r0 = src + (long)iy * w + ix;
        const u8 *r1 = r0 + w;
        float top = (float)r0[0] + fx * ((float)r0[1] - (float)r0[0]);
        float bot = (float)r1[0] + fx * ((float)r1[1] - (float)r1[0]);
        out_row[x] = clamp_u8(top + fy * (bot - top));
      }
    }
  }
}

void lc_rotate_rgba(const u32 *src, u32 *dst, i32 w, i32 h, float deg, u32 fill_rgba) {
  if (fabsf(deg) <= 0.02f) {
    if (src != dst) memcpy(dst, src, (size_t)w * (size_t)h * 4);
    return;
  }
  double a = (double)deg * (LC_PI / 180.0);
  double co = cos(a), si = sin(a);
  double cx = (double)w * 0.5, cy = (double)h * 0.5;

  for (i32 y = 0; y < h; y++) {
    double dy = (double)y - cy;
    double sx_base = cx - cx * co - si * dy;
    double sy_base = cy - cx * si + co * dy;
    u32 *out_row = dst + (long)y * w;
    for (i32 x = 0; x < w; x++) {
      double sx = sx_base + (double)x * co;
      double sy = sy_base + (double)x * si;
      if (sx < 0.0 || sy < 0.0 || sx >= (double)(w - 1) || sy >= (double)(h - 1)) {
        out_row[x] = fill_rgba;
      } else {
        i32 ix = (i32)sx;
        i32 iy = (i32)sy;
        float fx = (float)(sx - (double)ix);
        float fy = (float)(sy - (double)iy);
        const u32 *r0 = src + (long)iy * w + ix;
        const u32 *r1 = r0 + w;
        u32 p00 = r0[0], p10 = r0[1], p01 = r1[0], p11 = r1[1];
        u32 res = 0xFF000000u;
        for (i32 shift = 0; shift < 24; shift += 8) {
          float c00 = (float)((p00 >> shift) & 255u);
          float c10 = (float)((p10 >> shift) & 255u);
          float c01 = (float)((p01 >> shift) & 255u);
          float c11 = (float)((p11 >> shift) & 255u);
          float top = c00 + fx * (c10 - c00);
          float bot = c01 + fx * (c11 - c01);
          res |= ((u32)clamp_u8(top + fy * (bot - top))) << shift;
        }
        out_row[x] = res;
      }
    }
  }
}

/* ============================================================================
 * 1:1 Port of v35.html edgeMask(g, w, h)
 *   Stage 1: 4-edge scanline floodfill (g <= T)
 *   Stage 2: Detached black blocks inside 20% border bands
 *   Stage 3: 4-side segmented row/col luminance shadow/halftone bands (12% band)
 *   Guard:   !cnt || cnt > n * 0.5 -> abort
 *   Dilation Pass 1: it = max(3, round(max(w,h)/600)), expand into g < P * 0.7
 *   Dilation Pass 2: ex = max(2, round(max(w,h)/900)), expand into g < P * 0.93
 * ============================================================================ */
static int compute_edge_mask(const u8 *g, u8 *mk, i32 w, i32 h, i32 *out_P) {
  i32 n = w * h;
  memset(mk, 0, (size_t)n);
  if (w < 16 || h < 16) return 0;

  i32 hist[256];
  memset(hist, 0, sizeof(hist));
  for (i32 i = 0; i < n; i += 7) hist[g[i]]++;
  i32 P = 245;
  hist_peak(hist, &P, NULL);
  if (out_P) *out_P = P;

  i32 T = clamp_i32((i32)(P * 0.3), 20, 80);
  float T2 = (float)P * 0.7f;
  float T3 = (float)P * 0.93f;

  i32 *q = (i32 *)malloc((size_t)n * sizeof(i32));
  if (!q) return 0;
  i32 cnt = 0;

  /* Stage 1: Scanline floodfill from 4 edges */
  i32 sp = 0;
  for (i32 x = 0; x < w; x++) {
    if (g[x] <= T && !mk[x]) { mk[x] = 1; q[sp++] = x; }
    i32 bi = (h - 1) * w + x;
    if (g[bi] <= T && !mk[bi]) { mk[bi] = 1; q[sp++] = bi; }
  }
  for (i32 y = 1; y < h - 1; y++) {
    i32 li = y * w;
    if (g[li] <= T && !mk[li]) { mk[li] = 1; q[sp++] = li; }
    i32 ri = li + w - 1;
    if (g[ri] <= T && !mk[ri]) { mk[ri] = 1; q[sp++] = ri; }
  }

  while (sp > 0) {
    i32 p = q[--sp];
    i32 y = p / w, x = p - y * w;
    i32 row = y * w;
    i32 lx = x;
    while (lx > 0 && !mk[row + lx - 1] && g[row + lx - 1] <= T) lx--;
    i32 rx = x;
    while (rx < w - 1 && !mk[row + rx + 1] && g[row + rx + 1] <= T) rx++;
    for (i32 xi = lx; xi <= rx; xi++) {
      if (!mk[row + xi]) mk[row + xi] = 1;
    }
    if (y > 0) {
      i32 up = (y - 1) * w;
      int in_span = 0;
      for (i32 xi = lx; xi <= rx; xi++) {
        if (!mk[up + xi] && g[up + xi] <= T) {
          if (!in_span) { mk[up + xi] = 1; q[sp++] = up + xi; in_span = 1; }
        } else {
          in_span = 0;
        }
      }
    }
    if (y < h - 1) {
      i32 dn = (y + 1) * w;
      int in_span = 0;
      for (i32 xi = lx; xi <= rx; xi++) {
        if (!mk[dn + xi] && g[dn + xi] <= T) {
          if (!in_span) { mk[dn + xi] = 1; q[sp++] = dn + xi; in_span = 1; }
        } else {
          in_span = 0;
        }
      }
    }
  }
  /* Recount exact stage-1 count (scanline seed may have pre-marked pixels) */
  cnt = 0;
  for (i32 i = 0; i < n; i++) if (mk[i]) cnt++;

  /* Stage 2: Detached black blocks inside 20% border bands */
  {
    u8 *vis = (u8 *)calloc((size_t)n, 1);
    if (vis) {
      i32 bx = (i32)llround((double)w * 0.2);
      i32 by = (i32)llround((double)h * 0.2);
      double th = fmax(8.0, (double)(w < h ? w : h) * 0.005);

      for (i32 y = 0; y < h; y++) {
        int inY = (y < by || y >= h - by);
        i32 row = y * w;
        for (i32 x = 0; x < w; x++) {
          if (!inY && x >= bx && x < w - bx) {
            x = w - bx - 1;
            continue;
          }
          i32 idx = row + x;
          if (mk[idx] || vis[idx] || g[idx] > T) continue;

          i32 hd = 0, tl = 0;
          vis[idx] = 1;
          q[tl++] = idx;
          i32 x0 = x, x1 = x, y0 = y, y1 = y;
          while (hd < tl) {
            i32 p = q[hd++];
            i32 py = p / w, px = p - py * w;
            if (px < x0) x0 = px;
            if (px > x1) x1 = px;
            if (py < y0) y0 = py;
            if (py > y1) y1 = py;
            if (px > 0)     { i32 nb = p - 1; if (!mk[nb] && !vis[nb] && g[nb] <= T) { vis[nb] = 1; q[tl++] = nb; } }
            if (px < w - 1) { i32 nb = p + 1; if (!mk[nb] && !vis[nb] && g[nb] <= T) { vis[nb] = 1; q[tl++] = nb; } }
            if (py > 0)     { i32 nb = p - w; if (!mk[nb] && !vis[nb] && g[nb] <= T) { vis[nb] = 1; q[tl++] = nb; } }
            if (py < h - 1) { i32 nb = p + w; if (!mk[nb] && !vis[nb] && g[nb] <= T) { vis[nb] = 1; q[tl++] = nb; } }
          }

          i32 bw = x1 - x0 + 1;
          i32 bh = y1 - y0 + 1;
          i32 maxSide = bw > bh ? bw : bh;
          double thickness = (double)tl / (double)maxSide;
          if (thickness < th) continue;

          int keep = 0;
          /* Left band */
          if (x1 < bx) {
            double need = (x0 < w * 0.1) ? 0.2 : 0.8;
            if ((double)bh >= (double)h * need) keep = 1;
          }
          /* Right band */
          if (!keep && x0 >= w - bx) {
            double need = ((w - 1 - x1) < w * 0.1) ? 0.2 : 0.8;
            if ((double)bh >= (double)h * need) keep = 1;
          }
          /* Top band */
          if (!keep && y1 < by) {
            double need = (y0 < h * 0.1) ? 0.2 : 0.8;
            if ((double)bw >= (double)w * need) keep = 1;
          }
          /* Bottom band */
          if (!keep && y0 >= h - by) {
            double need = ((h - 1 - y1) < h * 0.1) ? 0.2 : 0.8;
            if ((double)bw >= (double)w * need) keep = 1;
          }

          if (keep) {
            for (i32 i = 0; i < tl; i++) {
              if (!mk[q[i]]) { mk[q[i]] = 1; cnt++; }
            }
          }
        }
      }
      free(vis);
    }
  }

  /* Stage 3: 4-side segmented row/col luminance shadow / halftone band */
  {
    double DM = fmax(14.0, (double)P * 0.06);
    i32 minDim = w < h ? w : h;
    i32 maxDim = w > h ? w : h;
    i32 gap = (i32)llround((double)minDim / 400.0);
    if (gap < 3) gap = 3;
    i32 pad = 2 + (i32)llround((double)maxDim / 600.0);

    for (i32 side = 0; side < 4; side++) {
      int horiz = (side < 2); /* 0=top, 1=bottom, 2=left, 3=right */
      i32 across = horiz ? h : w;
      i32 len    = horiz ? w : h;
      i32 band   = (i32)llround((double)across * 0.12);
      if (band < 1) continue;
      i32 gm     = (i32)llround((double)across * 0.012);
      if (gm < gap) gm = gap;
      i32 seg    = (i32)llround((double)len / 32.0);
      if (seg < 32) seg = 32;
      i32 nseg   = (len + seg - 1) / seg;

      i32 *ext = (i32 *)calloc((size_t)nseg, sizeof(i32));
      i32 *sm  = (i32 *)calloc((size_t)nseg, sizeof(i32));
      if (!ext || !sm) { free(ext); free(sm); continue; }

      for (i32 qs = 0; qs < nseg; qs++) {
        i32 s0 = qs * seg;
        i32 s1 = s0 + seg;
        if (s1 > len) s1 = len;
        i32 slen = s1 - s0;
        if (slen <= 0) continue;

        i32 last = -1, gp = 0;
        for (i32 k = 0; k < band; k++) {
          i32 ak = (side == 0 || side == 2) ? k : (across - 1 - k);
          double sum = 0.0;
          if (horiz) {
            const u8 *row = g + (long)ak * w;
            for (i32 s = s0; s < s1; s++) sum += (double)row[s];
          } else {
            for (i32 s = s0; s < s1; s++) sum += (double)g[(long)s * w + ak];
          }
          double mean = sum / (double)slen;
          if (mean < (double)P - DM) {
            last = k;
            gp = 0;
          } else {
            gp++;
            if (gp > (last < 0 ? 2 * gap : gm)) break;
          }
        }
        ext[qs] = (last >= 0) ? (last + 1) : 0;
      }

      for (i32 qs = 0; qs < nseg; qs++) {
        i32 e = ext[qs];
        if (qs > 0 && ext[qs - 1] > e) e = ext[qs - 1];
        if (qs + 1 < nseg && ext[qs + 1] > e) e = ext[qs + 1];
        sm[qs] = e;
      }

      for (i32 qs = 0; qs < nseg; qs++) {
        i32 e = sm[qs];
        if (e <= 0) continue;
        i32 lim = e + pad;
        if (lim > across) lim = across;
        i32 s0 = qs * seg;
        i32 s1 = s0 + seg;
        if (s1 > len) s1 = len;
        for (i32 k = 0; k < lim; k++) {
          i32 ak = (side == 0 || side == 2) ? k : (across - 1 - k);
          if (horiz) {
            i32 off = ak * w;
            for (i32 s = s0; s < s1; s++) {
              if (!mk[off + s]) { mk[off + s] = 1; cnt++; }
            }
          } else {
            for (i32 s = s0; s < s1; s++) {
              i32 idx = s * w + ak;
              if (!mk[idx]) { mk[idx] = 1; cnt++; }
            }
          }
        }
      }

      free(ext);
      free(sm);
    }
  }

  /* Safety guard: empty or >50% of page -> do not erase */
  if (cnt <= 0 || cnt > n / 2) {
    free(q);
    return 0;
  }

  /* Frontier-based 4-neighbor adaptive dilation */
  i32 *nxt = (i32 *)malloc((size_t)n * sizeof(i32));
  if (!nxt) { free(q); return 1; }

  i32 fcnt = 0;
  for (i32 y = 0; y < h; y++) {
    i32 row = y * w;
    for (i32 x = 0; x < w; x++) {
      i32 i = row + x;
      if (!mk[i]) continue;
      if ((x > 0 && !mk[i - 1]) || (x < w - 1 && !mk[i + 1]) ||
          (y > 0 && !mk[i - w]) || (y < h - 1 && !mk[i + w])) {
        q[fcnt++] = i;
      }
    }
  }

  i32 maxDim = w > h ? w : h;
  i32 it1 = (i32)llround((double)maxDim / 600.0);
  if (it1 < 3) it1 = 3;
  i32 it2 = (i32)llround((double)maxDim / 900.0);
  if (it2 < 2) it2 = 2;

  /* Dilation pass 1: g < T2 (P * 0.7) */
  for (i32 step = 0; step < it1 && fcnt > 0; step++) {
    i32 ncnt = 0;
    for (i32 fi = 0; fi < fcnt; fi++) {
      i32 p = q[fi];
      i32 py = p / w, px = p - py * w;
      if (px > 0)     { i32 nb = p - 1; if (!mk[nb] && (float)g[nb] < T2) { mk[nb] = 1; nxt[ncnt++] = nb; } }
      if (px < w - 1) { i32 nb = p + 1; if (!mk[nb] && (float)g[nb] < T2) { mk[nb] = 1; nxt[ncnt++] = nb; } }
      if (py > 0)     { i32 nb = p - w; if (!mk[nb] && (float)g[nb] < T2) { mk[nb] = 1; nxt[ncnt++] = nb; } }
      if (py < h - 1) { i32 nb = p + w; if (!mk[nb] && (float)g[nb] < T2) { mk[nb] = 1; nxt[ncnt++] = nb; } }
    }
    i32 *swp = q; q = nxt; nxt = swp;
    fcnt = ncnt;
  }

  /* Rebuild frontier for pass 2: g < T3 (P * 0.93) */
  fcnt = 0;
  for (i32 y = 0; y < h; y++) {
    i32 row = y * w;
    for (i32 x = 0; x < w; x++) {
      i32 i = row + x;
      if (!mk[i]) continue;
      if ((x > 0 && !mk[i - 1]) || (x < w - 1 && !mk[i + 1]) ||
          (y > 0 && !mk[i - w]) || (y < h - 1 && !mk[i + w])) {
        q[fcnt++] = i;
      }
    }
  }
  for (i32 step = 0; step < it2 && fcnt > 0; step++) {
    i32 ncnt = 0;
    for (i32 fi = 0; fi < fcnt; fi++) {
      i32 p = q[fi];
      i32 py = p / w, px = p - py * w;
      if (px > 0)     { i32 nb = p - 1; if (!mk[nb] && (float)g[nb] < T3) { mk[nb] = 1; nxt[ncnt++] = nb; } }
      if (px < w - 1) { i32 nb = p + 1; if (!mk[nb] && (float)g[nb] < T3) { mk[nb] = 1; nxt[ncnt++] = nb; } }
      if (py > 0)     { i32 nb = p - w; if (!mk[nb] && (float)g[nb] < T3) { mk[nb] = 1; nxt[ncnt++] = nb; } }
      if (py < h - 1) { i32 nb = p + w; if (!mk[nb] && (float)g[nb] < T3) { mk[nb] = 1; nxt[ncnt++] = nb; } }
    }
    i32 *swp = q; q = nxt; nxt = swp;
    fcnt = ncnt;
  }

  free(q);
  free(nxt);
  return 1;
}

void lc_remove_borders_gray(const u8 *src, u8 *dst, i32 w, i32 h, u8 paper) {
  i32 n = w * h;
  if (src != dst) memcpy(dst, src, (size_t)n);
  u8 *mk = (u8 *)malloc((size_t)n);
  if (!mk) return;
  i32 P = (i32)paper;
  if (compute_edge_mask(src, mk, w, h, &P)) {
    u8 fill = (u8)P;
    for (i32 i = 0; i < n; i++) {
      if (mk[i]) dst[i] = fill;
    }
  }
  free(mk);
}

void lc_remove_borders_rgba(const u32 *src, u32 *dst, i32 w, i32 h, u8 paper) {
  i32 n = w * h;
  if (src != dst) memcpy(dst, src, (size_t)n * 4);
  u8 *gray = (u8 *)malloc((size_t)n);
  u8 *mk = (u8 *)malloc((size_t)n);
  if (!gray || !mk) { free(gray); free(mk); return; }
  lc_gray_rgba(src, gray, n);
  i32 P = (i32)paper;
  if (compute_edge_mask(gray, mk, w, h, &P)) {
    u32 fill = 0xFF000000u | ((u32)P << 16) | ((u32)P << 8) | (u32)P;
    for (i32 i = 0; i < n; i++) {
      if (mk[i]) dst[i] = fill;
    }
  }
  free(gray);
  free(mk);
}

/* ============================================================================
 * 1:1 Port of v35.html bold(A, B, t, w, h, r)
 * ============================================================================ */
static void dil_min_f32(const float *src, float *dst, i32 w, i32 h, int square) {
  for (i32 y = 0; y < h; y++) {
    i32 y0 = y > 0 ? y - 1 : 0;
    i32 y1 = y < h - 1 ? y + 1 : h - 1;
    const float *rm = src + (long)y * w;
    const float *ru = src + (long)y0 * w;
    const float *rd = src + (long)y1 * w;
    float *out = dst + (long)y * w;
    for (i32 x = 0; x < w; x++) {
      i32 x0 = x > 0 ? x - 1 : 0;
      i32 x1 = x < w - 1 ? x + 1 : w - 1;
      float m = rm[x];
      if (rm[x0] < m) m = rm[x0];
      if (rm[x1] < m) m = rm[x1];
      if (ru[x] < m)  m = ru[x];
      if (rd[x] < m)  m = rd[x];
      if (square) {
        if (ru[x0] < m) m = ru[x0];
        if (ru[x1] < m) m = ru[x1];
        if (rd[x0] < m) m = rd[x0];
        if (rd[x1] < m) m = rd[x1];
      }
      out[x] = m;
    }
  }
}

static void bold_f32(float *A, float *B, float *t, double *col, i32 w, i32 h, float r) {
  if (r <= 0.001f) return;
  if (r > 12.0f) r = 12.0f;
  i32 n = w * h;
  i32 steps = (i32)floorf(r);
  float frac = r - (float)steps;

  for (i32 k = 0; k < steps; k++) {
    dil_min_f32(A, B, w, h, k & 1);
    memcpy(A, B, (size_t)n * sizeof(float));
  }
  if (frac > 1e-4f) {
    dil_min_f32(A, B, w, h, steps & 1);
    for (i32 i = 0; i < n; i++) {
      A[i] = A[i] + frac * (B[i] - A[i]);
    }
  }
  gb_f32(A, A, t, col, w, h, 0.6);
}

/* ============================================================================
 * 1:1 Port of v35.html despeck(o, w, h, k)
 *   T = max(k, round(k * 2 * n / 8.8e6))
 *   8-connected BFS on black pixels (o == 0); remove components with size <= T
 * ============================================================================ */
static void despeck_u8(u8 *o, i32 w, i32 h, i32 k) {
  if (k <= 0 || w < 3 || h < 3) return;
  i32 n = w * h;
  i32 T = (i32)llround((double)k * 2.0 * (double)n / 8.8e6);
  if (T < k) T = k;

  u8 *vis = (u8 *)calloc((size_t)n, 1);
  i32 *q = (i32 *)malloc((size_t)n * sizeof(i32));
  if (!vis || !q) { free(vis); free(q); return; }

  for (i32 i = 0; i < n; i++) {
    if (o[i] != 0 || vis[i]) continue;
    i32 hd = 0, tl = 0;
    vis[i] = 1;
    q[tl++] = i;
    while (hd < tl) {
      i32 p = q[hd++];
      i32 py = p / w, px = p - py * w;
      for (i32 dy = -1; dy <= 1; dy++) {
        i32 ny = py + dy;
        if (ny < 0 || ny >= h) continue;
        i32 nrow = ny * w;
        for (i32 dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          i32 nx = px + dx;
          if (nx < 0 || nx >= w) continue;
          i32 nb = nrow + nx;
          if (!vis[nb] && o[nb] == 0) {
            vis[nb] = 1;
            q[tl++] = nb;
          }
        }
      }
    }
    if (tl <= T) {
      for (i32 j = 0; j < tl; j++) o[q[j]] = 255;
    }
  }

  free(vis);
  free(q);
}

/* ============================================================================
 * 1:1 Port of v35.html otsu + paper-peak guards
 * ============================================================================ */
static i32 otsu_threshold_guarded(const i32 hist[256], i32 n, float contrast_c) {
  double sum = 0.0;
  for (i32 i = 0; i < 256; i++) sum += (double)i * (double)hist[i];
  double sumB = 0.0, bestVar = -1.0;
  i32 wB = 0, T = 128;
  for (i32 t = 0; t < 256; t++) {
    wB += hist[t];
    if (wB == 0) continue;
    i32 wF = n - wB;
    if (wF == 0) break;
    sumB += (double)t * (double)hist[t];
    double mB = sumB / (double)wB;
    double mF = (sum - sumB) / (double)wF;
    double v = (double)wB * (double)wF * (mB - mF) * (mB - mF);
    if (v > bestVar) { bestVar = v; T = t; }
  }

  i32 P = 245, bm = 0;
  hist_peak(hist, &P, &bm);
  if (bm >= (i32)((double)n * 0.05)) {
    i32 gp = (i32)(50.0f * fminf(1.0f, contrast_c));
    i32 lim = P - gp;
    if (lim < 0) lim = 0;
    i32 lc = 0;
    for (i32 k = 0; k < lim; k++) lc += hist[k];
    double fr = (double)lc / (double)n;
    if (fr < 3e-4) {
      T = -1;
    } else if (fr < 0.03) {
      T = (i32)llround((double)P * 0.65);
    } else {
      if (T > P - 40) T = P - 40;
    }
  }
  return T;
}

/* ============================================================================
 * Auto level LUT (v35.html lutG)
 * ============================================================================ */
static int build_auto_level_lut(const i32 hist[256], i32 n, i32 mode, u8 lut[256]) {
  if (mode <= 0 || n <= 0) return 0;
  i32 peak = 245, best_sum = -1;
  hist_peak(hist, &peak, &best_sum);
  int has_paper = (best_sum >= (i32)(n * 0.05));

  i32 q002 = 0, q500 = 128, q995 = 255, q998 = 255;
  {
    i32 acc = 0, t002 = (i32)(n * 0.002), t500 = (i32)(n * 0.50), t995 = (i32)(n * 0.995), t998 = (i32)(n * 0.998);
    int f002 = 0, f500 = 0, f995 = 0, f998 = 0;
    for (i32 k = 0; k < 256; k++) {
      acc += hist[k];
      if (!f002 && acc >= t002) { q002 = k; f002 = 1; }
      if (!f500 && acc >= t500) { q500 = k; f500 = 1; }
      if (!f995 && acc >= t995) { q995 = k; f995 = 1; }
      if (!f998 && acc >= t998) { q998 = k; f998 = 1; }
    }
  }

  if (mode == 1) {
    i32 lo = has_paper ? (i32)(peak * 0.6f) : 100;
    if (q002 < lo) lo = q002;
    i32 hi = q998;
    if (hi - lo < 40) return 0;
    float gain = 255.0f / (float)(hi - lo);
    for (i32 v = 0; v < 256; v++) {
      lut[v] = clamp_u8(((float)v - (float)lo) * gain);
    }
    return 1;
  }

  if (mode == 2) {
    i32 lo0 = has_paper ? (i32)(peak * 0.6f) : 100;
    if (q002 < lo0) lo0 = q002;
    i32 hi0 = (has_paper && peak > q998) ? peak : q998;
    i32 sp = hi0 - lo0;
    if (sp < 40) return 0;

    i32 il = lo0;
    if (has_paper && peak > 25) {
      i32 ink = 0;
      for (i32 k = 0; k < peak - 25; k++) ink += hist[k];
      if (ink >= (i32)(n * 0.0001)) {
        i32 c = 0;
        for (il = 0; il < peak - 25; il++) {
          c += hist[il];
          if (c >= (i32)(ink * 0.005)) break;
        }
      }
    }
    float lvP = clamp_f32((float)(peak - lo0) / (float)sp, 0.0f, 1.0f);
    float lvI = clamp_f32((float)(il - lo0) / (float)sp, 0.0f, 1.0f);
    float gap = has_paper ? (lvP - lvI) : 1.0f;
    float t = has_paper ? ((1.1f - gap) / 0.5f) : 0.3f;
    if (t < 0.5f && has_paper) t = 0.5f;
    if (t > 1.0f) t = 1.0f;
    float mid = clamp_f32(has_paper ? (lvP + lvI) * 0.5f : 0.5f, 0.2f, 0.8f);

    float a = 1.0f / (1.0f + expf(-10.0f * (0.0f - mid)));
    float b = 1.0f / (1.0f + expf(-10.0f * (1.0f - mid)));
    float denom = (b - a) > 1e-6f ? (b - a) : 1.0f;
    for (i32 v = 0; v < 256; v++) {
      float x = clamp_f32(((float)v - (float)lo0) / (float)sp, 0.0f, 1.0f);
      float s = 1.0f / (1.0f + expf(-10.0f * (x - mid)));
      float y = (s - a) / denom;
      lut[v] = clamp_u8(255.0f * (x + t * (y - x)));
    }
    return 1;
  }

  i32 hi = q995;
  if (has_paper && peak > hi) hi = peak;
  if (hi < 128) hi = 128;
  float md = (float)q500 * 255.0f / (float)hi;
  if (md > 255.0f) md = 255.0f;
  float gm = 1.0f;
  if (md < 150.0f && md > 20.0f) {
    gm = logf(150.0f / 255.0f) / logf(md / 255.0f);
    if (gm < 0.7f) gm = 0.7f;
  }
  for (i32 v = 0; v < 256; v++) {
    float x = (float)v / (float)hi;
    if (x > 1.0f) x = 1.0f;
    lut[v] = clamp_u8(255.0f * powf(x, gm));
  }
  return 1;
}

void lc_auto_level_gray(u8 *gray, i32 n, i32 mode) {
  if (mode <= 0 || n <= 0) return;
  i32 hist[256];
  memset(hist, 0, sizeof(hist));
  for (i32 i = 0; i < n; i++) hist[gray[i]]++;
  u8 lut[256];
  if (!build_auto_level_lut(hist, n, mode, lut)) return;
  for (i32 i = 0; i < n; i++) gray[i] = lut[gray[i]];
}

void lc_auto_level_rgba(u32 *rgba, i32 n, i32 mode) {
  if (mode <= 0 || n <= 0) return;
  i32 hist[256];
  memset(hist, 0, sizeof(hist));
  for (i32 i = 0; i < n; i++) {
    u32 px = rgba[i];
    u32 r = px & 255u;
    u32 g = (px >> 8) & 255u;
    u32 b = (px >> 16) & 255u;
    u32 lum = (r * 77u + g * 150u + b * 29u) >> 8;
    hist[lum]++;
  }
  u8 lut[256];
  if (!build_auto_level_lut(hist, n, mode, lut)) return;
  for (i32 i = 0; i < n; i++) {
    u32 px = rgba[i];
    u32 r = lut[px & 255u];
    u32 g = lut[(px >> 8) & 255u];
    u32 b = lut[(px >> 16) & 255u];
    u32 a = px & 0xFF000000u;
    rgba[i] = a | (b << 16) | (g << 8) | r;
  }
}

void lc_adjust_rgba(u32 *rgba, i32 w, i32 h, float brightness, float contrast, float smooth_radius) {
  i32 n = w * h;
  if (n <= 0) return;

  if (fabsf(brightness) > 0.01f || fabsf(contrast) > 0.01f) {
    i32 hist[256];
    memset(hist, 0, sizeof(hist));
    for (i32 i = 0; i < n; i++) {
      u32 px = rgba[i];
      u32 lum = ((px & 255u) * 77u + ((px >> 8) & 255u) * 150u + ((px >> 16) & 255u) * 29u) >> 8;
      hist[lum]++;
    }
    i32 P = 245;
    hist_peak(hist, &P, NULL);
    i32 lo = 0, acc = 0, tgt = (i32)(n * 0.005);
    for (i32 k = 0; k < 256; k++) { acc += hist[k]; if (acc >= tgt) { lo = k; break; } }
    float pv = clamp_f32(((float)lo + (float)P) * 0.5f, 60.0f, 200.0f);
    float c = expf(contrast / 70.0f);

    u8 lut[256];
    for (i32 i = 0; i < 256; i++) {
      lut[i] = clamp_u8(((float)i - pv) * c + pv + brightness);
    }
    for (i32 i = 0; i < n; i++) {
      u32 px = rgba[i];
      u32 r = lut[px & 255u];
      u32 g = lut[(px >> 8) & 255u];
      u32 bl = lut[(px >> 16) & 255u];
      rgba[i] = (px & 0xFF000000u) | (bl << 16) | (g << 8) | r;
    }
  }

  if (smooth_radius > 0.05f) {
    float *f_in = (float *)malloc((size_t)n * sizeof(float));
    float *f_out = (float *)malloc((size_t)n * sizeof(float));
    float *f_tmp = (float *)malloc((size_t)n * sizeof(float));
    double *col = (double *)malloc((size_t)w * sizeof(double));
    if (f_in && f_out && f_tmp && col) {
      for (i32 shift = 0; shift < 24; shift += 8) {
        u32 mask = ~(0xFFu << shift);
        for (i32 i = 0; i < n; i++) f_in[i] = (float)((rgba[i] >> shift) & 255u);
        gb_f32(f_in, f_out, f_tmp, col, w, h, (double)smooth_radius);
        for (i32 i = 0; i < n; i++) {
          rgba[i] = (rgba[i] & mask) | ((u32)clamp_u8(f_out[i]) << shift);
        }
      }
    }
    free(f_in); free(f_out); free(f_tmp); free(col);
  }
}

/* ============================================================================
 * 1:1 Port of v35.html proc(g, w, h, s)
 * ============================================================================ */
void lc_process_gray_pipeline(
  const u8 *src_gray,
  u8 *dst_gray,
  i32 w,
  i32 h,
  const LCScanParams *params,
  float *out_angle
) {
  i32 n = w * h;
  u8 *cur_buf = (u8 *)malloc((size_t)n);
  if (!cur_buf) {
    memcpy(dst_gray, src_gray, (size_t)n);
    if (out_angle) *out_angle = 0.0f;
    return;
  }
  u8 *cur = cur_buf;
  u8 *tmp_buf = NULL;
  memcpy(cur, src_gray, (size_t)n);

  float u = (params->upscale > 0.05f) ? params->upscale : 1.0f;

  /* 1. Border removal first (v35.html: if (s.eg) g = edgeG(g, w, h)) */
  if (params->remove_border) {
    lc_remove_borders_gray(cur, cur, w, h, 245);
  }

  /* Detect skew angle on border-cleaned grayscale (v35.html sk()) */
  float angle = params->auto_rotate ? lc_estimate_skew(cur, w, h) : params->manual_angle;
  if (out_angle) *out_angle = angle;

  /* 2. Auto level (v35.html: if (s.al) lutG) */
  if (params->auto_level > 0) {
    lc_auto_level_gray(cur, n, params->auto_level);
  }

  /* 3. Rotation (v35.html: if (abs(ang) > 0.02) rot(g, A, w, h, ang)) */
  if (fabsf(angle) > 0.02f) {
    tmp_buf = (u8 *)malloc((size_t)n);
    if (tmp_buf) {
      u8 paper = lc_paper_color_gray(cur, w, h);
      lc_rotate_gray(cur, tmp_buf, w, h, angle, paper);
      u8 *swp = cur;
      cur = tmp_buf;
      tmp_buf = swp;
    }
  }

  /* Gray mode parameter mask (v35.html: mode=='gray' zeros sharp, md, blur, br, ct) */
  float eff_sharp = (params->mode == 1) ? 0.0f : params->sharpen;
  float eff_md    = (params->mode == 1) ? 0.0f : params->detail_enhance;
  float eff_blur  = (params->mode == 1) ? 0.0f : params->blur;
  float eff_br    = (params->mode == 1) ? 0.0f : params->brightness;
  float eff_ct    = (params->mode == 1) ? 0.0f : params->contrast;
  float eff_sm    = (params->mode == 1) ? params->smooth_radius : 0.0f;

  int need_sm    = (eff_sm > 0.01f);
  int need_sharp = (eff_sharp > 0.01f);
  int need_dog   = (eff_md > 0.01f);
  int need_blur  = (eff_blur > 0.005f);
  int need_ctbr  = (fabsf(eff_ct) > 0.01f || fabsf(eff_br) > 0.01f);
  int need_adapt = (params->mode == 2 && params->thr_mode == 2);

  float contrast_c = 1.0f;

  if (need_sm || need_sharp || need_dog || need_blur || need_ctbr || need_adapt) {
    float *A = (float *)malloc((size_t)n * sizeof(float));
    float *B = (float *)malloc((size_t)n * sizeof(float));
    float *t = (float *)malloc((size_t)n * sizeof(float));
    double *col = (double *)malloc((size_t)w * sizeof(double));

    if (A && B && t && col) {
      for (i32 i = 0; i < n; i++) A[i] = (float)cur[i];

      /* 4. Gray smoothing: gb(A, A, t, w, h, sm * u) */
      if (need_sm) {
        gb_f32(A, A, t, col, w, h, (double)(eff_sm * u));
      }

      /* 5. Unsharp mask: gb(..., max(0.3, sr * u)) */
      if (need_sharp) {
        double sr = fmax(0.3, (double)params->sharp_radius * (double)u);
        gb_f32(A, B, t, col, w, h, sr);
        for (i32 i = 0; i < n; i++) {
          A[i] += eff_sharp * (A[i] - B[i]);
        }
      }

      /* 6. 3-scale DoG detail enhance without allocating extra C buffer:
       *    k0*(A - B0) + k1*(B0 - B1) + k2*(B1 - B2) = k0*A + (k1-k0)*B0 + (k2-k1)*B1 - k2*B2 */
      if (need_dog) {
        float *E = (float *)malloc((size_t)n * sizeof(float));
        if (E) {
          const double rr[3] = { 1.2, 2.5, 5.0 };
          const float  kk[3] = { 1.0f, 0.8f, 0.6f };
          for (i32 i = 0; i < n; i++) E[i] = kk[0] * A[i];
          gb_f32(A, B, t, col, w, h, fmax(0.3, rr[0] * (double)u));
          const float d1 = kk[1] - kk[0];
          for (i32 i = 0; i < n; i++) E[i] += d1 * B[i];
          gb_f32(B, B, t, col, w, h, fmax(0.3, rr[1] * (double)u));
          const float d2 = kk[2] - kk[1];
          for (i32 i = 0; i < n; i++) E[i] += d2 * B[i];
          gb_f32(B, B, t, col, w, h, fmax(0.3, rr[2] * (double)u));
          for (i32 i = 0; i < n; i++) {
            float e = eff_md * (E[i] - kk[2] * B[i]);
            A[i] += e / (1.0f + fabsf(e) / 70.0f);
          }
          free(E);
        }
      }

      /* 7. Bold / softening: bold(A, B, t, w, h, blur * u) */
      if (need_blur) {
        bold_f32(A, B, t, col, w, h, eff_blur * u);
      }

      /* 8. Dynamic-pivot exponential contrast & brightness */
      if (need_ctbr) {
        float pv = 128.0f;
        if (fabsf(eff_ct) > 0.01f) {
          i32 hist[256];
          memset(hist, 0, sizeof(hist));
          for (i32 i = 0; i < n; i++) hist[clamp_u8(A[i])]++;
          i32 P = 245;
          hist_peak(hist, &P, NULL);
          i32 lo = 0, acc = 0, tgt = (i32)(n * 0.005);
          for (i32 k = 0; k < 256; k++) { acc += hist[k]; if (acc >= tgt) { lo = k; break; } }
          pv = clamp_f32(((float)lo + (float)P) * 0.5f, 60.0f, 200.0f);
          contrast_c = expf(eff_ct / 70.0f);
        }
        for (i32 i = 0; i < n; i++) {
          A[i] = (A[i] - pv) * contrast_c + pv + eff_br;
        }
      }

      /* 9. Adaptive threshold or write back to cur */
      if (need_adapt) {
        double ar = (double)llround((double)(params->adapt_win > 2 ? params->adapt_win : 20) * (double)u);
        if (ar < 1.0) ar = 1.0;
        gb_f32(A, B, t, col, w, h, ar);
        float ac = (float)params->adapt_off;
        for (i32 i = 0; i < n; i++) {
          cur[i] = (A[i] < B[i] - ac) ? 0 : 255;
        }
      } else {
        for (i32 i = 0; i < n; i++) cur[i] = clamp_u8(A[i]);
      }
    }
    free(A); free(B); free(t); free(col);
  }

  /* 9b. Fixed or guarded Otsu binarization (if mode == 2 and not adaptive) */
  if (params->mode == 2 && !need_adapt) {
    i32 T;
    if (params->thr_mode == 1) {
      T = clamp_i32(params->fixed_thr, 0, 255);
    } else {
      i32 hist[256];
      memset(hist, 0, sizeof(hist));
      for (i32 i = 0; i < n; i++) hist[cur[i]]++;
      T = otsu_threshold_guarded(hist, n, contrast_c);
    }
    for (i32 i = 0; i < n; i++) {
      cur[i] = ((i32)cur[i] <= T) ? 0 : 255;
    }
  }

  /* 10. Connected-component despeckle (v35.html: if (s.dn > 0 && mode == 'mono') despeck) */
  if (params->mode == 2 && params->denoise > 0) {
    despeck_u8(cur, w, h, params->denoise);
  }

  /* 11. Invert */
  if (params->invert) {
    for (i32 i = 0; i < n; i++) cur[i] = (u8)(255 - cur[i]);
  }

  memcpy(dst_gray, cur, (size_t)n);
  free(cur_buf);
  free(tmp_buf);
}
