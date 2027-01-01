// Runs Concord's iOS library on a cloud Mac with a tunnel of its own. Each line of the standard input is one request; $H is the tunnel.
#include <net/if_utun.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/socket.h>
#include <sys/sys_domain.h>
#include <unistd.h>
int32_t concord_start(const void *options);
uint64_t concord_open_callback(bool (*deliver)(void *, const uint8_t *, size_t), void *, void (*release)(void *));
int32_t concord_send(uint64_t session, const uint8_t *data, size_t len);
uint64_t concord_adopt_fd(int32_t fd);
static bool deliver(void *c, const uint8_t *d, size_t n) { printf("reply %.*s\n", (int)(n > 600 ? 600 : n), d); fflush(stdout); return true; }
int main(void) {
  int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
  struct ctl_info info = {0}; strcpy(info.ctl_name, UTUN_CONTROL_NAME);
  ioctl(fd, CTLIOCGINFO, &info);
  struct sockaddr_ctl a = {.sc_len = sizeof a, .sc_family = AF_SYSTEM, .ss_sysaddr = AF_SYS_CONTROL, .sc_id = info.ctl_id, .sc_unit = 124};
  if (connect(fd, (struct sockaddr *)&a, sizeof a)) { perror("utun"); return 1; }
  system("ifconfig utun123 172.19.0.1 172.19.0.2 mtu 4064 up");
  if (concord_start(NULL)) { puts("no core"); return 1; }
  uint64_t session = concord_open_callback(deliver, NULL, NULL), handle = concord_adopt_fd(fd);
  static char line[1 << 16], out[1 << 16];
  while (fgets(line, sizeof line, stdin)) {
    line[strcspn(line, "\n")] = 0;
    char *h = strstr(line, "$H");
    if (h) { *h = 0; snprintf(out, sizeof out, "%s%llu%s", line, (unsigned long long)handle, h + 2); } else strcpy(out, line);
    concord_send(session, (uint8_t *)out, strlen(out));
  }
  for (;;) pause();
}
