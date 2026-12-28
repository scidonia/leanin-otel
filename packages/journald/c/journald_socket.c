/* Native AF_UNIX/SOCK_DGRAM send shim for the optional journald log sink.
 *
 * One datagram is sent to the configured journald socket path per call. The socket is created,
 * used once and closed, so the Lean sink handle owns no OS resource and no shutdown race.
 *
 * The entry point returns `0` on success or a positive `errno` value. Paths are validated
 * before the socket calls: an empty path or one containing an embedded NUL returns `EINVAL`,
 * and a path that does not fit in `sun_path` (including its trailing NUL) returns
 * `ENAMETOOLONG`. Off Linux the function compiles against libc and the Lean ABI headers and
 * returns `ENOSYS`; no memfd fallback is implemented.
 */

#include <lean/lean.h>
#include <errno.h>
#include <stdint.h>
#include <string.h>

#if defined(__linux__)
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#endif

LEAN_EXPORT lean_object *lean_journald_send(lean_object *path, lean_object *datagram) {
#if defined(__linux__)
  size_t path_length = lean_string_size(path) - 1;
  char const *path_data = lean_string_cstr(path);
  if (path_length == 0 || memchr(path_data, '\0', path_length) != NULL) {
    return lean_io_result_mk_ok(lean_box_uint32((uint32_t)EINVAL));
  }
  struct sockaddr_un address;
  memset(&address, 0, sizeof(address));
  if (path_length >= sizeof(address.sun_path)) {
    return lean_io_result_mk_ok(lean_box_uint32((uint32_t)ENAMETOOLONG));
  }
  address.sun_family = AF_UNIX;
  memcpy(address.sun_path, path_data, path_length);
  address.sun_path[path_length] = '\0';

#ifdef SOCK_CLOEXEC
  int fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC, 0);
#else
  int fd = socket(AF_UNIX, SOCK_DGRAM, 0);
#endif
  if (fd < 0) {
    int failure = errno > 0 ? errno : EIO;
    return lean_io_result_mk_ok(lean_box_uint32((uint32_t)failure));
  }

  size_t datagram_length = lean_sarray_size(datagram);
  unsigned char const *datagram_data = lean_sarray_cptr(datagram);
  int failure = 0;
  for (;;) {
    ssize_t sent = sendto(fd, datagram_data, datagram_length, 0,
                          (struct sockaddr *)&address, (socklen_t)sizeof(address));
    if (sent >= 0) {
      if ((size_t)sent != datagram_length) {
        failure = EIO;
      }
      break;
    }
    if (errno == EINTR) {
      continue;
    }
    failure = errno > 0 ? errno : EIO;
    break;
  }
  close(fd);
  return lean_io_result_mk_ok(lean_box_uint32((uint32_t)failure));
#else
  (void)path;
  (void)datagram;
  return lean_io_result_mk_ok(lean_box_uint32((uint32_t)ENOSYS));
#endif
}
