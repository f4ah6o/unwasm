#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "moonbit.h"

#ifdef _WIN32
#include <direct.h>
#include <io.h>
#include <process.h>
#include <windows.h>
#define w2m_mkdir_one(p) _mkdir(p)
#ifndef S_ISREG
#define S_ISREG(m) (((m) & _S_IFMT) == _S_IFREG)
#endif
#ifndef S_ISDIR
#define S_ISDIR(m) (((m) & _S_IFMT) == _S_IFDIR)
#endif
#else
#include <dirent.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#define w2m_mkdir_one(p) mkdir((p), 0755)
#endif

static char *bytes_to_cstr(moonbit_bytes_t b) {
  int32_t len = Moonbit_array_length(b);
  char *s = (char *)malloc((size_t)len + 1);
  if (!s) return NULL;
  if (len > 0) memcpy(s, b, (size_t)len);
  s[len] = '\0';
  return s;
}

static moonbit_bytes_t cstr_to_bytes(const char *s) {
  if (!s) return moonbit_make_bytes(0, 0);
  size_t len = strlen(s);
  moonbit_bytes_t b = moonbit_make_bytes((int32_t)len, 0);
  if (len > 0) memcpy(b, s, len);
  return b;
}

static int mkdir_p_cstr(const char *path) {
  if (!path || !*path) return 0;
  size_t len = strlen(path);
  char *tmp = (char *)malloc(len + 1);
  if (!tmp) return -1;
  memcpy(tmp, path, len + 1);
  for (size_t i = 1; i < len; i++) {
    if (tmp[i] == '/' || tmp[i] == '\\') {
#ifdef _WIN32
      if (i == 2 && tmp[1] == ':') continue;
#endif
      char saved = tmp[i];
      tmp[i] = '\0';
      w2m_mkdir_one(tmp);
      tmp[i] = saved;
    }
  }
  int rc = w2m_mkdir_one(tmp);
  if (rc != 0 && errno == EEXIST) rc = 0;
  free(tmp);
  return rc;
}

static void ensure_parent_dirs(const char *path) {
  size_t len = strlen(path);
  char *tmp = (char *)malloc(len + 1);
  if (!tmp) return;
  memcpy(tmp, path, len + 1);
  for (size_t i = 1; i < len; i++) {
    if (tmp[i] == '/' || tmp[i] == '\\') {
#ifdef _WIN32
      if (i == 2 && tmp[1] == ':') continue;
#endif
      char saved = tmp[i];
      tmp[i] = '\0';
      w2m_mkdir_one(tmp);
      tmp[i] = saved;
    }
  }
  free(tmp);
}

moonbit_bytes_t w2m_sys_read_file(moonbit_bytes_t path_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return moonbit_make_bytes(0, 0);
  FILE *f = fopen(path, "rb");
  free(path);
  if (!f) return moonbit_make_bytes(0, 0);
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  long sz = ftell(f);
  if (sz < 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  rewind(f);
  moonbit_bytes_t buf = moonbit_make_bytes((int32_t)sz, 0);
  if (sz > 0) {
    size_t n = fread(buf, 1, (size_t)sz, f);
    (void)n;
  }
  fclose(f);
  return buf;
}

int32_t w2m_sys_write_file(moonbit_bytes_t path_b, moonbit_bytes_t data_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return -1;
  ensure_parent_dirs(path);
  FILE *f = fopen(path, "wb");
  free(path);
  if (!f) return -1;
  int32_t dlen = Moonbit_array_length(data_b);
  if (dlen > 0) {
    size_t w = fwrite(data_b, 1, (size_t)dlen, f);
    if ((int32_t)w != dlen) {
      fclose(f);
      return -2;
    }
  }
  fclose(f);
  return 0;
}

int32_t w2m_sys_mkdir_p(moonbit_bytes_t path_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return -1;
  int rc = mkdir_p_cstr(path);
  free(path);
  return (int32_t)rc;
}

int32_t w2m_sys_remove_file(moonbit_bytes_t path_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return -1;
  int rc = remove(path);
  free(path);
  return (int32_t)rc;
}

static int remove_dir_recursive(const char *path) {
#ifdef _WIN32
  DWORD attr = GetFileAttributesA(path);
  if (attr == INVALID_FILE_ATTRIBUTES) return 0;
  if (!(attr & FILE_ATTRIBUTE_DIRECTORY)) {
    if (attr & FILE_ATTRIBUTE_READONLY) {
      SetFileAttributesA(path, FILE_ATTRIBUTE_NORMAL);
    }
    return DeleteFileA(path) ? 0 : -1;
  }
  size_t plen = strlen(path);
  char *pattern = (char *)malloc(plen + 3);
  if (!pattern) return -1;
  snprintf(pattern, plen + 3, "%s\\*", path);
  WIN32_FIND_DATAA fd;
  HANDLE h = FindFirstFileA(pattern, &fd);
  free(pattern);
  if (h != INVALID_HANDLE_VALUE) {
    do {
      if (strcmp(fd.cFileName, ".") == 0 || strcmp(fd.cFileName, "..") == 0) {
        continue;
      }
      size_t clen = plen + 1 + strlen(fd.cFileName) + 1;
      char *child = (char *)malloc(clen);
      if (!child) continue;
      snprintf(child, clen, "%s\\%s", path, fd.cFileName);
      remove_dir_recursive(child);
      free(child);
    } while (FindNextFileA(h, &fd));
    FindClose(h);
  }
  return RemoveDirectoryA(path) ? 0 : -1;
#else
  struct stat st;
  if (lstat(path, &st) != 0) return 0;
  if (!S_ISDIR(st.st_mode)) {
    return unlink(path);
  }
  DIR *d = opendir(path);
  if (!d) return -1;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
    size_t plen = strlen(path) + 1 + strlen(ent->d_name) + 1;
    char *child = (char *)malloc(plen);
    if (!child) continue;
    snprintf(child, plen, "%s/%s", path, ent->d_name);
    remove_dir_recursive(child);
    free(child);
  }
  closedir(d);
  return rmdir(path);
#endif
}

int32_t w2m_sys_remove_dir_all(moonbit_bytes_t path_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return -1;
  int rc = remove_dir_recursive(path);
  free(path);
  return (int32_t)rc;
}

int32_t w2m_sys_truncate_file(moonbit_bytes_t path_b, int64_t size) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return -1;
  ensure_parent_dirs(path);
  FILE *f = fopen(path, "wb");
  free(path);
  if (!f) return -1;
  int rc = 0;
  if (size > 0) {
#ifdef _WIN32
    rc = _chsize_s(_fileno(f), size);
#else
    rc = ftruncate(fileno(f), (off_t)size);
#endif
  }
  fclose(f);
  return (int32_t)rc;
}

int32_t w2m_sys_chmod_exec(moonbit_bytes_t path_b) {
#ifdef _WIN32
  (void)path_b;
  return 0;
#else
  char *path = bytes_to_cstr(path_b);
  if (!path) return -1;
  int rc = chmod(path, 0755);
  free(path);
  return (int32_t)rc;
#endif
}

int32_t w2m_sys_symlink(moonbit_bytes_t target_b, moonbit_bytes_t link_b) {
#ifdef _WIN32
  (void)target_b;
  (void)link_b;
  return -1;
#else
  char *target = bytes_to_cstr(target_b);
  char *linkp = bytes_to_cstr(link_b);
  if (!target || !linkp) {
    free(target);
    free(linkp);
    return -1;
  }
  unlink(linkp);
  int rc = symlink(target, linkp);
  free(target);
  free(linkp);
  return (int32_t)rc;
#endif
}

int32_t w2m_sys_is_file(moonbit_bytes_t path_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return 0;
  struct stat st;
  int ok = (stat(path, &st) == 0 && S_ISREG(st.st_mode)) ? 1 : 0;
  free(path);
  return (int32_t)ok;
}

int32_t w2m_sys_is_dir(moonbit_bytes_t path_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return 0;
  struct stat st;
  int ok = (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0;
  free(path);
  return (int32_t)ok;
}

int64_t w2m_sys_file_size(moonbit_bytes_t path_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return -1;
  struct stat st;
  int64_t sz = (stat(path, &st) == 0) ? (int64_t)st.st_size : -1;
  free(path);
  return sz;
}

int64_t w2m_sys_file_mtime(moonbit_bytes_t path_b) {
  char *path = bytes_to_cstr(path_b);
  if (!path) return -1;
  struct stat st;
  int64_t mt = (stat(path, &st) == 0) ? (int64_t)st.st_mtime : -1;
  free(path);
  return mt;
}

moonbit_bytes_t w2m_sys_list_dir(moonbit_bytes_t path_b) {
#ifdef _WIN32
  char *path = bytes_to_cstr(path_b);
  if (!path) return moonbit_make_bytes(0, 0);
  size_t plen = strlen(path);
  char *pattern = (char *)malloc(plen + 3);
  if (!pattern) {
    free(path);
    return moonbit_make_bytes(0, 0);
  }
  snprintf(pattern, plen + 3, "%s\\*", path);
  free(path);
  WIN32_FIND_DATAA fd;
  HANDLE h = FindFirstFileA(pattern, &fd);
  free(pattern);
  if (h == INVALID_HANDLE_VALUE) return moonbit_make_bytes(0, 0);
  size_t cap = 4096;
  size_t len = 0;
  char *buf = (char *)malloc(cap);
  if (!buf) {
    FindClose(h);
    return moonbit_make_bytes(0, 0);
  }
  do {
    if (strcmp(fd.cFileName, ".") == 0 || strcmp(fd.cFileName, "..") == 0) {
      continue;
    }
    size_t nlen = strlen(fd.cFileName);
    if (len + nlen + 2 > cap) {
      cap = (len + nlen + 2) * 2;
      char *nb = (char *)realloc(buf, cap);
      if (!nb) break;
      buf = nb;
    }
    memcpy(buf + len, fd.cFileName, nlen);
    len += nlen;
    buf[len++] = '\n';
  } while (FindNextFileA(h, &fd));
  FindClose(h);
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)len, 0);
  if (len > 0) memcpy(out, buf, len);
  free(buf);
  return out;
#else
  char *path = bytes_to_cstr(path_b);
  if (!path) return moonbit_make_bytes(0, 0);
  DIR *d = opendir(path);
  free(path);
  if (!d) return moonbit_make_bytes(0, 0);
  size_t cap = 4096;
  size_t len = 0;
  char *buf = (char *)malloc(cap);
  if (!buf) {
    closedir(d);
    return moonbit_make_bytes(0, 0);
  }
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
    size_t nlen = strlen(ent->d_name);
    if (len + nlen + 2 > cap) {
      cap = (len + nlen + 2) * 2;
      char *nb = (char *)realloc(buf, cap);
      if (!nb) break;
      buf = nb;
    }
    memcpy(buf + len, ent->d_name, nlen);
    len += nlen;
    buf[len++] = '\n';
  }
  closedir(d);
  moonbit_bytes_t out = moonbit_make_bytes((int32_t)len, 0);
  if (len > 0) memcpy(out, buf, len);
  free(buf);
  return out;
#endif
}

moonbit_bytes_t w2m_sys_mkdtemp(moonbit_bytes_t prefix_b) {
#ifdef _WIN32
  char *prefix = bytes_to_cstr(prefix_b);
  if (!prefix) return moonbit_make_bytes(0, 0);
  char tmp[MAX_PATH];
  DWORD tlen = GetTempPathA(MAX_PATH, tmp);
  if (tlen == 0 || tlen >= MAX_PATH) {
    strcpy(tmp, ".");
    tlen = 1;
  }
  for (DWORD i = 0; i < tlen; i++) {
    if (tmp[i] == '\\') tmp[i] = '/';
  }
  while (tlen > 1 && tmp[tlen - 1] == '/') {
    tmp[--tlen] = '\0';
  }
  static unsigned long counter = 0;
  DWORD pid = GetCurrentProcessId();
  ULONGLONG tick = GetTickCount64();
  size_t n = (size_t)tlen + 1 + strlen(prefix) + 48;
  char *cand = (char *)malloc(n);
  if (!cand) {
    free(prefix);
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t out = moonbit_make_bytes(0, 0);
  for (int attempt = 0; attempt < 256; attempt++) {
    unsigned long seq = ++counter;
    snprintf(
        cand,
        n,
        "%s/%s%lu_%llu_%lu",
        tmp,
        prefix,
        (unsigned long)pid,
        (unsigned long long)tick,
        seq);
    if (_mkdir(cand) == 0) {
      out = cstr_to_bytes(cand);
      break;
    }
  }
  free(cand);
  free(prefix);
  return out;
#else
  char *prefix = bytes_to_cstr(prefix_b);
  if (!prefix) return moonbit_make_bytes(0, 0);
  const char *tmp = getenv("TMPDIR");
  if (!tmp || !*tmp) tmp = "/tmp";
  size_t n = strlen(tmp) + 1 + strlen(prefix) + 7;
  char *tmpl = (char *)malloc(n);
  if (!tmpl) {
    free(prefix);
    return moonbit_make_bytes(0, 0);
  }
  snprintf(tmpl, n, "%s/%sXXXXXX", tmp, prefix);
  free(prefix);
  char *res = mkdtemp(tmpl);
  moonbit_bytes_t out = res ? cstr_to_bytes(res) : moonbit_make_bytes(0, 0);
  free(tmpl);
  return out;
#endif
}

int32_t w2m_sys_cpu_count(void) {
#ifdef _WIN32
  SYSTEM_INFO si;
  GetSystemInfo(&si);
  return (int32_t)(si.dwNumberOfProcessors > 0 ? si.dwNumberOfProcessors : 2);
#else
  long n = sysconf(_SC_NPROCESSORS_ONLN);
  return (int32_t)(n > 0 ? n : 2);
#endif
}

static int32_t g_last_exit_code = 0;

int32_t w2m_sys_last_exit_code(void) {
  return g_last_exit_code;
}

#ifdef _WIN32
static void append_win_arg(
    char **buf,
    size_t *len,
    size_t *cap,
    const char *arg) {
  int need_quote = (*arg == '\0');
  for (const char *p = arg; *p; p++) {
    if (*p == ' ' || *p == '\t' || *p == '"' || *p == '\n' || *p == '\v') {
      need_quote = 1;
      break;
    }
  }
  size_t alen = strlen(arg);
  size_t worst = alen * 2 + 4;
  if (*len + worst > *cap) {
    size_t ncap = (*cap + worst) * 2;
    char *nb = (char *)realloc(*buf, ncap);
    if (!nb) return;
    *buf = nb;
    *cap = ncap;
  }
  if (*len > 0) (*buf)[(*len)++] = ' ';
  if (!need_quote) {
    memcpy(*buf + *len, arg, alen);
    *len += alen;
    (*buf)[*len] = '\0';
    return;
  }
  (*buf)[(*len)++] = '"';
  size_t bs = 0;
  for (const char *p = arg; *p; p++) {
    if (*p == '\\') {
      bs++;
    } else if (*p == '"') {
      for (size_t k = 0; k < bs * 2 + 1; k++) (*buf)[(*len)++] = '\\';
      (*buf)[(*len)++] = '"';
      bs = 0;
    } else {
      for (size_t k = 0; k < bs; k++) (*buf)[(*len)++] = '\\';
      bs = 0;
      (*buf)[(*len)++] = *p;
    }
  }
  for (size_t k = 0; k < bs * 2; k++) (*buf)[(*len)++] = '\\';
  (*buf)[(*len)++] = '"';
  (*buf)[*len] = '\0';
}
#endif

int64_t w2m_sys_spawn_cmd(
    moonbit_bytes_t argv_nul_b,
    moonbit_bytes_t cwd_b,
    moonbit_bytes_t stdout_path_b,
    moonbit_bytes_t stderr_path_b) {
#ifdef _WIN32
  int32_t alen = Moonbit_array_length(argv_nul_b);
  if (alen <= 0) return -1;
  char *buf = (char *)malloc((size_t)alen + 1);
  if (!buf) return -1;
  memcpy(buf, argv_nul_b, (size_t)alen);
  buf[alen] = '\0';

  size_t clcap = 256;
  size_t cllen = 0;
  char *cmdline = (char *)malloc(clcap);
  if (!cmdline) {
    free(buf);
    return -1;
  }
  cmdline[0] = '\0';

  for (int32_t i = 0; i < alen; ) {
    append_win_arg(&cmdline, &cllen, &clcap, buf + i);
    while (i < alen && buf[i] != '\0') i++;
    i++;
  }
  free(buf);

  char *cwd = bytes_to_cstr(cwd_b);
  char *out_p = bytes_to_cstr(stdout_path_b);
  char *err_p = bytes_to_cstr(stderr_path_b);

  SECURITY_ATTRIBUTES sa;
  ZeroMemory(&sa, sizeof(sa));
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = TRUE;

  HANDLE h_out = INVALID_HANDLE_VALUE;
  HANDLE h_err = INVALID_HANDLE_VALUE;
  if (out_p && out_p[0] != '\0') {
    h_out = CreateFileA(
        out_p,
        GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        &sa,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        NULL);
  }
  if (err_p && err_p[0] != '\0') {
    h_err = CreateFileA(
        err_p,
        GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        &sa,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        NULL);
  }

  STARTUPINFOA si;
  ZeroMemory(&si, sizeof(si));
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
  si.hStdOutput =
      (h_out != INVALID_HANDLE_VALUE) ? h_out : GetStdHandle(STD_OUTPUT_HANDLE);
  si.hStdError =
      (h_err != INVALID_HANDLE_VALUE) ? h_err : GetStdHandle(STD_ERROR_HANDLE);

  PROCESS_INFORMATION pi;
  ZeroMemory(&pi, sizeof(pi));
  const char *cwd_arg = (cwd && cwd[0] != '\0') ? cwd : NULL;
  BOOL ok = CreateProcessA(
      NULL,
      cmdline,
      NULL,
      NULL,
      TRUE,
      0,
      NULL,
      cwd_arg,
      &si,
      &pi);

  if (h_out != INVALID_HANDLE_VALUE) CloseHandle(h_out);
  if (h_err != INVALID_HANDLE_VALUE) CloseHandle(h_err);
  free(cwd);
  free(out_p);
  free(err_p);
  free(cmdline);

  if (!ok) return -1;
  CloseHandle(pi.hThread);
  return (int64_t)(uintptr_t)pi.hProcess;
#else
  int32_t alen = Moonbit_array_length(argv_nul_b);
  if (alen <= 0) return -1;
  char *buf = (char *)malloc((size_t)alen + 1);
  if (!buf) return -1;
  memcpy(buf, argv_nul_b, (size_t)alen);
  buf[alen] = '\0';

  int argc = 0;
  for (int32_t i = 0; i < alen; ) {
    argc++;
    while (i < alen && buf[i] != '\0') i++;
    i++;
  }
  char **argv = (char **)malloc((size_t)(argc + 1) * sizeof(char *));
  if (!argv) {
    free(buf);
    return -1;
  }
  int idx = 0;
  for (int32_t i = 0; i < alen; ) {
    argv[idx++] = buf + i;
    while (i < alen && buf[i] != '\0') i++;
    i++;
  }
  argv[idx] = NULL;

  char *cwd = bytes_to_cstr(cwd_b);
  char *out_p = bytes_to_cstr(stdout_path_b);
  char *err_p = bytes_to_cstr(stderr_path_b);

  pid_t pid = fork();
  if (pid == 0) {
    if (cwd && cwd[0] != '\0') {
      if (chdir(cwd) != 0) _exit(127);
    }
    if (out_p && out_p[0] != '\0') {
      int fd = open(out_p, O_WRONLY | O_CREAT | O_TRUNC, 0644);
      if (fd >= 0) {
        dup2(fd, STDOUT_FILENO);
        close(fd);
      }
    }
    if (err_p && err_p[0] != '\0') {
      int fd = open(err_p, O_WRONLY | O_CREAT | O_TRUNC, 0644);
      if (fd >= 0) {
        dup2(fd, STDERR_FILENO);
        close(fd);
      }
    }
    execvp(argv[0], argv);
    _exit(127);
  }

  free(cwd);
  free(out_p);
  free(err_p);
  free(argv);
  free(buf);
  return (int64_t)pid;
#endif
}

int64_t w2m_sys_wait_any(void) {
#ifdef _WIN32
  g_last_exit_code = -1;
  return -1;
#else
  int status = 0;
  pid_t pid = waitpid(-1, &status, 0);
  if (pid <= 0) {
    g_last_exit_code = -1;
    return (int64_t)pid;
  }
  if (WIFEXITED(status)) {
    g_last_exit_code = (int32_t)WEXITSTATUS(status);
  } else if (WIFSIGNALED(status)) {
    g_last_exit_code = (int32_t)(128 + WTERMSIG(status));
  } else {
    g_last_exit_code = -1;
  }
  return (int64_t)pid;
#endif
}

int32_t w2m_sys_wait_pid(int64_t pid) {
#ifdef _WIN32
  if (pid <= 0) return -1;
  HANDLE h = (HANDLE)(uintptr_t)pid;
  WaitForSingleObject(h, INFINITE);
  DWORD code = 1;
  if (!GetExitCodeProcess(h, &code)) {
    CloseHandle(h);
    return -1;
  }
  CloseHandle(h);
  return (int32_t)code;
#else
  int status = 0;
  pid_t r = waitpid((pid_t)pid, &status, 0);
  if (r <= 0) return -1;
  if (WIFEXITED(status)) return (int32_t)WEXITSTATUS(status);
  if (WIFSIGNALED(status)) return (int32_t)(128 + WTERMSIG(status));
  return -1;
#endif
}
