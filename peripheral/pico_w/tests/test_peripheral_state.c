#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "peripheral_state.h"

static void test_reset_zeroes_everything(void) {
    ps_state_t s;
    memset(&s, 0xFF, sizeof s);
    ps_reset(&s);
    ps_state_t z;
    memset(&z, 0, sizeof z);
    assert(s.read_counter == 0 && s.rw_value_len == 0 && s.long_value_len == 0);
    assert(s.write_with_resp_len == 0 && s.notify_payload_len == 0 && s.rw_descriptor_len == 0);
    assert(s.wwr_count == 0 && s.wwr_last_seq == 0 && s.wwr_out_of_order == 0);
    assert(!s.alt_adv_pending && !s.periodic_active && !s.stream_active && s.stream_seq == 0);
    for (int i = 0; i < PS_RW_MAX; i++) assert(s.rw_value[i] == 0 && s.write_with_resp_value[i] == 0 && s.rw_descriptor_value[i] == 0);
    for (int i = 0; i < PS_LONG_MAX; i++) assert(s.long_value[i] == 0);
    for (int i = 0; i < PS_NOTIFY_PAYLOAD_MAX; i++) assert(s.notify_payload[i] == 0);
    (void)z;
}

static void test_btleplug_opcodes(void) {
    ps_state_t s; ps_reset(&s);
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
    ps_state_t s; ps_reset(&s);
    uint8_t cmd[301]; memset(cmd, 0xAB, sizeof cmd); cmd[0] = 0x06;
    ps_btleplug_command(&s, cmd, 301);   /* 300-byte payload */
    assert(s.notify_payload_len == 244);
    assert(s.notify_payload[243] == 0xAB);
}

static void test_truncated_commands_are_ignored(void) {
    ps_state_t s; ps_reset(&s);
    s.read_counter = 5; s.stream_len = 9;
    ps_state_t before = s;
    uint8_t a[] = {0x01, 0x10}, b[] = {0x03}, c[] = {0x01, 0x10, 0x00};
    assert(ps_gdble_command(&s, a, 2).actions == 0);
    assert(ps_gdble_command(&s, c, 3).actions == 0);
    assert(ps_gdble_command(&s, b, 1).actions == 0);
    assert(ps_gdble_command(&s, a, 0).actions == 0);
    assert(ps_btleplug_command(&s, a, 0).actions == 0);
    assert(memcmp(&s, &before, sizeof s) == 0);
    uint8_t zero_interval[] = {0x01, 0, 0, 10};
    assert(ps_gdble_command(&s, zero_interval, 4).actions == 0);
    assert(memcmp(&s, &before, sizeof s) == 0);
}

static void test_stream_length_is_clamped(void) {
    ps_state_t s; ps_reset(&s);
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
    ps_state_t s; ps_reset(&s);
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
    ps_state_t s; ps_reset(&s);
    uint8_t z[] = {0x03, 0, 0}, f[] = {0x03, 40, 0};
    assert(ps_gdble_command(&s, z, 3).actions == 0);
    ps_effect_t e = ps_gdble_command(&s, f, 3);
    assert(e.actions == PS_ACT_GO_SILENT && e.silent_seconds == 40);
}

static void test_wwr_sequence_tracking(void) {
    ps_state_t s; ps_reset(&s);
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
    ps_state_t s; ps_reset(&s);
    uint8_t o[4];
    assert(ps_read_counter(&s, o) == 4);
    assert(o[0] == 0 && o[1] == 0 && o[2] == 0 && o[3] == 0);
    assert(ps_read_counter(&s, o) == 4);
    assert(o[0] == 1 && o[1] == 0 && o[2] == 0 && o[3] == 0);
}

static void test_stream_payload_seq_and_filler(void) {
    ps_state_t s; ps_reset(&s);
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
