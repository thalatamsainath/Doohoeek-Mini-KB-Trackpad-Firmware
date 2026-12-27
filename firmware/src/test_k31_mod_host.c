#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* Include k31_mod.c directly in host-test mode */
#include "k31_mod.c"

/* --- Mock hardware state --- */
uint8_t  mock_system_type = 4u; /* iPhone by default for tests */
uint8_t  mock_cur_ch = 0u;
uint8_t  mock_bat_pct = 88u;
uint8_t  mock_fn_state = 0u;
uint8_t  mock_adv_buf[64];
uint16_t mock_adv_off = 0u;
uint8_t  mock_ch_flag = 0u;
uint16_t mock_led_tmr = 0u;
const uint8_t *mock_bank_table_ptr = NULL;
uint8_t  mock_running_bank = 0u;
uint8_t  mock_state_mem[128];

static uint8_t  mock_nvram[K31_CONFIG_SIZE];
static uint32_t nvram_write_count = 0u;

static uint32_t reply_count = 0u;
static uint8_t  last_reply_op = 0u;
static uint8_t  last_reply_buf[32];
static uint32_t last_reply_len = 0u;

static uint32_t select_ch_count = 0u;
static uint32_t last_selected_ch = 99u;

static uint32_t i2c_write_count = 0u;
static uint8_t  last_i2c_dev = 0u, last_i2c_reg = 0u, last_i2c_val = 0u;
static uint8_t  mock_gesture_id, mock_gesture_x, mock_gesture_y;
static uint8_t  mock_gesture_x_hi, mock_gesture_y_hi;
static uint32_t gesture_x_reads, gesture_y_reads, gesture_buf_reads;
static uint32_t i2c_buf_fail;
static uint32_t hid_report_count;
static uint32_t hid_report_idxs[8];
static uint32_t hid_report_lens[8];
static uint8_t  hid_reports[8][8];
static uint32_t mouse_report_count;
static uint8_t  mouse_reports[8][6];
static uint32_t conn_param_count = 0u;

static uint32_t commit_called = 0u;
static uint32_t commit_return = 1u;
static uint32_t flash_read_return = 1u;
static uint32_t mcu_reset_count = 0u;
static uint8_t  mock_boot_hdr[88];
static uint8_t  mock_tbl[16];

static void reset_mocks(void) {
    memset(mock_state_mem, 0, sizeof(mock_state_mem));
    memset(mock_nvram, 0xFF, sizeof(mock_nvram));
    memset(mock_adv_buf, 0, sizeof(mock_adv_buf));
    memset(last_reply_buf, 0, sizeof(last_reply_buf));
    memset(mock_boot_hdr, 0, sizeof(mock_boot_hdr));
    memset(mock_tbl, 0, sizeof(mock_tbl));
    /* Bank 0 active, valid Bank 1 metadata (size = 69972 = 0x11154, sum16 = 0xD0F3) */
    mock_boot_hdr[0] = 0u;
    mock_boot_hdr[81] = 0x54u;
    mock_boot_hdr[82] = 0x11u;
    mock_boot_hdr[83] = 0x01u;
    mock_boot_hdr[84] = 0x00u;
    mock_boot_hdr[85] = 0xF3u;
    mock_boot_hdr[86] = 0xD0u;
    mock_tbl[0x0A] = 0x40u;
    mock_bank_table_ptr = NULL; /* tests set pointer when valid */
    mock_running_bank = 0u;

    mock_system_type = 4u;
    mock_cur_ch = 0u;
    mock_bat_pct = 88u;
    mock_fn_state = 0u;
    mock_adv_off = 0u;
    mock_ch_flag = 0u;
    mock_led_tmr = 0u;
    nvram_write_count = 0u;
    reply_count = 0u;
    last_reply_op = 0u;
    last_reply_len = 0u;
    select_ch_count = 0u;
    last_selected_ch = 99u;
    i2c_write_count = 0u;
    last_i2c_dev = last_i2c_reg = last_i2c_val = 0u;
    mock_gesture_id = mock_gesture_x = mock_gesture_y = 0u;
    mock_gesture_x_hi = mock_gesture_y_hi = 0u;
    gesture_x_reads = gesture_y_reads = gesture_buf_reads = 0u;
    i2c_buf_fail = 0u;
    hid_report_count = 0u;
    memset(hid_report_idxs, 0, sizeof(hid_report_idxs));
    memset(hid_report_lens, 0, sizeof(hid_report_lens));
    memset(hid_reports, 0, sizeof(hid_reports));
    mouse_report_count = 0u;
    memset(mouse_reports, 0, sizeof(mouse_reports));
    conn_param_count = 0u;
    commit_called = 0u;
    commit_return = 1u;
    flash_read_return = 1u;
    mcu_reset_count = 0u;
}

void fn_boot_init_orig(uint32_t cb) { (void)cb; }
uint32_t fn_nvram_read(uint32_t off, uint32_t len, void *buf) {
    assert(off == K31_NVRAM_OFFSET && len == sizeof(K31Config));
    memcpy(buf, mock_nvram, len);
    return 1u;
}
uint32_t fn_nvram_write(uint32_t off, uint32_t len, void *buf) {
    assert(off == K31_NVRAM_OFFSET && len == sizeof(K31Config));
    memcpy(mock_nvram, buf, len);
    nvram_write_count++;
    return 1u;
}
void fn_stage_ota_reply(uint8_t op, const void *buf, uint32_t len) {
    reply_count++;
    last_reply_op = op;
    last_reply_len = len;
    assert(len <= sizeof(last_reply_buf));
    memcpy(last_reply_buf, buf, len);
}
uint32_t fn_i2c_read_buf(uint8_t dev, uint8_t reg, uint8_t *out, uint32_t len) {
    assert(dev == 0x33u && reg == 0x62u && out && len == 4u);
    gesture_buf_reads++;
    if (i2c_buf_fail) {
        return 1u;
    }
    out[0] = mock_gesture_x;
    out[1] = mock_gesture_x_hi;
    out[2] = mock_gesture_y;
    out[3] = mock_gesture_y_hi;
    return 0u;
}
uint32_t fn_i2c_read_byte(uint8_t dev, uint8_t reg, uint8_t *out) {
    assert(dev == 0x33u && out);
    switch (reg) {
    case 0x60u: *out = mock_gesture_id; break;
    case 0x62u: *out = mock_gesture_x; gesture_x_reads++; break;
    case 0x64u: *out = mock_gesture_y; gesture_y_reads++; break;
    default: assert(0 && "unexpected touchpad register");
    }
    return 0u;
}
uint32_t fn_i2c_write_byte(uint8_t dev, uint8_t reg, uint8_t val) {
    i2c_write_count++;
    last_i2c_dev = dev;
    last_i2c_reg = reg;
    last_i2c_val = val;
    return 0u;
}
uint32_t fn_kbd_report_idx(void) { return 1u; }
uint32_t fn_hid_send(uint32_t idx, uint32_t len, const void *buf) {
    assert(((idx == 1u && len == 8u) || (idx == 7u && len == 2u)) && hid_report_count < 8u);
    memset(hid_reports[hid_report_count], 0, sizeof(hid_reports[0]));
    memcpy(hid_reports[hid_report_count], buf, len);
    hid_report_idxs[hid_report_count] = idx;
    hid_report_lens[hid_report_count] = len;
    hid_report_count++;
    return 0u;
}
void fn_mouse_send(const void *buf6) {
    assert(buf6 && mouse_report_count < 8u);
    memcpy(mouse_reports[mouse_report_count++], buf6, 6u);
}
void fn_conn_param_update(const uint16_t *params) { (void)params; conn_param_count++; }
uint32_t fn_conn_param_get(uint16_t *params) {
    params[0] = 12u; params[1] = 300u; params[2] = 430u; params[3] = 0u;
    return 1u;
}
void fn_gatt_read_reply(uint32_t len, const void *buf) { (void)len; (void)buf; }
void fn_adv_set_data(void *a, uint32_t b, void *c, uint32_t d) { (void)a; (void)b; (void)c; (void)d; }
void fn_select_channel(uint32_t ch) {
    select_ch_count++;
    last_selected_ch = ch;
}
void fn_ble_timer_stop(uint32_t id) { (void)id; }
void fn_led_set(uint32_t led, uint32_t on) { (void)led; (void)on; }
void fn_led_blink(uint32_t led) { (void)led; }
void fn_key_release_orig(uint32_t keycode, void *list) { (void)keycode; (void)list; }
uint32_t fn_ota_verify_commit(uint32_t mode, const uint8_t *ver, uint32_t size, uint32_t sum16) {
    (void)mode; (void)ver;
    assert(size == 69972u && sum16 == 0xD0F3u);
    commit_called++;
    if (commit_return == 1u) {
        mock_boot_hdr[0] = (uint8_t)(mock_boot_hdr[0] ^ 1u);
    }
    return commit_return;
}
void fn_mcu_reset(void) { mcu_reset_count++; }
uint32_t fn_rom_flash_read(uint32_t addr, uint32_t len, void *dst) {
    assert(addr == 0x40u && len == 87u);
    if (flash_read_return == 1u) {
        memcpy(dst, mock_boot_hdr, len);
    }
    return flash_read_return;
}

static void save_cfg_to_nvram(uint8_t version, uint8_t flags, uint8_t latency) {
    memset(mock_nvram, 0xFF, sizeof(mock_nvram));
    if (version == K31_CONFIG_VERSION) {
        K31Config c;
        memset(&c, 0, sizeof(c));
        c.magic = K31_CONFIG_MAGIC;
        c.version = version;
        c.flags = flags;
        c.slave_latency = latency;
        c.pointer_gain = K31_DEFAULT_GAIN_Q4;
        c.crc16 = k31_crc16((const uint8_t *)&c, K31_CONFIG_BODY_LEN);
        memcpy(mock_nvram, &c, sizeof(c));
    } else {
        /* 64-byte legacy v1..v6 layout with CRC at offset 62 */
        uint8_t legacy[64];
        memset(legacy, 0, sizeof(legacy));
        legacy[0] = 0x4Du; legacy[1] = 0x31u; legacy[2] = 0x33u; legacy[3] = 0x4Bu;
        legacy[4] = version;
        legacy[5] = flags;
        legacy[6] = latency;
        legacy[7] = K31_DEFAULT_GAIN_Q4;
        uint16_t crc = k31_crc16(legacy, 62u);
        legacy[62] = (uint8_t)(crc & 0xFFu);
        legacy[63] = (uint8_t)(crc >> 8);
        memcpy(mock_nvram, legacy, sizeof(legacy));
    }
}

#if !K31_STAGE1_ONLY
static void pack_mouse_xy(uint8_t *rep6, uint8_t btn, int16_t dx, int16_t dy) {
    memset(rep6, 0, 6u);
    rep6[0] = btn;
    uint16_t ux = (uint16_t)dx & 0x0FFFu;
    uint16_t uy = (uint16_t)dy & 0x0FFFu;
    rep6[1] = (uint8_t)(ux & 0xFFu);
    rep6[2] = (uint8_t)(((ux >> 8) & 0x0Fu) | ((uy & 0x0Fu) << 4));
    rep6[3] = (uint8_t)((uy >> 4) & 0xFFu);
}

static void unpack_mouse_xy(const uint8_t *rep6, int16_t *dx_out, int16_t *dy_out) {
    int16_t dx = (int16_t)((uint16_t)rep6[1] | ((uint16_t)(rep6[2] & 0x0Fu) << 8));
    if (dx & 0x0800) dx = (int16_t)((uint16_t)dx | 0xF000u);
    int16_t dy = (int16_t)(((uint16_t)rep6[2] >> 4) | ((uint16_t)rep6[3] << 4));
    if (dy & 0x0800) dy = (int16_t)((uint16_t)dy | 0xF000u);
    *dx_out = dx;
    *dy_out = dy;
}
#endif

int main(void) {
    /* 1. Fresh erased NVRAM loads safe v7 defaults (1.00x stock pointer curve, iPad override OFF, Touch Bar & Pinch active) */
    reset_mocks();
    k31_ensure_init();
    assert(STATE->cfg.magic == K31_CONFIG_MAGIC);
    assert(STATE->cfg.version == 7u);
    assert((STATE->cfg.flags & FLAG_IPHONE_IPAD) == 0u);
    assert(STATE->cfg.flags == FLAG_DEFAULTS);
    assert(STATE->cfg.slave_latency == K31_DEFAULT_LATENCY);
    assert(STATE->cfg.pointer_gain == 4u);
    assert(STATE->last_slot == K31_SLOT_NONE);
    assert(STATE->cfg.gestures[7][0] == 0x01u && STATE->cfg.gestures[7][1] == 0x50u);
    assert(STATE->cfg.gestures[8][0] == 0x01u && STATE->cfg.gestures[8][1] == 0x4Fu);
    assert(STATE->cfg.ios_gestures[0][0] == K31_ACTION_CONSUMER && STATE->cfg.ios_gestures[0][1] == K31_CONS_BIT_HOME);
    assert(STATE->cfg.ios_gestures[4][0] == K31_ACTION_CONSUMER && STATE->cfg.ios_gestures[4][1] == K31_CONS_BIT_EJECT_KB);
    assert(STATE->cfg.ios_touchbar[0][0] == 0x00u && STATE->cfg.ios_touchbar[0][1] == 0x29u);
    assert(STATE->cfg.ios_touchbar[1][0] == K31_ACTION_CONSUMER && STATE->cfg.ios_touchbar[1][1] == K31_CONS_BIT_HOME);
    assert(STATE->cfg.ios_touchbar[2][0] == K31_ACTION_MOUSE_BTN && STATE->cfg.ios_touchbar[2][1] == K31_MOUSE_BTN_4);
    assert(STATE->cfg.ios_touchbar[12][0] == K31_ACTION_CONSUMER && STATE->cfg.ios_touchbar[12][1] == K31_CONS_BIT_VOL_UP);
    assert(STATE->cfg.mac_pinch[0][0] == 0x08u && STATE->cfg.mac_pinch[0][1] == 0x2Eu);
    assert(STATE->cfg.mac_pinch[1][0] == 0x08u && STATE->cfg.mac_pinch[1][1] == 0x2Du);
    assert(STATE->cfg.ios_pinch[0][0] == 0x08u && STATE->cfg.ios_pinch[0][1] == 0x2Eu);
    assert(STATE->cfg.ios_pinch[1][0] == 0x08u && STATE->cfg.ios_pinch[1][1] == 0x2Du);
    assert(STATE->cfg.crc16 == k31_crc16((const uint8_t *)&STATE->cfg, K31_CONFIG_BODY_LEN));

    /* 2. Legacy v1/v3 configs (never released) reset to v7 defaults; v4/v5/v6 64-byte configs migrate custom gestures & populate Touch Bar + Pinch */
    for (uint8_t old_ver = 1u; old_ver <= 3u; old_ver += 2u) {
        reset_mocks();
        save_cfg_to_nvram(old_ver, FLAG_IPHONE_IPAD | FLAG_MAC_GESTURES, 7u);
        k31_ensure_init();
        assert(STATE->cfg.version == 7u);
        assert((STATE->cfg.flags & FLAG_IPHONE_IPAD) == 0u);
        assert(STATE->cfg.flags == FLAG_DEFAULTS);
        assert(STATE->cfg.slave_latency == K31_DEFAULT_LATENCY);
        assert(STATE->cfg.pointer_gain == 4u);
    }
    for (uint8_t mig_ver = 4u; mig_ver <= 6u; mig_ver++) {
        reset_mocks();
        K31Config def;
        k31_load_defaults(&def);
        uint8_t prev64[64];
        memset(prev64, 0, sizeof(prev64));
        memcpy(prev64, &def, 56u); /* magic..ios_gestures[11][1] */
        prev64[4] = mig_ver;
        prev64[5] = (uint8_t)((FLAG_MAC_GESTURES | FLAG_SWAP_ALT_CMD | FLAG_CH3_ENABLED | FLAG_IOS_GESTURES) | FLAG_IPHONE_IPAD);
        prev64[6] = 9u;
        prev64[7] = 11u; /* v4/v5 reset to 4; v6 keeps user-chosen 11 */
        prev64[32 + 7 * 2] = K31_ACTION_MOUSE_BTN;
        prev64[32 + 7 * 2 + 1] = K31_MOUSE_BTN_4;
        uint16_t crc64 = k31_crc16(prev64, 62u);
        prev64[62] = (uint8_t)(crc64 & 0xFFu);
        prev64[63] = (uint8_t)(crc64 >> 8);
        memset(mock_nvram, 0xFF, sizeof(mock_nvram)); /* trailing bytes 64..95 are 0xFF in flash! */
        memcpy(mock_nvram, prev64, sizeof(prev64));
        k31_ensure_init();
        assert(STATE->cfg.version == 7u);
        assert((STATE->cfg.flags & FLAG_IPHONE_IPAD) == 0u);
#if K31_STAGE1_ONLY
        assert(STATE->cfg.pointer_gain == 4u);
        assert(STATE->cfg.slave_latency == 23u);
#else
        assert((STATE->cfg.flags & FLAG_IOS_TOUCHBAR) != 0u);
        assert(STATE->cfg.slave_latency == 9u);
        assert(STATE->cfg.pointer_gain == (mig_ver == 6u ? 11u : 4u));
        assert(STATE->cfg.ios_gestures[7][0] == K31_ACTION_MOUSE_BTN && STATE->cfg.ios_gestures[7][1] == K31_MOUSE_BTN_4);
        /* Bytes 62..95 did NOT corrupt ios_touchbar[3..12] or pinch defaults */
        assert(STATE->cfg.ios_touchbar[3][0] == 0x08u && STATE->cfg.ios_touchbar[3][1] == 0x2Cu);
        assert(STATE->cfg.ios_touchbar[12][0] == K31_ACTION_CONSUMER && STATE->cfg.ios_touchbar[12][1] == K31_CONS_BIT_VOL_UP);
        assert(STATE->cfg.ios_pinch[0][0] == 0x08u && STATE->cfg.ios_pinch[0][1] == 0x2Eu);
        assert(STATE->cfg.ios_pan_speed == 0u && STATE->cfg.mac_scroll_step == 0u && STATE->cfg.ios_scroll_step == 0u && STATE->cfg.reserved1[0] == 0u);
#endif
        assert(STATE->cfg.crc16 == k31_crc16((const uint8_t *)&STATE->cfg, K31_CONFIG_BODY_LEN));
    }

    /* 2b. A real 07B (v2) config keeps its macOS gestures, delay and switches, and gains the iPhone defaults */
    {
        reset_mocks();
        K31Config def;
        k31_load_defaults(&def);
        uint8_t v2[64];
        memset(v2, 0, sizeof(v2));
        memcpy(v2, &def, 32u);
        v2[4] = 2u;
        v2[5] = FLAG_MAC_GESTURES | FLAG_IPHONE_IPAD | FLAG_CH3_ENABLED; /* Option/Command swap turned off */
        v2[6] = 9u;
        v2[8] = 0x0Cu; v2[9] = 0x07u;    /* swipe up changed by the user */
        v2[22] = 0x08u; v2[23] = 0x2Fu;  /* 0x41 left: 07B default */
        v2[24] = 0x08u; v2[25] = 0x04u;  /* 0x41 right: changed by the user */
        uint16_t crc = k31_crc16(v2, 62u);
        v2[62] = (uint8_t)(crc & 0xFFu);
        v2[63] = (uint8_t)(crc >> 8);
        memset(mock_nvram, 0xFF, sizeof(mock_nvram));
        memcpy(mock_nvram, v2, sizeof(v2));
        k31_ensure_init();
        assert(STATE->cfg.version == 7u);
        assert(STATE->cfg.gestures[0][0] == 0x0Cu && STATE->cfg.gestures[0][1] == 0x07u);
        assert(STATE->cfg.gestures[7][0] == 0x01u && STATE->cfg.gestures[7][1] == 0x50u);
        assert(STATE->cfg.gestures[8][0] == 0x08u && STATE->cfg.gestures[8][1] == 0x04u);
        assert(memcmp(STATE->cfg.ios_gestures, def.ios_gestures, sizeof(def.ios_gestures)) == 0);
#if !K31_STAGE1_ONLY
        assert(STATE->cfg.slave_latency == 9u);
        assert(STATE->cfg.flags == (FLAG_MAC_GESTURES | FLAG_CH3_ENABLED | FLAG_IOS_GESTURES | FLAG_IOS_TOUCHBAR));
#endif
        assert(STATE->cfg.crc16 == k31_crc16((const uint8_t *)&STATE->cfg, K31_CONFIG_BODY_LEN));
    }

    /* 2c. A customized config saved by K31_MOD_09 loads byte for byte */
    {
        reset_mocks();
        K31Config saved;
        k31_load_defaults(&saved);
        saved.slave_latency = K31_DEFAULT_LATENCY;
        saved.gestures[2][1] = 0x11u;
        saved.ios_gestures[4][0] = 0x0Au;
        saved.ios_touchbar[12][1] = 0x20u;
        saved.ios_pinch[1][0] = 0x0Cu;
        saved.crc16 = k31_crc16((const uint8_t *)&saved, K31_CONFIG_BODY_LEN);
        memcpy(mock_nvram, &saved, sizeof(saved));
        k31_ensure_init();
        assert(memcmp(&STATE->cfg, &saved, sizeof(saved)) == 0);
    }

    /* 3. Valid saved v7 config is preserved (with disallowed/reserved flags including FLAG_IPHONE_IPAD sanitized) */
    reset_mocks();
    save_cfg_to_nvram(7u, (uint8_t)(FLAG_MAC_GESTURES | FLAG_IOS_GESTURES | FLAG_CH3_ENABLED | FLAG_IPHONE_IPAD | 0xC0u), 9u);
    k31_ensure_init();
    assert(STATE->cfg.version == 7u);
    assert((STATE->cfg.flags & FLAG_IPHONE_IPAD) == 0u);
#if K31_STAGE1_ONLY
    assert(STATE->cfg.flags == 0u);
    assert(STATE->cfg.slave_latency == 23u);
#else
    assert(STATE->cfg.flags == (FLAG_MAC_GESTURES | FLAG_IOS_GESTURES | FLAG_CH3_ENABLED));
    assert(STATE->cfg.slave_latency == 9u);
#endif
    assert(STATE->cfg.crc16 == k31_crc16((const uint8_t *)&STATE->cfg, K31_CONFIG_BODY_LEN));

    /* 4. op 0x30: pages 0..6 succeed (0..5 config, 6 status); page 7 and 255 return 0xFF error reply */
    reset_mocks();
    for (uint8_t page = 0u; page <= K31_STATUS_PAGE; page++) {
        uint8_t cmd[2] = {0x30u, page};
        uint32_t before = reply_count;
        k31_ota_hook(cmd, 2u);
        assert(reply_count == before + 1u);
        assert(last_reply_op == 0x30u && last_reply_len == 16u);
    }
    assert(last_reply_buf[0] == 7u && last_reply_buf[11] == K31_SLOT_NONE);
    /* Link interval (15 ms here), latency capped to one byte, and a report counter that wraps */
    assert(last_reply_buf[12] == 12u && last_reply_buf[13] == 0u && last_reply_buf[14] == 0xFFu && last_reply_buf[15] == 0u);
    for (uint32_t i = 0u; i < 259u; i++) {
        uint8_t move[6] = {0u, 1u, 0u, 0u, 0u, 0u};
        mouse_report_count = 0u; /* the mock keeps only 8 reports */
        k31_mouse_report_hook(move);
    }
    {
        uint8_t cmd[2] = {0x30u, K31_STATUS_PAGE};
        k31_ota_hook(cmd, 2u);
        assert(last_reply_buf[15] == 3u);
    }
    {
        uint8_t bad1[2] = {0x30u, 7u};
        uint32_t before = reply_count;
        k31_ota_hook(bad1, 2u);
        assert(reply_count == before + 1u && last_reply_op == 0x30u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);

        uint8_t bad2[2] = {0x30u, 255u};
        before = reply_count;
        k31_ota_hook(bad2, 2u);
        assert(reply_count == before + 1u && last_reply_op == 0x30u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
    }

    /* 5. op 0x31: short/invalid frames ALWAYS return 0xFF; valid frame patches up to byte 94 and keeps v7 magic/version */
    reset_mocks();
    {
        uint8_t s1[1] = {0x31u};
        uint8_t s2[2] = {0x31u, 5u};
        uint8_t c0[4] = {0x31u, 5u, 0u, 0u};
        uint8_t c15[18] = {0x31u, 5u, 15u};
        uint8_t oob[4] = {0x31u, K31_CONFIG_BODY_LEN, 1u, 0u};
        uint8_t trunc[4] = {0x31u, 5u, 2u, 0u};
        uint32_t before;

        before = reply_count; k31_ota_hook(s1, sizeof(s1));
        assert(reply_count == before + 1u && last_reply_op == 0x31u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        before = reply_count; k31_ota_hook(s2, sizeof(s2));
        assert(reply_count == before + 1u && last_reply_op == 0x31u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        before = reply_count; k31_ota_hook(c0, sizeof(c0));
        assert(reply_count == before + 1u && last_reply_op == 0x31u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        before = reply_count; k31_ota_hook(c15, sizeof(c15));
        assert(reply_count == before + 1u && last_reply_op == 0x31u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        before = reply_count; k31_ota_hook(oob, sizeof(oob));
        assert(reply_count == before + 1u && last_reply_op == 0x31u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        before = reply_count; k31_ota_hook(trunc, sizeof(trunc));
        assert(reply_count == before + 1u && last_reply_op == 0x31u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);

        uint8_t ok_patch[4] = {0x31u, 4u, 1u, 99u}; /* try corrupting version */
        before = reply_count; k31_ota_hook(ok_patch, sizeof(ok_patch));
        assert(reply_count == before + 1u && last_reply_op == 0x31u && last_reply_len == 3u && last_reply_buf[0] == 0x00u);
        assert(STATE->cfg.version == 7u && STATE->cfg.magic == K31_CONFIG_MAGIC);
        assert(STATE->cfg.crc16 == k31_crc16((const uint8_t *)&STATE->cfg, K31_CONFIG_BODY_LEN));

        /* Patching flags + latency: reserved/disallowed bits stripped; Stage 1 skips conn_param_update */
        uint8_t fl_lat[5] = {0x31u, 5u, 2u, 0xFFu, 7u};
        conn_param_count = 0u;
        k31_ota_hook(fl_lat, sizeof(fl_lat));
        assert(last_reply_op == 0x31u && last_reply_len == 3u && last_reply_buf[0] == 0x00u);
#if K31_STAGE1_ONLY
        assert(STATE->cfg.flags == 0u);
        assert(STATE->cfg.slave_latency == 23u);
        assert(conn_param_count == 0u);
#else
        assert(STATE->cfg.flags == K31_ALLOWED_FLAGS);
        assert(STATE->cfg.slave_latency == 7u);
        assert(conn_param_count == 1u);
#endif
    }

    /* 6. op 0x34: Stage 1 ALWAYS rejects ch 2; Full build gates ch 2 on FLAG_CH3_ENABLED */
    reset_mocks();
    {
        uint8_t clr_ch3[4] = {0x31u, 5u, 1u, 0u};
        k31_ota_hook(clr_ch3, sizeof(clr_ch3));
        uint8_t cmd_ch2[2] = {0x34u, 2u};
        k31_ota_hook(cmd_ch2, 2u);
        assert(last_reply_op == 0x34u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        assert(select_ch_count == 0u);

        uint8_t cmd_ch1[2] = {0x34u, 1u};
        k31_ota_hook(cmd_ch1, 2u);
        assert(last_reply_op == 0x34u && last_reply_len == 2u && last_reply_buf[0] == 0x00u);
        assert(select_ch_count == 1u && last_selected_ch == 1u);

        uint8_t set_ch3[4] = {0x31u, 5u, 1u, FLAG_CH3_ENABLED};
        k31_ota_hook(set_ch3, sizeof(set_ch3));
        k31_ota_hook(cmd_ch2, 2u);
#if K31_STAGE1_ONLY
        assert(STATE->cfg.flags == 0u);
        assert(last_reply_op == 0x34u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        assert(select_ch_count == 1u);
        /* Even if RAM flags are forcibly poked in Stage 1, 0x34 ch=2 MUST still be rejected */
        STATE->cfg.flags = FLAG_CH3_ENABLED;
        k31_ota_hook(cmd_ch2, 2u);
        assert(last_reply_op == 0x34u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        assert(select_ch_count == 1u);
#else
        assert(last_reply_op == 0x34u && last_reply_len == 2u && last_reply_buf[0] == 0x00u);
        assert(select_ch_count == 2u && last_selected_ch == 2u);
#endif

        uint8_t cmd_ch3[2] = {0x34u, 3u};
        k31_ota_hook(cmd_ch3, 2u);
        assert(last_reply_op == 0x34u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
    }

    /* 7. k31_normal_key_hook & k31_key_release_hook */
    reset_mocks();
    {
        uint8_t r7p[8] = {0};
        /* Fn + Backspace (0x2A) must NOT reset config and must emit normally */
        mock_fn_state = 0x20u;
        STATE->cfg.slave_latency = 12u;
        STATE->initialized = 1u;
        assert(k31_normal_key_hook(0x2Au, r7p) == 0u);
        assert(r7p[3] == 1u);
        assert(nvram_write_count == 0u && STATE->cfg.slave_latency == 12u);

        /* Fn + Tab (0x2B) resets config to v7 defaults and persists to NVRAM */
        assert(k31_normal_key_hook(0x2Bu, r7p) == 1u);
        assert(nvram_write_count == 1u);
        assert(STATE->cfg.version == 7u && STATE->cfg.slave_latency == K31_DEFAULT_LATENCY);
        assert((STATE->cfg.flags & FLAG_IPHONE_IPAD) == 0u);

        /* Normal non-4-aligned and 4-aligned keys emit normally */
        mock_fn_state = 0u;
        r7p[3] = 0u;
        assert(k31_normal_key_hook(0x15u, r7p) == 0u && r7p[3] == 1u);
        r7p[3] = 0u;
        assert(k31_normal_key_hook(0x04u, r7p) == 0u && r7p[3] == 1u);

        /* Fn + Q: Stage 1 NEVER selects ch 2 even if forced in RAM; Full build obeys FLAG_CH3_ENABLED */
        mock_fn_state = 0x20u;
        STATE->cfg.flags = 0u;
        select_ch_count = 0u;
        assert(k31_normal_key_hook(0x14u, r7p) == 0u && select_ch_count == 0u);
        STATE->cfg.flags = FLAG_CH3_ENABLED;
#if K31_STAGE1_ONLY
        assert(k31_normal_key_hook(0x14u, r7p) == 0u && select_ch_count == 0u);
#else
        assert(k31_normal_key_hook(0x14u, r7p) == 1u && select_ch_count == 1u && last_selected_ch == 2u);
#endif
        k31_key_release_hook(0x14u, NULL);

        /* 5x Fn + R rollback with debounce */
        mock_bank_table_ptr = mock_tbl;
        mock_fn_state = 0x20u;
        STATE->rollback_cnt = 0u;
        STATE->rollback_pressed = 0u;
        for (int i = 0; i < 4; i++) {
            assert(k31_normal_key_hook(0x15u, r7p) == 1u);
            assert(k31_normal_key_hook(0x15u, r7p) == 1u); /* held: no double count */
            k31_key_release_hook(0x15u, NULL);
        }
        assert(STATE->rollback_cnt == 4u && mcu_reset_count == 0u);
        assert(k31_normal_key_hook(0x15u, r7p) == 1u);
        assert(commit_called == 1u && mcu_reset_count == 1u);
    }

    /* 8. k31_iphone_os_hook ALWAYS preserves iPhone 0x59 mode even if FLAG_IPHONE_IPAD is sent over BLE (prevents iOS BLE disconnect) */
    reset_mocks();
    {
        mock_system_type = 4u;
        k31_iphone_os_hook(0x33u, 0x72u, 0x59u);
        assert(mock_system_type == 4u);
        assert(i2c_write_count == 1u && last_i2c_val == 0x59u);

        uint8_t en_iph[4] = {0x31u, 5u, 1u, FLAG_IPHONE_IPAD};
        k31_ota_hook(en_iph, sizeof(en_iph));
        assert((STATE->cfg.flags & FLAG_IPHONE_IPAD) == 0u);
        k31_iphone_os_hook(0x33u, 0x72u, 0x59u);
        assert(mock_system_type == 4u);
        assert(i2c_write_count == 2u && last_i2c_val == 0x59u);
    }

    /* 9. op 0x35: unverified/zero-length pending header rejected; reset gated on rollback_armed; retry idempotent */
    reset_mocks();
    mock_bank_table_ptr = mock_tbl;
    mock_running_bank = 0u;
    {
        uint8_t bad_rb[3] = {0x35u, 0x00u, 0x00u};
        uint8_t ok_rb[3]  = {0x35u, 0xA5u, 0x5Au};
        uint8_t rst_cmd[3] = {0x35u, 0x5Au, 0xA5u};

        /* Unarmed direct reset MUST be rejected */
        k31_ota_hook(rst_cmd, sizeof(rst_cmd));
        assert(mcu_reset_count == 0u && last_reply_op == 0x35u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);

        /* Pre-existing pending bank (hdr[0]==1) with zero-length image MUST fail */
        mock_boot_hdr[0] = 1u;
        mock_boot_hdr[81] = mock_boot_hdr[82] = mock_boot_hdr[83] = mock_boot_hdr[84] = 0u;
        k31_ota_hook(ok_rb, sizeof(ok_rb));
        assert(last_reply_op == 0x35u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        assert(commit_called == 0u && STATE->rollback_armed == 0u);

        /* Pre-existing pending bank (hdr[0]==1) with valid size but NOT verified in this boot MUST fail */
        mock_boot_hdr[81] = 0x54u; mock_boot_hdr[82] = 0x11u; mock_boot_hdr[83] = 0x01u; mock_boot_hdr[84] = 0x00u;
        k31_ota_hook(ok_rb, sizeof(ok_rb));
        assert(last_reply_op == 0x35u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        assert(commit_called == 0u && STATE->rollback_armed == 0u);

        /* Wrong magic fails */
        mock_boot_hdr[0] = 0u;
        k31_ota_hook(bad_rb, sizeof(bad_rb));
        assert(last_reply_op == 0x35u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        assert(commit_called == 0u && mock_boot_hdr[0] == 0u && STATE->rollback_armed == 0u);

        /* Failed ROM commit keeps rollback_armed == 0 and blocks direct reset */
        commit_return = 0u;
        k31_ota_hook(ok_rb, sizeof(ok_rb));
        assert(last_reply_op == 0x35u && last_reply_len == 1u && last_reply_buf[0] == 0xFFu);
        assert(commit_called == 1u && mock_boot_hdr[0] == 0u && STATE->rollback_armed == 0u);
        k31_ota_hook(rst_cmd, sizeof(rst_cmd));
        assert(mcu_reset_count == 0u && last_reply_op == 0x35u && last_reply_buf[0] == 0xFFu);

        /* Successful commit flips hdr[0] 0 -> 1 and arms rollback_armed == 1 */
        commit_return = 1u;
        k31_ota_hook(ok_rb, sizeof(ok_rb));
        assert(last_reply_op == 0x35u && last_reply_len == 1u && last_reply_buf[0] == 0x00u);
        assert(commit_called == 2u && mock_boot_hdr[0] == 1u && STATE->rollback_armed == 1u);

        /* Retrying rollback in same boot stays on Bank 1 idempotently (never flips back to 0) */
        k31_ota_hook(ok_rb, sizeof(ok_rb));
        assert(last_reply_op == 0x35u && last_reply_len == 1u && last_reply_buf[0] == 0x00u);
        assert(commit_called == 2u && mock_boot_hdr[0] == 1u && STATE->rollback_armed == 1u);

        /* Armed direct reset [0x35, 0x5A, 0xA5] executes fn_mcu_reset() */
        k31_ota_hook(rst_cmd, sizeof(rst_cmd));
        assert(mcu_reset_count == 1u && commit_called == 2u && STATE->rollback_armed == 0u);
        k31_ota_hook(rst_cmd, sizeof(rst_cmd));
        assert(mcu_reset_count == 1u && last_reply_buf[0] == 0xFFu);
    }

    /* 10. Recheck bank, version, size and checksum before retry or reset. */
    const uint8_t commit_rollback[] = {0x35u, 0xA5u, 0x5Au};
    const uint8_t reset_rollback[] = {0x35u, 0x5Au, 0xA5u};
    const uint8_t changed_header_offsets[] = {0u, 76u, 81u, 85u};
    for (unsigned int i = 0u; i < sizeof(changed_header_offsets); i++) {
        for (unsigned int retry = 0u; retry < 2u; retry++) {
            reset_mocks();
            mock_bank_table_ptr = mock_tbl;
            k31_ota_hook(commit_rollback, sizeof(commit_rollback));
            assert(commit_called == 1u && STATE->rollback_armed == 1u);
            mock_boot_hdr[changed_header_offsets[i]] ^= 1u;
            k31_ota_hook(retry ? commit_rollback : reset_rollback, sizeof(commit_rollback));
            assert(commit_called == 1u && mcu_reset_count == 0u);
            assert(STATE->rollback_armed == 0u && last_reply_buf[0] == 0xFFu);
        }
    }

    reset_mocks();
    mock_bank_table_ptr = mock_tbl;
    k31_ota_hook(commit_rollback, sizeof(commit_rollback));
    flash_read_return = 0u;
    k31_ota_hook(reset_rollback, sizeof(reset_rollback));
    assert(STATE->rollback_armed == 0u && mcu_reset_count == 0u && last_reply_buf[0] == 0xFFu);

    /* A change to the ROM's running-bank cache cannot redirect an armed retry. */
    reset_mocks();
    mock_bank_table_ptr = mock_tbl;
    k31_ota_hook(commit_rollback, sizeof(commit_rollback));
    mock_running_bank = 1u;
    k31_ota_hook(commit_rollback, sizeof(commit_rollback));
    assert(commit_called == 1u && mock_boot_hdr[0] == 1u && last_reply_buf[0] == 0x00u);

    /* 11. The custom hook leaves stock commands and their replies alone. */
    const uint8_t stock_ops[] = {0x10u, 0x18u, 0x22u, 0x23u, 0x25u, 0x27u, 0x28u, 0x29u, 0x2Au, 0x2Bu};
    reset_mocks();
    for (unsigned int i = 0u; i < sizeof(stock_ops); i++) {
        const uint8_t cmd[] = {stock_ops[i], 0u};
        k31_ota_hook(cmd, sizeof(cmd));
    }
    assert(STATE->initialized == 0u && reply_count == 0u);
    assert(commit_called == 0u && mcu_reset_count == 0u && nvram_write_count == 0u && select_ch_count == 0u);

    const uint8_t stock_update_ops[] = {0x18u, 0x25u, 0x27u, 0x28u};
    for (unsigned int i = 0u; i < sizeof(stock_update_ops); i++) {
        reset_mocks();
        mock_bank_table_ptr = mock_tbl;
        k31_ota_hook(commit_rollback, sizeof(commit_rollback));
        assert(STATE->rollback_armed == 1u && reply_count == 1u);
        const uint8_t cmd[] = {stock_update_ops[i], 0u};
        k31_ota_hook(cmd, sizeof(cmd));
        assert(STATE->rollback_armed == 0u && reply_count == 1u);
        k31_ota_hook(reset_rollback, sizeof(reset_rollback));
        assert(mcu_reset_count == 0u && commit_called == 1u && last_reply_buf[0] == 0xFFu);
    }

    /* Status reads and session initialization still support retrying a lost commit ACK. */
    reset_mocks();
    mock_bank_table_ptr = mock_tbl;
    k31_ota_hook(commit_rollback, sizeof(commit_rollback));
    const uint8_t stock_init[] = {0x10u, 0u};
    const uint8_t stock_info[] = {0x23u, 0u};
    k31_ota_hook(stock_init, sizeof(stock_init));
    k31_ota_hook(stock_info, sizeof(stock_info));
    assert(STATE->rollback_armed == 1u && reply_count == 1u);
    k31_ota_hook(reset_rollback, sizeof(reset_rollback));
    assert(mcu_reset_count == 1u && commit_called == 1u);

#if !K31_STAGE1_ONLY
    /* 12. macOS tap/release pair produces one shortcut and preserves last_gid == 0x3F across 0x40 release. */
    reset_mocks();
    mock_system_type = 3u;
    uint8_t gid;
    mock_gesture_id = 0x3Fu;
    assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
    assert(STATE->last_gid == 0x3Fu && STATE->gesture_count == 1u);
    assert(hid_report_count == 2u && hid_report_idxs[0] == 1u && hid_report_lens[0] == 8u);
    assert(hid_reports[0][0] == 0x08u && hid_reports[0][2] == 0x2Cu);
    const uint8_t release[8] = {0};
    assert(memcmp(hid_reports[1], release, sizeof(release)) == 0);
    mock_gesture_id = 0x40u;
    assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0x40u);
    assert(STATE->last_gid == 0x3Fu && STATE->gesture_count == 1u);
    assert(hid_report_count == 2u);

    /* 0x41 swipes on macOS emit Space Left/Right (Ctrl+Left/Right) & Mission Control/Expose, and 0x42 preserves last_gid/gsub. */
    const uint8_t axes[][4] = {
        {0xFFu, 0x00u, 0x01u, 0x50u}, {0x01u, 0x00u, 0x01u, 0x4Fu},
        {0x00u, 0xFFu, 0x01u, 0x52u}, {0x00u, 0x01u, 0x01u, 0x51u},
        {0xFDu, 0x01u, 0x01u, 0x50u}, /* dx=-3, dy=+1 -> dominant Left (Space Left) */
        {0x01u, 0xFCu, 0x01u, 0x52u}, /* dx=+1, dy=-4 -> dominant Up (Mission Control) */
    };
    for (unsigned int i = 0u; i < sizeof(axes) / sizeof(axes[0]); i++) {
        reset_mocks();
        mock_system_type = 3u;
        mock_gesture_id = 0x41u;
        mock_gesture_x = axes[i][0];
        mock_gesture_y = axes[i][1];
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(gesture_buf_reads == 1u && gesture_x_reads == 0u && gesture_y_reads == 0u);
        assert(STATE->last_gid == 0x41u && STATE->gesture_count == 1u);
        assert(hid_report_count == 2u && hid_report_idxs[0] == 1u);
        assert(hid_reports[0][0] == axes[i][2] && hid_reports[0][2] == axes[i][3]);
        assert(memcmp(hid_reports[1], release, sizeof(release)) == 0);
        mock_gesture_id = 0x42u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0x42u);
        assert(STATE->last_gid == 0x41u && STATE->gesture_count == 1u);
        assert(hid_report_count == 2u);
    }

    /* 13. iPhone Duo / iOS gesture profile (REG_SYSTEM_TYPE == 4) + Consumer & Mouse Button HID actions */
    /* 3F Swipe Up (0x11) -> AC Home (Consumer bit 2 -> 0x0004 on report idx 7) */
    reset_mocks();
    mock_system_type = 4u;
    mock_gesture_id = 0x11u;
    assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
    assert(hid_report_count == 2u && hid_report_idxs[0] == 7u && hid_report_lens[0] == 2u);
    assert(hid_reports[0][0] == 0x04u && hid_reports[0][1] == 0x00u);
    assert(hid_reports[1][0] == 0x00u && hid_reports[1][1] == 0x00u);

    /* 3F Swipe Down (0x12) -> Spotlight (Cmd+Space) */
    reset_mocks();
    mock_system_type = 4u;
    mock_gesture_id = 0x12u;
    assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
    assert(hid_report_count == 2u && hid_report_idxs[0] == 1u && hid_reports[0][0] == 0x08u && hid_reports[0][2] == 0x2Cu);

    /* 3F Tap (0x3F) -> Toggle Virtual Keyboard (Consumer bit 0 -> 0x0001), and 0x40 release is swallowed without clobbering last_gid */
    reset_mocks();
    mock_system_type = 4u;
    mock_gesture_id = 0x3Fu;
    assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
    assert(STATE->last_gid == 0x3Fu && STATE->gesture_count == 1u);
    assert(hid_report_count == 2u && hid_report_idxs[0] == 7u && hid_reports[0][0] == 0x01u && hid_reports[0][1] == 0x00u);
    mock_gesture_id = 0x40u;
    assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
    assert(STATE->last_gid == 0x3Fu && STATE->gesture_count == 1u && hid_report_count == 2u);

    /* Live BLE config patch (0x31) binding iOS 3F Left/Right (slots 7 & 8, offsets 46 & 48) to Mouse Buttons 4 & 5 */
    reset_mocks();
    mock_system_type = 4u;
    {
        uint8_t patch_mbtn[7] = {
            0x31u, 32u + 7u * 2u, 4u,
            K31_ACTION_MOUSE_BTN, K31_MOUSE_BTN_4,
            K31_ACTION_MOUSE_BTN, K31_MOUSE_BTN_5,
        };
        k31_ota_hook(patch_mbtn, sizeof(patch_mbtn));
        assert(last_reply_op == 0x31u && last_reply_buf[0] == 0x00u);

        /* Consecutive 0x41 ticks in the SAME physical swipe fire ONLY ONCE; tap-to-click (0x0B) & move (0x01) are NEVER blocked! */
        mock_gesture_id = 0x41u;
        mock_gesture_x = 0xFFu;
        mock_gesture_y = 0x00u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(STATE->swipe41_latched == 1u && STATE->last_gid == 0x41u && STATE->last_gsub == 0xFFu && STATE->gesture_count == 1u);
        assert(mouse_report_count == 2u && hid_report_count == 0u);
        const uint8_t zero6[6] = {0};
        assert(mouse_reports[0][0] == K31_MOUSE_BTN_4 && memcmp(&mouse_reports[0][1], &zero6[1], 5u) == 0);
        assert(memcmp(mouse_reports[1], zero6, 6u) == 0);

        /* 2nd and 3rd 0x41 ticks mid-swipe are swallowed with ZERO extra button pulses */
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(mouse_report_count == 2u && STATE->gesture_count == 1u);

        /* Release 0x42 immediately unlatches swipe41 with ZERO dead-time cooldown afterwards */
        mock_gesture_id = 0x42u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(STATE->swipe41_latched == 0u);
        assert(STATE->last_gid == 0x41u && STATE->last_gsub == 0xFFu && STATE->gesture_count == 1u);

        /* Tap-to-click (0x0B / 0x0C) and 1-finger move (0x01) pass straight through to stock untouched! */
        mock_gesture_id = 0x0Bu;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0x0Bu);
        mock_gesture_id = 0x0Cu;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0x0Cu);
        mock_gesture_id = 0x01u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0x01u);

        /* Next 3F Swipe Right fires immediately on the first 0x41 packet without waiting */
        mock_gesture_id = 0x41u;
        mock_gesture_x = 0x01u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(mouse_report_count == 4u && mouse_reports[2][0] == K31_MOUSE_BTN_5);
        assert(memcmp(mouse_reports[3], zero6, 6u) == 0);

        /* Even if 0x42 were ever missed over I2C, the very next 1F move (0x01) or tap (0x0B) unlatches swipe41 */
        assert(STATE->swipe41_latched == 1u);
        mock_gesture_id = 0x01u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0x01u);
        assert(STATE->swipe41_latched == 0u);

        /* Zero mouse button mask safely emits 0 mouse reports */
        uint8_t patch_mzero[5] = {0x31u, 32u + 7u * 2u, 2u, K31_ACTION_MOUSE_BTN, 0x00u};
        k31_ota_hook(patch_mzero, sizeof(patch_mzero));
        mouse_report_count = 0u;
        mock_gesture_id = 0x41u;
        mock_gesture_x = 0xFFu;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u && mouse_report_count == 0u);
    }

    /* 14. Default pointer_gain == 4 (1.00x) leaves mouse reports 100% untouched; optional >1.00x scales cleanly */
    reset_mocks();
    mock_system_type = 4u;
    {
        uint8_t rep6[6];
        int16_t sx = 0, sy = 0;

        /* Stock 1.00x default passes (-3, +5) through byte-for-byte unchanged */
        pack_mouse_xy(rep6, 0x01u, -3, 5);
        uint8_t expected_raw[6];
        memcpy(expected_raw, rep6, 6u);
        k31_mouse_report_hook(rep6);
        assert(mouse_report_count == 1u && memcmp(mouse_reports[0], expected_raw, 6u) == 0);

        /* Optional 2.00x gain (pointer_gain = 8) doubles deltas cleanly and clamps +-2047 */
        uint8_t set_gain8[4] = {0x31u, 7u, 1u, 8u};
        k31_ota_hook(set_gain8, sizeof(set_gain8));
        pack_mouse_xy(rep6, 0x00u, -10, 7);
        k31_mouse_report_hook(rep6);
        unpack_mouse_xy(mouse_reports[1], &sx, &sy);
        assert(sx == -20 && sy == 14);

        pack_mouse_xy(rep6, 0x00u, 1800, -1800);
        k31_mouse_report_hook(rep6);
        unpack_mouse_xy(mouse_reports[2], &sx, &sy);
        assert(sx == 2047 && sy == -2047);
    }

    /* 15. iPhone sideways scroll: even single steps, nothing queued, vertical and Mac untouched */
    reset_mocks();
    mock_system_type = 4u;
    {
        #define PAN(d) (mouse_report_count = 0u, memset(rep, 0, 6u), rep[5] = (uint8_t)(int8_t)(d), \
                        k31_mouse_report_hook(rep), assert(mouse_report_count == 1u), (int)(int8_t)mouse_reports[0][5])
        uint8_t rep[6];
        uint8_t gid = 0u;
        /* Counts captured from a real slow, normal and fast swipe: every report is one even step */
        static const int8_t slow[] = {-6, -5, -7, -6, -7, -6, -6, -6, -5, -5, -5, -6, -5};
        static const int8_t fast[] = {8, 7, 8, 6, 7, 8, 8, 8, 8, 8, 7, 6, 7, 5};
        for (unsigned i = 0; i < sizeof(slow); i++) assert(PAN(slow[i]) == -2);
        for (unsigned i = 0; i < sizeof(fast); i++) assert(PAN(fast[i]) == 2);

        /* Smaller counts add up to a step; an extreme burst is still one step and leaves nothing behind */
        for (int i = 0; i < 4; i++) assert(PAN(1) == 0);
        assert(PAN(1) == 2 && STATE->pan_accum == 0);
        assert(PAN(127) == 2 && PAN(-128) == -2 && PAN(0) == 0 && STATE->pan_accum == 0);

        /* Reversing drops the old remainder */
        assert(PAN(4) == 0 && PAN(-1) == 0 && STATE->pan_accum == -1);

        /* Vertical scroll keeps the remainder (diagonal swipes); any other event clears it */
        mock_gesture_id = 0x07u;
        (void)k31_tp_gesture_hook(0x33u, 0x60u, &gid);
        assert(gid == 0x07u && STATE->pan_accum == -1);
        mock_gesture_id = 0x01u;
        (void)k31_tp_gesture_hook(0x33u, 0x60u, &gid);
        assert(gid == 0x01u && STATE->pan_accum == 0);

        /* Buttons, movement and the vertical wheel pass through */
        mouse_report_count = 0u;
        uint8_t mixed[6] = {0x01u, 0x12u, 0x34u, 0x56u, 0x88u, 0x7Fu};
        k31_mouse_report_hook(mixed);
        assert(memcmp(mouse_reports[0], (const uint8_t[]){0x01u, 0x12u, 0x34u, 0x56u, 0x88u, 0x02u}, 6u) == 0);

        /* Live speed changes over BLE; an unknown value falls back to the default */
        uint8_t set_speed[4] = {0x31u, 0x5Au, 1u, K31_PAN_RAW};
        k31_ota_hook(set_speed, sizeof(set_speed));
        assert(PAN(93) == 93 && PAN(-128) == -128);
        for (uint8_t speed = 0u; speed < 7u; speed++) {
            set_speed[3] = speed;
            k31_ota_hook(set_speed, sizeof(set_speed));
            int want = (speed >= 1u && speed <= 4u) ? (int)speed : 2;
            assert(PAN(6) == want && PAN(-6) == -want);
        }

        /* Hosts other than iPhone and Mac keep the stock sideways scroll */
        for (uint8_t host = 0u; host < 6u; host++) {
            mock_system_type = host;
            if (host != 3u && host != 4u) assert(PAN(-77) == -77);
        }
        #undef PAN
    }
    /* 15b. Mac scroll: each report is one even step in both directions; everything else passes through */
    reset_mocks();
    mock_system_type = 3u;
    {
        #define MAC(w, h) (mouse_report_count = 0u, memcpy(rep, (const uint8_t[]){1u, 0x12u, 0x34u, 0x56u, (uint8_t)(int8_t)(w), (uint8_t)(int8_t)(h)}, 6u), \
                           k31_mouse_report_hook(rep), assert(mouse_report_count == 1u && memcmp(mouse_reports[0], (const uint8_t[]){1u, 0x12u, 0x34u, 0x56u}, 4u) == 0), \
                           (int)(int8_t)mouse_reports[0][4] * 1000 + (int)(int8_t)mouse_reports[0][5])
        uint8_t rep[6];
        /* Counts captured from a real fast upward swipe */
        static const int8_t fast[] = {3, 2, 3, 4, 4, 4, 3};
        for (unsigned i = 0; i < sizeof(fast); i++) assert(MAC(fast[i], 0) == 1000 && MAC(-fast[i], 0) == -1000);
        assert(MAC(0, 7) == 1 && MAC(0, -7) == -1 && MAC(0, 0) == 0);
        assert(MAC(127, -128) == 999 && MAC(-128, 127) == -999);
        uint8_t set_step[4] = {0x31u, 0x5Bu, 1u, K31_PAN_RAW};
        k31_ota_hook(set_step, sizeof(set_step));
        assert(MAC(-4, 7) == -3993);
        for (uint8_t step = 0u; step < 7u; step++) {
            set_step[3] = step;
            k31_ota_hook(set_step, sizeof(set_step));
            int want = (step == 0u) ? 1 : (step <= 4u) ? (int)step : 3; /* unknown values leave it raw */
            assert(MAC(3, 0) == want * 1000 && MAC(-3, 0) == -want * 1000);
        }
        for (uint8_t host = 0u; host < 6u; host++) {
            mock_system_type = host;
            if (host != 3u) assert(MAC(-3, 0) == -3000);
        }
        /* iPhone up/down is raw until a step is chosen, and never affects sideways or the Mac */
        mock_system_type = 4u;
        set_step[1] = 0x5Cu;
        for (uint8_t step = 0u; step < 7u; step++) {
            set_step[3] = step;
            k31_ota_hook(set_step, sizeof(set_step));
            int want = (step >= 1u && step <= 4u) ? (int)step : 3;
            assert(MAC(3, 0) == want * 1000 && MAC(-3, 0) == -want * 1000 && MAC(0, 7) == 2);
        }
        mock_system_type = 3u;
        set_step[1] = 0x5Bu; set_step[3] = 2u;
        k31_ota_hook(set_step, sizeof(set_step));
        assert(MAC(-4, 0) == -2000);
        #undef MAC
    }

    /* Live BLE config patch (0x31) to iOS slot 0 -> Apple Globe (bit 13 = 0x2000 -> [0x00, 0x20]) */
    reset_mocks();
    mock_system_type = 4u;
    {
        uint8_t patch_globe[5] = {0x31u, 32u, 2u, K31_ACTION_CONSUMER, K31_CONS_BIT_GLOBE};
        k31_ota_hook(patch_globe, sizeof(patch_globe));
        assert(last_reply_op == 0x31u && last_reply_buf[0] == 0x00u);
        mock_gesture_id = 0x11u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(hid_report_count == 2u && hid_report_idxs[0] == 7u);
        assert(hid_reports[0][0] == 0x00u && hid_reports[0][1] == 0x20u);

        /* Invalid Consumer key code (0x7F) safely emits 0 HID reports */
        uint8_t patch_invalid[5] = {0x31u, 32u, 2u, K31_ACTION_CONSUMER, 0x7Fu};
        k31_ota_hook(patch_invalid, sizeof(patch_invalid));
        hid_report_count = 0u;
        mock_gesture_id = 0x11u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u && hid_report_count == 0u);

        /* Independent toggle gating: disabling FLAG_IOS_GESTURES passes iOS gestures untouched while macOS stays active */
        uint8_t mac_only[4] = {0x31u, 5u, 1u, FLAG_MAC_GESTURES};
        k31_ota_hook(mac_only, sizeof(mac_only));
        mock_gesture_id = 0x11u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0x11u && hid_report_count == 0u);
        mock_system_type = 3u;
        mock_gesture_id = 0x11u;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u && hid_report_count == 2u);
    }

    /* 15. 2-Finger Pinch to Zoom (0x09 + 0x0A release): stepped accumulation, direction reversal, custom Screen Zoom & macOS */
    reset_mocks();
    mock_system_type = 4u;
    {
        /* Step 1 (+1): accumulates without prematurely firing */
        mock_gesture_id = 0x09u;
        mock_gesture_x = 0x01u; /* +1 */
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(hid_report_count == 0u && STATE->pinch_accum == 1);

        /* Step 2 (+1 -> total +2): fires Pinch Out (Zoom In = Cmd+= = [0x08, 0x2E]) and resets accum */
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(hid_report_count == 2u && hid_report_idxs[0] == 1u);
        assert(hid_reports[0][0] == 0x08u && hid_reports[0][2] == 0x2Eu);
        assert(memcmp(hid_reports[1], release, sizeof(release)) == 0);
        assert(STATE->last_gid == 0x09u && STATE->last_slot == K31_SLOT_PINCH_OUT && STATE->gesture_count == 1u);
        assert(STATE->pinch_accum == 0);

        /* Direction reversal mid-gesture: +1 followed by -1 resets accum to -1, then -1 fires Pinch In (Cmd+- = [0x08, 0x2D]) */
        mock_gesture_x = 0x01u; /* +1 */
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u && STATE->pinch_accum == 1);
        mock_gesture_x = 0xFFu; /* -1 */
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u && STATE->pinch_accum == -1 && hid_report_count == 2u);
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u && STATE->pinch_accum == 0 && hid_report_count == 4u);
        assert(hid_reports[2][0] == 0x08u && hid_reports[2][2] == 0x2Du);
        assert(STATE->last_slot == K31_SLOT_PINCH_IN && STATE->gesture_count == 2u);

        /* Extreme -128 delta (0x80) does not UBSan overflow and fires cleanly once */
        hid_report_count = 0u;
        mock_gesture_x = 0x80u; /* -128 */
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u && hid_report_count == 2u);
        assert(hid_reports[0][0] == 0x08u && hid_reports[0][2] == 0x2Du);

        /* 0x0A pinch release is swallowed cleanly without overwriting last_gid/last_slot or incrementing gesture_count */
        uint16_t gc_before = STATE->gesture_count;
        mock_gesture_id = 0x0Au;
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u);
        assert(STATE->last_gid == 0x09u && STATE->last_slot == K31_SLOT_PINCH_IN && STATE->gesture_count == gc_before);

        /* Customizing iOS Pinch to Accessibility Screen Zoom (Opt+Cmd+=/Opt+Cmd+- = [0x0C, 0x2E]/[0x0C, 0x2D]) at offset 0x56 (86) */
        uint8_t patch_pinch[7] = {0x31u, 0x56u, 4u, 0x0Cu, 0x2Eu, 0x0Cu, 0x2Du};
        k31_ota_hook(patch_pinch, sizeof(patch_pinch));
        assert(last_reply_op == 0x31u && last_reply_buf[0] == 0x00u);
        hid_report_count = 0u;
        mock_gesture_id = 0x09u;
        mock_gesture_x = 0x02u; /* +2 fires immediately */
        assert(k31_tp_gesture_hook(0x33u, 0x60u, &gid) == 0u && gid == 0u && hid_report_count == 2u);
        assert(hid_reports[0][0] == 0x0Cu && hid_reports[0][2] == 0x2Eu);
    }

    /* 16. iPhone Duo Capacitive Touch Bar (13 printed zones: Esc, F1..F12) */
    reset_mocks();
    mock_system_type = 4u;
    {
        uint8_t press_rep[8] = {0};
        uint8_t rel_rep[8] = {0};

        /* Zone 0 (Esc = 0x29): default emits Escape shortcut [0x00, 0x29] + release, swallows stock release */
        press_rep[2] = 0x29u;
        assert(k31_touchbar_hid_hook(1u, 8u, press_rep) == 0u);
        assert(k31_touchbar_hid_hook(1u, 8u, rel_rep) == 0u);
        assert(hid_report_count == 2u && hid_report_idxs[0] == 1u && hid_reports[0][2] == 0x29u);
        assert(memcmp(hid_reports[1], release, 8u) == 0);
        assert(STATE->last_gid == K31_GID_TOUCHBAR && STATE->last_gsub == 0u && STATE->last_slot == K31_SLOT_TOUCHBAR_BASE);

        /* Zone 1 (F1 = 0x3A): default emits Consumer AC Home (bit 2 -> 0x0004 on idx 7) */
        hid_report_count = 0u;
        press_rep[2] = 0x3Au;
        assert(k31_touchbar_hid_hook(1u, 8u, press_rep) == 0u);
        assert(k31_touchbar_hid_hook(1u, 8u, rel_rep) == 0u);
        assert(hid_report_count == 2u && hid_report_idxs[0] == 7u && hid_reports[0][0] == 0x04u);
        assert(STATE->last_slot == (uint8_t)(K31_SLOT_TOUCHBAR_BASE + 1u));

        /* Zone 2 (F2 = 0x3B): default emits Mouse Button 4 (App Switcher via AssistiveTouch) */
        hid_report_count = 0u;
        mouse_report_count = 0u;
        press_rep[2] = 0x3Bu;
        assert(k31_touchbar_hid_hook(1u, 8u, press_rep) == 0u);
        assert(k31_touchbar_hid_hook(1u, 8u, rel_rep) == 0u);
        assert(hid_report_count == 0u && mouse_report_count == 2u && mouse_reports[0][0] == K31_MOUSE_BTN_4);
        assert(STATE->last_slot == (uint8_t)(K31_SLOT_TOUCHBAR_BASE + 2u));

        /* Zone 12 (F12 = 0x45): default emits Consumer Volume Up (bit 11 -> 0x0800 on idx 7) */
        hid_report_count = 0u;
        press_rep[2] = 0x45u;
        assert(k31_touchbar_hid_hook(1u, 8u, press_rep) == 0u);
        assert(k31_touchbar_hid_hook(1u, 8u, rel_rep) == 0u);
        assert(hid_report_count == 2u && hid_report_idxs[0] == 7u && hid_reports[0][1] == 0x08u);
        assert(STATE->last_slot == (uint8_t)(K31_SLOT_TOUCHBAR_BASE + 12u));

        /* On macOS (REG_SYSTEM_TYPE == 3) or when FLAG_IOS_TOUCHBAR is disabled, F1..F12 pass straight through as raw F-keys
         * while still updating last_slot so Live Gesture Detector detects the tapped Touch Bar key! */
        mock_system_type = 3u;
        hid_report_count = 0u;
        press_rep[2] = 0x3Cu; /* F3 -> zone 3 */
        assert(k31_touchbar_hid_hook(1u, 8u, press_rep) == 0u);
        assert(k31_touchbar_hid_hook(1u, 8u, rel_rep) == 0u);
        assert(hid_report_count == 2u && hid_report_idxs[0] == 1u && hid_reports[0][2] == 0x3Cu);
        assert(memcmp(hid_reports[1], release, 8u) == 0);
        assert(STATE->last_slot == (uint8_t)(K31_SLOT_TOUCHBAR_BASE + 3u));

        mock_system_type = 4u;
        uint8_t disable_tb[4] = {0x31u, 5u, 1u, (uint8_t)(FLAG_DEFAULTS & ~FLAG_IOS_TOUCHBAR)};
        k31_ota_hook(disable_tb, sizeof(disable_tb));
        hid_report_count = 0u;
        press_rep[2] = 0x3Du; /* F4 -> raw 0x3D */
        assert(k31_touchbar_hid_hook(1u, 8u, press_rep) == 0u);
        assert(k31_touchbar_hid_hook(1u, 8u, rel_rep) == 0u);
        assert(hid_report_count == 2u && hid_report_idxs[0] == 1u && hid_reports[0][2] == 0x3Du);
    }
#endif

    printf("ALL HOST TESTS PASSED (K31_STAGE1_ONLY=%d, K31_CONFIG_VERSION=%u, FLAG_DEFAULTS=0x%02X, LAT=%u)\n",
           K31_STAGE1_ONLY, K31_CONFIG_VERSION, FLAG_DEFAULTS, K31_DEFAULT_LATENCY);
    return 0;
}
