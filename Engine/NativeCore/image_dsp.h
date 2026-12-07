#ifndef LEAFCLEAR_IMAGE_DSP_H
#define LEAFCLEAR_IMAGE_DSP_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  int32_t mode;          /* 0=orig, 1=gray, 2=mono */
  int32_t auto_level;    /* 0=none, 1=levels, 2=contrast, 3=brighten */
  int32_t auto_rotate;   /* 0/1 */
  float   manual_angle;  /* degrees, e.g. -8..8 */
  int32_t remove_border; /* 0/1 */
  int32_t thr_mode;      /* 0=otsu, 1=fixed, 2=adaptive */
  int32_t fixed_thr;     /* 0..255 */
  int32_t adapt_win;     /* 3..80 (default 20) */
  int32_t adapt_off;     /* -20..40 (default 10) */
  float   brightness;    /* -100..100 */
  float   contrast;      /* -100..100 */
  float   sharpen;       /* 0..4 */
  float   sharp_radius;  /* 0..6 */
  float   smooth_radius; /* base px radius at 1x (v35: sm * 0.075) */
  float   detail_enhance;/* 0..10 multi-scale DoG detail enhancement */
  float   blur;          /* 0..0.5 stroke bolding / softening (v35: blur) */
  float   upscale;       /* renderedW / (pageW * baseScale), >= 0.25 */
  int32_t denoise;       /* 0..5 connected-component despeckle (v35: dn) */
  int32_t invert;        /* 0/1 */
} LCScanParams;

/* Auto tone / levels LUT (1=levels stretch, 2=S-curve contrast, 3=gamma brighten) */
void lc_auto_level_gray(uint8_t *gray, int32_t n, int32_t mode);
void lc_auto_level_rgba(uint32_t *rgba, int32_t n, int32_t mode);

/* Brightness/contrast LUT and optional 2-pass box smoothing for RGBA ("orig") mode */
void lc_adjust_rgba(uint32_t *rgba, int32_t w, int32_t h, float brightness, float contrast, float smooth_radius);

/* Estimate paper background luminance (0..255) */
uint8_t lc_paper_color_gray(const uint8_t *gray, int32_t w, int32_t h);

/* Estimate skew angle in degrees (-8.0 .. +8.0) using v35.html 1-strip vs 4-strip cross-validated projection */
float lc_estimate_skew(const uint8_t *gray, int32_t w, int32_t h);

/* Bilinear rotation of 8-bit grayscale image around center; out-of-bounds filled with fill (v35.html warp) */
void lc_rotate_gray(const uint8_t *src, uint8_t *dst, int32_t w, int32_t h, float deg, uint8_t fill);

/* Bilinear rotation of RGBA (uint32_t) image around center; out-of-bounds filled with fill_rgba (v35.html warp) */
void lc_rotate_rgba(const uint32_t *src, uint32_t *dst, int32_t w, int32_t h, float deg, uint32_t fill_rgba);

/* 3-stage border & shadow band removal + 2-pass adaptive dilation (v35.html edgeMask) */
void lc_remove_borders_gray(const uint8_t *src, uint8_t *dst, int32_t w, int32_t h, uint8_t paper);
void lc_remove_borders_rgba(const uint32_t *src, uint32_t *dst, int32_t w, int32_t h, uint8_t paper);

/* Full grayscale/mono enhancement pipeline (1:1 v35.html proc); returns detected/applied angle in out_angle */
void lc_process_gray_pipeline(
  const uint8_t *src_gray,
  uint8_t *dst_gray,
  int32_t w,
  int32_t h,
  const LCScanParams *params,
  float *out_angle
);

#ifdef __cplusplus
}
#endif

#endif
