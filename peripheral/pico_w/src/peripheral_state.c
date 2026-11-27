#include "peripheral_state.h"

#include <string.h>

void ps_reset(ps_state_t *s) {
    bool notify = s->notify_enabled, indicate = s->indicate_enabled;
    bool cfg = s->configurable_notify_enabled;
    memset(s, 0, sizeof *s);
    /* Subscription (CCCD) state belongs to the connection, not the test state. */
    s->notify_enabled = notify;
    s->indicate_enabled = indicate;
    s->configurable_notify_enabled = cfg;
}

ps_effect_t ps_btleplug_command(ps_state_t *s, const uint8_t *data, uint16_t len) {
    ps_effect_t e = {0, 0};
    if (len == 0) return e;
    switch (data[0]) {
    case PROFILE_OPCODE_BTLEPLUG_START_NOTIFICATIONS: e.actions = PS_ACT_START_PERIODIC; break;
    case PROFILE_OPCODE_BTLEPLUG_STOP_NOTIFICATIONS: e.actions = PS_ACT_STOP_PERIODIC; break;
    case PROFILE_OPCODE_BTLEPLUG_TRIGGER_DISCONNECT: e.actions = PS_ACT_DISCONNECT_DELAYED; break;
    case PROFILE_OPCODE_BTLEPLUG_CHANGE_ADVERTISEMENTS: s->alt_adv_pending = true; break;
    case PROFILE_OPCODE_BTLEPLUG_RESET_STATE:
        ps_reset(s);
        e.actions = PS_ACT_STOP_PERIODIC | PS_ACT_STOP_STREAM;
        break;
    case PROFILE_OPCODE_BTLEPLUG_SET_NOTIFICATION_PAYLOAD:
        if (len > 1) {
            uint16_t n = (uint16_t)(len - 1);
            if (n > PS_NOTIFY_PAYLOAD_MAX) n = PS_NOTIFY_PAYLOAD_MAX;
            memcpy(s->notify_payload, data + 1, n);
            s->notify_payload_len = n;
        }
        break;
    default: break;
    }
    return e;
}

ps_effect_t ps_gdble_command(ps_state_t *s, const uint8_t *data, uint16_t len) {
    ps_effect_t e = {0, 0};
    if (len == 0) return e;
    switch (data[0]) {
    case PROFILE_OPCODE_GDBLE_STREAM_START:
        if (len >= 4) {
            uint16_t interval = (uint16_t)(data[1] | (data[2] << 8));
            uint8_t n = data[3];
            if (interval == 0) break;
            if (n < PS_STREAM_LEN_MIN) n = PS_STREAM_LEN_MIN;
            if (n > PS_STREAM_LEN_MAX) n = PS_STREAM_LEN_MAX;
            s->stream_interval_ms = interval;
            s->stream_len = n;
            s->stream_active = true;
            e.actions = PS_ACT_START_STREAM;
        }
        break;
    case PROFILE_OPCODE_GDBLE_STREAM_STOP:
        s->stream_active = false;
        e.actions = PS_ACT_STOP_STREAM;
        break;
    case PROFILE_OPCODE_GDBLE_GO_SILENT:
        if (len >= 3) {
            uint16_t secs = (uint16_t)(data[1] | (data[2] << 8));
            if (secs != 0) {
                e.actions = PS_ACT_GO_SILENT;
                e.silent_seconds = secs;
            }
        }
        break;
    default: break;
    }
    return e;
}

void ps_on_connected(ps_state_t *s) {
    s->alt_adv_pending = false;
}

uint16_t ps_read_counter(ps_state_t *s, uint8_t out[4]) {
    uint32_t v = s->read_counter++;
    out[0] = (uint8_t)v;
    out[1] = (uint8_t)(v >> 8);
    out[2] = (uint8_t)(v >> 16);
    out[3] = (uint8_t)(v >> 24);
    return 4;
}

uint8_t ps_write_buffer(uint8_t *buf, uint16_t cap, uint16_t *len, uint16_t offset,
                        const uint8_t *data, uint16_t data_len, bool grow_only) {
    uint32_t end = (uint32_t)offset + data_len;
    if (end > cap) return PS_ATT_ERR_INVALID_OFFSET;
    if (data_len) memcpy(buf + offset, data, data_len);
    if (grow_only) {
        if (end > *len) *len = (uint16_t)end;
    } else {
        *len = (uint16_t)end;
    }
    return 0;
}

void ps_write_without_response(ps_state_t *s, uint16_t offset, const uint8_t *data, uint16_t len) {
    if (ps_write_buffer(s->rw_value, PS_RW_MAX, &s->rw_value_len, offset, data, len, false) != 0)
        return;  /* overflow: change nothing, including sequence tracking */
    if (len > 0) {
        uint8_t seq = data[0];
        if (s->wwr_count != 0 && seq != (uint8_t)(s->wwr_last_seq + 1) && s->wwr_out_of_order < 255)
            s->wwr_out_of_order++;
        s->wwr_last_seq = seq;
        s->wwr_count++;
    }
}

uint16_t ps_read_write_log(const ps_state_t *s, uint8_t out[4]) {
    out[0] = (uint8_t)(s->wwr_count & 0xFF);
    out[1] = (uint8_t)(s->wwr_count >> 8);
    out[2] = s->wwr_last_seq;
    out[3] = s->wwr_out_of_order;
    return 4;
}

uint16_t ps_stream_payload(ps_state_t *s, uint8_t *out, uint16_t cap) {
    uint16_t n = s->stream_len;
    if (n > cap) n = cap;
    uint32_t v = s->stream_seq++;
    for (uint16_t i = 0; i < n; i++) {
        out[i] = i < 4 ? (uint8_t)(v >> (8 * i)) : 0xA5;
    }
    return n;
}

void ps_prep_reset(ps_prep_t *q) {
    q->handle = 0;
    q->offset = 0;
    q->len = 0;
    q->error = 0;
}

uint8_t ps_prep_queue(ps_prep_t *q, uint16_t handle, uint16_t cap, uint16_t offset,
                      const uint8_t *data, uint16_t len) {
    if (cap > sizeof q->data) cap = sizeof q->data;
    if (q->handle == 0) {
        q->handle = handle;
        q->offset = offset;
    } else if (handle != q->handle) {
        return PS_ATT_ERR_PREPARE_QUEUE_FULL; /* one attribute per transaction */
    }
    if (q->error != 0) return 0; /* already failed; Execute reports it */
    uint32_t end = (uint32_t)offset + len;
    if ((uint32_t)offset != (uint32_t)q->offset + q->len || end > cap) {
        q->error = PS_ATT_ERR_INVALID_OFFSET;
        return 0;
    }
    /* q->len + len == end - q->offset <= cap <= sizeof q->data */
    if (len) memcpy(&q->data[q->len], data, len);
    q->len = (uint16_t)(q->len + len);
    return 0;
}

uint8_t ps_prep_validate(const ps_prep_t *q) {
    return q->error;
}

void ps_prep_execute(ps_prep_t *q, ps_prep_apply_t apply, void *ctx) {
    if (q->handle != 0 && q->error == 0) apply(ctx, q->handle, q->offset, q->data, q->len);
    ps_prep_reset(q);
}
