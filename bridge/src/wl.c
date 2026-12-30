/* omarkable-panel: minimal Wayland client for wlr-screencopy (wire protocol by hand).
 * SPDX-License-Identifier: MIT
 *
 * Only what the bridge needs: wl_display, wl_registry, wl_callback, wl_shm, wl_shm_pool,
 * wl_buffer, wl_output and zwlr_screencopy_manager_v1 / zwlr_screencopy_frame_v1
 * (wlr-protocols, versions 1 to 3). Written by hand so the binary depends on nothing but
 * glibc and runs unchanged on the stock OS or inside the Arch chroot. */
#define _GNU_SOURCE
#include "wl.h"
#include "pixfmt.h"

#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

enum objtype {
    OBJ_FREE = 0, OBJ_DISPLAY, OBJ_REGISTRY, OBJ_CALLBACK, OBJ_SHM, OBJ_POOL, OBJ_BUFFER,
    OBJ_OUTPUT, OBJ_SCREENCOPY, OBJ_FRAME, OBJ_ZOMBIE
};

#define MAX_IDS 1024
#define MAX_OUTPUTS 8

struct output {
    uint32_t global, id, version;
    char name[64];
    int width, height;
};

struct omk_wl {
    int fd;
    int verbose;
    uint8_t types[MAX_IDS];
    uint8_t out[16384];
    size_t out_len;
    int out_fds[4];
    int n_out_fds;
    uint8_t in[65536];
    size_t in_len;

    uint32_t registry, shm, screencopy, screencopy_version;
    uint32_t shm_global, screencopy_global, screencopy_global_version;
    struct output outputs[MAX_OUTPUTS];
    int n_outputs;
    struct output *output;
    uint32_t sync_cb;
    int sync_done;

    /* shm buffer */
    uint32_t pool, buffer;
    int buf_fd;
    uint8_t *buf_map;
    size_t buf_size;
    int buf_w, buf_h, buf_stride, buf_format;
    int buf_swap;    /* the buffer's format has red and blue swapped: convert each frame on arrival */
    int buf_fresh;   /* a new buffer since the last frame: convert all of it (the reader takes it all) */

    /* current capture */
    uint32_t frame;
    int with_damage;
    int offer_ok, offer_w, offer_h, offer_stride, offer_format;
    int offer_kind;  /* OMK_PIXFMT_NATIVE, or OMK_PIXFMT_SWAP_RB (XBGR8888 from sway on GLES2) */
    int copied;
    struct omk_frame cur;
    int fatal;
};

static uint32_t new_id(struct omk_wl *w, enum objtype t) {
    for (uint32_t i = 2; i < MAX_IDS; i++)
        if (w->types[i] == OBJ_FREE) { w->types[i] = (uint8_t)t; return i; }
    fprintf(stderr, "omarkable-panel: out of Wayland object ids\n");
    w->fatal = 1;
    return 0;
}

/* ---- request encoding ---- */
struct msg { uint8_t b[512]; size_t n; };

static void m_begin(struct msg *m) { m->n = 8; }
static void m_u32(struct msg *m, uint32_t v) { memcpy(m->b + m->n, &v, 4); m->n += 4; }
static void m_str(struct msg *m, const char *s) {
    uint32_t len = (uint32_t)strlen(s) + 1;
    m_u32(m, len);
    memcpy(m->b + m->n, s, len);
    size_t pad = (len + 3u) & ~3u;
    memset(m->b + m->n + len, 0, pad - len);
    m->n += pad;
}

static int queue(struct omk_wl *w, uint32_t id, uint16_t opcode, struct msg *m, int fd) {
    uint32_t h0 = id, h1 = ((uint32_t)m->n << 16) | opcode;
    memcpy(m->b, &h0, 4);
    memcpy(m->b + 4, &h1, 4);
    if (w->out_len + m->n > sizeof w->out || (fd >= 0 && w->n_out_fds >= 4))
        if (omk_wl_flush(w) < 0) return -1;
    memcpy(w->out + w->out_len, m->b, m->n);
    w->out_len += m->n;
    if (fd >= 0) w->out_fds[w->n_out_fds++] = fd;
    return 0;
}

int omk_wl_flush(struct omk_wl *w) {
    size_t off = 0;
    while (off < w->out_len) {
        struct iovec iov = {w->out + off, w->out_len - off};
        struct msghdr mh = {0};
        char cbuf[CMSG_SPACE(sizeof(int) * 4)];
        mh.msg_iov = &iov;
        mh.msg_iovlen = 1;
        if (w->n_out_fds > 0) {
            memset(cbuf, 0, sizeof cbuf);
            mh.msg_control = cbuf;
            mh.msg_controllen = CMSG_SPACE(sizeof(int) * w->n_out_fds);
            struct cmsghdr *c = CMSG_FIRSTHDR(&mh);
            c->cmsg_level = SOL_SOCKET;
            c->cmsg_type = SCM_RIGHTS;
            c->cmsg_len = CMSG_LEN(sizeof(int) * w->n_out_fds);
            memcpy(CMSG_DATA(c), w->out_fds, sizeof(int) * w->n_out_fds);
        }
        ssize_t r = sendmsg(w->fd, &mh, MSG_NOSIGNAL);
        if (r < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN) {
                struct pollfd p = {w->fd, POLLOUT, 0};
                poll(&p, 1, 1000);
                continue;
            }
            return -1;
        }
        w->n_out_fds = 0; /* fds go with the first byte sent */
        off += (size_t)r;
    }
    w->out_len = 0;
    return 0;
}

/* ---- requests ---- */
static void req_sync(struct omk_wl *w) {
    struct msg m; m_begin(&m);
    w->sync_cb = new_id(w, OBJ_CALLBACK);
    w->sync_done = 0;
    m_u32(&m, w->sync_cb);
    queue(w, 1, 0, &m, -1);
}

static uint32_t req_bind(struct omk_wl *w, uint32_t global, const char *iface, uint32_t ver,
                         enum objtype t) {
    struct msg m; m_begin(&m);
    uint32_t id = new_id(w, t);
    m_u32(&m, global);
    m_str(&m, iface);
    m_u32(&m, ver);
    m_u32(&m, id);
    queue(w, w->registry, 0, &m, -1);
    return id;
}

static void destroy_buffer(struct omk_wl *w) {
    struct msg m;
    if (w->buffer) { m_begin(&m); queue(w, w->buffer, 0, &m, -1); w->types[w->buffer] = OBJ_ZOMBIE; w->buffer = 0; }
    if (w->pool) { m_begin(&m); queue(w, w->pool, 1, &m, -1); w->types[w->pool] = OBJ_ZOMBIE; w->pool = 0; }
    omk_wl_flush(w);
    if (w->buf_map) munmap(w->buf_map, w->buf_size);
    if (w->buf_fd >= 0) close(w->buf_fd);
    w->buf_map = NULL;
    w->buf_fd = -1;
    w->buf_size = 0;
}

static int ensure_buffer(struct omk_wl *w, int width, int height, int stride, int format) {
    if (w->buffer && w->buf_w == width && w->buf_h == height && w->buf_stride == stride &&
        w->buf_format == format)
        return 0;
    destroy_buffer(w);
    size_t size = (size_t)stride * (size_t)height;
    int fd = memfd_create("omarkable-panel", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, (off_t)size) < 0) {
        fprintf(stderr, "omarkable-panel: shm buffer: %s\n", strerror(errno));
        if (fd >= 0) close(fd);
        return -1;
    }
    uint8_t *map = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (map == MAP_FAILED) {
        fprintf(stderr, "omarkable-panel: mmap: %s\n", strerror(errno));
        close(fd);
        return -1;
    }
    struct msg m;
    m_begin(&m);
    w->pool = new_id(w, OBJ_POOL);
    m_u32(&m, w->pool);
    m_u32(&m, (uint32_t)size);
    queue(w, w->shm, 0, &m, fd);
    m_begin(&m);
    w->buffer = new_id(w, OBJ_BUFFER);
    m_u32(&m, w->buffer);
    m_u32(&m, 0);
    m_u32(&m, (uint32_t)width);
    m_u32(&m, (uint32_t)height);
    m_u32(&m, (uint32_t)stride);
    m_u32(&m, (uint32_t)format);
    queue(w, w->pool, 0, &m, -1);
    if (omk_wl_flush(w) < 0) return -1;
    w->buf_fd = fd;
    w->buf_map = map;
    w->buf_size = size;
    w->buf_w = width;
    w->buf_h = height;
    w->buf_stride = stride;
    w->buf_format = format;
    w->buf_swap = omk_pixfmt_kind((uint32_t)format) == OMK_PIXFMT_SWAP_RB;
    w->buf_fresh = 1;
    if (w->verbose)
        fprintf(stderr, "omarkable-panel: shm buffer %dx%d stride %d format %d\n", width, height,
                stride, format);
    return 0;
}

static void frame_copy(struct omk_wl *w) {
    if (w->copied) return;
    if (!w->offer_ok) {
        fprintf(stderr, "omarkable-panel: compositor offers no XRGB8888/ARGB8888/XBGR8888/ABGR8888 shm buffer\n");
        w->fatal = 1;
        return;
    }
    if (ensure_buffer(w, w->offer_w, w->offer_h, w->offer_stride, w->offer_format) < 0) {
        w->fatal = 1;
        return;
    }
    struct msg m; m_begin(&m);
    m_u32(&m, w->buffer);
    int dmg = w->with_damage && w->screencopy_version >= 2;
    queue(w, w->frame, dmg ? 2 : 0, &m, -1);
    omk_wl_flush(w);
    w->copied = 1;
    w->cur.full = !dmg;
}

void omk_wl_cancel(struct omk_wl *w) {
    if (!w->frame) return;
    struct msg m; m_begin(&m);
    queue(w, w->frame, 1, &m, -1); /* zwlr_screencopy_frame_v1.destroy */
    w->types[w->frame] = OBJ_ZOMBIE;
    w->frame = 0;
    omk_wl_flush(w);
}

int omk_wl_capture(struct omk_wl *w, int with_damage, int overlay_cursor) {
    struct msg m; m_begin(&m);
    w->frame = new_id(w, OBJ_FRAME);
    if (!w->frame) return -1;
    m_u32(&m, w->frame);
    m_u32(&m, overlay_cursor ? 1 : 0); /* overlay_cursor: only while a mouse is connected (cursor.h) */
    m_u32(&m, w->output->id);
    queue(w, w->screencopy, 0, &m, -1);
    w->with_damage = with_damage;
    w->offer_ok = 0;
    w->copied = 0;
    memset(&w->cur, 0, sizeof w->cur);
    return omk_wl_flush(w);
}

/* ---- event decoding ---- */
static uint32_t a_u32(const uint8_t *p, size_t *o, size_t n) {
    uint32_t v = 0;
    if (*o + 4 <= n) memcpy(&v, p + *o, 4);
    *o += 4;
    return v;
}
static const char *a_str(const uint8_t *p, size_t *o, size_t n) {
    uint32_t len = a_u32(p, o, n);
    if (len == 0 || *o + len > n) return "";
    const char *s = (const char *)p + *o;
    *o += (len + 3u) & ~3u;
    return s[len - 1] == 0 ? s : "";
}

static struct output *find_output(struct omk_wl *w, uint32_t id) {
    for (int i = 0; i < w->n_outputs; i++)
        if (w->outputs[i].id == id) return &w->outputs[i];
    return NULL;
}

/* Returns 1 when the current frame became ready, -1 on capture failure. */
static int handle(struct omk_wl *w, uint32_t id, uint16_t op, const uint8_t *p, size_t n) {
    size_t o = 0;
    uint8_t t = id < MAX_IDS ? w->types[id] : OBJ_FREE;
    switch (t) {
    case OBJ_DISPLAY:
        if (op == 0) {
            uint32_t obj = a_u32(p, &o, n), code = a_u32(p, &o, n);
            const char *msg = a_str(p, &o, n);
            fprintf(stderr, "omarkable-panel: compositor error on object %u code %u: %s\n", obj, code, msg);
            w->fatal = 1;
        } else if (op == 1) {
            uint32_t gone = a_u32(p, &o, n);
            if (gone > 1 && gone < MAX_IDS) w->types[gone] = OBJ_FREE;
        }
        break;
    case OBJ_REGISTRY:
        if (op == 0) {
            uint32_t name = a_u32(p, &o, n);
            const char *iface = a_str(p, &o, n);
            uint32_t ver = a_u32(p, &o, n);
            if (!strcmp(iface, "wl_shm")) w->shm_global = name;
            else if (!strcmp(iface, "zwlr_screencopy_manager_v1")) {
                w->screencopy_global = name;
                w->screencopy_global_version = ver;
            } else if (!strcmp(iface, "wl_output") && w->n_outputs < MAX_OUTPUTS) {
                struct output *out = &w->outputs[w->n_outputs++];
                memset(out, 0, sizeof *out);
                out->global = name;
                out->version = ver < 4 ? ver : 4;
            }
        }
        break;
    case OBJ_CALLBACK:
        if (op == 0 && id == w->sync_cb) w->sync_done = 1;
        w->types[id] = OBJ_ZOMBIE; /* freed by delete_id */
        break;
    case OBJ_OUTPUT: {
        struct output *out = find_output(w, id);
        if (!out) break;
        if (op == 1) { /* mode: flags, width, height, refresh */
            uint32_t flags = a_u32(p, &o, n);
            int mw = (int)a_u32(p, &o, n), mh = (int)a_u32(p, &o, n);
            if (flags & 1) { out->width = mw; out->height = mh; } /* current */
        } else if (op == 4) {
            snprintf(out->name, sizeof out->name, "%s", a_str(p, &o, n));
        }
        break;
    }
    case OBJ_FRAME:
        if (id != w->frame) break;
        switch (op) {
        case 0: { /* buffer: format, width, height, stride (shm) */
            uint32_t fmt = a_u32(p, &o, n);
            int bw = (int)a_u32(p, &o, n), bh = (int)a_u32(p, &o, n), bs = (int)a_u32(p, &o, n);
            /* B, G, R, X formats first; sway on the GLES2 renderer offers only XBGR8888, which is
             * taken with red and blue swapped on arrival (src/pixfmt.c) */
            int kind = omk_pixfmt_kind(fmt);
            if (kind != OMK_PIXFMT_NONE && (!w->offer_ok || (kind == OMK_PIXFMT_NATIVE && w->offer_kind != kind))) {
                w->offer_ok = 1;
                w->offer_kind = kind;
                w->offer_format = (int)fmt;
                w->offer_w = bw;
                w->offer_h = bh;
                w->offer_stride = bs;
            }
            if (w->screencopy_version < 3) frame_copy(w);
            break;
        }
        case 1: /* flags */
            w->cur.y_invert = (a_u32(p, &o, n) & 1) != 0;
            break;
        case 2: /* ready */
            return 1;
        case 3: /* failed */
            return -1;
        case 4: { /* damage */
            struct omk_rect r;
            r.x = (int)a_u32(p, &o, n);
            r.y = (int)a_u32(p, &o, n);
            r.w = (int)a_u32(p, &o, n);
            r.h = (int)a_u32(p, &o, n);
            if (w->cur.n_damage < OMK_MAX_DAMAGE) w->cur.damage[w->cur.n_damage++] = r;
            else w->cur.full = 1;
            break;
        }
        case 5: /* linux_dmabuf: not used */
            break;
        case 6: /* buffer_done */
            frame_copy(w);
            break;
        }
        break;
    default:
        break; /* shm formats, buffer release, zombies */
    }
    return 0;
}

static int parse(struct omk_wl *w, struct omk_frame *f) {
    size_t off = 0;
    int result = 0;
    while (w->in_len - off >= 8 && result == 0 && !w->fatal) {
        uint32_t id, h1;
        memcpy(&id, w->in + off, 4);
        memcpy(&h1, w->in + off + 4, 4);
        size_t size = h1 >> 16;
        uint16_t op = (uint16_t)(h1 & 0xffff);
        if (size < 8) { w->fatal = 1; break; }
        if (w->in_len - off < size) break;
        int r = handle(w, id, op, w->in + off + 8, size - 8);
        off += size;
        if (r != 0) {
            /* The frame is finished either way: destroy it. */
            struct msg m; m_begin(&m);
            queue(w, w->frame, 1, &m, -1);
            w->types[w->frame] = OBJ_ZOMBIE;
            omk_wl_flush(w);
            if (r == 1) {
                w->cur.pixels = w->buf_map;
                w->cur.width = w->buf_w;
                w->cur.height = w->buf_h;
                w->cur.stride = w->buf_stride;
                if (w->cur.n_damage == 0) w->cur.full = 1;
                if (w->buf_swap)
                    omk_pixfmt_to_xrgb(w->buf_map, w->buf_stride, w->buf_w, w->buf_h, w->cur.damage,
                                       w->cur.n_damage, w->cur.full || w->buf_fresh);
                w->buf_fresh = 0;
                *f = w->cur;
            }
            w->frame = 0;
            result = r;
        }
    }
    memmove(w->in, w->in + off, w->in_len - off);
    w->in_len -= off;
    if (w->fatal) return -2;
    return result;
}

static int read_socket(struct omk_wl *w, int block) {
    if (w->in_len >= sizeof w->in) return -1;
    struct iovec iov = {w->in + w->in_len, sizeof w->in - w->in_len};
    char cbuf[CMSG_SPACE(sizeof(int) * 28)];
    struct msghdr mh = {0};
    mh.msg_iov = &iov;
    mh.msg_iovlen = 1;
    mh.msg_control = cbuf;
    mh.msg_controllen = sizeof cbuf;
    ssize_t r;
    do r = recvmsg(w->fd, &mh, (block ? 0 : MSG_DONTWAIT) | MSG_CMSG_CLOEXEC);
    while (r < 0 && errno == EINTR);
    if (r < 0) return (errno == EAGAIN || errno == EWOULDBLOCK) ? 0 : -1;
    if (r == 0) return -1;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&mh); c; c = CMSG_NXTHDR(&mh, c)) {
        if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS) {
            int nfd = (int)((c->cmsg_len - CMSG_LEN(0)) / sizeof(int));
            int fds[28];
            memcpy(fds, CMSG_DATA(c), sizeof(int) * (size_t)(nfd < 28 ? nfd : 28));
            for (int i = 0; i < nfd && i < 28; i++) close(fds[i]); /* none expected */
        }
    }
    w->in_len += (size_t)r;
    return 1;
}

int omk_wl_dispatch(struct omk_wl *w, struct omk_frame *f) {
    int r = parse(w, f);
    if (r != 0) return r;
    int rr = read_socket(w, 0);
    if (rr < 0) return -2;
    if (rr == 0) return 0;
    return parse(w, f);
}

int omk_wl_fd(struct omk_wl *w) { return w->fd; }

static int roundtrip(struct omk_wl *w) {
    struct omk_frame dummy;
    req_sync(w);
    if (omk_wl_flush(w) < 0) return -1;
    while (!w->sync_done) {
        if (parse(w, &dummy) < 0) return -1;
        if (w->sync_done) break;
        if (read_socket(w, 1) < 0) return -1;
    }
    return 0;
}

struct omk_wl *omk_wl_connect(const char *output_name, int verbose, int *err) {
    const char *disp = getenv("WAYLAND_DISPLAY");
    const char *rt = getenv("XDG_RUNTIME_DIR");
    struct sockaddr_un addr = {0};
    addr.sun_family = AF_UNIX;
    if (!disp || !*disp) disp = "wayland-0";
    int len;
    if (disp[0] == '/') len = snprintf(addr.sun_path, sizeof addr.sun_path, "%s", disp);
    else if (rt && *rt) len = snprintf(addr.sun_path, sizeof addr.sun_path, "%s/%s", rt, disp);
    else {
        fprintf(stderr, "omarkable-panel: XDG_RUNTIME_DIR is not set\n");
        *err = 5;
        return NULL;
    }
    if (len < 0 || (size_t)len >= sizeof addr.sun_path) {
        fprintf(stderr, "omarkable-panel: Wayland socket path too long\n");
        *err = 5;
        return NULL;
    }
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0 || connect(fd, (struct sockaddr *)&addr, sizeof addr) < 0) {
        fprintf(stderr, "omarkable-panel: cannot connect to %s: %s\n", addr.sun_path, strerror(errno));
        if (fd >= 0) close(fd);
        *err = 5;
        return NULL;
    }
    struct omk_wl *w = calloc(1, sizeof *w);
    if (!w) { close(fd); *err = 5; return NULL; }
    w->fd = fd;
    w->verbose = verbose;
    w->buf_fd = -1;
    w->types[1] = OBJ_DISPLAY;

    struct msg m; m_begin(&m);
    w->registry = new_id(w, OBJ_REGISTRY);
    m_u32(&m, w->registry);
    queue(w, 1, 1, &m, -1);
    if (roundtrip(w) < 0) goto fail5;

    if (!w->shm_global || !w->screencopy_global || w->n_outputs == 0) {
        fprintf(stderr, "omarkable-panel: compositor lacks%s%s%s\n", w->shm_global ? "" : " wl_shm",
                w->screencopy_global ? "" : " zwlr_screencopy_manager_v1",
                w->n_outputs ? "" : " outputs");
        *err = 6;
        goto fail;
    }
    w->shm = req_bind(w, w->shm_global, "wl_shm", 1, OBJ_SHM);
    w->screencopy_version = w->screencopy_global_version < 3 ? w->screencopy_global_version : 3;
    w->screencopy = req_bind(w, w->screencopy_global, "zwlr_screencopy_manager_v1",
                             w->screencopy_version, OBJ_SCREENCOPY);
    for (int i = 0; i < w->n_outputs; i++)
        w->outputs[i].id = req_bind(w, w->outputs[i].global, "wl_output", w->outputs[i].version,
                                    OBJ_OUTPUT);
    if (roundtrip(w) < 0) goto fail5;

    for (int i = 0; i < w->n_outputs; i++) {
        if (verbose)
            fprintf(stderr, "omarkable-panel: output %d name=%s mode=%dx%d\n", i,
                    w->outputs[i].name[0] ? w->outputs[i].name : "?", w->outputs[i].width,
                    w->outputs[i].height);
        if (!w->output && (!output_name || !strcmp(output_name, w->outputs[i].name)))
            w->output = &w->outputs[i];
    }
    if (!w->output) {
        fprintf(stderr, "omarkable-panel: no output named %s\n", output_name);
        *err = 6;
        goto fail;
    }
    if (verbose)
        fprintf(stderr, "omarkable-panel: screencopy v%u on output %s\n", w->screencopy_version,
                w->output->name[0] ? w->output->name : "?");
    return w;
fail5:
    fprintf(stderr, "omarkable-panel: Wayland connection failed during setup\n");
    *err = 5;
fail:
    close(w->fd);
    free(w);
    return NULL;
}
