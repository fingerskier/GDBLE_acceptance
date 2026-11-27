/* Pure peripheral state for the GDBLE reference peripheral.
 * No BTstack or pico-sdk includes: host-testable plain C11.
 * Behaviour mirrors btleplug's test peripheral (BSD-3-Clause) plus GDBLE extras. */
#ifndef PERIPHERAL_STATE_H
#define PERIPHERAL_STATE_H

#include <stdbool.h>
#include <stdint.h>

#include "profile_values.h" /* generated from profile/profile.toml by tools/gen_profile.py */

/* Sizes and limits from the profile's [limits]. */
#define PS_RW_MAX PROFILE_LIMIT_RW_VALUE_SIZE
#define PS_LONG_MAX PROFILE_LIMIT_LONG_VALUE_SIZE
#define PS_NOTIFY_PAYLOAD_MAX PROFILE_LIMIT_NOTIFY_PAYLOAD_MAX
#define PS_STREAM_LEN_MIN PROFILE_LIMIT_STREAM_LEN_MIN
#define PS_STREAM_LEN_MAX PROFILE_LIMIT_STREAM_LEN_MAX
/* ATT protocol error codes. */
#define PS_ATT_ERR_INVALID_OFFSET 0x07
#define PS_ATT_ERR_PREPARE_QUEUE_FULL 0x09

/* The state keeps value lengths in uint16_t and the stream length in a uint8_t, and a stream
 * payload starts with a u32 sequence number. */
_Static_assert(PS_RW_MAX > 0 && PS_LONG_MAX > 0 && PS_NOTIFY_PAYLOAD_MAX > 0, "empty buffer");
_Static_assert(PS_RW_MAX <= UINT16_MAX && PS_LONG_MAX <= UINT16_MAX && PS_NOTIFY_PAYLOAD_MAX <= UINT16_MAX,
               "a buffer is too long for its uint16_t length");
_Static_assert(4 <= PS_STREAM_LEN_MIN && PS_STREAM_LEN_MIN <= PS_STREAM_LEN_MAX && PS_STREAM_LEN_MAX <= UINT8_MAX,
               "stream lengths must be 4 <= min <= max <= 255");

enum {
    PS_ACT_START_PERIODIC = 1u << 0,
    PS_ACT_STOP_PERIODIC = 1u << 1,
    PS_ACT_DISCONNECT_DELAYED = 1u << 2,
    PS_ACT_START_STREAM = 1u << 3,
    PS_ACT_STOP_STREAM = 1u << 4,
    PS_ACT_GO_SILENT = 1u << 5
};

typedef struct {
    uint32_t actions;
    uint16_t silent_seconds;
} ps_effect_t;

typedef struct ps_state {
    bool notify_enabled;
    bool indicate_enabled;
    bool configurable_notify_enabled;
    uint32_t read_counter;
    uint8_t rw_value[PS_RW_MAX];
    uint16_t rw_value_len;
    uint8_t long_value[PS_LONG_MAX];
    uint16_t long_value_len;
    uint8_t write_with_resp_value[PS_RW_MAX];
    uint16_t write_with_resp_len;
    uint8_t notify_payload[PS_NOTIFY_PAYLOAD_MAX];
    uint16_t notify_payload_len;
    uint8_t rw_descriptor_value[PS_RW_MAX];
    uint16_t rw_descriptor_len;
    /* Write-without-response ordering log. */
    uint16_t wwr_count;
    uint8_t wwr_last_seq;
    uint8_t wwr_out_of_order;
    /* Set by btleplug opcode 0x04; cleared on connect and reset. */
    bool alt_adv_pending;
    /* Periodic notifications and GDBLE stream. */
    bool periodic_active;
    bool stream_active;
    uint16_t stream_interval_ms;
    uint8_t stream_len;
    uint32_t stream_seq;
} ps_state_t;

void        ps_reset(ps_state_t *s);
ps_effect_t ps_btleplug_command(ps_state_t *s, const uint8_t *data, uint16_t len);
ps_effect_t ps_gdble_command(ps_state_t *s, const uint8_t *data, uint16_t len);
void        ps_on_connected(ps_state_t *s);
uint16_t    ps_read_counter(ps_state_t *s, uint8_t out[4]);
uint8_t     ps_write_buffer(uint8_t *buf, uint16_t cap, uint16_t *len, uint16_t offset,
                            const uint8_t *data, uint16_t data_len, bool grow_only);
void        ps_write_without_response(ps_state_t *s, uint16_t offset, const uint8_t *data, uint16_t len);
uint16_t    ps_read_write_log(const ps_state_t *s, uint8_t out[4]);
uint16_t    ps_stream_payload(ps_state_t *s, uint8_t *out, uint16_t cap);

/* ---- Long writes (Prepare Write requests, then Execute Write) ------------------------
 *
 * The queue of one transaction. Its segments must be for one attribute and each must start
 * where the previous one ended; they are applied as one write at Execute, as Zephyr's ATT
 * layer does for btleplug's firmware. A segment that breaks a rule is reported at Execute,
 * never while queueing: BTstack latches an Invalid Offset returned while queueing and does
 * not clear it on a cancel or a disconnect, so it would fail the next valid long write. */
typedef struct {
    uint16_t handle; /* the attribute being written; 0 while the queue is empty */
    uint16_t offset; /* where the first segment starts */
    uint16_t len;    /* bytes queued */
    uint8_t error;   /* the error for Execute, or 0 */
    uint8_t data[PS_LONG_MAX];
} ps_prep_t;

/* Applies the reassembled write: `len` bytes at `offset` of attribute `handle`. */
typedef void (*ps_prep_apply_t)(void *ctx, uint16_t handle, uint16_t offset, const uint8_t *data,
                                uint16_t len);

/* Empties the queue and drops its error: a cancel, a disconnect. */
void    ps_prep_reset(ps_prep_t *q);
/* Queues one segment for `handle` (not 0), whose value holds at most `cap` bytes (clamped
 * to PS_LONG_MAX). Returns PS_ATT_ERR_PREPARE_QUEUE_FULL for a second attribute, which is
 * refused at once, and otherwise 0. A segment that leaves a gap, goes back, or ends past
 * `cap` is dropped, and the transaction fails at Execute with PS_ATT_ERR_INVALID_OFFSET. */
uint8_t ps_prep_queue(ps_prep_t *q, uint16_t handle, uint16_t cap, uint16_t offset,
                      const uint8_t *data, uint16_t len);
/* The transaction's error for Execute, or 0 (BTstack asks before it executes). */
uint8_t ps_prep_validate(const ps_prep_t *q);
/* Applies the queued write once, unless the queue is empty or failed, then empties it. */
void    ps_prep_execute(ps_prep_t *q, ps_prep_apply_t apply, void *ctx);

#endif
