/* Pure peripheral state for the GDBLE reference peripheral.
 * No BTstack or pico-sdk includes: host-testable plain C11.
 * Behaviour mirrors btleplug's test peripheral (BSD-3-Clause) plus GDBLE extras. */
#ifndef PERIPHERAL_STATE_H
#define PERIPHERAL_STATE_H

#include <stdbool.h>
#include <stdint.h>

#define PS_RW_MAX 256
#define PS_LONG_MAX 512
#define PS_NOTIFY_PAYLOAD_MAX 244
#define PS_STREAM_LEN_MIN 4
#define PS_STREAM_LEN_MAX 180
#define PS_ATT_ERR_INVALID_OFFSET 0x07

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

#endif
