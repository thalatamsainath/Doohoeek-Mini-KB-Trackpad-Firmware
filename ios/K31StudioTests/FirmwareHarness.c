/* Reuses the firmware's own host-test mocks, so the app is tested against the C code
 * that is compiled into the release image rather than a second description of it. */
#define K31_HOST_TEST 1
#define K31_STAGE1_ONLY 0
#define main k31_host_test_main
#include "../../firmware/src/test_k31_mod_host.c"
#undef main

#include "FirmwareHarness.h"

void k31_harness_reset(void) {
    reset_mocks();
    mock_bank_table_ptr = mock_tbl;
}

uint32_t k31_harness_command(const uint8_t *command, uint32_t length, uint8_t reply[32]) {
    uint32_t before = reply_count;
    k31_ota_hook(command, length);
    if (reply_count == before) return 0;
    reply[0] = 0x0E;
    reply[1] = (uint8_t)(last_reply_len + 1u);
    reply[2] = last_reply_op;
    memcpy(reply + 3, last_reply_buf, last_reply_len);
    return last_reply_len + 3u;
}

void k31_harness_stored_config(uint8_t out[96]) { memcpy(out, mock_nvram, 96); }
uint32_t k31_harness_save_count(void) { return nvram_write_count; }
uint32_t k31_harness_reset_count(void) { return mcu_reset_count; }
uint32_t k31_harness_selected_channel(void) { return last_selected_ch; }
void k31_harness_fail_bank_verification(void) { commit_return = 0u; }

void k31_harness_simulate_pinch(int8_t delta) {
    uint8_t gid = 0u;
    hid_report_count = 0u;
    mouse_report_count = 0u;
    mock_gesture_id = 0x09u;
    mock_gesture_x = (uint8_t)delta;
    (void)k31_tp_gesture_hook(0x33u, 0x60u, &gid);
}

int8_t k31_harness_simulate_pan(int8_t raw) {
    uint8_t report[6] = {0, 0, 0, 0, 0, (uint8_t)raw};
    mouse_report_count = 0u;
    k31_mouse_report_hook(report);
    return (int8_t)mouse_reports[0][5];
}

int8_t k31_harness_simulate_wheel(uint8_t host, int8_t raw) {
    uint8_t report[6] = {0, 0, 0, 0, (uint8_t)raw, 0};
    uint8_t previous = mock_system_type;
    mock_system_type = host;
    mouse_report_count = 0u;
    k31_mouse_report_hook(report);
    mock_system_type = previous;
    return (int8_t)mouse_reports[0][4];
}

void k31_harness_simulate_touchbar(uint8_t hid_usage) {
    uint8_t press[8] = {0, 0, hid_usage, 0, 0, 0, 0, 0};
    uint8_t release_rep[8] = {0};
    hid_report_count = 0u;
    mouse_report_count = 0u;
    (void)k31_touchbar_hid_hook(1u, 8u, press);
    (void)k31_touchbar_hid_hook(1u, 8u, release_rep);
}
