// The C interface of Concord (GPL-3.0), from bins/ios and crates/ffi of its source.
#include <resolv.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
typedef struct { uint32_t worker_threads; uint64_t memory_limit; uint64_t memory_safety_margin; } ConcordIosOptions;
int32_t concord_start(const ConcordIosOptions *_Nullable options);
void concord_memory_pressure(int32_t level);
uint64_t concord_open_callback(bool (*_Nonnull deliver)(void *_Nullable context, const uint8_t *_Nullable data, size_t length),
                               void *_Nullable context, void (*_Nullable release)(void *_Nullable context));
int32_t concord_send(uint64_t session, const uint8_t *_Nullable data, size_t length);
void concord_close(uint64_t session);
uint64_t concord_adopt_fd(int32_t fd);
