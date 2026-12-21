#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <limits.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#include <errno.h>
#include "moonbit.h"

static void ensure_parent_dirs(const char *path) {
  char *tmp = strdup(path);
  if (!tmp) return;
  for (char *p = tmp + 1; *p; p++) {
    if (*p == '/') {
      *p = '\0';
      mkdir(tmp, 0755);
      *p = '/';
    }
  }
  free(tmp);
}

static char *copy_path_cstr(moonbit_bytes_t path_bytes) {
  int32_t plen = Moonbit_array_length(path_bytes);
  if (plen < 0) return NULL;
  char *path = (char *)malloc((size_t)plen + 1);
  if (!path) return NULL;
  if (plen > 0) {
    memcpy(path, path_bytes, (size_t)plen);
  }
  path[plen] = '\0';
  return path;
}

moonbit_bytes_t w2m_read_file(moonbit_bytes_t path_bytes) {
  char *path = copy_path_cstr(path_bytes);
  if (!path) {
    return moonbit_make_bytes(0, 0);
  }
  FILE *f = fopen(path, "rb");
  free(path);
  if (!f) {
    return moonbit_make_bytes(0, 0);
  }
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  long sz = ftell(f);
  if (sz < 0 || sz > (long)(INT32_MAX - 64)) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  if (fseek(f, 0, SEEK_SET) != 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t buf = moonbit_make_bytes((int32_t)sz, 0);
  if (sz > 0) {
    size_t got = 0;
    while (got < (size_t)sz) {
      size_t n = fread(buf + got, 1, (size_t)sz - got, f);
      if (n == 0) {
        fclose(f);
        return moonbit_make_bytes(0, 0);
      }
      got += n;
    }
  }
  fclose(f);
  return buf;
}

int32_t w2m_write_file(moonbit_bytes_t path_bytes, moonbit_bytes_t data_bytes) {
  char *path = copy_path_cstr(path_bytes);
  if (!path) {
    return -1;
  }
  ensure_parent_dirs(path);
  FILE *f = fopen(path, "wb");
  free(path);
  if (!f) {
    return -1;
  }
  int32_t dlen = Moonbit_array_length(data_bytes);
  if (dlen < 0) {
    fclose(f);
    return -2;
  }
  if (dlen > 0) {
    size_t total = (size_t)dlen;
    size_t written = fwrite(data_bytes, 1, total, f);
    if (written != total) {
      fclose(f);
      return -2;
    }
  }
  if (fclose(f) != 0) {
    return -3;
  }
  return 0;
}

int64_t w2m_file_open(moonbit_bytes_t path_bytes) {
  char *path = copy_path_cstr(path_bytes);
  if (!path) {
    return 0;
  }
  ensure_parent_dirs(path);
  FILE *f = fopen(path, "wb");
  free(path);
  if (!f) {
    return 0;
  }
  return (int64_t)(uintptr_t)f;
}

int32_t w2m_file_write(int64_t handle, moonbit_bytes_t data_bytes, int32_t len) {
  FILE *f = (FILE *)(uintptr_t)handle;
  if (!f || len < 0) {
    return -1;
  }
  int32_t cap = Moonbit_array_length(data_bytes);
  if (len > cap) {
    return -2;
  }
  if (len > 0) {
    size_t total = (size_t)len;
    size_t written = fwrite(data_bytes, 1, total, f);
    if (written != total) {
      return -3;
    }
  }
  return 0;
}

int32_t w2m_file_close(int64_t handle) {
  FILE *f = (FILE *)(uintptr_t)handle;
  if (!f) {
    return -1;
  }
  if (fclose(f) != 0) {
    return -2;
  }
  return 0;
}

int64_t w2m_now_ms(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
    return 0;
  }
  return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

int64_t w2m_rss_kb(void) {
  FILE *f = fopen("/proc/self/statm", "r");
  if (!f) {
    return -1;
  }
  unsigned long long size_pages = 0;
  unsigned long long resident_pages = 0;
  int ok = fscanf(f, "%llu %llu", &size_pages, &resident_pages);
  fclose(f);
  if (ok != 2) {
    return -1;
  }
  long page_size = sysconf(_SC_PAGESIZE);
  if (page_size <= 0) {
    page_size = 4096;
  }
  return (int64_t)((resident_pages * (unsigned long long)page_size) / 1024ULL);
}

int64_t w2m_max_rss_kb(void) {
  struct rusage ru;
  if (getrusage(RUSAGE_SELF, &ru) != 0) {
    return -1;
  }
  return (int64_t)ru.ru_maxrss;
}

