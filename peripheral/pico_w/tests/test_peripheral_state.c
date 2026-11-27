#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "peripheral_state.h"

/* States start zeroed (`= {0}`), as the firmware's static one does, and bools are only ever
 * set to true or false: ps_reset reads the CCC flags before clearing the struct. */

/* Compares field by field: memcmp on whole structs would also compare padding bytes. */
static int state_equal(const ps_state_t *a, const ps_state_t *b) {
    return a->notify_enabled == b->notify_enabled && a->indicate_enabled == b->indicate_enabled &&
           a->configurable_notify_enabled == b->configurable_notify_enabled &&
           a->read_counter == b->read_counter &&
           memcmp(a->rw_value, b->rw_value, sizeof a->rw_value) == 0 && a->rw_value_len == b->rw_value_len &&
           memcmp(a->long_value, b->long_value, sizeof a->long_value) == 0 &&
           a->long_value_len == b->long_value_len &&
           memcmp(a->write_with_resp_value, b->write_with_resp_value, sizeof a->write_with_resp_value) == 0 &&
           a->write_with_resp_len == b->write_with_resp_len &&
           memcmp(a->notify_payload, b->notify_payload, sizeof a->notify_payload) == 0 &&
           a->notify_payload_len == b->notify_payload_len &&
           memcmp(a->rw_descriptor_value, b->rw_descriptor_value, sizeof a->rw_descriptor_value) == 0 &&
           a->rw_descriptor_len == b->rw_descriptor_len && a->wwr_count == b->wwr_count &&
           a->wwr_last_seq == b->wwr_last_seq && a->wwr_out_of_order == b->wwr_out_of_order &&
           a->alt_adv_pending == b->alt_adv_pending && a->periodic_active == b->periodic_active &&
           a->stream_active == b->stream_active && a->stream_interval_ms == b->stream_interval_ms &&
           a->stream_len == b->stream_len && a->stream_seq == b->stream_seq;
}

static void test_reset_zeroes_everything(void) {
    ps_state_t s = {0};
    s.notify_enabled = s.indicate_enabled = s.configurable_notify_enabled = true;
    s.read_counter = 7;
    memset(s.rw_value, 0xAB, sizeof s.rw_value); s.rw_value_len = 3;
    memset(s.long_value, 0xAB, sizeof s.long_value); s.long_value_len = 3;
    memset(s.write_with_resp_value, 0xAB, sizeof s.write_with_resp_value); s.write_with_resp_len = 3;
    memset(s.notify_payload, 0xAB, sizeof s.notify_payload); s.notify_payload_len = 3;
    memset(s.rw_descriptor_value, 0xAB, sizeof s.rw_descriptor_value); s.rw_descriptor_len = 3;
    s.wwr_count = 3; s.wwr_last_seq = 3; s.wwr_out_of_order = 3;
    s.alt_adv_pending = s.periodic_active = s.stream_active = true;
    s.stream_interval_ms = 50; s.stream_len = 20; s.stream_seq = 9;
    ps_reset(&s);
    assert(s.read_counter == 0 && s.rw_value_len == 0 && s.long_value_len == 0);
    assert(s.write_with_resp_len == 0 && s.notify_payload_len == 0 && s.rw_descriptor_len == 0);
    assert(s.wwr_count == 0 && s.wwr_last_seq == 0 && s.wwr_out_of_order == 0);
    assert(!s.alt_adv_pending && !s.periodic_active && !s.stream_active && s.stream_seq == 0);
    assert(s.stream_interval_ms == 0 && s.stream_len == 0);
    for (int i = 0; i < PS_RW_MAX; i++) assert(s.rw_value[i] == 0 && s.write_with_resp_value[i] == 0 && s.rw_descriptor_value[i] == 0);
    for (int i = 0; i < PS_LONG_MAX; i++) assert(s.long_value[i] == 0);
    for (int i = 0; i < PS_NOTIFY_PAYLOAD_MAX; i++) assert(s.notify_payload[i] == 0);
    /* The CCC enable flags survive: they belong to the connection. main.c derives them from
     * the CCC values, which btleplug's 0x05 reset leaves alone, so clearing them here would
     * stop notifications to a central that is still subscribed. */
    assert(s.notify_enabled && s.indicate_enabled && s.configurable_notify_enabled);
}

static void test_btleplug_opcodes(void) {
    ps_state_t s = {0}; ps_reset(&s);
    uint8_t c1[] = {0x01}, c2[] = {0x02}, c3[] = {0x03}, c4[] = {0x04}, c5[] = {0x05}, c6[] = {0x06, 1, 2, 3}, c9[] = {0x63};
    assert(ps_btleplug_command(&s, c1, 1).actions == PS_ACT_START_PERIODIC);
    assert(ps_btleplug_command(&s, c2, 1).actions == PS_ACT_STOP_PERIODIC);
    assert(ps_btleplug_command(&s, c3, 1).actions == PS_ACT_DISCONNECT_DELAYED);
    assert(ps_btleplug_command(&s, c4, 1).actions == 0 && s.alt_adv_pending);
    s.read_counter = 7;
    assert(ps_btleplug_command(&s, c5, 1).actions == (PS_ACT_STOP_PERIODIC | PS_ACT_STOP_STREAM));
    assert(s.read_counter == 0 && !s.alt_adv_pending);
    assert(ps_btleplug_command(&s, c6, 4).actions == 0);
    assert(s.notify_payload_len == 3 && s.notify_payload[0] == 1 && s.notify_payload[2] == 3);
    assert(ps_btleplug_command(&s, c9, 1).actions == 0);
    assert(ps_btleplug_command(&s, c6, 1).actions == 0 && s.notify_payload_len == 3);
}

static void test_set_payload_truncates_to_244(void) {
    ps_state_t s = {0}; ps_reset(&s);
    uint8_t cmd[301]; memset(cmd, 0xAB, sizeof cmd); cmd[0] = 0x06;
    ps_btleplug_command(&s, cmd, 301);   /* 300-byte payload */
    assert(s.notify_payload_len == 244);
    assert(s.notify_payload[243] == 0xAB);
}

static void test_truncated_commands_are_ignored(void) {
    ps_state_t s = {0}; ps_reset(&s);
    s.read_counter = 5; s.stream_len = 9;
    ps_state_t before = s;
    uint8_t a[] = {0x01, 0x10}, b[] = {0x03}, c[] = {0x01, 0x10, 0x00};
    assert(ps_gdble_command(&s, a, 2).actions == 0);
    assert(ps_gdble_command(&s, c, 3).actions == 0);
    assert(ps_gdble_command(&s, b, 1).actions == 0);
    assert(ps_gdble_command(&s, a, 0).actions == 0);
    assert(ps_btleplug_command(&s, a, 0).actions == 0);
    assert(state_equal(&s, &before));
    uint8_t zero_interval[] = {0x01, 0, 0, 10};
    assert(ps_gdble_command(&s, zero_interval, 4).actions == 0);
    assert(state_equal(&s, &before));
}

static void test_stream_length_is_clamped(void) {
    ps_state_t s = {0}; ps_reset(&s);
    uint8_t lo[] = {0x01, 100, 0, 1}, hi[] = {0x01, 100, 0, 255};
    uint8_t out[256];
    assert(ps_gdble_command(&s, lo, 4).actions == PS_ACT_START_STREAM);
    assert(s.stream_len == 4 && s.stream_interval_ms == 100);
    assert(ps_stream_payload(&s, out, sizeof out) == 4);
    assert(ps_gdble_command(&s, hi, 4).actions == PS_ACT_START_STREAM);
    assert(s.stream_len == 180);
    assert(ps_stream_payload(&s, out, sizeof out) == 180);
    uint8_t stop[] = {0x02};
    assert(ps_gdble_command(&s, stop, 1).actions == PS_ACT_STOP_STREAM);
}

static void test_write_past_end_is_rejected(void) {
    uint8_t buf[PS_RW_MAX]; memset(buf, 1, sizeof buf);
    uint16_t len = 5; uint8_t data[10] = {9};
    assert(ps_write_buffer(buf, PS_RW_MAX, &len, 250, data, 10, false) == 0x07);
    assert(len == 5 && buf[250] == 1 && buf[255] == 1);
    assert(ps_write_buffer(buf, PS_RW_MAX, &len, 246, data, 10, false) == 0 && len == 256);
    len = 20;
    assert(ps_write_buffer(buf, PS_RW_MAX, &len, 0, data, 4, true) == 0 && len == 20);
    assert(ps_write_buffer(buf, PS_RW_MAX, &len, 0, data, 4, false) == 0 && len == 4);
}

static void test_alt_adv_cleared_on_connect_and_reset(void) {
    ps_state_t s = {0}; ps_reset(&s);
    uint8_t c4[] = {0x04};
    ps_btleplug_command(&s, c4, 1);
    assert(s.alt_adv_pending);
    ps_on_connected(&s);
    assert(!s.alt_adv_pending);
    ps_btleplug_command(&s, c4, 1);
    ps_reset(&s);
    assert(!s.alt_adv_pending);
}

static void test_go_silent_edge_cases(void) {
    ps_state_t s = {0}; ps_reset(&s);
    uint8_t z[] = {0x03, 0, 0}, f[] = {0x03, 40, 0};
    assert(ps_gdble_command(&s, z, 3).actions == 0);
    ps_effect_t e = ps_gdble_command(&s, f, 3);
    assert(e.actions == PS_ACT_GO_SILENT && e.silent_seconds == 40);
}

static void test_wwr_sequence_tracking(void) {
    ps_state_t s = {0}; ps_reset(&s);
    uint8_t log[4], d;
    for (int i = 0; i < 50; i++) { d = (uint8_t)i; ps_write_without_response(&s, 0, &d, 1); }
    assert(ps_read_write_log(&s, log) == 4);
    assert(log[0] == 50 && log[1] == 0 && log[2] == 49 && log[3] == 0);
    d = 51; ps_write_without_response(&s, 0, &d, 1);
    ps_read_write_log(&s, log);
    assert(log[3] == 1);
    ps_reset(&s);
    d = 0; ps_write_without_response(&s, 0, &d, 1);
    for (int i = 0; i < 300; i++) { d = (uint8_t)(i * 2 + 5); ps_write_without_response(&s, 0, &d, 1); }
    ps_read_write_log(&s, log);
    assert(log[3] == 255);
    /* overflow changes nothing, including sequence tracking */
    ps_reset(&s);
    uint8_t big[10] = {7};
    ps_write_without_response(&s, 250, big, 10);
    ps_read_write_log(&s, log);
    assert(s.wwr_count == 0 && s.rw_value_len == 0 && log[0] == 0);
}

static void test_counter_read_le_and_increments(void) {
    ps_state_t s = {0}; ps_reset(&s);
    uint8_t o[4];
    assert(ps_read_counter(&s, o) == 4);
    assert(o[0] == 0 && o[1] == 0 && o[2] == 0 && o[3] == 0);
    assert(ps_read_counter(&s, o) == 4);
    assert(o[0] == 1 && o[1] == 0 && o[2] == 0 && o[3] == 0);
}

static void test_stream_payload_seq_and_filler(void) {
    ps_state_t s = {0}; ps_reset(&s);
    uint8_t cmd[] = {0x01, 50, 0, 20}, p[PS_STREAM_LEN_MAX];
    ps_gdble_command(&s, cmd, 4);
    assert(ps_stream_payload(&s, p, sizeof p) == 20);
    assert(p[0] == 0 && p[1] == 0 && p[2] == 0 && p[3] == 0);
    for (int i = 4; i < 20; i++) assert(p[i] == 0xA5);
    assert(ps_stream_payload(&s, p, sizeof p) == 20);
    assert(p[0] == 1 && p[1] == 0);
    for (int i = 4; i < 20; i++) assert(p[i] == 0xA5);
    assert(ps_stream_payload(&s, p, 6) == 6);
}

int main(void) {
    test_reset_zeroes_everything();
    test_btleplug_opcodes();
    test_set_payload_truncates_to_244();
    test_truncated_commands_are_ignored();
    test_stream_length_is_clamped();
    test_write_past_end_is_rejected();
    test_alt_adv_cleared_on_connect_and_reset();
    test_go_silent_edge_cases();
    test_wwr_sequence_tracking();
    test_counter_read_le_and_increments();
    test_stream_payload_seq_and_filler();
    puts("ALL PASSED");
    return 0;
}
