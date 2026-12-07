#include "k_mt.h"
#include <stddef.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef int32_t i32;
typedef uint64_t u64;

static inline i32 cl(i32 v, i32 m) { return v < 0 ? 0 : (v > m ? m : v); }

/* RGBA → 8 位灰度（与 JS/WASM 版 (r*77+g*150+b*29)>>8 逐值相同） */
void lc_gray_rgba(const u32 *restrict s, u8 *restrict o, i32 n) {
  for (i32 i = 0; i < n; i++) {
    u32 p = s[i];
    o[i] = (u8)(((p & 255) * 77 + ((p >> 8) & 255) * 150 + ((p >> 16) & 255) * 29) >> 8);
  }
}

/* 盒式模糊（半径 r 可为小数），双精度累加，与原 k.c 逐位一致 */
static void hpass(const float *restrict a, float *restrict t, i32 w, i32 h, i32 ri, double f) {
  i32 W = w - 1;
  for (i32 y = 0; y < h; y++) {
    const float *A = a + (long)y * w;
    float *T = t + (long)y * w;
    double s = 0;
    for (i32 x = -ri; x <= ri; x++) s += A[cl(x, W)];
    i32 lo = ri + 1, hi = w - ri - 2;
    if (hi < lo) { lo = 0; hi = -1; }
    i32 x = 0;
    for (; x < lo && x < w; x++) {
      double e = A[cl(x + ri + 1, W)];
      T[x] = (float)(s + f * ((double)A[cl(x - ri - 1, W)] + e));
      s += e - (double)A[cl(x - ri, W)];
    }
    for (; x <= hi; x++) {
      double e = A[x + ri + 1];
      T[x] = (float)(s + f * ((double)A[x - ri - 1] + e));
      s += e - (double)A[x - ri];
    }
    for (; x < w; x++) {
      double e = A[cl(x + ri + 1, W)];
      T[x] = (float)(s + f * ((double)A[cl(x - ri - 1, W)] + e));
      s += e - (double)A[cl(x - ri, W)];
    }
  }
}

static void vpass(const float *restrict t, float *restrict o, double *restrict c, i32 w, i32 h, i32 ri, double f, double k) {
  i32 H = h - 1;
  for (i32 x = 0; x < w; x++) c[x] = 0;
  for (i32 y = -ri; y <= ri; y++) {
    const float *r = t + (long)cl(y, H) * w;
    for (i32 x = 0; x < w; x++) c[x] += (double)r[x];
  }
  for (i32 y = 0; y < h; y++) {
    const float *P = t + (long)cl(y + ri + 1, H) * w;
    const float *Q = t + (long)cl(y - ri, H) * w;
    const float *E = t + (long)cl(y - ri - 1, H) * w;
    float *O = o + (long)y * w;
    for (i32 x = 0; x < w; x++) {
      O[x] = (float)((c[x] + f * ((double)E[x] + (double)P[x])) * k);
      c[x] += (double)P[x] - (double)Q[x];
    }
  }
}

void lc_box_f32(const float *a, float *o, float *t, double *c, i32 w, i32 h, double r) {
  i32 ri = (i32)r;
  double f = r - ri, d = 2 * r + 1, k = 1 / (d * d);
  hpass(a, t, w, h, ri, f);
  vpass(t, o, c, w, h, ri, f, k);
}

/* 线程安全的 MQ 算术编码器状态（替代原 k.c 的 static 全局变量） */
static const u16 QE[47] = {
  0x5601,0x3401,0x1801,0x0AC1,0x0521,0x0221,0x5601,0x5401,0x4801,0x3801,0x3001,0x2401,0x1C01,0x1601,
  0x5601,0x5401,0x5101,0x4801,0x3801,0x3401,0x3001,0x2801,0x2401,0x2201,0x1C01,0x1801,0x1601,0x1401,
  0x1201,0x1101,0x0AC1,0x09C1,0x08A1,0x0521,0x0441,0x02A1,0x0221,0x0141,0x0111,0x0085,0x0049,0x0025,
  0x0015,0x0009,0x0005,0x0001,0x5601
};
static const u8 NM[47] = {
  1,2,3,4,5,38,7,8,9,10,11,12,13,29,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,
  37,38,39,40,41,42,43,44,45,45,46
};
static const u8 NL[47] = {
  1,6,9,12,29,33,6,14,14,14,17,18,20,21,14,14,15,16,17,18,19,19,20,21,22,23,24,25,26,27,28,29,30,31,32,
  33,34,35,36,37,38,39,40,41,42,43,46
};

typedef struct {
  u8 *gb;
  i32 bp;
  i32 CT;
  u32 A;
  i32 C;
} MQState;

typedef struct {
  u8 *ap;
  u8 *aend;
} Arena;

static inline void bo(MQState *st) {
  if (st->gb[st->bp] == 255) {
    st->gb[++st->bp] = (u8)((u32)st->C >> 20);
    st->C &= 0xFFFFF;
    st->CT = 7;
  } else if (st->C < 0x8000000) {
    st->gb[++st->bp] = (u8)((u32)st->C >> 19);
    st->C &= 0x7FFFF;
    st->CT = 8;
  } else {
    st->gb[st->bp]++;
    if (st->gb[st->bp] == 255) {
      st->C &= 0x7FFFFFF;
      st->gb[++st->bp] = (u8)((u32)st->C >> 20);
      st->C &= 0xFFFFF;
      st->CT = 7;
    } else {
      st->gb[++st->bp] = (u8)((u32)st->C >> 19);
      st->C &= 0x7FFFF;
      st->CT = 8;
    }
  }
}

static inline void en(MQState *st, u8 *I, u8 *M, u32 c, u32 d) {
  u32 i = I[c], q = QE[i];
  st->A -= q;
  if (d == M[c]) {
    if (st->A & 0x8000) { st->C += (i32)q; return; }
    if (st->A < q) st->A = q;
    else st->C += (i32)q;
    I[c] = NM[i];
  } else {
    if (st->A < q) st->C += (i32)q;
    else st->A = q;
    if (i == 0 || i == 6 || i == 14) M[c] ^= 1;
    I[c] = NL[i];
  }
  do {
    st->A <<= 1;
    st->C = (i32)((u32)st->C << 1);
    if (--st->CT == 0) bo(st);
  } while (!(st->A & 0x8000));
}

static inline void mqi(MQState *st, u8 *b) {
  st->gb = b;
  memset(b, 0, 16);
  st->bp = 0;
  st->A = 0x8000;
  st->C = 0;
  st->CT = 12;
}

static inline i32 mqe(MQState *st, u8 *o) {
  u32 t = (u32)st->C + st->A;
  st->C |= 0xFFFF;
  if ((u32)st->C >= t) st->C -= 0x8000;
  st->C = (i32)((u32)st->C << st->CT);
  bo(st);
  st->C = (i32)((u32)st->C << st->CT);
  bo(st);
  i32 n = st->bp;
  if (st->gb[n] == 255) n--;
  memcpy(o, st->gb + 1, (size_t)n);
  o[n] = 255;
  o[n + 1] = 172;
  return n + 2;
}

i32 lc_jb2gen(const u8 *px, i32 w, i32 h, u8 *bm, u8 *I, u8 *M, u8 *buf, i32 cap, u8 *out) {
  i32 sw = w + 5;
  memset(bm, 0, (size_t)(h + 2) * (size_t)sw);
  memset(I, 0, 65536);
  memset(M, 0, 65536);
  MQState st;
  mqi(&st, buf);

  for (i32 y = 0; y < h; y++) {
    u8 *r = bm + (long)(y + 2) * sw;
    const u8 *p = px + (long)y * w;
    for (i32 x = 0; x < w; x++) r[x] = p[x] ? 0 : 1;
  }
  for (i32 y = 0; y < h; y++) {
    const u8 *r2 = bm + (long)y * sw, *r1 = r2 + sw, *r0 = r1 + sw;
    u32 a = ((u32)r2[0] << 2) | ((u32)r2[1] << 1) | r2[2];
    u32 b = ((u32)r1[0] << 3) | ((u32)r1[1] << 2) | ((u32)r1[2] << 1) | r1[3];
    u32 c = 0;
    for (i32 x = 0; x < w; x++) {
      u32 p = r0[x];
      en(&st, I, M, (a << 11) | (b << 4) | c, p);
      a = ((a << 1) & 31) | r2[x + 3];
      b = ((b << 1) & 127) | r1[x + 4];
      c = ((c << 1) & 15) | p;
    }
    if (st.bp > cap - 16) return -1;
  }
  return mqe(&st, out);
}

void lc_denoise(const u8 *restrict px, u8 *restrict o, i32 w, i32 h) {
  memcpy(o, px, (size_t)w * (size_t)h);
  for (i32 y = 1; y < h - 1; y++) {
    const u8 *r = px + (long)y * w;
    u8 *q = o + (long)y * w;
    for (i32 x = 1; x < w - 1; x++) {
      i32 nb = (r[x - w - 1] == 0) + (r[x - w] == 0) + (r[x - w + 1] == 0)
             + (r[x - 1] == 0) + (r[x + 1] == 0)
             + (r[x + w - 1] == 0) + (r[x + w] == 0) + (r[x + w + 1] == 0);
      if (r[x] == 0) { if (nb <= 1) q[x] = 255; }
      else if (nb >= 7) q[x] = 0;
    }
  }
}

static inline void *ba(Arena *ar, long n) {
  ar->ap = (u8 *)(((uintptr_t)ar->ap + 7u) & ~(uintptr_t)7u);
  if (ar->aend - ar->ap < n) return NULL;
  void *r = ar->ap;
  ar->ap += n;
  return r;
}

typedef struct { u8 I[512], M[512]; } CX;

static void ia(MQState *st, CX *X, i32 v, i32 oob) {
  u32 P = 1, m = v < 0 ? (u32)-v : (u32)v;
#define B(d) do { u32 d_ = (d); en(st, X->I, X->M, P, d_); P = P < 256 ? (P << 1) | d_ : (((P << 1) | d_) & 511) | 256; } while (0)
#define N(a, n) for (i32 k_ = (n) - 1; k_ >= 0; k_--) B(((a) >> k_) & 1)
  if (oob) { B(1); B(0); N(0u, 2); return; }
  B(v < 0);
  if (m < 4) { B(0); N(m, 2); }
  else if (m < 20) { B(1); B(0); N(m - 4, 4); }
  else if (m < 84) { B(1); B(1); B(0); N(m - 20, 6); }
  else if (m < 340) { B(1); B(1); B(1); B(0); N(m - 84, 8); }
  else if (m < 4436) { B(1); B(1); B(1); B(1); B(0); N(m - 340, 12); }
  else { B(1); B(1); B(1); B(1); B(1); N(m - 4436, 32); }
#undef B
#undef N
}

static void genr(MQState *st, const u8 *b, i32 w, i32 h, u8 *bm, u8 *I, u8 *M) {
  i32 sw = w + 5;
  memset(bm, 0, (size_t)(h + 2) * (size_t)sw);
  for (i32 y = 0; y < h; y++) memcpy(bm + (long)(y + 2) * sw, b + (long)y * w, (size_t)w);
  for (i32 y = 0; y < h; y++) {
    const u8 *r2 = bm + (long)y * sw, *r1 = r2 + sw, *r0 = r1 + sw;
    u32 a = ((u32)r2[0] << 2) | ((u32)r2[1] << 1) | r2[2];
    u32 bb = ((u32)r1[0] << 3) | ((u32)r1[1] << 2) | ((u32)r1[2] << 1) | r1[3];
    u32 c = 0;
    for (i32 x = 0; x < w; x++) {
      u32 p = r0[x];
      en(st, I, M, (a << 11) | (bb << 4) | c, p);
      a = ((a << 1) & 31) | r2[x + 3];
      bb = ((bb << 1) & 127) | r1[x + 4];
      c = ((c << 1) & 15) | p;
    }
  }
}

typedef struct { i32 w, h, a, k; u8 *b, *d; } Rp;
typedef struct { i32 r, x, y; } In;
#define MAXC 131072

static i32 hard(const Rp *P, const Rp *Q, i32 sx, i32 sy, i32 lim) {
  i32 c = 0;
  for (i32 y = 0; y < P->h; y++)
    for (i32 x = 0; x < P->w; x++)
      if (P->b[y * P->w + x]) {
        i32 X = x - sx, Y = y - sy;
        if (X < 0 || Y < 0 || X >= Q->w || Y >= Q->h || !Q->d[Y * Q->w + X])
          if (++c > lim) return c;
      }
  for (i32 y = 0; y < Q->h; y++)
    for (i32 x = 0; x < Q->w; x++)
      if (Q->b[y * Q->w + x]) {
        i32 X = x + sx, Y = y + sy;
        if (X < 0 || Y < 0 || X >= P->w || Y >= P->h || !P->d[Y * P->w + X])
          if (++c > lim) return c;
      }
  return c;
}

static void ssort(u64 *a, i32 n) {
  for (i32 g = n / 2; g > 0; g /= 2)
    for (i32 i = g; i < n; i++) {
      u64 v = a[i];
      i32 j = i;
      for (; j >= g && a[j - g] > v; j -= g) a[j] = a[j - g];
      a[j] = v;
    }
}

static inline void p32(u8 *o, u32 v) {
  o[0] = (u8)(v >> 24);
  o[1] = (u8)(v >> 16);
  o[2] = (u8)(v >> 8);
  o[3] = (u8)v;
}

static inline u8 *seg(u8 *o, u32 num, u32 ty, i32 nref, u32 len) {
  p32(o, num);
  o[4] = (u8)ty;
  o[5] = (u8)(nref << 5);
  u8 *q = o + 6;
  if (nref) *q++ = 2;
  *q++ = 1;
  p32(q, len);
  return q + 4;
}

static const u8 ATB[8] = {3, 255, 253, 255, 2, 254, 254, 254};

i32 lc_jb2sym(const u8 *px, i32 w, i32 h, u8 *work, i32 wcap, u8 *out, i32 ocap) {
  i32 n = w * h, cap = (n >> 2) + 65536;
  Arena ar = {work, work + wcap};
  u8 *res = (u8 *)ba(&ar, n);
  u8 *vis = (u8 *)ba(&ar, n);
  u8 *I = (u8 *)ba(&ar, 65536);
  u8 *M = (u8 *)ba(&ar, 65536);
  u8 *bm = (u8 *)ba(&ar, (long)(h + 2) * (w + 5));
  u8 *mb = (u8 *)ba(&ar, cap);
  i32 *q = (i32 *)ba(&ar, 4L * n);
  Rp *R = (Rp *)ba(&ar, (long)sizeof(Rp) * MAXC);
  In *S = (In *)ba(&ar, (long)sizeof(In) * MAXC);
  if (!res || !vis || !I || !M || !bm || !mb || !q || !R || !S || ocap < 3 * cap + 4096) return -1;

  memcpy(res, px, (size_t)n);
  memset(vis, 0, (size_t)n);
  i32 nr = 0, ni = 0;
  i32 mx = (i32)((w < h ? w : h) / 12.0 + 0.5);
  if (mx < 24) mx = 24;
  i32 bside = mx + 1;
  i32 *bhead = (i32 *)ba(&ar, (long)bside * bside * (long)sizeof(i32));
  i32 *bnext = (i32 *)ba(&ar, (long)sizeof(i32) * MAXC);
  if (!bhead || !bnext) return -1;
  for (i32 i = 0; i < bside * bside; i++) bhead[i] = -1;

  for (i32 s = 0; s < n; s++) {
    if (px[s] || vis[s]) continue;
    i32 hd = 0, tl = 0, x0 = w, x1 = 0, y0 = h, y1 = 0;
    q[tl++] = s;
    vis[s] = 1;
    while (hd < tl) {
      i32 p = q[hd++], y = p / w, x = p - y * w;
      if (x < x0) x0 = x;
      if (x > x1) x1 = x;
      if (y < y0) y0 = y;
      if (y > y1) y1 = y;
      for (i32 Y = y > 0 ? y - 1 : 0; Y <= (y < h - 1 ? y + 1 : h - 1); Y++)
        for (i32 X = x > 0 ? x - 1 : 0; X <= (x < w - 1 ? x + 1 : w - 1); X++) {
          i32 k = Y * w + X;
          if (!px[k] && !vis[k]) { vis[k] = 1; q[tl++] = k; }
        }
    }
    i32 bw = x1 - x0 + 1, bh = y1 - y0 + 1;
    if (bw > mx || bh > mx) continue;
    u8 *mark = ar.ap;
    u8 *b = (u8 *)ba(&ar, (long)bw * bh);
    u8 *d = (u8 *)ba(&ar, (long)bw * bh);
    if (!b || !d || nr >= MAXC || ni >= MAXC) return -1;
    memset(b, 0, (size_t)bw * (size_t)bh);
    memset(d, 0, (size_t)bw * (size_t)bh);
    for (i32 i = 0; i < tl; i++) {
      i32 p = q[i], y = p / w;
      b[(y - y0) * bw + p - y * w - x0] = 1;
      res[p] = 255;
    }
    for (i32 y = 0; y < bh; y++)
      for (i32 x = 0; x < bw; x++)
        if (b[y * bw + x])
          for (i32 j = y > 0 ? y - 1 : 0; j <= (y < bh - 1 ? y + 1 : bh - 1); j++)
            for (i32 i = x > 0 ? x - 1 : 0; i <= (x < bw - 1 ? x + 1 : bw - 1); i++)
              d[j * bw + i] = 1;

    Rp Aa = {bw, bh, tl, 0, b, d};
    i32 t = (bw > 40 || bh > 40) ? 2 : 1, best = -1, bs = 1 << 30, bx = 0, by = 0;
    i32 hlo = bh - t; if (hlo < 1) hlo = 1;
    i32 hhi = bh + t; if (hhi > mx) hhi = mx;
    i32 wlo = bw - t; if (wlo < 1) wlo = 1;
    i32 whi = bw + t; if (whi > mx) whi = mx;
    for (i32 h2 = hlo; h2 <= hhi; h2++) {
      for (i32 w2 = wlo; w2 <= whi; w2++) {
        for (i32 r = bhead[h2 * bside + w2]; r >= 0; r = bnext[r]) {
          const Rp *Bq = &R[r];
          i32 mxa = Aa.a > Bq->a ? Aa.a : Bq->a;
          i32 df = Aa.a - Bq->a;
          if (df < 0) df = -df;
          if (df > 0.25 * mxa) continue;
          i32 lim = (i32)(0.01 * (Aa.a + Bq->a) + 0.5);
          if (lim < 2) lim = 2;
          i32 ox = (bw - Bq->w + 1) >> 1, oy = (bh - Bq->h + 1) >> 1;
          for (i32 j = -1; j <= 1; j++)
            for (i32 i = -1; i <= 1; i++) {
              i32 v = hard(&Aa, Bq, ox + i, oy + j, lim);
              if (v <= lim && (v < bs || (v == bs && r < best))) { bs = v; best = r; bx = ox + i; by = oy + j; }
            }
        }
      }
    }
    if (best >= 0) {
      ar.ap = mark;
      S[ni].r = best;
      S[ni].x = x0 + bx;
      S[ni].y = y0 + by;
      ni++;
    } else {
      R[nr] = Aa;
      i32 bidx = bh * bside + bw;
      bnext[nr] = bhead[bidx];
      bhead[bidx] = nr;
      S[ni].r = nr;
      S[ni].x = x0;
      S[ni].y = y0;
      ni++;
      nr++;
    }
  }

  u8 *o = out;
  seg(o, 0, 48, 0, 19);
  o += 11;
  p32(o, (u32)w);
  p32(o + 4, (u32)h);
  memset(o + 8, 0, 8);
  o[16] = 1;
  o[17] = 0;
  o[18] = 0;
  o += 19;

  u8 *h1 = o;
  o += 11;
  u8 *rh = o;
  p32(rh, (u32)w);
  p32(rh + 4, (u32)h);
  memset(rh + 8, 0, 10);
  memcpy(rh + 18, ATB, 8);
  i32 g = lc_jb2gen(res, w, h, bm, I, M, mb, cap, rh + 26);
  if (g < 0) return -1;
  seg(h1, 1, 38, 0, (u32)(26 + g));
  o = rh + 26 + g;
  if (!nr) return (i32)(o - out);

  u64 *ky = (u64 *)ba(&ar, 8L * (nr > ni ? nr : ni));
  CX *DH = (CX *)ba(&ar, (long)sizeof(CX));
  CX *DW = (CX *)ba(&ar, (long)sizeof(CX));
  CX *EX = (CX *)ba(&ar, (long)sizeof(CX));
  CX *T = (CX *)ba(&ar, (long)sizeof(CX));
  CX *FS = (CX *)ba(&ar, (long)sizeof(CX));
  CX *DS = (CX *)ba(&ar, (long)sizeof(CX));
  u8 *GI = (u8 *)ba(&ar, 65536);
  u8 *GM = (u8 *)ba(&ar, 65536);
  i32 L = 0;
  while ((1 << L) < nr) L++;
  u8 *II = (u8 *)ba(&ar, 2L << (L + 1));
  if (!ky || !DH || !DW || !EX || !T || !FS || !DS || !GI || !GM || !II) return -1;

  memset(DH, 0, sizeof(CX));
  memset(DW, 0, sizeof(CX));
  memset(EX, 0, sizeof(CX));
  memset(T, 0, sizeof(CX));
  memset(FS, 0, sizeof(CX));
  memset(DS, 0, sizeof(CX));
  memset(GI, 0, 65536);
  memset(GM, 0, 65536);
  memset(II, 0, (size_t)(2L << (L + 1)));

  for (i32 i = 0; i < nr; i++) ky[i] = ((u64)R[i].h << 37) | ((u64)R[i].w << 17) | (u64)i;
  ssort(ky, nr);
  for (i32 i = 0; i < nr; i++) R[ky[i] & 0x1FFFF].k = i;

  MQState st;
  mqi(&st, mb);
  i32 ph = 0;
  for (i32 i = 0; i < nr;) {
    const Rp *a = &R[ky[i] & 0x1FFFF];
    i32 H = a->h;
    ia(&st, DH, H - ph, 0);
    ph = H;
    i32 pw = 0;
    for (; i < nr && R[ky[i] & 0x1FFFF].h == H; i++) {
      const Rp *r = &R[ky[i] & 0x1FFFF];
      ia(&st, DW, r->w - pw, 0);
      pw = r->w;
      genr(&st, r->b, r->w, H, bm, GI, GM);
      if (st.bp > cap - 65536) return -1;
    }
    ia(&st, DW, 0, 1);
  }
  ia(&st, EX, 0, 0);
  ia(&st, EX, nr, 0);

  u8 *h2 = o;
  o += 11;
  *o++ = 0;
  *o++ = 0;
  memcpy(o, ATB, 8);
  o += 8;
  p32(o, (u32)nr);
  p32(o + 4, (u32)nr);
  o += 8;
  i32 sl = mqe(&st, o);
  o += sl;
  seg(h2, 2, 0, 0, (u32)(18 + sl));

  for (i32 i = 0; i < ni; i++) ky[i] = ((u64)(S[i].y + R[S[i].r].h - 1) << 42) | ((u64)S[i].x << 20) | (u64)i;
  ssort(ky, ni);
  mqi(&st, mb);
  ia(&st, T, 0, 0);
  i32 sT = 0, fS = 0, i = 0;
  while (i < ni) {
    i32 t = (i32)(ky[i] >> 42);
    ia(&st, T, t - sT, 0);
    sT = t;
    i32 cs = 0, first = 1;
    for (; i < ni && (i32)(ky[i] >> 42) == t; i++) {
      const In *v = &S[ky[i] & 0xFFFFF];
      const Rp *r = &R[v->r];
      if (first) { ia(&st, FS, v->x - fS, 0); fS = v->x; first = 0; }
      else ia(&st, DS, v->x - cs, 0);
      u32 P = 1;
      for (i32 k = L - 1; k >= 0; k--) {
        u32 dd = (u32)((r->k >> k) & 1);
        en(&st, II, II + (1L << (L + 1)), P, dd);
        P = (P << 1) | dd;
      }
      cs = v->x + r->w - 1;
    }
    ia(&st, DS, 0, 1);
    if (st.bp > cap - 65536) return -1;
  }

  u8 *h3 = o;
  o += 12;
  u8 *th = o;
  p32(th, (u32)w);
  p32(th + 4, (u32)h);
  memset(th + 8, 0, 11);
  p32(th + 19, (u32)ni);
  o = th + 23;
  i32 tl2 = mqe(&st, o);
  o += tl2;
  seg(h3, 3, 6, 1, (u32)(23 + tl2));
  return (i32)(o - out);
}
