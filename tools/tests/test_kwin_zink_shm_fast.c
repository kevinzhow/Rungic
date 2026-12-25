#define _GNU_SOURCE
#include <assert.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned int GLenum;
typedef int GLint;
typedef int GLsizei;
typedef unsigned int GLuint;
typedef unsigned int EGLBoolean;

#ifdef BUILD_FAKE_GL_LIB
GLint s_rl = 0, s_sp = 0, s_sr = 0, s_align = 4;
GLint s_swiz_r = 0x1903, s_swiz_g = 0x1904, s_swiz_b = 0x1905, s_swiz_a = 0x1906;
GLint s_img_ifmt = 0;
GLenum s_img_fmt = 0;
GLint s_sub_x = -1, s_sub_y = -1;
GLsizei s_sub_w = -1, s_sub_h = -1;
GLenum s_sub_fmt = 0;
const void *s_sub_ptr = NULL;
GLint s_sub_rl = -1, s_sub_sp = -1, s_sub_sr = -1;
EGLBoolean s_egl_make_current_ret = 1;
static uintptr_t s_next_ctx = 0x1000;

void glActiveTexture(GLenum t) { (void)t; }
void glBindTexture(GLenum t, GLuint id) { (void)t; (void)id; }
void glDeleteTextures(GLsizei n, const GLuint *ids) { (void)n; (void)ids; }
void glBindBuffer(GLenum t, GLuint b) { (void)t; (void)b; }
void glPixelStorei(GLenum p, GLint v) {
    if (p == 0x0CF2) s_rl = v;
    else if (p == 0x0CF4) s_sp = v;
    else if (p == 0x0CF3) s_sr = v;
    else if (p == 0x0CF5) s_align = v;
}
void glTexParameteri(GLenum t, GLenum p, GLint v) {
    (void)t;
    if (p == 0x8E42) s_swiz_r = v;
    else if (p == 0x8E43) s_swiz_g = v;
    else if (p == 0x8E44) s_swiz_b = v;
    else if (p == 0x8E45) s_swiz_a = v;
}
void glTexParameteriv(GLenum t, GLenum p, const GLint *v) {
    (void)t;
    if (p == 0x8E46) {
        s_swiz_r = v[0]; s_swiz_g = v[1]; s_swiz_b = v[2]; s_swiz_a = v[3];
    } else if (p == 0x8E42) s_swiz_r = v[0];
    else if (p == 0x8E43) s_swiz_g = v[0];
    else if (p == 0x8E44) s_swiz_b = v[0];
    else if (p == 0x8E45) s_swiz_a = v[0];
}
void glGetTexParameteriv(GLenum t, GLenum p, GLint *v) {
    (void)t;
    if (p == 0x8E42) v[0] = s_swiz_r;
    else if (p == 0x8E43) v[0] = s_swiz_g;
    else if (p == 0x8E44) v[0] = s_swiz_b;
    else if (p == 0x8E45) v[0] = s_swiz_a;
    else if (p == 0x8E46) {
        v[0] = s_swiz_r; v[1] = s_swiz_g; v[2] = s_swiz_b; v[3] = s_swiz_a;
    }
}
void glTexStorage2D(GLenum t, GLsizei l, GLenum i, GLsizei w, GLsizei h) {
    (void)t; (void)l; (void)w; (void)h;
    s_img_ifmt = (GLint)i;
}
void glTexImage2D(GLenum t, GLint l, GLint i, GLsizei w, GLsizei h, GLint b, GLenum f, GLenum ty, const void *p) {
    (void)t; (void)l; (void)w; (void)h; (void)b; (void)ty; (void)p;
    s_img_ifmt = i; s_img_fmt = f;
}
void glTexSubImage2D(GLenum t, GLint l, GLint x, GLint y, GLsizei w, GLsizei h, GLenum f, GLenum ty, const void *p) {
    (void)t; (void)l; (void)ty;
    s_sub_x = x; s_sub_y = y; s_sub_w = w; s_sub_h = h; s_sub_fmt = f; s_sub_ptr = p;
    s_sub_rl = s_rl; s_sub_sp = s_sp; s_sub_sr = s_sr;
}
void *eglCreateContext(void *dpy, void *cfg, void *share, const int *attr) {
    (void)dpy; (void)cfg; (void)share; (void)attr;
    s_next_ctx += 0x100;
    return (void *)s_next_ctx;
}
EGLBoolean eglMakeCurrent(void *dpy, void *draw, void *read, void *ctx) {
    (void)dpy; (void)draw; (void)read; (void)ctx;
    return s_egl_make_current_ret;
}
EGLBoolean eglDestroyContext(void *dpy, void *ctx) {
    (void)dpy; (void)ctx;
    return 1;
}
void *eglGetProcAddress(const char *name) {
    if (!name) return NULL;
    if (strcmp(name, "glTexStorage2D") == 0) return (void *)glTexStorage2D;
    if (strcmp(name, "glTexParameteri") == 0) return (void *)glTexParameteri;
    return NULL;
}
#else
extern GLint s_rl, s_sp, s_sr, s_align;
extern GLint s_swiz_r, s_swiz_g, s_swiz_b, s_swiz_a;
extern GLint s_img_ifmt;
extern GLenum s_img_fmt;
extern GLint s_sub_x, s_sub_y;
extern GLsizei s_sub_w, s_sub_h;
extern GLenum s_sub_fmt;
extern const void *s_sub_ptr;
extern GLint s_sub_rl, s_sub_sp, s_sub_sr;
extern EGLBoolean s_egl_make_current_ret;
extern void *eglGetProcAddress(const char *name);

int main(void) {
    // Strip exact self basename across colon/whitespace delimiters; keep neighbor & prefix-similar names.
    const char *preload = getenv("LD_PRELOAD");
    assert(preload != NULL && strcmp(preload, "/opt/keep_other.so:/opt/not_libkwin_zink_shm_fast.so") == 0);

    // NULL symbol lookup must not crash.
    const char *volatile null_sym = NULL;
    assert(dlsym(RTLD_DEFAULT, null_sym) == NULL);

    // Resolving exported EGL symbols via dlsym(RTLD_DEFAULT, ...) must NOT self-recurse!
    void *(*p_create_ctx)(void *, void *, void *, const int *) = dlsym(RTLD_DEFAULT, "eglCreateContext");
    EGLBoolean (*p_make_cur)(void *, void *, void *, void *) = dlsym(RTLD_DEFAULT, "eglMakeCurrent");
    EGLBoolean (*p_destroy_ctx)(void *, void *) = dlsym(RTLD_DEFAULT, "eglDestroyContext");
    void (*p_active)(GLenum) = dlsym(RTLD_DEFAULT, "glActiveTexture");
    void (*p_bind)(GLenum, GLuint) = dlsym(RTLD_DEFAULT, "glBindTexture");
    void (*p_del)(GLsizei, const GLuint *) = dlsym(RTLD_DEFAULT, "glDeleteTextures");
    void (*p_buf)(GLenum, GLuint) = dlsym(RTLD_DEFAULT, "glBindBuffer");
    void (*p_ps)(GLenum, GLint) = dlsym(RTLD_DEFAULT, "glPixelStorei");
    void (*p_tpi)(GLenum, GLenum, GLint) = eglGetProcAddress("glTexParameteri");
    void (*p_tpv)(GLenum, GLenum, const GLint *) = dlsym(RTLD_DEFAULT, "glTexParameteriv");
    void (*p_gtpv)(GLenum, GLenum, GLint *) = dlsym(RTLD_DEFAULT, "glGetTexParameteriv");
    void (*p_storage)(GLenum, GLsizei, GLenum, GLsizei, GLsizei) = eglGetProcAddress("glTexStorage2D");
    void (*p_img)(GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum, const void *) = dlsym(RTLD_DEFAULT, "glTexImage2D");
    void (*p_sub)(GLenum, GLint, GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, const void *) = dlsym(RTLD_DEFAULT, "glTexSubImage2D");

    void *ctx1 = p_create_ctx(NULL, NULL, NULL, NULL);
    void *ctx1_shared = p_create_ctx(NULL, NULL, ctx1, NULL);
    void *ctx2_isolated = p_create_ctx(NULL, NULL, NULL, NULL);
    assert(ctx1 && ctx1_shared && ctx2_isolated);
    assert(p_make_cur(NULL, NULL, NULL, ctx1) == 1);

    uint8_t buf[100 * 40 * 4];
    p_active(0x84C0);
    p_bind(0x0DE1, 7);
    p_img(0x0DE1, 0, 0x80E1, 100, 40, 0, 0x80E1, 0x1401, buf);
    assert(s_img_ifmt == 0x8058 && s_img_fmt == 0x1908);
    assert(s_swiz_r == 0x1905 && s_swiz_b == 0x1903);

    // Mip level > 0 on swizzled texture also rewrites BGRA -> RGBA8.
    p_img(0x0DE1, 1, 0x80E1, 50, 20, 0, 0x80E1, 0x1401, buf);
    assert(s_img_ifmt == 0x8058 && s_img_fmt == 0x1908);

    // XRGB8888 alpha swizzle composes with B<->R and round-trips through glGetTexParameteriv.
    GLint xrgb[4] = {0x1903, 0x1904, 0x1905, 1};
    p_tpv(0x0DE1, 0x8E46, xrgb);
    assert(s_swiz_r == 0x1905 && s_swiz_g == 0x1904 && s_swiz_b == 0x1903 && s_swiz_a == 1);
    GLint got[4] = {0};
    p_gtpv(0x0DE1, 0x8E46, got);
    assert(got[0] == 0x1903 && got[1] == 0x1904 && got[2] == 0x1905 && got[3] == 1);

    // Single-channel glTexParameteri and glTexParameteriv both remap R<->B.
    p_tpi(0x0DE1, 0x8E42, 0x1903);
    assert(s_swiz_r == 0x1905);
    GLint single_b = 0x1905;
    p_tpv(0x0DE1, 0x8E44, &single_b);
    assert(s_swiz_b == 0x1903);

    // Subrect with SKIP_PIXELS/ROWS advances pointer and zeros SP/SR, respecting UNPACK_ALIGNMENT=8.
    p_ps(0x0CF5, 8);
    p_ps(0x0CF2, 99);
    p_ps(0x0CF4, 5);
    p_ps(0x0CF3, 10);
    p_ps(0x0CF4, -3);
    p_sub(0x0DE1, 0, 5, 10, 40, 20, 0x80E1, 0x1401, buf);
    assert(s_sub_fmt == 0x1908);
    assert(s_sub_x == 5 && s_sub_y == 10 && s_sub_w == 40 && s_sub_h == 20);
    assert(s_sub_sp == 0 && s_sub_sr == 0 && s_sub_rl == 99);
    assert(s_sub_ptr == buf + 10 * 400 + 5 * 4);
    assert(s_sp == 5 && s_sr == 10);

    // Bound PBO bypasses pointer rewriting but STILL rewrites BGRA -> RGBA on swizzled texture.
    p_buf(0x88EC, 1);
    p_sub(0x0DE1, 0, 5, 10, 40, 20, 0x80E1, 0x1401, (const void *)0x100);
    assert(s_sub_fmt == 0x1908 && s_sub_ptr == (const void *)0x100 && s_sub_sp == 5);
    p_buf(0x88EC, 0);

    // Multi-unit tracking: GL_TEXTURE1 binding does not clobber GL_TEXTURE0.
    p_active(0x84C1);
    p_bind(0x0DE1, 9);
    p_sub(0x0DE1, 0, 0, 0, 10, 10, 0x80E1, 0x1401, buf);
    assert(s_sub_fmt == 0x80E1);
    p_active(0x84C0);

    // Shared context sees texture 7 as BGRA-swizzled; isolated context does NOT alias texture 7!
    assert(p_make_cur(NULL, NULL, NULL, ctx1_shared) == 1);
    p_bind(0x0DE1, 7);
    p_sub(0x0DE1, 0, 0, 0, 10, 10, 0x80E1, 0x1401, buf);
    assert(s_sub_fmt == 0x1908);

    assert(p_make_cur(NULL, NULL, NULL, ctx2_isolated) == 1);
    p_bind(0x0DE1, 7);
    p_img(0x0DE1, 0, 0x8058, 16, 16, 0, 0x1908, 0x1401, buf);
    p_sub(0x0DE1, 0, 0, 0, 10, 10, 0x80E1, 0x1401, buf);
    assert(s_sub_fmt == 0x80E1);

    // Failed eglMakeCurrent preserves active context state.
    s_egl_make_current_ret = 0;
    assert(p_make_cur(NULL, NULL, NULL, ctx1) == 0);
    s_egl_make_current_ret = 1;
    assert(p_make_cur(NULL, NULL, NULL, ctx1) == 1);
    // Texture 7 in ctx1 is still swizzled despite ctx2 reallocating its own texture 7!
    p_sub(0x0DE1, 0, 5, 10, 40, 20, 0x80E1, 0x1401, buf);
    assert(s_sub_fmt == 0x1908 && s_sub_ptr == buf + 10 * 400 + 5 * 4);

    // glTexStorage2D + glDeleteTextures round-trip.
    p_bind(0x0DE1, 11);
    p_storage(0x0DE1, 1, 0x93A1, 32, 32);
    assert(s_img_ifmt == 0x8058 && s_swiz_r == 0x1905 && s_swiz_b == 0x1903);
    GLuint del_id = 11;
    p_del(1, &del_id);
    p_bind(0x0DE1, 11);
    p_sub(0x0DE1, 0, 0, 0, 8, 8, 0x80E1, 0x1401, buf);
    assert(s_sub_fmt == 0x80E1);

    // Reallocating texture 7 in ctx1 with non-BGRA resets swizzle back to R=RED, B=BLUE.
    p_bind(0x0DE1, 7);
    p_img(0x0DE1, 0, 0x8058, 100, 40, 0, 0x1908, 0x1401, buf);
    assert(s_swiz_r == 0x1903 && s_swiz_b == 0x1905);

    // Texture ID >= 65536 is not tracked and must not rewrite BGRA -> RGBA8.
    p_bind(0x0DE1, 70000);
    p_img(0x0DE1, 0, 0x80E1, 16, 16, 0, 0x80E1, 0x1401, buf);
    assert(s_img_ifmt == 0x80E1 && s_img_fmt == 0x80E1);

    // Destroying a context while it is still current keeps its tex_group alive until unbind (EGL 3.7.2).
    p_bind(0x0DE1, 15);
    p_img(0x0DE1, 0, 0x80E1, 16, 16, 0, 0x80E1, 0x1401, buf);
    assert(p_destroy_ctx(NULL, ctx1_shared) == 1);
    assert(p_destroy_ctx(NULL, ctx1) == 1);
    p_sub(0x0DE1, 0, 0, 0, 8, 8, 0x80E1, 0x1401, buf);
    assert(s_sub_fmt == 0x1908);
    assert(p_make_cur(NULL, NULL, NULL, NULL) == 1);
    assert(p_destroy_ctx(NULL, ctx2_isolated) == 1);

    puts("KWIN_SHM_FAST_UNIT_OK");
    return 0;
}
#endif
