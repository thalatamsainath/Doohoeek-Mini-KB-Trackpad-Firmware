#pragma once
#include <stdint.h>

/// Runs the real firmware command handler (firmware/src/k31_mod.c) on the host.
void k31_harness_reset(void);
/// Returns the length of the full FF01 reply frame, or 0 if the firmware sent none.
uint32_t k31_harness_command(const uint8_t *command, uint32_t length, uint8_t reply[32]);
void k31_harness_stored_config(uint8_t out[96]);
uint32_t k31_harness_save_count(void);
uint32_t k31_harness_reset_count(void);
uint32_t k31_harness_selected_channel(void);
void k31_harness_fail_bank_verification(void);
void k31_harness_simulate_pinch(int8_t delta);
/// Returns the sideways scroll value sent to an iPhone for one raw trackpad count.
int8_t k31_harness_simulate_pan(int8_t raw);
/// Sends one vertical scroll report as the given host (3 = Mac, 4 = iPhone).
int8_t k31_harness_simulate_wheel(uint8_t host, int8_t raw);
void k31_harness_simulate_touchbar(uint8_t hid_usage);
