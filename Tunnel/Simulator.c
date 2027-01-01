// The simulator has no VPN, and the core is only built for the device.
#include <TargetConditionals.h>
#if TARGET_OS_SIMULATOR
#include "Concord.h"
int32_t concord_start(const ConcordIosOptions *options) { return -1; }
void concord_memory_pressure(int32_t level) {}
uint64_t concord_open_callback(bool (*deliver)(void *, const uint8_t *, size_t), void *context, void (*release)(void *)) { return 0; }
int32_t concord_send(uint64_t session, const uint8_t *data, size_t length) { return -1; }
void concord_close(uint64_t session) {}
uint64_t concord_adopt_fd(int32_t fd) { return 0; }
#endif
