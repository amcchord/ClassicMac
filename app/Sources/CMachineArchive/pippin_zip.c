#ifndef _FILE_OFFSET_BITS
#define _FILE_OFFSET_BITS 64
#endif

#include "CMachineArchive.h"

#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <unistd.h>
#endif

#define CM_ZIP_MAX_DISC_BYTES ((int64_t)1500000000LL)
#define CM_ZIP_MAX_CUE_BYTES ((int64_t)262144)
#define CM_ZIP_IO_CHUNK 65536
#define CM_CD_RAW_SECTOR 2352
#define CM_CD_ISO_SECTOR 2048
#define CM_PROGRESS_STEP 262144

static const uint8_t kRawSyncHeader[12] = {
    0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00
};

static void set_err(char *buf, size_t cap, const char *msg) {
    if (!buf || cap == 0)
        return;
    if (!msg)
        msg = "Unknown disc conversion error.";
    size_t n = strlen(msg);
    if (n >= cap)
        n = cap - 1;
    memcpy(buf, msg, n);
    buf[n] = '\0';
}

static FILE *cm_fopen(const char *path, const char *mode) {
#ifdef _WIN32
    int wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    int mlen = MultiByteToWideChar(CP_UTF8, 0, mode, -1, NULL, 0);
    if (wlen <= 0 || mlen <= 0 || mlen > 16)
        return NULL;
    wchar_t *wpath = (wchar_t *)malloc((size_t)wlen * sizeof(wchar_t));
    wchar_t wmode[16];
    if (!wpath)
        return NULL;
    MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, wlen);
    MultiByteToWideChar(CP_UTF8, 0, mode, -1, wmode, mlen);
    FILE *f = _wfopen(wpath, wmode);
    free(wpath);
    return f;
#else
    return fopen(path, mode);
#endif
}

static int cm_fseek64(FILE *f, int64_t offset, int origin) {
#ifdef _WIN32
    return _fseeki64(f, offset, origin);
#else
    return fseeko(f, (off_t)offset, origin);
#endif
}

static int64_t cm_ftell64(FILE *f) {
#ifdef _WIN32
    return (int64_t)_ftelli64(f);
#else
    return (int64_t)ftello(f);
#endif
}

static void cm_unlink(const char *path) {
#ifdef _WIN32
    int wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
    if (wlen > 0) {
        wchar_t *wpath = (wchar_t *)malloc((size_t)wlen * sizeof(wchar_t));
        if (wpath) {
            MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, wlen);
            _wunlink(wpath);
            free(wpath);
        }
    }
#else
    unlink(path);
#endif
}

static bool cm_replace_file(const char *src_part, const char *dest_path) {
#ifdef _WIN32
    int slen = MultiByteToWideChar(CP_UTF8, 0, src_part, -1, NULL, 0);
    int dlen = MultiByteToWideChar(CP_UTF8, 0, dest_path, -1, NULL, 0);
    if (slen <= 0 || dlen <= 0)
        return false;
    wchar_t *wsrc = (wchar_t *)malloc((size_t)slen * sizeof(wchar_t));
    wchar_t *wdst = (wchar_t *)malloc((size_t)dlen * sizeof(wchar_t));
    bool ok = false;
    if (wsrc && wdst) {
        MultiByteToWideChar(CP_UTF8, 0, src_part, -1, wsrc, slen);
        MultiByteToWideChar(CP_UTF8, 0, dest_path, -1, wdst, dlen);
        ok = MoveFileExW(wsrc, wdst, MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED) != 0;
    }
    free(wsrc);
    free(wdst);
    return ok;
#else
    return rename(src_part, dest_path) == 0;
#endif
}

static uint16_t rd16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd64(const uint8_t *p) {
    return (uint64_t)rd32(p) | ((uint64_t)rd32(p + 4) << 32);
}

static bool has_ci_ext(const char *name, const char *ext) {
    size_t nlen = strlen(name);
    size_t elen = strlen(ext);
    if (nlen < elen)
        return false;
    const char *tail = name + (nlen - elen);
    for (size_t i = 0; i < elen; ++i) {
        if (tolower((unsigned char)tail[i]) != tolower((unsigned char)ext[i]))
            return false;
    }
    return true;
}

static const char *base_name(const char *path) {
    const char *last = path;
    for (const char *p = path; *p; ++p) {
        if (*p == '/' || *p == '\\')
            last = p + 1;
    }
    return last;
}

static bool ci_equals(const char *a, const char *b) {
    while (*a && *b) {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b))
            return false;
        ++a;
        ++b;
    }
    return *a == '\0' && *b == '\0';
}

static bool is_safe_archive_name(const char *name, size_t len) {
    if (!name || len == 0 || len > 1024)
        return false;
    if (name[0] == '/' || name[0] == '\\')
        return false;
    if (len >= 2 && isalpha((unsigned char)name[0]) && name[1] == ':')
        return false;
    size_t seg_start = 0;
    for (size_t i = 0; i <= len; ++i) {
        if (i < len && name[i] == '\0')
            return false;
        if (i == len || name[i] == '/' || name[i] == '\\') {
            size_t seg_len = i - seg_start;
            if (seg_len == 2 && name[seg_start] == '.' && name[seg_start + 1] == '.')
                return false;
            seg_start = i + 1;
        }
    }
    return true;
}

static bool is_ignored_entry(const char *name, size_t len) {
    if (len == 0)
        return true;
    if (name[len - 1] == '/' || name[len - 1] == '\\')
        return true;
    if (strncmp(name, "__MACOSX/", 9) == 0 || strncmp(name, "__MACOSX\\", 9) == 0)
        return true;
    const char *b = base_name(name);
    if (b[0] == '.')
        return true;
    return false;
}

typedef struct {
    char *name;
    uint16_t flags;
    uint16_t method;
    uint32_t crc;
    int64_t comp_size;
    int64_t uncomp_size;
    int64_t local_off;
} ZipEntry;

typedef enum {
    SECTOR_MODE_UNKNOWN = 0,
    SECTOR_MODE_RAW_2352 = 1,
    SECTOR_MODE_ISO_2048 = 2
} SectorMode;

typedef struct {
    FILE *out;
    int64_t expected_uncomp_size;
    int raw_payload_hint; /* 0 = auto, 16 = MODE1, 24 = MODE2 */
    SectorMode mode;
    int raw_payload_offset;
    uint8_t sector_buf[CM_CD_RAW_SECTOR];
    size_t sector_fill;
    int64_t raw_bytes_seen;
    int64_t last_reported;
    CMProgressFn progress;
    CMCancelFn cancel;
    void *ctx;
} SectorWriter;

static void writer_init(SectorWriter *w, FILE *out, int64_t expected_uncomp_size,
                        int raw_payload_hint, CMProgressFn progress,
                        CMCancelFn cancel, void *ctx) {
    memset(w, 0, sizeof(*w));
    w->out = out;
    w->expected_uncomp_size = expected_uncomp_size;
    w->raw_payload_hint = raw_payload_hint;
    w->mode = SECTOR_MODE_UNKNOWN;
    w->progress = progress;
    w->cancel = cancel;
    w->ctx = ctx;
}

static bool writer_decide_mode(SectorWriter *w, char *err_buf, size_t err_cap) {
    if (w->sector_fill >= 12 &&
        memcmp(w->sector_buf, kRawSyncHeader, sizeof(kRawSyncHeader)) == 0 &&
        w->expected_uncomp_size >= CM_CD_RAW_SECTOR &&
        (w->expected_uncomp_size % CM_CD_RAW_SECTOR) == 0) {
        uint8_t m = w->sector_fill >= 16 ? w->sector_buf[15] : 0;
        if (m == 2)
            w->raw_payload_offset = 24;
        else if (m == 1)
            w->raw_payload_offset = 16;
        else if (w->raw_payload_hint == 24)
            w->raw_payload_offset = 24;
        else
            w->raw_payload_offset = 16;
        w->mode = SECTOR_MODE_RAW_2352;
        return true;
    }
    if (w->expected_uncomp_size >= CM_CD_ISO_SECTOR &&
        (w->expected_uncomp_size % CM_CD_ISO_SECTOR) == 0) {
        w->mode = SECTOR_MODE_ISO_2048;
        return true;
    }
    set_err(err_buf, err_cap, "Unsupported disc image sector format.");
    return false;
}

static bool writer_push(SectorWriter *w, const uint8_t *data, size_t len,
                        char *err_buf, size_t err_cap) {
    if (len == 0)
        return true;
    if (w->cancel && w->cancel(w->ctx)) {
        set_err(err_buf, err_cap, "Disc conversion was canceled.");
        return false;
    }
    w->raw_bytes_seen += (int64_t)len;
    if (w->raw_bytes_seen > w->expected_uncomp_size) {
        set_err(err_buf, err_cap, "Disc image exceeded its declared size.");
        return false;
    }

    size_t pos = 0;
    if (w->mode == SECTOR_MODE_UNKNOWN) {
        size_t need = (size_t)CM_CD_RAW_SECTOR - w->sector_fill;
        size_t take = len < need ? len : need;
        memcpy(w->sector_buf + w->sector_fill, data, take);
        w->sector_fill += take;
        pos += take;
        if (w->sector_fill < CM_CD_RAW_SECTOR) {
            return true;
        }
        if (!writer_decide_mode(w, err_buf, err_cap))
            return false;
        if (w->mode == SECTOR_MODE_ISO_2048) {
            if (fwrite(w->sector_buf, 1, w->sector_fill, w->out) != w->sector_fill) {
                set_err(err_buf, err_cap, "Failed writing output ISO file.");
                return false;
            }
            w->sector_fill = 0;
        } else {
            if (fwrite(w->sector_buf + w->raw_payload_offset, 1, CM_CD_ISO_SECTOR, w->out) != CM_CD_ISO_SECTOR) {
                set_err(err_buf, err_cap, "Failed writing converted ISO sector.");
                return false;
            }
            w->sector_fill = 0;
        }
    }

    if (w->mode == SECTOR_MODE_ISO_2048) {
        size_t rem = len - pos;
        if (rem > 0 && fwrite(data + pos, 1, rem, w->out) != rem) {
            set_err(err_buf, err_cap, "Failed writing output ISO file.");
            return false;
        }
    } else if (w->mode == SECTOR_MODE_RAW_2352) {
        while (pos < len) {
            if (w->sector_fill == 0 && len - pos >= CM_CD_RAW_SECTOR) {
                if (fwrite(data + pos + w->raw_payload_offset, 1, CM_CD_ISO_SECTOR, w->out) != CM_CD_ISO_SECTOR) {
                    set_err(err_buf, err_cap, "Failed writing converted ISO sector.");
                    return false;
                }
                pos += CM_CD_RAW_SECTOR;
            } else {
                size_t need = (size_t)CM_CD_RAW_SECTOR - w->sector_fill;
                size_t rem = len - pos;
                size_t take = rem < need ? rem : need;
                memcpy(w->sector_buf + w->sector_fill, data + pos, take);
                w->sector_fill += take;
                pos += take;
                if (w->sector_fill == CM_CD_RAW_SECTOR) {
                    if (fwrite(w->sector_buf + w->raw_payload_offset, 1, CM_CD_ISO_SECTOR, w->out) != CM_CD_ISO_SECTOR) {
                        set_err(err_buf, err_cap, "Failed writing converted ISO sector.");
                        return false;
                    }
                    w->sector_fill = 0;
                }
            }
        }
    }

    if (w->progress &&
        (w->raw_bytes_seen - w->last_reported >= CM_PROGRESS_STEP ||
         w->raw_bytes_seen == w->expected_uncomp_size)) {
        w->last_reported = w->raw_bytes_seen;
        w->progress(w->ctx, w->raw_bytes_seen, w->expected_uncomp_size);
    }
    return true;
}

static bool writer_finish(SectorWriter *w, char *err_buf, size_t err_cap) {
    if (w->mode == SECTOR_MODE_UNKNOWN) {
        if (!writer_decide_mode(w, err_buf, err_cap))
            return false;
        if (w->mode == SECTOR_MODE_ISO_2048 && w->sector_fill > 0) {
            if (fwrite(w->sector_buf, 1, w->sector_fill, w->out) != w->sector_fill) {
                set_err(err_buf, err_cap, "Failed writing output ISO file.");
                return false;
            }
            w->sector_fill = 0;
        }
    }
    if (w->sector_fill != 0 || w->raw_bytes_seen != w->expected_uncomp_size) {
        set_err(err_buf, err_cap, "Disc image ended early or had an incomplete sector.");
        return false;
    }
    if (w->progress)
        w->progress(w->ctx, w->raw_bytes_seen, w->expected_uncomp_size);
    return true;
}

static bool read_zip_entry_bytes(FILE *f, const ZipEntry *entry, uint8_t **out_buf,
                                 size_t *out_len, char *err_buf, size_t err_cap) {
    *out_buf = NULL;
    *out_len = 0;
    if ((entry->flags & 1u) != 0) {
        set_err(err_buf, err_cap, "Encrypted ZIP entries are not supported.");
        return false;
    }
    if (entry->method != 0 && entry->method != 8) {
        set_err(err_buf, err_cap, "Unsupported ZIP compression method.");
        return false;
    }
    if (entry->uncomp_size <= 0 || entry->uncomp_size > CM_ZIP_MAX_CUE_BYTES) {
        set_err(err_buf, err_cap, "CUE descriptor is too large or empty.");
        return false;
    }

    uint8_t lh[30];
    if (cm_fseek64(f, entry->local_off, SEEK_SET) != 0 || fread(lh, 1, 30, f) != 30) {
        set_err(err_buf, err_cap, "Failed reading ZIP local header.");
        return false;
    }
    if (rd32(lh) != 0x04034B50u) {
        set_err(err_buf, err_cap, "Invalid ZIP local header signature.");
        return false;
    }
    uint16_t lh_name_len = rd16(lh + 26);
    uint16_t lh_extra_len = rd16(lh + 28);
    if (cm_fseek64(f, (int64_t)lh_name_len + (int64_t)lh_extra_len, SEEK_CUR) != 0) {
        set_err(err_buf, err_cap, "Failed seeking to ZIP payload.");
        return false;
    }

    uint8_t *comp = (uint8_t *)malloc((size_t)(entry->comp_size > 0 ? entry->comp_size : 1));
    uint8_t *uncomp = (uint8_t *)malloc((size_t)entry->uncomp_size + 1);
    if (!comp || !uncomp) {
        free(comp);
        free(uncomp);
        set_err(err_buf, err_cap, "Out of memory reading .cue descriptor.");
        return false;
    }
    if (fread(comp, 1, (size_t)entry->comp_size, f) != (size_t)entry->comp_size) {
        free(comp);
        free(uncomp);
        set_err(err_buf, err_cap, "Failed reading .cue entry from ZIP.");
        return false;
    }

    if (entry->method == 0) {
        if (entry->comp_size != entry->uncomp_size) {
            free(comp);
            free(uncomp);
            set_err(err_buf, err_cap, "Invalid stored entry size.");
            return false;
        }
        memcpy(uncomp, comp, (size_t)entry->uncomp_size);
    } else {
        z_stream zs;
        memset(&zs, 0, sizeof(zs));
        zs.next_in = comp;
        zs.avail_in = (uInt)entry->comp_size;
        zs.next_out = uncomp;
        zs.avail_out = (uInt)entry->uncomp_size;
        if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
            free(comp);
            free(uncomp);
            set_err(err_buf, err_cap, "Failed initializing zlib for .cue entry.");
            return false;
        }
        int zret = inflate(&zs, Z_FINISH);
        inflateEnd(&zs);
        if (zret != Z_STREAM_END || (int64_t)zs.total_out != entry->uncomp_size) {
            free(comp);
            free(uncomp);
            set_err(err_buf, err_cap, "Failed decompressing .cue entry.");
            return false;
        }
    }
    free(comp);

    uLong crc = crc32(0L, uncomp, (uInt)entry->uncomp_size);
    if ((uint32_t)crc != entry->crc) {
        free(uncomp);
        set_err(err_buf, err_cap, "CUE descriptor failed CRC-32 check.");
        return false;
    }

    uncomp[entry->uncomp_size] = '\0';
    *out_buf = uncomp;
    *out_len = (size_t)entry->uncomp_size;
    return true;
}

static bool extract_zip_entry_to_writer(FILE *f, const ZipEntry *entry, SectorWriter *w,
                                        char *err_buf, size_t err_cap) {
    if ((entry->flags & 1u) != 0) {
        set_err(err_buf, err_cap, "Encrypted ZIP archives are not supported.");
        return false;
    }
    if (entry->method != 0 && entry->method != 8) {
        set_err(err_buf, err_cap, "Unsupported ZIP compression method.");
        return false;
    }

    uint8_t lh[30];
    if (cm_fseek64(f, entry->local_off, SEEK_SET) != 0 || fread(lh, 1, 30, f) != 30) {
        set_err(err_buf, err_cap, "Failed reading ZIP local file header.");
        return false;
    }
    if (rd32(lh) != 0x04034B50u) {
        set_err(err_buf, err_cap, "Invalid ZIP local file header.");
        return false;
    }
    uint16_t lh_name_len = rd16(lh + 26);
    uint16_t lh_extra_len = rd16(lh + 28);
    if (cm_fseek64(f, (int64_t)lh_name_len + (int64_t)lh_extra_len, SEEK_CUR) != 0) {
        set_err(err_buf, err_cap, "Failed seeking to ZIP image stream.");
        return false;
    }

    uint8_t *in_buf = (uint8_t *)malloc(CM_ZIP_IO_CHUNK);
    uint8_t *out_buf = (uint8_t *)malloc(CM_ZIP_IO_CHUNK);
    if (!in_buf || !out_buf) {
        free(in_buf);
        free(out_buf);
        set_err(err_buf, err_cap, "Out of memory extracting ZIP image.");
        return false;
    }

    uLong running_crc = crc32(0L, Z_NULL, 0);
    int64_t comp_rem = entry->comp_size;
    bool ok = true;

    if (entry->method == 0) {
        if (entry->comp_size != entry->uncomp_size) {
            set_err(err_buf, err_cap, "Stored ZIP entry size mismatch.");
            ok = false;
        }
        while (ok && comp_rem > 0) {
            size_t want = comp_rem > CM_ZIP_IO_CHUNK ? CM_ZIP_IO_CHUNK : (size_t)comp_rem;
            size_t got = fread(in_buf, 1, want, f);
            if (got != want) {
                set_err(err_buf, err_cap, "Unexpected end of ZIP archive.");
                ok = false;
                break;
            }
            comp_rem -= (int64_t)got;
            running_crc = crc32(running_crc, in_buf, (uInt)got);
            if (!writer_push(w, in_buf, got, err_buf, err_cap)) {
                ok = false;
                break;
            }
        }
    } else {
        z_stream zs;
        memset(&zs, 0, sizeof(zs));
        if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
            free(in_buf);
            free(out_buf);
            set_err(err_buf, err_cap, "Failed initializing zlib inflater.");
            return false;
        }

        bool stream_ended = false;
        while (ok && !stream_ended) {
            if (zs.avail_in == 0) {
                if (comp_rem <= 0) {
                    set_err(err_buf, err_cap, "Truncated compressed ZIP stream.");
                    ok = false;
                    break;
                }
                size_t want = comp_rem > CM_ZIP_IO_CHUNK ? CM_ZIP_IO_CHUNK : (size_t)comp_rem;
                size_t got = fread(in_buf, 1, want, f);
                if (got == 0) {
                    set_err(err_buf, err_cap, "Failed reading compressed ZIP bytes.");
                    ok = false;
                    break;
                }
                comp_rem -= (int64_t)got;
                zs.next_in = in_buf;
                zs.avail_in = (uInt)got;
            }

            do {
                zs.next_out = out_buf;
                zs.avail_out = CM_ZIP_IO_CHUNK;
                int zret = inflate(&zs, Z_NO_FLUSH);
                size_t produced = CM_ZIP_IO_CHUNK - zs.avail_out;
                if (produced > 0) {
                    running_crc = crc32(running_crc, out_buf, (uInt)produced);
                    if (!writer_push(w, out_buf, produced, err_buf, err_cap)) {
                        ok = false;
                        break;
                    }
                }
                if (zret == Z_STREAM_END) {
                    stream_ended = true;
                    break;
                }
                if (zret != Z_OK) {
                    set_err(err_buf, err_cap, "Corrupt compressed data in ZIP archive.");
                    ok = false;
                    break;
                }
            } while (ok && zs.avail_out == 0);
        }
        inflateEnd(&zs);
    }

    free(in_buf);
    free(out_buf);

    if (!ok)
        return false;
    if ((uint32_t)running_crc != entry->crc) {
        set_err(err_buf, err_cap, "Disc image inside ZIP failed CRC-32 verification.");
        return false;
    }
    return writer_finish(w, err_buf, err_cap);
}

/* Parses a .cue sheet to find the first MODE1/MODE2 data track filename and sector payload offset. */
static bool parse_cue_data_track(const char *cue_text, char *out_filename,
                                 size_t out_cap, int *out_mode_hint) {
    char current_file[1024] = {0};
    const char *p = cue_text;
    while (*p) {
        const char *eol = p;
        while (*eol && *eol != '\r' && *eol != '\n')
            ++eol;
        size_t line_len = (size_t)(eol - p);
        char line[1024];
        size_t copy_len = line_len < sizeof(line) - 1 ? line_len : sizeof(line) - 1;
        memcpy(line, p, copy_len);
        line[copy_len] = '\0';

        char *trim = line;
        while (*trim == ' ' || *trim == '\t')
            ++trim;

        if (strncmp(trim, "FILE ", 5) == 0 || strncmp(trim, "file ", 5) == 0) {
            char *q1 = strchr(trim, '"');
            if (q1) {
                char *q2 = strchr(q1 + 1, '"');
                if (q2 && (size_t)(q2 - (q1 + 1)) < sizeof(current_file)) {
                    size_t flen = (size_t)(q2 - (q1 + 1));
                    memcpy(current_file, q1 + 1, flen);
                    current_file[flen] = '\0';
                }
            } else {
                char *arg = trim + 5;
                while (*arg == ' ' || *arg == '\t')
                    ++arg;
                char *sp = arg;
                while (*sp && *sp != ' ' && *sp != '\t')
                    ++sp;
                size_t flen = (size_t)(sp - arg);
                if (flen > 0 && flen < sizeof(current_file)) {
                    memcpy(current_file, arg, flen);
                    current_file[flen] = '\0';
                }
            }
        } else if ((strncmp(trim, "TRACK ", 6) == 0 || strncmp(trim, "track ", 6) == 0) &&
                   current_file[0] != '\0') {
            for (char *c = trim; *c; ++c)
                *c = (char)toupper((unsigned char)*c);
            int hint = -1;
            if (strstr(trim, "MODE1/2352") != NULL)
                hint = 16;
            else if (strstr(trim, "MODE2/2352") != NULL)
                hint = 24;
            else if (strstr(trim, "MODE1/2048") != NULL)
                hint = 0;
            if (hint >= 0) {
                size_t clen = strlen(current_file);
                if (clen >= out_cap)
                    clen = out_cap - 1;
                memcpy(out_filename, current_file, clen);
                out_filename[clen] = '\0';
                *out_mode_hint = hint;
                return true;
            }
        }

        p = *eol ? eol + 1 : eol;
    }

    if (current_file[0] != '\0') {
        size_t clen = strlen(current_file);
        if (clen >= out_cap)
            clen = out_cap - 1;
        memcpy(out_filename, current_file, clen);
        out_filename[clen] = '\0';
        *out_mode_hint = 0;
        return true;
    }
    return false;
}

static bool find_zip_entry(const ZipEntry *entries, size_t count,
                           const char *cue_file_ref, const ZipEntry **chosen,
                           int *mode_hint) {
    *chosen = NULL;
    *mode_hint = 0;

    if (cue_file_ref && cue_file_ref[0] != '\0') {
        if (!is_safe_archive_name(cue_file_ref, strlen(cue_file_ref)))
            return false;
        const char *ref_base = base_name(cue_file_ref);
        for (size_t i = 0; i < count; ++i) {
            if (ci_equals(entries[i].name, cue_file_ref)) {
                *chosen = &entries[i];
                return true;
            }
        }
        for (size_t i = 0; i < count; ++i) {
            if (ci_equals(base_name(entries[i].name), ref_base)) {
                *chosen = &entries[i];
                return true;
            }
        }
    }

    const ZipEntry *best = NULL;
    for (size_t i = 0; i < count; ++i) {
        const char *n = entries[i].name;
        if (has_ci_ext(n, ".iso") || has_ci_ext(n, ".img") ||
            has_ci_ext(n, ".toast") || has_ci_ext(n, ".cdr") ||
            has_ci_ext(n, ".bin")) {
            if (!best || entries[i].uncomp_size > best->uncomp_size)
                best = &entries[i];
        }
    }
    *chosen = best;
    return best != NULL;
}

static void free_zip_entries(ZipEntry *entries, size_t count) {
    if (!entries)
        return;
    for (size_t i = 0; i < count; ++i)
        free(entries[i].name);
    free(entries);
}

static bool parse_zip_central_directory(FILE *f, int64_t file_size,
                                        ZipEntry **out_entries,
                                        size_t *out_count,
                                        char *err_buf, size_t err_cap) {
    *out_entries = NULL;
    *out_count = 0;
    if (file_size < 22) {
        set_err(err_buf, err_cap, "File is too small to be a ZIP archive.");
        return false;
    }

    int64_t scan_size = file_size < 65557 ? file_size : 65557;
    uint8_t *tail = (uint8_t *)malloc((size_t)scan_size);
    if (!tail) {
        set_err(err_buf, err_cap, "Out of memory reading ZIP footer.");
        return false;
    }
    if (cm_fseek64(f, file_size - scan_size, SEEK_SET) != 0 ||
        fread(tail, 1, (size_t)scan_size, f) != (size_t)scan_size) {
        free(tail);
        set_err(err_buf, err_cap, "Failed reading ZIP footer.");
        return false;
    }

    int64_t eocd_pos = -1;
    uint64_t cd_count = 0;
    int64_t cd_size = 0;
    int64_t cd_offset = 0;
    for (int64_t i = scan_size - 22; i >= 0; --i) {
        if (rd32(tail + i) == 0x06054B50u) {
            uint16_t comment_len = rd16(tail + i + 20);
            if (i + 22 + comment_len == scan_size) {
                eocd_pos = (file_size - scan_size) + i;
                cd_count = rd16(tail + i + 10);
                cd_size = rd32(tail + i + 12);
                cd_offset = rd32(tail + i + 16);
                break;
            }
        }
    }
    free(tail);

    if (eocd_pos < 0) {
        set_err(err_buf, err_cap, "Invalid ZIP archive (missing End of Central Directory).");
        return false;
    }

    if (cd_count == 0xFFFFu || (uint32_t)cd_size == 0xFFFFFFFFu ||
        (uint32_t)cd_offset == 0xFFFFFFFFu) {
        if (eocd_pos >= 20) {
            uint8_t loc[20];
            if (cm_fseek64(f, eocd_pos - 20, SEEK_SET) == 0 &&
                fread(loc, 1, 20, f) == 20 && rd32(loc) == 0x07064B50u) {
                int64_t z64_off = (int64_t)rd64(loc + 8);
                uint8_t z64[56];
                if (z64_off >= 0 && z64_off + 56 <= eocd_pos &&
                    cm_fseek64(f, z64_off, SEEK_SET) == 0 &&
                    fread(z64, 1, 56, f) == 56 && rd32(z64) == 0x06064B50u) {
                    cd_count = rd64(z64 + 32);
                    cd_size = (int64_t)rd64(z64 + 40);
                    cd_offset = (int64_t)rd64(z64 + 48);
                }
            }
        }
    }

    if (cd_count == 0 || cd_count > 4096 || cd_offset < 0 || cd_size <= 0 ||
        cd_offset + cd_size > file_size) {
        set_err(err_buf, err_cap, "Invalid ZIP central directory bounds.");
        return false;
    }

    uint8_t *cd = (uint8_t *)malloc((size_t)cd_size);
    if (!cd) {
        set_err(err_buf, err_cap, "Out of memory reading ZIP directory.");
        return false;
    }
    if (cm_fseek64(f, cd_offset, SEEK_SET) != 0 ||
        fread(cd, 1, (size_t)cd_size, f) != (size_t)cd_size) {
        free(cd);
        set_err(err_buf, err_cap, "Failed reading ZIP central directory.");
        return false;
    }

    ZipEntry *entries = (ZipEntry *)calloc((size_t)cd_count, sizeof(ZipEntry));
    if (!entries) {
        free(cd);
        set_err(err_buf, err_cap, "Out of memory allocating ZIP entries.");
        return false;
    }

    size_t valid_count = 0;
    int64_t cursor = 0;
    for (uint64_t idx = 0; idx < cd_count; ++idx) {
        if (cursor + 46 > cd_size || rd32(cd + cursor) != 0x02014B50u) {
            free_zip_entries(entries, valid_count);
            free(cd);
            set_err(err_buf, err_cap, "Malformed ZIP central directory entry.");
            return false;
        }
        const uint8_t *hdr = cd + cursor;
        uint16_t flags = rd16(hdr + 8);
        uint16_t method = rd16(hdr + 10);
        uint32_t crc = rd32(hdr + 16);
        uint64_t comp_sz = rd32(hdr + 20);
        uint64_t uncomp_sz = rd32(hdr + 24);
        uint16_t nlen = rd16(hdr + 28);
        uint16_t xlen = rd16(hdr + 30);
        uint16_t clen = rd16(hdr + 32);
        uint64_t lhoff = rd32(hdr + 42);
        int64_t rec_len = 46 + (int64_t)nlen + (int64_t)xlen + (int64_t)clen;
        if (cursor + rec_len > cd_size) {
            free_zip_entries(entries, valid_count);
            free(cd);
            set_err(err_buf, err_cap, "Truncated ZIP central directory record.");
            return false;
        }

        const char *raw_name = (const char *)(hdr + 46);
        if (!is_safe_archive_name(raw_name, nlen)) {
            free_zip_entries(entries, valid_count);
            free(cd);
            set_err(err_buf, err_cap, "Rejected unsafe path inside ZIP archive.");
            return false;
        }

        if (xlen > 0 && (uncomp_sz == 0xFFFFFFFFu || comp_sz == 0xFFFFFFFFu ||
                         lhoff == 0xFFFFFFFFu)) {
            const uint8_t *xp = hdr + 46 + nlen;
            const uint8_t *xend = xp + xlen;
            while (xp + 4 <= xend) {
                uint16_t eid = rd16(xp);
                uint16_t esz = rd16(xp + 2);
                xp += 4;
                if (xp + esz > xend)
                    break;
                if (eid == 0x0001u) {
                    const uint8_t *z = xp;
                    if (uncomp_sz == 0xFFFFFFFFu && z + 8 <= xp + esz) {
                        uncomp_sz = rd64(z);
                        z += 8;
                    }
                    if (comp_sz == 0xFFFFFFFFu && z + 8 <= xp + esz) {
                        comp_sz = rd64(z);
                        z += 8;
                    }
                    if (lhoff == 0xFFFFFFFFu && z + 8 <= xp + esz) {
                        lhoff = rd64(z);
                    }
                    break;
                }
                xp += esz;
            }
        }

        char *name_copy = (char *)malloc((size_t)nlen + 1);
        if (!name_copy) {
            free_zip_entries(entries, valid_count);
            free(cd);
            set_err(err_buf, err_cap, "Out of memory copying entry name.");
            return false;
        }
        memcpy(name_copy, raw_name, nlen);
        name_copy[nlen] = '\0';

        if (!is_ignored_entry(name_copy, nlen)) {
            entries[valid_count].name = name_copy;
            entries[valid_count].flags = flags;
            entries[valid_count].method = method;
            entries[valid_count].crc = crc;
            entries[valid_count].comp_size = (int64_t)comp_sz;
            entries[valid_count].uncomp_size = (int64_t)uncomp_sz;
            entries[valid_count].local_off = (int64_t)lhoff;
            ++valid_count;
        } else {
            free(name_copy);
        }

        cursor += rec_len;
    }

    free(cd);
    *out_entries = entries;
    *out_count = valid_count;
    return true;
}

bool cm_extract_pippin_zip_to_iso(const char *zip_path,
                                  const char *dest_iso_path,
                                  CMProgressFn progress,
                                  CMCancelFn cancel,
                                  void *ctx,
                                  char *err_buf,
                                  size_t err_cap) {
    if (!zip_path || !dest_iso_path) {
        set_err(err_buf, err_cap, "Invalid arguments to ZIP extractor.");
        return false;
    }

    FILE *f = cm_fopen(zip_path, "rb");
    if (!f) {
        set_err(err_buf, err_cap, "Could not open downloaded ZIP archive.");
        return false;
    }
    if (cm_fseek64(f, 0, SEEK_END) != 0) {
        fclose(f);
        set_err(err_buf, err_cap, "Could not determine ZIP archive size.");
        return false;
    }
    int64_t file_size = cm_ftell64(f);

    ZipEntry *entries = NULL;
    size_t count = 0;
    if (!parse_zip_central_directory(f, file_size, &entries, &count, err_buf, err_cap)) {
        fclose(f);
        return false;
    }

    char cue_target[1024] = {0};
    int mode_hint = 0;
    for (size_t i = 0; i < count; ++i) {
        if (has_ci_ext(entries[i].name, ".cue") &&
            entries[i].uncomp_size > 0 &&
            entries[i].uncomp_size <= CM_ZIP_MAX_CUE_BYTES) {
            uint8_t *cue_bytes = NULL;
            size_t cue_len = 0;
            char cue_err[128];
            if (read_zip_entry_bytes(f, &entries[i], &cue_bytes, &cue_len,
                                     cue_err, sizeof(cue_err))) {
                parse_cue_data_track((const char *)cue_bytes, cue_target,
                                     sizeof(cue_target), &mode_hint);
                free(cue_bytes);
                if (cue_target[0] != '\0')
                    break;
            }
        }
    }

    const ZipEntry *chosen = NULL;
    int unused_hint = 0;
    find_zip_entry(entries, count, cue_target, &chosen, &unused_hint);
    if (!chosen) {
        free_zip_entries(entries, count);
        fclose(f);
        set_err(err_buf, err_cap, "The ZIP archive did not contain a Pippin CD image (.iso, .bin, or .img).");
        return false;
    }
    if (chosen->uncomp_size <= 0 || chosen->uncomp_size > CM_ZIP_MAX_DISC_BYTES ||
        chosen->comp_size < 0 || chosen->comp_size > CM_ZIP_MAX_DISC_BYTES) {
        free_zip_entries(entries, count);
        fclose(f);
        set_err(err_buf, err_cap, "Pippin disc image size is out of bounds.");
        return false;
    }

    size_t dlen = strlen(dest_iso_path);
    char *part_path = (char *)malloc(dlen + 16);
    if (!part_path) {
        free_zip_entries(entries, count);
        fclose(f);
        set_err(err_buf, err_cap, "Out of memory allocating destination path.");
        return false;
    }
    memcpy(part_path, dest_iso_path, dlen);
    memcpy(part_path + dlen, ".part", 6);

    cm_unlink(part_path);
    FILE *out = cm_fopen(part_path, "wb");
    if (!out) {
        free(part_path);
        free_zip_entries(entries, count);
        fclose(f);
        set_err(err_buf, err_cap, "Could not create destination .iso file.");
        return false;
    }

    SectorWriter writer;
    writer_init(&writer, out, chosen->uncomp_size, mode_hint, progress, cancel, ctx);
    if (progress)
        progress(ctx, 0, chosen->uncomp_size);

    bool ok = extract_zip_entry_to_writer(f, chosen, &writer, err_buf, err_cap);
    if (ok && fflush(out) != 0) {
        set_err(err_buf, err_cap, "Failed flushing extracted ISO image to disk.");
        ok = false;
    }
    fclose(out);
    fclose(f);
    free_zip_entries(entries, count);

    if (ok) {
        if (!cm_replace_file(part_path, dest_iso_path)) {
            set_err(err_buf, err_cap, "Could not move extracted ISO into place.");
            ok = false;
        }
    }
    if (!ok)
        cm_unlink(part_path);

    free(part_path);
    return ok;
}

bool cm_convert_raw_bin_to_iso(const char *src_path,
                               const char *dest_iso_path,
                               CMProgressFn progress,
                               CMCancelFn cancel,
                               void *ctx,
                               char *err_buf,
                               size_t err_cap) {
    if (!src_path || !dest_iso_path) {
        set_err(err_buf, err_cap, "Invalid disc conversion arguments.");
        return false;
    }

    char *resolved_src = NULL;
    const char *actual_path = src_path;
    int mode_hint = 0;

    if (has_ci_ext(src_path, ".cue")) {
        FILE *cf = cm_fopen(src_path, "rb");
        if (!cf) {
            set_err(err_buf, err_cap, "Could not open .cue file.");
            return false;
        }
        cm_fseek64(cf, 0, SEEK_END);
        int64_t csize = cm_ftell64(cf);
        cm_fseek64(cf, 0, SEEK_SET);
        if (csize <= 0 || csize > CM_ZIP_MAX_CUE_BYTES) {
            fclose(cf);
            set_err(err_buf, err_cap, "The .cue file is empty or too large.");
            return false;
        }
        char *cbuf = (char *)malloc((size_t)csize + 1);
        if (!cbuf) {
            fclose(cf);
            set_err(err_buf, err_cap, "Out of memory reading .cue file.");
            return false;
        }
        if (fread(cbuf, 1, (size_t)csize, cf) != (size_t)csize) {
            free(cbuf);
            fclose(cf);
            set_err(err_buf, err_cap, "Failed reading .cue file.");
            return false;
        }
        fclose(cf);
        cbuf[csize] = '\0';

        char target_name[1024] = {0};
        if (!parse_cue_data_track(cbuf, target_name, sizeof(target_name), &mode_hint)) {
            free(cbuf);
            set_err(err_buf, err_cap, "Could not find a data track inside the .cue file.");
            return false;
        }
        free(cbuf);

        const char *ref_base = base_name(target_name);
        if (!is_safe_archive_name(target_name, strlen(target_name)) || ref_base[0] == '\0') {
            set_err(err_buf, err_cap, "The .cue file references an unsafe binary path.");
            return false;
        }
        const char *slash = strrchr(src_path, '/');
        const char *bslash = strrchr(src_path, '\\');
        const char *sep = slash > bslash ? slash : bslash;
        size_t dir_len = sep ? (size_t)(sep - src_path + 1) : 0;
        size_t rlen = strlen(ref_base);
        resolved_src = (char *)malloc(dir_len + rlen + 1);
        if (!resolved_src) {
            set_err(err_buf, err_cap, "Out of memory resolving .bin path.");
            return false;
        }
        if (dir_len > 0)
            memcpy(resolved_src, src_path, dir_len);
        memcpy(resolved_src + dir_len, ref_base, rlen + 1);
        actual_path = resolved_src;
    }

    FILE *in = cm_fopen(actual_path, "rb");
    free(resolved_src);
    if (!in) {
        set_err(err_buf, err_cap, "Could not open source disc image.");
        return false;
    }
    cm_fseek64(in, 0, SEEK_END);
    int64_t src_size = cm_ftell64(in);
    cm_fseek64(in, 0, SEEK_SET);
    if (src_size <= 0 || src_size > CM_ZIP_MAX_DISC_BYTES) {
        fclose(in);
        set_err(err_buf, err_cap, "Disc image size is empty or unsupported.");
        return false;
    }

    size_t dlen = strlen(dest_iso_path);
    char *part_path = (char *)malloc(dlen + 16);
    if (!part_path) {
        fclose(in);
        set_err(err_buf, err_cap, "Out of memory allocating destination path.");
        return false;
    }
    memcpy(part_path, dest_iso_path, dlen);
    memcpy(part_path + dlen, ".part", 6);

    cm_unlink(part_path);
    FILE *out = cm_fopen(part_path, "wb");
    if (!out) {
        free(part_path);
        fclose(in);
        set_err(err_buf, err_cap, "Could not create destination .iso file.");
        return false;
    }

    uint8_t *buf = (uint8_t *)malloc(CM_ZIP_IO_CHUNK);
    if (!buf) {
        fclose(out);
        cm_unlink(part_path);
        free(part_path);
        fclose(in);
        set_err(err_buf, err_cap, "Out of memory converting disc image.");
        return false;
    }

    SectorWriter writer;
    writer_init(&writer, out, src_size, mode_hint, progress, cancel, ctx);
    if (progress)
        progress(ctx, 0, src_size);

    bool ok = true;
    for (;;) {
        size_t got = fread(buf, 1, CM_ZIP_IO_CHUNK, in);
        if (got == 0) {
            if (ferror(in)) {
                set_err(err_buf, err_cap, "Failed reading source disc image.");
                ok = false;
            }
            break;
        }
        if (!writer_push(&writer, buf, got, err_buf, err_cap)) {
            ok = false;
            break;
        }
    }
    free(buf);
    fclose(in);

    if (ok)
        ok = writer_finish(&writer, err_buf, err_cap);
    if (ok && fflush(out) != 0) {
        set_err(err_buf, err_cap, "Failed flushing converted ISO to disk.");
        ok = false;
    }
    fclose(out);

    if (ok) {
        if (!cm_replace_file(part_path, dest_iso_path)) {
            set_err(err_buf, err_cap, "Could not move converted ISO into place.");
            ok = false;
        }
    }
    if (!ok)
        cm_unlink(part_path);

    free(part_path);
    return ok;
}
