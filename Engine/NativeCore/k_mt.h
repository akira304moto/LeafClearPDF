#ifndef LEAFCLEAR_K_MT_H
#define LEAFCLEAR_K_MT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void lc_gray_rgba(const uint32_t *s, uint8_t *o, int32_t n);
void lc_box_f32(const float *a, float *o, float *t, double *c, int32_t w, int32_t h, double r);
void lc_denoise(const uint8_t *px, uint8_t *o, int32_t w, int32_t h);
int32_t lc_jb2gen(const uint8_t *px, int32_t w, int32_t h, uint8_t *bm, uint8_t *I, uint8_t *M, uint8_t *buf, int32_t cap, uint8_t *out);
int32_t lc_jb2sym(const uint8_t *px, int32_t w, int32_t h, uint8_t *work, int32_t wcap, uint8_t *out, int32_t ocap);

#ifdef __cplusplus
}
#endif

#endif
