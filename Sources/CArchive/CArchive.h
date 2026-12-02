#ifndef CARCHIVE_H
#define CARCHIVE_H

// The part of libarchive's reading API that comic archives use (Sources/TVCore/ComicLibArchive.swift). Every Apple SDK
// (iOS, tvOS, macOS, and their simulators) ships libarchive as libarchive.tbd with RAR, RAR 5 and 7-Zip reading built
// in, but without its headers, so the functions are declared here. They are libarchive 3's stable C API.

#include <stdint.h>
#include <sys/types.h>

struct archive;
struct archive_entry;

#define CARCHIVE_EOF 1
#define CARCHIVE_OK 0
#define CARCHIVE_RETRY (-10)
#define CARCHIVE_WARN (-20)
#define CARCHIVE_FAILED (-25)
#define CARCHIVE_FATAL (-30)

typedef ssize_t archive_read_callback(struct archive *, void *client, const void **buffer);
typedef int64_t archive_skip_callback(struct archive *, void *client, int64_t request);
typedef int64_t archive_seek_callback(struct archive *, void *client, int64_t offset, int whence);

struct archive *archive_read_new(void);
int archive_read_support_format_rar(struct archive *);
int archive_read_support_format_rar5(struct archive *);
int archive_read_support_format_7zip(struct archive *);
int archive_read_set_read_callback(struct archive *, archive_read_callback *);
int archive_read_set_skip_callback(struct archive *, archive_skip_callback *);
int archive_read_set_seek_callback(struct archive *, archive_seek_callback *);
int archive_read_set_callback_data(struct archive *, void *);
int archive_read_open1(struct archive *);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
const char *archive_error_string(struct archive *);

const char *archive_entry_pathname(struct archive_entry *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
int archive_entry_size_is_set(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);

#endif
