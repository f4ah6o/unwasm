#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <limits.h>
#include <string.h>
#include <sys/stat.h>
#include <errno.h>
#ifdef _WIN32
#include <windows.h>
#include <direct.h>
#else
#include <time.h>
#include <unistd.h>
#include <sys/wait.h>
#endif
#include "moonbit.h"

static void ensure_parent_dirs(const char *path) {
  char *tmp = strdup(path);
  if (!tmp) return;
  for (char *p = tmp + 1; *p; p++) {
    if (*p == '/') {
      *p = '\0';
#ifdef _WIN32
      _mkdir(tmp);
#else
      mkdir(tmp, 0755);
#endif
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

int64_t w2m_monotonic_ns(void) {
#ifdef _WIN32
  static LARGE_INTEGER freq = {0};
  if (freq.QuadPart == 0) {
    QueryPerformanceFrequency(&freq);
  }
  LARGE_INTEGER ctr;
  QueryPerformanceCounter(&ctr);
  return (int64_t)((double)ctr.QuadPart * 1e9 / (double)freq.QuadPart);
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
#endif
}

int32_t w2m_write_stderr(moonbit_bytes_t data_bytes, int32_t len) {
  if (len < 0) return -1;
  int32_t cap = Moonbit_array_length(data_bytes);
  if (len > cap) return -2;
  if (len > 0) {
    size_t written = fwrite(data_bytes, 1, (size_t)len, stderr);
    if (written != (size_t)len) return -3;
    fflush(stderr);
  }
  return 0;
}

int32_t w2m_file_write_str(int64_t handle, moonbit_string_t str) {
  FILE *f = (FILE *)(uintptr_t)handle;
  if (!f) return -1;
  int32_t len = Moonbit_array_length(str);
  if (len <= 0) return 0;
  uint8_t buf[65536];
  int32_t pos = 0;
  for (int32_t i = 0; i < len; i++) {
    uint32_t cu = str[i];
    if (pos > 65530) {
      if (fwrite(buf, 1, (size_t)pos, f) != (size_t)pos) return -3;
      pos = 0;
    }
    if (cu < 0x80) {
      buf[pos++] = (uint8_t)cu;
    } else if (cu < 0x800) {
      buf[pos++] = (uint8_t)(0xC0 | (cu >> 6));
      buf[pos++] = (uint8_t)(0x80 | (cu & 0x3F));
    } else if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len) {
      uint32_t lo = str[i + 1];
      if (lo >= 0xDC00 && lo <= 0xDFFF) {
        i++;
        uint32_t cp = 0x10000 + (((cu - 0xD800) << 10) | (lo - 0xDC00));
        buf[pos++] = (uint8_t)(0xF0 | (cp >> 18));
        buf[pos++] = (uint8_t)(0x80 | ((cp >> 12) & 0x3F));
        buf[pos++] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
        buf[pos++] = (uint8_t)(0x80 | (cp & 0x3F));
      } else {
        buf[pos++] = 0xEF; buf[pos++] = 0xBF; buf[pos++] = 0xBD;
      }
    } else {
      buf[pos++] = (uint8_t)(0xE0 | (cu >> 12));
      buf[pos++] = (uint8_t)(0x80 | ((cu >> 6) & 0x3F));
      buf[pos++] = (uint8_t)(0x80 | (cu & 0x3F));
    }
  }
  if (pos > 0) {
    if (fwrite(buf, 1, (size_t)pos, f) != (size_t)pos) return -3;
  }
  return 0;
}

int32_t w2m_cpu_count(void) {
#ifdef _WIN32
  SYSTEM_INFO si;
  GetSystemInfo(&si);
  return si.dwNumberOfProcessors > 0 ? (int32_t)si.dwNumberOfProcessors : 1;
#else
  long n = sysconf(_SC_NPROCESSORS_ONLN);
  if (n < 1) return 1;
  if (n > 256) return 256;
  return (int32_t)n;
#endif
}

int32_t w2m_getpid(void) {
#ifdef _WIN32
  return (int32_t)GetCurrentProcessId();
#else
  return (int32_t)getpid();
#endif
}

int32_t w2m_fork_supported(void) {
#ifdef _WIN32
  return 0;
#else
  return 1;
#endif
}

int32_t w2m_fork(void) {
#ifdef _WIN32
  return -1;
#else
  fflush(stdout);
  fflush(stderr);
  pid_t pid = fork();
  return (int32_t)pid;
#endif
}

void w2m_exit_raw(int32_t code) {
  _exit((int)code);
}

int32_t w2m_waitpid(int32_t pid) {
#ifdef _WIN32
  (void)pid;
  return -1;
#else
  int status = 0;
  pid_t r;
  do {
    r = waitpid((pid_t)pid, &status, 0);
  } while (r < 0 && errno == EINTR);
  if (r < 0) return -1;
  if (WIFEXITED(status)) return (int32_t)WEXITSTATUS(status);
  if (WIFSIGNALED(status)) return (int32_t)(128 + WTERMSIG(status));
  return -1;
#endif
}

int32_t w2m_remove_file(moonbit_bytes_t path_bytes) {
  char *path = copy_path_cstr(path_bytes);
  if (!path) return -1;
  int rc = remove(path);
  free(path);
  return (int32_t)rc;
}

