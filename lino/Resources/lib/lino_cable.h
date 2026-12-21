#ifndef LINO_CABLE_H
#define LINO_CABLE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*LinoCableEventCallback)(void *ctx, const char *event_json);

uint64_t lino_cable_start_make_credential(
    const char *request_json,
    LinoCableEventCallback cb,
    void *ctx
);

uint64_t lino_cable_start_get_assertion(
    const char *request_json,
    LinoCableEventCallback cb,
    void *ctx
);

void lino_cable_cancel(uint64_t handle);

#ifdef __cplusplus
}
#endif

#endif /* LINO_CABLE_H */
