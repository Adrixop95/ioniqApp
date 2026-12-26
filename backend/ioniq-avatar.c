/* ioniq-avatar.c - own photos as profile pictures.
 *
 *   ioniq-avatar <photo.jpg|png> <size> <out.png> [<size> <out.png>...]
 *       the middle of the photo as round pictures
 *   ioniq-avatar --hook <folder URL> <slot:number,...> <in.qml> <out.qml> [<in.qml> <out.qml>...]
 *       makes the car's QML show <folder>/<slot>/<kind>.png where it would show built-in picture
 *       pro_ic_detailinfo_<kind>_<number>. A file it does not understand gets no <out.qml>.
 *   ioniq-avatar --check <photo>
 *   ioniq-avatar --selftest
 *
 * Exit: 0 ok, 2 usage, 3 the photo cannot be read or is too big, 5 write, 6 no QML file was understood.
 */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wsign-compare"
#pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_JPEG
#define STBI_ONLY_PNG
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#define STBI_MAX_DIMENSIONS 12000
#include "../third_party/stb/stb_image.h"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "../third_party/stb/stb_image_write.h"
#pragma GCC diagnostic pop

#define MAX_FILE   (15L * 1024 * 1024)
#define MAX_PIXELS (25L * 1000 * 1000) /* 24 MP is what new iPhones take: about 115 MB while it is read */
#define MAX_SIZE   1024

typedef unsigned char u8;

static u8 *read_file(const char *path, long *len) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    u8 *buf = NULL;
    if (fseek(f, 0, SEEK_END) == 0 && (*len = ftell(f)) > 0 && *len <= MAX_FILE && fseek(f, 0, SEEK_SET) == 0) {
        buf = malloc((size_t)*len);
        if (buf && fread(buf, 1, (size_t)*len, f) != (size_t)*len) {
            free(buf);
            buf = NULL;
        }
    }
    fclose(f);
    return buf;
}

static unsigned get16(const u8 *p, int le) { return le ? p[0] | p[1] << 8 : p[0] << 8 | p[1]; }
static unsigned long get32(const u8 *p, int le) {
    return le ? get16(p, 1) | (unsigned long)get16(p + 2, 1) << 16 : (unsigned long)get16(p, 0) << 16 | get16(p + 2, 0);
}

/* Phones store a portrait photo lying on its side, with a note how to turn it: EXIF orientation 1..8 */
static int exif_orientation(const u8 *d, long len) {
    if (len < 4 || d[0] != 0xFF || d[1] != 0xD8) return 1;
    long i = 2;
    while (i + 4 <= len && d[i] == 0xFF && d[i + 1] != 0xDA) {
        long seg = (long)get16(d + i + 2, 0);
        if (seg < 2 || i + 2 + seg > len) return 1;
        const u8 *p = d + i + 4;
        long n = seg - 2;
        if (d[i + 1] == 0xE1 && n >= 14 && memcmp(p, "Exif\0\0", 6) == 0) {
            const u8 *t = p + 6;
            n -= 6;
            int le = t[0] == 'I';
            unsigned long ifd = get32(t + 4, le);
            if (ifd > (unsigned long)n - 2) return 1;
            unsigned count = get16(t + ifd, le);
            for (unsigned k = 0; k < count; k++) {
                unsigned long e = ifd + 2 + 12UL * k;
                if (e + 12 > (unsigned long)n) return 1;
                if (get16(t + e, le) == 0x0112) {
                    unsigned o = get16(t + e + 8, le);
                    return o >= 1 && o <= 8 ? (int)o : 1;
                }
            }
            return 1;
        }
        i += 2 + seg;
    }
    return 1;
}

typedef struct {
    u8 *px; /* RGBA or RGB, as stored */
    int w, h, ch, orient;
} Photo;

static int photo_w(const Photo *p) { return p->orient >= 5 ? p->h : p->w; }
static int photo_h(const Photo *p) { return p->orient >= 5 ? p->w : p->h; }

static const u8 *photo_at(const Photo *p, int x, int y) {
    int sx = x, sy = y;
    switch (p->orient) {
        case 2: sx = p->w - 1 - x; break;
        case 3: sx = p->w - 1 - x; sy = p->h - 1 - y; break;
        case 4: sy = p->h - 1 - y; break;
        case 5: sx = y; sy = x; break;
        case 6: sx = y; sy = p->h - 1 - x; break;
        case 7: sx = p->w - 1 - y; sy = p->h - 1 - x; break;
        case 8: sx = p->w - 1 - y; sy = x; break;
    }
    return p->px + ((size_t)sy * (size_t)p->w + (size_t)sx) * (size_t)p->ch;
}

static int photo_from_memory(Photo *p, const u8 *data, long len) {
    int n;
    memset(p, 0, sizeof *p);
    if (!stbi_info_from_memory(data, (int)len, &p->w, &p->h, &n)) return 0;
    if (p->w < 16 || p->h < 16 || (long)p->w * p->h > MAX_PIXELS) return 0;
    p->ch = n == 2 || n == 4 ? 4 : 3;
    p->px = stbi_load_from_memory(data, (int)len, &p->w, &p->h, &n, p->ch);
    p->orient = exif_orientation(data, len);
    return p->px != NULL;
}

/* Share of picture pixel (x, y) inside the circle, 0..255 */
static int round_alpha(int size, int x, int y) {
    int in = 0;
    for (int v = 0; v < 8; v++)
        for (int u = 0; u < 8; u++) {
            int dx = 16 * x + 2 * u + 1 - 8 * size, dy = 16 * y + 2 * v + 1 - 8 * size;
            in += dx * dx + dy * dy <= 64 * size * size;
        }
    return in * 255 / 64;
}

/* Fills `out` (size*size RGBA) with the middle of the photo, as a circle: the car's own round mask is
 * not in use everywhere. */
static void fit(const Photo *p, int size, u8 *out) {
    int pw = photo_w(p), ph = photo_h(p);
    double s = (double)(pw < ph ? pw : ph) / size, ox = (pw - s * size) / 2, oy = (ph - s * size) / 2;
    memset(out, 0, (size_t)size * size * 4);
    for (int y = 0; y < size; y++)
        for (int x = 0; x < size; x++) {
            int ax = (int)(ox + x * s), bx = (int)(ox + (x + 1) * s);
            int ay = (int)(oy + y * s), by = (int)(oy + (y + 1) * s);
            if (ax >= pw) ax = pw - 1;
            if (ay >= ph) ay = ph - 1;
            if (bx <= ax) bx = ax + 1;
            if (by <= ay) by = ay + 1;
            if (bx > pw) bx = pw;
            if (by > ph) by = ph;
            unsigned long long r = 0, g = 0, b = 0, a = 0, n = 0;
            for (int v = ay; v < by; v++)
                for (int u = ax; u < bx; u++) {
                    const u8 *q = photo_at(p, u, v);
                    unsigned qa = p->ch == 4 ? q[3] : 255;
                    r += q[0] * qa; g += q[1] * qa; b += q[2] * qa;
                    a += qa;
                    n++;
                }
            u8 *o = out + ((size_t)y * size + x) * 4;
            if (a) { o[0] = (u8)(r / a); o[1] = (u8)(g / a); o[2] = (u8)(b / a); }
            o[3] = (u8)(a / n * (unsigned)round_alpha(size, x, y) / 255);
        }
}

static int load_photo(Photo *p, const char *path) {
    long len = 0;
    u8 *data = read_file(path, &len);
    int ok = data && photo_from_memory(p, data, len);
    free(data);
    return ok;
}

static int convert(const Photo *p, int size, const char *path) {
    u8 *out = malloc((size_t)size * size * 4);
    if (!out) return 5;
    fit(p, size, out);
    int ok = stbi_write_png(path, size, size, 4, out, size * 4);
    free(out);
    return ok ? 0 : 5;
}

/* ---- QML ---------------------------------------------------------------------------------------- */

/* Position after a comment or string that starts at i, or i itself */
static size_t skip_text(const char *s, size_t i) {
    if (s[i] == '/' && s[i + 1] == '/') {
        while (s[i] && s[i] != '\n') i++;
    } else if (s[i] == '/' && s[i + 1] == '*') {
        i += 2;
        while (s[i] && !(s[i] == '*' && s[i + 1] == '/')) i++;
        if (s[i]) i += 2;
    } else if (s[i] == '"' || s[i] == '\'') {
        char q = s[i++];
        while (s[i] && s[i] != q && s[i] != '\n') i += s[i] == '\\' && s[i + 1] ? 2 : 1;
        if (s[i]) i++;
    }
    return i;
}

static int ident(char c) { return isalnum((unsigned char)c) || c == '_' || c == '$'; }

/* Is "<name> :" at position i? Returns the position after the colon */
static size_t binding_at(const char *s, size_t i, const char *name) {
    size_t n = strlen(name);
    if (strncmp(s + i, name, n) != 0 || (i && (ident(s[i - 1]) || s[i - 1] == '.'))) return 0;
    i += n;
    while (s[i] == ' ' || s[i] == '\t') i++;
    return s[i] == ':' ? i + 1 : 0;
}

/* Position of the '{' of the object with this id, or -1. Two objects with it: -1 */
static long object_of(const char *s, const char *id) {
    size_t open[128];
    int depth = 0;
    long found = -1;
    for (size_t i = 0; s[i];) {
        size_t k = skip_text(s, i);
        if (k != i) { i = k; continue; }
        if (s[i] == '{') {
            if (depth == 128) return -1;
            open[depth++] = i;
        } else if (s[i] == '}') {
            if (!depth--) return -1;
        } else if (depth && (k = binding_at(s, i, "id"))) {
            while (s[k] == ' ' || s[k] == '\t') k++;
            size_t n = strlen(id);
            if (strncmp(s + k, id, n) == 0 && !ident(s[k + n])) {
                if (found >= 0) return -1;
                found = (long)open[depth - 1];
            }
        }
        i++;
    }
    return found;
}

/* Position of the only "themeSource:" of an object (from its '{'), or of the whole file (from = -1; one
 * that shows a mask does not count). None or several: -1 */
static long theme_source(const char *s, long from) {
    int depth = 0;
    long found = -1;
    for (size_t i = from < 0 ? 0 : (size_t)from; s[i];) {
        size_t k = skip_text(s, i);
        if (k != i) { i = k; continue; }
        if (s[i] == '{') depth++;
        if (s[i] == '}' && !--depth && from >= 0) break;
        if ((from < 0 || depth == 1) && (k = binding_at(s, i, "themeSource"))) {
            int mask = 0;
            for (; from < 0 && s[k] && !strchr("\n;}", s[k]); k++) mask |= strncmp(s + k, "mask", 4) == 0;
            if (!mask) {
                if (found >= 0) return -1;
                found = (long)i;
            }
        }
        i++;
    }
    return found;
}

#define MARK "// ioniq-avatar"

/* Appends s, with "<id>.themeSource" outside of comments and strings as "<id>.ioniqStockSource": a value that
 * comes in from outside (property alias img: bug.themeSource) must not get past our choice. Returns the length */
static size_t copy_renamed(char *out, const char *s, const char *id) {
    static const char from[] = ".themeSource", to[] = ".ioniqStockSource";
    size_t w = 0, n = id ? strlen(id) : 0;
    for (size_t i = 0; s[i];) {
        size_t k = skip_text(s, i);
        if (k != i) {
            memcpy(out + w, s + i, k - i);
            w += k - i;
            i = k;
        } else if (id && strncmp(s + i, id, n) == 0 && !(i && (ident(s[i - 1]) || s[i - 1] == '.'))
                   && strncmp(s + i + n, from, sizeof from - 1) == 0 && !ident(s[i + n + sizeof from - 1])) {
            memcpy(out + w, id, n);
            memcpy(out + w + n, to, sizeof to - 1);
            w += n + sizeof to - 1;
            i += n + sizeof from - 1;
        } else {
            out[w++] = s[i++];
        }
    }
    out[w] = 0;
    return w;
}

/* The stock expression moves to a property of its own, and themeSource takes our file where that one names a
 * replaced picture. Everything else in the file stays as it is. NULL: not understood */
static char *hook_qml(const char *s, const char *url, const char *slots) {
    static const char *ids[] = { "imgShow", "bug" }; /* clock (QHMI_ProfileImage), status bar and settings */
    const char *id = NULL;
    if (strncmp(s, MARK, strlen(MARK)) == 0) return NULL;
    long at = -1;
    int named = 0;
    for (size_t i = 0; i < 2 && !named; i++) {
        long o = object_of(s, ids[i]);
        if (o >= 0) { named = 1; id = ids[i]; at = theme_source(s, o); }
    }
    if (!named) at = theme_source(s, -1);
    if (at < 0) return NULL;
    size_t cap = strlen(s) + strlen(url) + 8 * strlen(slots) + 1024, w;
    char *out = malloc(cap);
    if (!out) return NULL;
    w = (size_t)snprintf(out, cap, "%s %s\n%.*s", MARK, slots, (int)at, s);
    w += (size_t)snprintf(out + w, cap - w,
        "themeSource: {\n"
        "    var m = /pro_ic_detailinfo_(01|02|03|05|06)_(\\d\\d)(_selected)?(\\.png)?$/.exec(ioniqStockSource)\n"
        "    var slot = m ? ({");
    for (const char *c = slots; *c && w < cap; c += *c == ',') { /* "<slot>:<number>" -> "<number>": <slot> */
        const char *nr = strchr(c, ':');
        size_t n = nr ? strcspn(nr + 1, ",") : 0;
        if (nr) w += (size_t)snprintf(out + w, cap - w, " \"%.*s\": %.*s,", (int)n, nr + 1, (int)(nr - c), c);
        c = nr ? nr + 1 + n : c + strlen(c);
    }
    if (w < cap) w += (size_t)snprintf(out + w - 1, cap - w + 1,
        " })[m[2]] : 0\n"
        "    return slot ? \"%s/\" + slot + \"/\" + m[1] + \".png\" : ioniqStockSource\n"
        "}\n"
        "property string ioniqStockSource%s", url, s + at + strlen("themeSource")) - 1;
    if (w >= cap) { free(out); return NULL; }
    char *all = malloc(w * 2 + 1); /* a name grows by less than half */
    if (all) copy_renamed(all, out, id);
    free(out);
    return all;
}

static int hook_file(const char *url, const char *slots, const char *in, const char *out_path) {
    long len = 0;
    u8 *raw = read_file(in, &len);
    char *s = raw ? malloc((size_t)len + 1) : NULL, *out = NULL;
    int ok = 0;
    if (s) {
        memcpy(s, raw, (size_t)len);
        s[len] = 0;
        if (strlen(s) == (size_t)len) out = hook_qml(s, url, slots);
    }
    FILE *f = out ? fopen(out_path, "wb") : NULL;
    if (f) {
        ok = fputs(out, f) >= 0;
        if (fclose(f) != 0) ok = 0;
        if (!ok) remove(out_path);
    }
    if (!ok) fprintf(stderr, "ioniq-avatar: %s: %s\n", in, out ? "cannot write" : "not as expected, left alone");
    free(out);
    free(s);
    free(raw);
    return ok;
}

static int hook_args_ok(const char *url, const char *slots) {
    for (; *url; url++) if (!ident(*url) && !strchr("/:.-", *url)) return 0;
    if (!*slots) return 0;
    for (; *slots; slots++) if (!isdigit((unsigned char)*slots) && *slots != ':' && *slots != ',') return 0;
    return 1;
}

static int fails;
static void expect(int ok, const char *what) {
    if (!ok) { fprintf(stderr, "selftest: %s\n", what); fails++; }
}

static int selftest(void) {
    /* a 4x2 photo whose first pixel is red, in each orientation: where does red end up? */
    static const int at[9][2] = { {0, 0}, {0, 0}, {3, 0}, {3, 1}, {0, 1}, {0, 0}, {1, 0}, {1, 3}, {0, 3} };
    u8 small[4 * 2 * 3] = { 255 };
    for (int o = 1; o <= 8; o++) {
        Photo p = { small, 4, 2, 3, o };
        expect(photo_w(&p) == (o >= 5 ? 2 : 4), "width of a turned photo");
        expect(photo_at(&p, at[o][0], at[o][1])[0] == 255, "orientation");
    }

    u8 exif[] = { 0xFF, 0xD8, 0xFF, 0xE1, 0, 34, 'E', 'x', 'i', 'f', 0, 0, 'M', 'M', 0, 42, 0, 0, 0, 8,
                  0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, 6, 0, 0, 0, 0, 0, 0, 0xFF, 0xDA };
    expect(exif_orientation(exif, sizeof exif) == 6, "EXIF orientation");
    for (long n = 0; n < (long)sizeof exif; n++) {
        u8 *cut = malloc((size_t)n + 1);
        memcpy(cut, exif, (size_t)n);
        int o = exif_orientation(cut, n);
        expect(o >= 1 && o <= 8, "cut EXIF");
        free(cut);
    }
    exif[19] = 0xFF; /* directory outside of the segment */
    expect(exif_orientation(exif, sizeof exif) == 1, "bad EXIF offset");

    /* wide photo, green in the middle and red at both sides: the round picture is all green */
    enum { W = 300, H = 100, S = 40 };
    u8 *px = calloc(W * H, 3), out[S * S * 4];
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) px[(y * W + x) * 3 + (x >= 100 && x < 200 ? 1 : 0)] = 255;
    Photo wide = { px, W, H, 3, 1 };
    fit(&wide, S, out);
    int good = 1;
    for (int i = 0; i < S * S; i++)
        if (out[i * 4 + 3] && (out[i * 4] || out[i * 4 + 1] != 255)) good = 0;
    expect(good, "round picture from the middle of the photo");
    expect(out[3] == 0 && out[(S / 2 * S + S / 2) * 4 + 3] == 255, "transparent corner, solid middle");
    free(px);
    u8 red[16 * 16 * 3] = { 0 };
    for (int i = 0; i < 16 * 16; i++) red[i * 3] = 255;
    Photo tiny = { red, 16, 16, 3, 1 };
    fit(&tiny, S, out);
    expect(out[(S / 2 * S + S / 2) * 4] == 255 && out[(S / 2 * S + S / 2) * 4 + 1] == 0, "photo smaller than the picture");

    /* QML */
    static const char *good_qml[] = {
        "Item { QThemeImage { id: imgShow\n themeSource: a ? b : c } Image { themeSource: x } }",
        "Item { Q { id : bug; themeSource: { return \"}\" } Q { themeSource: y } } }",
        "Q { themeSource: root.src }\nM { themeSource: d.home_profile_mask }",
        "Item { // id: imgShow {\n Q { themeSource: u } }",
    };
    static const char *bad_qml[] = {
        "Item { source: a }", "Q { themeSource: a } Q { themeSource: b }", "Item { id: imgShow }",
        "I { id: bug; themeSource: a } I { id: bug; themeSource: b }", "a.themeSource: b", "} id: bug", "", "\"", "/*",
    };
    for (size_t i = 0; i < sizeof good_qml / sizeof *good_qml; i++) {
        char *h = hook_qml(good_qml[i], "file:///p", "1:12");
        expect(h && strstr(h, "\nproperty string ioniqStockSource:"), good_qml[i]);
        char *again = h ? hook_qml(h, "file:///p", "1:12") : NULL;
        expect(!again, "hooked twice");
        free(again);
        free(h);
    }
    char *al = hook_qml("Item { property alias img: bug.themeSource // bug.themeSource\n Q { id: bug; themeSource: \"\" }"
                        " property var a: debug.themeSource + bug.themeSourceX + o.bug.themeSource }", "file:///p", "1:12");
    expect(al && strstr(al, "alias img: bug.ioniqStockSource // bug.themeSource\n") &&
           strstr(al, "debug.themeSource + bug.themeSourceX + o.bug.themeSource"), "alias to the picture");
    free(al);
    for (size_t i = 0; i < sizeof bad_qml / sizeof *bad_qml; i++) {
        char *h = hook_qml(bad_qml[i], "file:///p", "1:12");
        expect(!h, bad_qml[i]);
        free(h);
    }
    expect(hook_args_ok("file:///rw_data/x", "1:12,3:10") && !hook_args_ok("a\"b", "1:12") && !hook_args_ok("a", "1;2"), "arguments");

    Photo none;
    expect(!photo_from_memory(&none, (const u8 *)"\0\0\0\030ftypheic", 12), "HEIC is refused");
    if (!fails) puts("ioniq-avatar selftest OK");
    return fails ? 1 : 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--selftest") == 0) return selftest();
    if (argc == 3 && strcmp(argv[1], "--check") == 0) {
        Photo p;
        if (!load_photo(&p, argv[2])) return 3;
        printf("%dx%d\n", photo_w(&p), photo_h(&p));
        free(p.px);
        return 0;
    }
    if (argc >= 6 && argc % 2 == 0 && strcmp(argv[1], "--hook") == 0 && hook_args_ok(argv[2], argv[3])) {
        int done = 0;
        for (int i = 4; i < argc; i += 2) done += hook_file(argv[2], argv[3], argv[i], argv[i + 1]);
        return done ? 0 : 6;
    }
    int bad = argc < 4 || argc % 2 || argv[1][0] == '-';
    for (int i = 2; !bad && i < argc; i += 2) bad = atoi(argv[i]) < 16 || atoi(argv[i]) > MAX_SIZE;
    if (bad) {
        fprintf(stderr, "usage: ioniq-avatar <photo> <size> <out.png>... | --hook <url> <slot:number,...> <in> <out>..."
                        " | --check <photo> | --selftest\n");
        return 2;
    }
    Photo p;
    if (!load_photo(&p, argv[1])) return 3;
    int rc = 0;
    for (int i = 2; i < argc && !rc; i += 2) rc = convert(&p, atoi(argv[i]), argv[i + 1]);
    free(p.px);
    return rc;
}
