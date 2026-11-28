#ifndef CLASSICMAC_MACHINE_ARCHIVE_H
#define CLASSICMAC_MACHINE_ARCHIVE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define CM_TAR_BLOCK 512
#define CM_SPARSE_HEADER_LIMIT 65536
#define CM_SPARSE_MAP_LIMIT (8 * 1048576)

typedef struct {
    int64_t offset;
    int64_t length;
} CMSparseExtent;

typedef bool (*CMTarReadBlock)(void *context, uint8_t *block);

// The only PAX extension accepted by the machine importer is a sparse disk.
bool cm_sparse_disk_size(const uint8_t *pax, size_t length, int64_t *disk_size);

// Reads the GNU sparse 1.0 map, consuming whole blocks. The caller frees the
// returned extents. A null result indicates a malformed map or a read failure.
CMSparseExtent *cm_sparse_read_map(CMTarReadBlock read, void *context,
                                 int64_t disk_size, int64_t member_size,
                                 size_t *count);

typedef void (*CMProgressFn)(void *ctx, int64_t done, int64_t total);
typedef bool (*CMCancelFn)(void *ctx);

// Extracts a Pippin CD image from a .zip archive directly into a 2048-byte/sector
// .iso file at dest_iso_path (atomically via a sibling .part file).
// Supports Stored (0) and Deflate (8), ZIP64, .cue Track 1 MODE1/2352 or
// MODE2/2352 selection, CRC-32 verification, path traversal rejection, and
// streaming 2352->2048 sector stripping without an intermediate .bin file.
bool cm_extract_pippin_zip_to_iso(const char *zip_path,
                                  const char *dest_iso_path,
                                  CMProgressFn progress,
                                  CMCancelFn cancel,
                                  void *ctx,
                                  char *err_buf,
                                  size_t err_cap);

// Converts a local raw 2352-byte Mode 1/2 .bin (or .cue referencing a .bin) or
// 2048-byte .iso/.img/.toast/.cdr to a 2048-byte/sector .iso at dest_iso_path.
bool cm_convert_raw_bin_to_iso(const char *src_path,
                               const char *dest_iso_path,
                               CMProgressFn progress,
                               CMCancelFn cancel,
                               void *ctx,
                               char *err_buf,
                               size_t err_cap);

#ifdef __cplusplus
}
#endif
#endif
