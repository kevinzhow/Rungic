// SPDX-License-Identifier: MIT
// Preloaded into kwin_wayland under Mesa Zink to bypass slow BGRA uploads (re-stored as
// GL_RGBA8 with R<->B hardware swizzle) and non-zero GL_UNPACK_SKIP_{PIXELS,ROWS} offsets.

#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned int GLenum;
typedef int GLint;
typedef int GLsizei;
typedef unsigned int GLuint;
typedef unsigned int EGLBoolean;

#define EGL_TRUE                 1u
#define GL_UNPACK_ROW_LENGTH     0x0CF2
#define GL_UNPACK_SKIP_ROWS      0x0CF3
#define GL_UNPACK_SKIP_PIXELS    0x0CF4
#define GL_UNPACK_ALIGNMENT      0x0CF5
#define GL_TEXTURE_2D            0x0DE1
#define GL_TEXTURE0              0x84C0
#define GL_RGBA                  0x1908
#define GL_RGBA8                 0x8058
#define GL_BGRA_EXT              0x80E1
#define GL_BGRA8_EXT             0x93A1
#define GL_UNSIGNED_BYTE         0x1401
#define GL_PIXEL_UNPACK_BUFFER   0x88EC
#define GL_TEXTURE_SWIZZLE_R     0x8E42
#define GL_TEXTURE_SWIZZLE_G     0x8E43
#define GL_TEXTURE_SWIZZLE_B     0x8E44
#define GL_TEXTURE_SWIZZLE_A     0x8E45
#define GL_TEXTURE_SWIZZLE_RGBA  0x8E46
#define GL_RED                   0x1903
#define GL_BLUE                  0x1905

#define MAX_TRACKED_TEXTURES 65536u
#define MAX_TEX_UNITS        32u
#define MAX_EGL_CONTEXTS     64u
#define SELF_LIB_BASENAME    "libkwin_zink_shm_fast.so"

struct tex_group {
    uint32_t refs;
    uint8_t swizzled[MAX_TRACKED_TEXTURES];
};

struct gl_ctx_state {
    GLint rl;
    GLint sp;
    GLint sr;
    GLint align;
    GLuint unpack_pbo;
    GLuint active_unit;
    GLuint bound_tex[MAX_TEX_UNITS];
};

struct egl_ctx_slot {
    void *ctx;
    struct tex_group *group;
    struct gl_ctx_state state;
};

static struct tex_group g_default_group = { .refs = 1u };
static struct egl_ctx_slot g_ctx_slots[MAX_EGL_CONTEXTS];
static pthread_mutex_t g_ctx_lock = PTHREAD_MUTEX_INITIALIZER;

static __thread void *g_cur_ctx = NULL;
static __thread struct tex_group *g_cur_group = &g_default_group;
static __thread struct gl_ctx_state g_state = {
    .rl = 0,
    .sp = 0,
    .sr = 0,
    .align = 4,
    .unpack_pbo = 0,
    .active_unit = 0,
    .bound_tex = {0},
};

static int g_enabled = 0;
static _Atomic(void *) g_gl_handle = NULL;

typedef void *(*dlsym_fn)(void *, const char *);
typedef void (*glActiveTexture_fn)(GLenum);
typedef void (*glBindTexture_fn)(GLenum, GLuint);
typedef void (*glDeleteTextures_fn)(GLsizei, const GLuint *);
typedef void (*glBindBuffer_fn)(GLenum, GLuint);
typedef void (*glPixelStorei_fn)(GLenum, GLint);
typedef void (*glTexParameteri_fn)(GLenum, GLenum, GLint);
typedef void (*glTexParameteriv_fn)(GLenum, GLenum, const GLint *);
typedef void (*glGetTexParameteriv_fn)(GLenum, GLenum, GLint *);
typedef void (*glTexStorage2D_fn)(GLenum, GLsizei, GLenum, GLsizei, GLsizei);
typedef void (*glTexImage2D_fn)(
    GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum, const void *);
typedef void (*glTexSubImage2D_fn)(
    GLenum, GLint, GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, const void *);
typedef void *(*eglGetProcAddress_fn)(const char *);
typedef void *(*eglCreateContext_fn)(void *, void *, void *, const int *);
typedef EGLBoolean (*eglMakeCurrent_fn)(void *, void *, void *, void *);
typedef EGLBoolean (*eglDestroyContext_fn)(void *, void *);

static _Atomic(void *) real_dlsym_ptr = NULL;
static _Atomic(void *) real_glActiveTexture_ptr = NULL;
static _Atomic(void *) real_glBindTexture_ptr = NULL;
static _Atomic(void *) real_glDeleteTextures_ptr = NULL;
static _Atomic(void *) real_glBindBuffer_ptr = NULL;
static _Atomic(void *) real_glPixelStorei_ptr = NULL;
static _Atomic(void *) real_glTexParameteri_ptr = NULL;
static _Atomic(void *) real_glTexParameteriv_ptr = NULL;
static _Atomic(void *) real_glGetTexParameteriv_ptr = NULL;
static _Atomic(void *) real_glTexStorage2D_ptr = NULL;
static _Atomic(void *) real_glTexImage2D_ptr = NULL;
static _Atomic(void *) real_glTexSubImage2D_ptr = NULL;
static _Atomic(void *) real_eglGetProcAddress_ptr = NULL;
static _Atomic(void *) real_eglCreateContext_ptr = NULL;
static _Atomic(void *) real_eglMakeCurrent_ptr = NULL;
static _Atomic(void *) real_eglDestroyContext_ptr = NULL;

void *eglCreateContext(void *dpy, void *config, void *share_ctx, const int *attrib_list);
EGLBoolean eglMakeCurrent(void *dpy, void *draw, void *read, void *ctx);
EGLBoolean eglDestroyContext(void *dpy, void *ctx);

static void reset_gl_ctx_state(struct gl_ctx_state *st) {
    memset(st, 0, sizeof(*st));
    st->align = 4;
}

static GLuint current_bound_tex(void) {
    if (g_state.active_unit < MAX_TEX_UNITS) {
        return g_state.bound_tex[g_state.active_unit];
    }
    return 0;
}

static void strip_self_from_ld_preload(void) {
    const char *preload = getenv("LD_PRELOAD");
    if (!preload || !preload[0]) return;
    size_t len = strlen(preload);
    char *copy = malloc(len + 1);
    char *out = malloc(len + 1);
    if (!copy || !out) {
        free(copy);
        free(out);
        return;
    }
    memcpy(copy, preload, len + 1);
    out[0] = '\0';
    size_t out_len = 0;
    char *saveptr = NULL;
    for (char *tok = strtok_r(copy, ": \t", &saveptr); tok; tok = strtok_r(NULL, ": \t", &saveptr)) {
        const char *slash = strrchr(tok, '/');
        const char *base = slash ? (slash + 1) : tok;
        if (strcmp(base, SELF_LIB_BASENAME) == 0) {
            continue;
        }
        size_t tlen = strlen(tok);
        if (out_len > 0) out[out_len++] = ':';
        memcpy(out + out_len, tok, tlen);
        out_len += tlen;
        out[out_len] = '\0';
    }
    if (out_len == 0) {
        unsetenv("LD_PRELOAD");
    } else {
        setenv("LD_PRELOAD", out, 1);
    }
    free(copy);
    free(out);
}

__attribute__((constructor))
static void kwin_zink_shm_fast_init(void) {
    const char *drv = getenv("MESA_LOADER_DRIVER_OVERRIDE");
    const char *flag = getenv("RAP_KWIN_SHM_FAST");
    g_enabled = (drv && strcmp(drv, "zink") == 0) && (!flag || strcmp(flag, "0") != 0);
    strip_self_from_ld_preload();
}

static dlsym_fn get_real_dlsym(void) {
    void *p = atomic_load_explicit(&real_dlsym_ptr, memory_order_acquire);
    if (!p) {
        p = dlvsym(RTLD_NEXT, "dlsym", "GLIBC_2.17");
        if (!p) p = dlvsym(RTLD_NEXT, "dlsym", "GLIBC_2.2.5");
        if (!p) p = dlvsym(RTLD_NEXT, "dlsym", "GLIBC_2.34");
        if (p) {
            atomic_store_explicit(&real_dlsym_ptr, p, memory_order_release);
        }
    }
    return (dlsym_fn)p;
}

static void *resolve_fallback(const char *name) {
    dlsym_fn real_ds = get_real_dlsym();
    void *glh = atomic_load_explicit(&g_gl_handle, memory_order_acquire);
    void *p = (real_ds && glh) ? real_ds(glh, name) : NULL;
    if (!p && real_ds) p = real_ds(RTLD_DEFAULT, name);
    eglGetProcAddress_fn egl_gpa =
        (eglGetProcAddress_fn)atomic_load_explicit(&real_eglGetProcAddress_ptr, memory_order_acquire);
    if (!p && egl_gpa) p = egl_gpa(name);
    return p;
}

static void *resolve_egl_next(_Atomic(void *) *slot, const char *name, void *self_fn) {
    void *p = atomic_load_explicit(slot, memory_order_acquire);
    if (p && p != self_fn) return p;
    dlsym_fn real_ds = get_real_dlsym();
    if (!real_ds) return NULL;
    p = real_ds(RTLD_NEXT, name);
    if (p && p != self_fn) {
        atomic_store_explicit(slot, p, memory_order_release);
        return p;
    }
    return NULL;
}

static glTexParameteri_fn resolve_gl_tex_parameteri(void) {
    void *p = atomic_load_explicit(&real_glTexParameteri_ptr, memory_order_acquire);
    if (!p) {
        p = resolve_fallback("glTexParameteri");
        if (p) atomic_store_explicit(&real_glTexParameteri_ptr, p, memory_order_release);
    }
    return (glTexParameteri_fn)p;
}

static GLint remap_rb_swizzle(GLint param) {
    if (param == GL_RED) return GL_BLUE;
    if (param == GL_BLUE) return GL_RED;
    return param;
}

static int tex_is_bgra_swizzled(GLuint tex) {
    if (tex == 0 || tex >= MAX_TRACKED_TEXTURES) return 0;
    pthread_mutex_lock(&g_ctx_lock);
    struct tex_group *grp = g_cur_group ? g_cur_group : &g_default_group;
    uint8_t v = grp->swizzled[tex];
    pthread_mutex_unlock(&g_ctx_lock);
    return v != 0;
}

static uint8_t tex_swap_swizzled(GLuint tex, uint8_t swizzled) {
    if (tex == 0 || tex >= MAX_TRACKED_TEXTURES) return 0;
    pthread_mutex_lock(&g_ctx_lock);
    struct tex_group *grp = g_cur_group ? g_cur_group : &g_default_group;
    uint8_t prev = grp->swizzled[tex];
    grp->swizzled[tex] = swizzled;
    pthread_mutex_unlock(&g_ctx_lock);
    return prev;
}

static struct egl_ctx_slot *find_ctx_slot_locked(void *ctx) {
    for (size_t i = 0; i < MAX_EGL_CONTEXTS; i++) {
        if (g_ctx_slots[i].ctx == ctx) return &g_ctx_slots[i];
    }
    return NULL;
}

static struct egl_ctx_slot *find_or_alloc_ctx_slot_locked(void *ctx) {
    size_t free_idx = MAX_EGL_CONTEXTS;
    for (size_t i = 0; i < MAX_EGL_CONTEXTS; i++) {
        if (g_ctx_slots[i].ctx == ctx) return &g_ctx_slots[i];
        if (g_ctx_slots[i].ctx == NULL && free_idx == MAX_EGL_CONTEXTS) free_idx = i;
    }
    if (free_idx == MAX_EGL_CONTEXTS) return NULL;
    g_ctx_slots[free_idx].ctx = ctx;
    g_ctx_slots[free_idx].group = NULL;
    reset_gl_ctx_state(&g_ctx_slots[free_idx].state);
    return &g_ctx_slots[free_idx];
}

static struct tex_group *alloc_tex_group_locked(void) {
    struct tex_group *grp = calloc(1, sizeof(*grp));
    if (grp) grp->refs = 1u;
    return grp;
}

static void release_tex_group_locked(struct tex_group *grp) {
    if (!grp || grp == &g_default_group) return;
    if (grp->refs > 0) grp->refs--;
    if (grp->refs == 0) free(grp);
}

static void my_glActiveTexture(GLenum texture) {
    if (texture >= GL_TEXTURE0 && (texture - GL_TEXTURE0) < MAX_TEX_UNITS) {
        g_state.active_unit = texture - GL_TEXTURE0;
    } else {
        g_state.active_unit = MAX_TEX_UNITS;
    }
    glActiveTexture_fn fn =
        (glActiveTexture_fn)atomic_load_explicit(&real_glActiveTexture_ptr, memory_order_acquire);
    if (fn) fn(texture);
}

static void my_glBindTexture(GLenum target, GLuint texture) {
    if (target == GL_TEXTURE_2D && g_state.active_unit < MAX_TEX_UNITS) {
        g_state.bound_tex[g_state.active_unit] = texture;
    }
    glBindTexture_fn fn =
        (glBindTexture_fn)atomic_load_explicit(&real_glBindTexture_ptr, memory_order_acquire);
    if (fn) fn(target, texture);
}

static void my_glDeleteTextures(GLsizei n, const GLuint *textures) {
    if (textures && n > 0) {
        pthread_mutex_lock(&g_ctx_lock);
        struct tex_group *grp = g_cur_group ? g_cur_group : &g_default_group;
        for (GLsizei i = 0; i < n; i++) {
            GLuint id = textures[i];
            if (id > 0 && id < MAX_TRACKED_TEXTURES) {
                grp->swizzled[id] = 0;
            }
        }
        pthread_mutex_unlock(&g_ctx_lock);
        for (GLuint u = 0; u < MAX_TEX_UNITS; u++) {
            for (GLsizei i = 0; i < n; i++) {
                if (g_state.bound_tex[u] == textures[i]) {
                    g_state.bound_tex[u] = 0;
                }
            }
        }
    }
    glDeleteTextures_fn fn =
        (glDeleteTextures_fn)atomic_load_explicit(&real_glDeleteTextures_ptr, memory_order_acquire);
    if (fn) fn(n, textures);
}

static void my_glBindBuffer(GLenum target, GLuint buffer) {
    if (target == GL_PIXEL_UNPACK_BUFFER) g_state.unpack_pbo = buffer;
    glBindBuffer_fn fn =
        (glBindBuffer_fn)atomic_load_explicit(&real_glBindBuffer_ptr, memory_order_acquire);
    if (fn) fn(target, buffer);
}

static void my_glPixelStorei(GLenum pname, GLint param) {
    if (pname == GL_UNPACK_ROW_LENGTH && param >= 0) g_state.rl = param;
    else if (pname == GL_UNPACK_SKIP_PIXELS && param >= 0) g_state.sp = param;
    else if (pname == GL_UNPACK_SKIP_ROWS && param >= 0) g_state.sr = param;
    else if (pname == GL_UNPACK_ALIGNMENT &&
             (param == 1 || param == 2 || param == 4 || param == 8)) {
        g_state.align = param;
    }
    glPixelStorei_fn fn =
        (glPixelStorei_fn)atomic_load_explicit(&real_glPixelStorei_ptr, memory_order_acquire);
    if (fn) fn(pname, param);
}

static void my_glTexParameteri(GLenum target, GLenum pname, GLint param) {
    if (g_enabled && target == GL_TEXTURE_2D && tex_is_bgra_swizzled(current_bound_tex())) {
        if (pname == GL_TEXTURE_SWIZZLE_R || pname == GL_TEXTURE_SWIZZLE_G ||
            pname == GL_TEXTURE_SWIZZLE_B || pname == GL_TEXTURE_SWIZZLE_A) {
            param = remap_rb_swizzle(param);
        }
    }
    glTexParameteri_fn fn =
        (glTexParameteri_fn)atomic_load_explicit(&real_glTexParameteri_ptr, memory_order_acquire);
    if (fn) fn(target, pname, param);
}

static void my_glTexParameteriv(GLenum target, GLenum pname, const GLint *params) {
    glTexParameteriv_fn fn =
        (glTexParameteriv_fn)atomic_load_explicit(&real_glTexParameteriv_ptr, memory_order_acquire);
    if (!fn) return;
    if (g_enabled && params && target == GL_TEXTURE_2D &&
        tex_is_bgra_swizzled(current_bound_tex())) {
        if (pname == GL_TEXTURE_SWIZZLE_RGBA) {
            GLint remapped[4] = {
                remap_rb_swizzle(params[0]),
                remap_rb_swizzle(params[1]),
                remap_rb_swizzle(params[2]),
                remap_rb_swizzle(params[3]),
            };
            fn(target, pname, remapped);
            return;
        }
        if (pname == GL_TEXTURE_SWIZZLE_R || pname == GL_TEXTURE_SWIZZLE_G ||
            pname == GL_TEXTURE_SWIZZLE_B || pname == GL_TEXTURE_SWIZZLE_A) {
            GLint remapped = remap_rb_swizzle(params[0]);
            fn(target, pname, &remapped);
            return;
        }
    }
    fn(target, pname, params);
}

static void my_glGetTexParameteriv(GLenum target, GLenum pname, GLint *params) {
    glGetTexParameteriv_fn fn =
        (glGetTexParameteriv_fn)atomic_load_explicit(&real_glGetTexParameteriv_ptr, memory_order_acquire);
    if (!fn) return;
    fn(target, pname, params);
    if (g_enabled && params && target == GL_TEXTURE_2D && tex_is_bgra_swizzled(current_bound_tex())) {
        if (pname == GL_TEXTURE_SWIZZLE_R || pname == GL_TEXTURE_SWIZZLE_G ||
            pname == GL_TEXTURE_SWIZZLE_B || pname == GL_TEXTURE_SWIZZLE_A) {
            params[0] = remap_rb_swizzle(params[0]);
        } else if (pname == GL_TEXTURE_SWIZZLE_RGBA) {
            for (int i = 0; i < 4; i++) {
                params[i] = remap_rb_swizzle(params[i]);
            }
        }
    }
}

static void my_glTexStorage2D(
    GLenum target, GLsizei levels, GLenum internalformat, GLsizei width, GLsizei height) {
    GLenum actual_ifmt = internalformat;
    uint8_t swizzled = 0;
    uint8_t prev_swizzled = 0;
    GLuint bound = current_bound_tex();
    glTexParameteri_fn tp_fn = NULL;
    if (target == GL_TEXTURE_2D) {
        if (g_enabled && bound > 0 && bound < MAX_TRACKED_TEXTURES &&
            (internalformat == GL_BGRA8_EXT || internalformat == GL_BGRA_EXT)) {
            tp_fn = resolve_gl_tex_parameteri();
            if (tp_fn) {
                actual_ifmt = GL_RGBA8;
                swizzled = 1;
            }
        }
        prev_swizzled = tex_swap_swizzled(bound, swizzled);
    }
    glTexStorage2D_fn fn =
        (glTexStorage2D_fn)atomic_load_explicit(&real_glTexStorage2D_ptr, memory_order_acquire);
    if (fn) fn(target, levels, actual_ifmt, width, height);
    if (swizzled && tp_fn) {
        tp_fn(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_BLUE);
        tp_fn(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_B, GL_RED);
    } else if (prev_swizzled) {
        glTexParameteri_fn reset_fn = tp_fn ? tp_fn : resolve_gl_tex_parameteri();
        if (reset_fn) {
            reset_fn(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_RED);
            reset_fn(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_B, GL_BLUE);
        }
    }
}

static void my_glTexImage2D(
    GLenum target, GLint level, GLint internalformat, GLsizei width, GLsizei height,
    GLint border, GLenum format, GLenum type, const void *pixels) {
    GLint actual_ifmt = internalformat;
    GLenum actual_fmt = format;
    uint8_t swizzled = 0;
    uint8_t prev_swizzled = 0;
    GLuint bound = current_bound_tex();
    glTexParameteri_fn tp_fn = NULL;
    if (target == GL_TEXTURE_2D) {
        int bgra_u8 = (internalformat == GL_BGRA8_EXT || internalformat == GL_BGRA_EXT) &&
                      format == GL_BGRA_EXT && type == GL_UNSIGNED_BYTE;
        if (level == 0) {
            if (g_enabled && bound > 0 && bound < MAX_TRACKED_TEXTURES && bgra_u8) {
                tp_fn = resolve_gl_tex_parameteri();
                if (tp_fn) {
                    actual_ifmt = GL_RGBA8;
                    actual_fmt = GL_RGBA;
                    swizzled = 1;
                }
            }
            prev_swizzled = tex_swap_swizzled(bound, swizzled);
        } else if (g_enabled && bgra_u8 && tex_is_bgra_swizzled(bound)) {
            actual_ifmt = GL_RGBA8;
            actual_fmt = GL_RGBA;
        }
    }
    glTexImage2D_fn fn =
        (glTexImage2D_fn)atomic_load_explicit(&real_glTexImage2D_ptr, memory_order_acquire);
    if (fn) fn(target, level, actual_ifmt, width, height, border, actual_fmt, type, pixels);
    if (target == GL_TEXTURE_2D && level == 0) {
        if (swizzled && tp_fn) {
            tp_fn(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_BLUE);
            tp_fn(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_B, GL_RED);
        } else if (prev_swizzled) {
            glTexParameteri_fn reset_fn = tp_fn ? tp_fn : resolve_gl_tex_parameteri();
            if (reset_fn) {
                reset_fn(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_R, GL_RED);
                reset_fn(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_B, GL_BLUE);
            }
        }
    }
}

static void my_glTexSubImage2D(
    GLenum target, GLint level, GLint xoffset, GLint yoffset, GLsizei width, GLsizei height,
    GLenum format, GLenum type, const void *pixels) {
    glTexSubImage2D_fn fn =
        (glTexSubImage2D_fn)atomic_load_explicit(&real_glTexSubImage2D_ptr, memory_order_acquire);
    if (!fn) return;
    if (!g_enabled || target != GL_TEXTURE_2D) {
        fn(target, level, xoffset, yoffset, width, height, format, type, pixels);
        return;
    }

    int swizzled = tex_is_bgra_swizzled(current_bound_tex());
    GLenum actual_fmt = (swizzled && format == GL_BGRA_EXT) ? GL_RGBA : format;

    if (g_state.unpack_pbo != 0 || pixels == NULL ||
        type != GL_UNSIGNED_BYTE || width <= 0 || height <= 0) {
        fn(target, level, xoffset, yoffset, width, height, actual_fmt, type, pixels);
        return;
    }

    GLint orig_rl = g_state.rl;
    GLint orig_sp = g_state.sp;
    GLint orig_sr = g_state.sr;

    if ((actual_fmt == GL_BGRA_EXT || actual_fmt == GL_RGBA) && (orig_sp > 0 || orig_sr > 0)) {
        void *ps_p = atomic_load_explicit(&real_glPixelStorei_ptr, memory_order_acquire);
        if (!ps_p) {
            ps_p = resolve_fallback("glPixelStorei");
            if (ps_p) atomic_store_explicit(&real_glPixelStorei_ptr, ps_p, memory_order_release);
        }
        if (ps_p) {
            glPixelStorei_fn ps_fn = (glPixelStorei_fn)ps_p;
            GLint row_pixels = (orig_rl > 0) ? orig_rl : width;
            size_t align = (g_state.align == 1 || g_state.align == 2 ||
                            g_state.align == 4 || g_state.align == 8)
                               ? (size_t)g_state.align
                               : 4u;
            size_t raw_row = (size_t)row_pixels * 4u;
            size_t stride_bytes = (raw_row + (align - 1u)) & ~(align - 1u);
            const uint8_t *ptr = (const uint8_t *)pixels +
                                 (size_t)orig_sr * stride_bytes + (size_t)orig_sp * 4u;
            ps_fn(GL_UNPACK_SKIP_PIXELS, 0);
            ps_fn(GL_UNPACK_SKIP_ROWS, 0);
            fn(target, level, xoffset, yoffset, width, height, actual_fmt, type, ptr);
            ps_fn(GL_UNPACK_SKIP_PIXELS, orig_sp);
            ps_fn(GL_UNPACK_SKIP_ROWS, orig_sr);
            return;
        }
    }

    fn(target, level, xoffset, yoffset, width, height, actual_fmt, type, pixels);
}

void *eglCreateContext(void *dpy, void *config, void *share_ctx, const int *attrib_list) {
    eglCreateContext_fn fn = (eglCreateContext_fn)resolve_egl_next(
        &real_eglCreateContext_ptr, "eglCreateContext", (void *)eglCreateContext);
    if (!fn) return NULL;
    void *ctx = fn(dpy, config, share_ctx, attrib_list);
    if (!ctx) return NULL;

    pthread_mutex_lock(&g_ctx_lock);
    struct tex_group *grp = NULL;
    if (share_ctx != NULL) {
        struct egl_ctx_slot *share_slot = find_or_alloc_ctx_slot_locked(share_ctx);
        if (share_slot) {
            if (!share_slot->group) share_slot->group = alloc_tex_group_locked();
            grp = share_slot->group;
            if (grp) grp->refs++;
        }
    }
    if (!grp) grp = alloc_tex_group_locked();
    struct egl_ctx_slot *slot = find_or_alloc_ctx_slot_locked(ctx);
    if (slot) {
        if (slot->group && slot->group != grp) release_tex_group_locked(slot->group);
        slot->group = grp;
    } else if (grp) {
        release_tex_group_locked(grp);
    }
    pthread_mutex_unlock(&g_ctx_lock);
    return ctx;
}

EGLBoolean eglMakeCurrent(void *dpy, void *draw, void *read, void *ctx) {
    eglMakeCurrent_fn fn = (eglMakeCurrent_fn)resolve_egl_next(
        &real_eglMakeCurrent_ptr, "eglMakeCurrent", (void *)eglMakeCurrent);
    if (!fn) return 0;
    EGLBoolean ok = fn(dpy, draw, read, ctx);
    if (ok != EGL_TRUE || ctx == g_cur_ctx) {
        return ok;
    }

    pthread_mutex_lock(&g_ctx_lock);
    if (g_cur_ctx != NULL) {
        // Non-allocating lookup: if another thread already destroyed g_cur_ctx, do not resurrect it.
        struct egl_ctx_slot *prev_slot = find_ctx_slot_locked(g_cur_ctx);
        if (prev_slot) {
            prev_slot->state = g_state;
        }
    }
    release_tex_group_locked(g_cur_group);

    reset_gl_ctx_state(&g_state);
    g_cur_group = &g_default_group;
    if (ctx != NULL) {
        struct egl_ctx_slot *slot = find_or_alloc_ctx_slot_locked(ctx);
        if (slot) {
            if (!slot->group) slot->group = alloc_tex_group_locked();
            g_state = slot->state;
            if (slot->group) {
                slot->group->refs++;
                g_cur_group = slot->group;
            }
        }
    }
    g_cur_ctx = ctx;
    pthread_mutex_unlock(&g_ctx_lock);
    return ok;
}

EGLBoolean eglDestroyContext(void *dpy, void *ctx) {
    eglDestroyContext_fn fn = (eglDestroyContext_fn)resolve_egl_next(
        &real_eglDestroyContext_ptr, "eglDestroyContext", (void *)eglDestroyContext);
    if (!fn) return 0;
    EGLBoolean ok = fn(dpy, ctx);
    if (ok == EGL_TRUE && ctx != NULL) {
        pthread_mutex_lock(&g_ctx_lock);
        for (size_t i = 0; i < MAX_EGL_CONTEXTS; i++) {
            if (g_ctx_slots[i].ctx == ctx) {
                struct tex_group *grp = g_ctx_slots[i].group;
                g_ctx_slots[i].ctx = NULL;
                g_ctx_slots[i].group = NULL;
                reset_gl_ctx_state(&g_ctx_slots[i].state);
                // Per EGL 3.7.2, any thread where ctx is still current keeps its own TLS ref on
                // grp until eglMakeCurrent unbinds it.
                release_tex_group_locked(grp);
                break;
            }
        }
        pthread_mutex_unlock(&g_ctx_lock);
    }
    return ok;
}

#define WRAP_GL_SYM(name, slot, wrapper)                                     \
    do {                                                                     \
        if (strcmp(sym, name) == 0) {                                        \
            if (orig == (void *)(wrapper)) return orig;                      \
            atomic_store_explicit(&(slot), orig, memory_order_release);      \
            if (handle && handle != RTLD_DEFAULT && handle != RTLD_NEXT) {   \
                atomic_store_explicit(&g_gl_handle, handle, memory_order_release); \
            }                                                                \
            return (void *)(wrapper);                                        \
        }                                                                    \
    } while (0)

#define WRAP_EGL_SYM(name, slot, wrapper)                                    \
    do {                                                                     \
        if (strcmp(sym, name) == 0) {                                        \
            if (orig != (void *)(wrapper)) {                                 \
                atomic_store_explicit(&(slot), orig, memory_order_release);  \
            } else {                                                         \
                resolve_egl_next(&(slot), name, (void *)(wrapper));          \
            }                                                                \
            return (void *)(wrapper);                                        \
        }                                                                    \
    } while (0)

static void *maybe_wrap(void *handle, const char *sym, void *orig) {
    if (!orig || !sym) return orig;
    WRAP_GL_SYM("glActiveTexture", real_glActiveTexture_ptr, my_glActiveTexture);
    WRAP_GL_SYM("glBindTexture", real_glBindTexture_ptr, my_glBindTexture);
    WRAP_GL_SYM("glDeleteTextures", real_glDeleteTextures_ptr, my_glDeleteTextures);
    WRAP_GL_SYM("glBindBuffer", real_glBindBuffer_ptr, my_glBindBuffer);
    WRAP_GL_SYM("glPixelStorei", real_glPixelStorei_ptr, my_glPixelStorei);
    WRAP_GL_SYM("glTexParameteri", real_glTexParameteri_ptr, my_glTexParameteri);
    WRAP_GL_SYM("glTexParameteriv", real_glTexParameteriv_ptr, my_glTexParameteriv);
    WRAP_GL_SYM("glGetTexParameteriv", real_glGetTexParameteriv_ptr, my_glGetTexParameteriv);
    WRAP_GL_SYM("glTexStorage2D", real_glTexStorage2D_ptr, my_glTexStorage2D);
    WRAP_GL_SYM("glTexImage2D", real_glTexImage2D_ptr, my_glTexImage2D);
    WRAP_GL_SYM("glTexSubImage2D", real_glTexSubImage2D_ptr, my_glTexSubImage2D);
    WRAP_EGL_SYM("eglCreateContext", real_eglCreateContext_ptr, eglCreateContext);
    WRAP_EGL_SYM("eglMakeCurrent", real_eglMakeCurrent_ptr, eglMakeCurrent);
    WRAP_EGL_SYM("eglDestroyContext", real_eglDestroyContext_ptr, eglDestroyContext);
    return orig;
}

void *dlsym(void *handle, const char *symbol) {
    dlsym_fn real_ds = get_real_dlsym();
    if (!real_ds) return NULL;
    const char *volatile sym_v = symbol;
    if (!sym_v) return NULL;
    void *orig = real_ds(handle, symbol);
    if ((symbol[0] == 'g' && symbol[1] == 'l') ||
        (symbol[0] == 'e' && symbol[1] == 'g' && symbol[2] == 'l')) {
        return maybe_wrap(handle, symbol, orig);
    }
    return orig;
}

void *eglGetProcAddress(const char *procname) {
    eglGetProcAddress_fn egl_gpa = (eglGetProcAddress_fn)resolve_egl_next(
        &real_eglGetProcAddress_ptr, "eglGetProcAddress", (void *)eglGetProcAddress);
    void *orig = egl_gpa ? egl_gpa(procname) : NULL;
    if (procname && ((procname[0] == 'g' && procname[1] == 'l') ||
                     (procname[0] == 'e' && procname[1] == 'g' && procname[2] == 'l'))) {
        return maybe_wrap(NULL, procname, orig);
    }
    return orig;
}
