#include <stdint.h>

/*
 * K31_MOD_11 — Freestanding Cortex-M0 extension module for Hailuck K31_DEUK_02
 * (PixArt PAR2860QN, flash base 0x10000000, linked at 0x10011200).
 *
 * Zero writable .data/.bss: all mutable state lives in reserved SRAM at
 * 0x20006678 (128 bytes reserved by lowering heap end 0x10009C40 -> 0x20006678).
 *
 * Persistent config (96 bytes, schema v7) is stored in NVRAM offset 0x200 via
 * PixArt's native nvram_read / nvram_write wrappers.
 */

#ifndef K31_STAGE1_ONLY
#define K31_STAGE1_ONLY 0
#endif

#ifdef K31_HOST_TEST
#define K31_STATIC
/* Host-side mock declarations provided by test_k31_mod_host.c */
extern uint8_t  mock_system_type;
extern uint8_t  mock_cur_ch;
extern uint8_t  mock_bat_pct;
extern uint8_t  mock_fn_state;
extern uint8_t  mock_adv_buf[64];
extern uint16_t mock_adv_off;
extern uint8_t  mock_ch_flag;
extern uint16_t mock_led_tmr;
extern const uint8_t *mock_bank_table_ptr;
extern uint8_t  mock_running_bank;
extern uint8_t  mock_state_mem[128];

#define REG_SYSTEM_TYPE      mock_system_type
#define REG_CUR_CH           mock_cur_ch
#define REG_BAT_PCT          mock_bat_pct
#define REG_FN_STATE         mock_fn_state
#define REG_ADV_BUF          mock_adv_buf
#define REG_ADV_OFF          mock_adv_off
#define REG_CH_FLAG          mock_ch_flag
#define REG_LED_TMR          mock_led_tmr
#define REG_BANK_TABLE_PTR   mock_bank_table_ptr
#define REG_RUNNING_BANK     mock_running_bank

extern void     fn_boot_init_orig(uint32_t cb);
extern uint32_t fn_nvram_read(uint32_t off, uint32_t len, void *buf);
extern uint32_t fn_nvram_write(uint32_t off, uint32_t len, void *buf);
extern void     fn_stage_ota_reply(uint8_t op, const void *buf, uint32_t len);
extern uint32_t fn_i2c_read_buf(uint8_t dev, uint8_t reg, uint8_t *out, uint32_t len);
extern uint32_t fn_i2c_read_byte(uint8_t dev, uint8_t reg, uint8_t *out);
extern uint32_t fn_i2c_write_byte(uint8_t dev, uint8_t reg, uint8_t val);
extern uint32_t fn_kbd_report_idx(void);
extern uint32_t fn_hid_send(uint32_t idx, uint32_t len, const void *buf);
extern void     fn_mouse_send(const void *buf6);
extern void     fn_conn_param_update(const uint16_t *params);
extern uint32_t fn_conn_param_get(uint16_t *params);
extern void     fn_gatt_read_reply(uint32_t len, const void *buf);
extern void     fn_adv_set_data(void *a, uint32_t b, void *c, uint32_t d);
extern void     fn_select_channel(uint32_t ch);
extern void     fn_ble_timer_stop(uint32_t id);
extern void     fn_led_set(uint32_t led, uint32_t on);
extern void     fn_led_blink(uint32_t led);
extern void     fn_key_release_orig(uint32_t keycode, void *list);
extern uint32_t fn_ota_verify_commit(uint32_t mode, const uint8_t *ver, uint32_t size, uint32_t sum16);
extern void     fn_mcu_reset(void);
extern uint32_t fn_rom_flash_read(uint32_t addr, uint32_t len, void *dst);
#else
#define K31_STATIC static

/* --- Stock firmware RAM globals (verified in K31_DEUK_02_backup.bin) --- */
#define REG_SYSTEM_TYPE   (*(volatile uint8_t  *)0x200039B1u) /* 0=Win,1=And,2=iPad,3=Mac,4=iPh */
#define REG_CUR_CH        (*(volatile uint8_t  *)0x20003902u) /* 0=Ch1,1=Ch2,2=Ch3 */
#define REG_BAT_PCT       (*(volatile uint8_t  *)0x20003064u)
#define REG_FN_STATE      (*(volatile uint8_t  *)0x20005358u) /* bit 5 (0x20) = Fn held */
#define REG_ADV_BUF       ((uint8_t            *)0x200038CEu)
#define REG_ADV_OFF       (*(volatile uint16_t *)0x200038EEu)
#define REG_CH_FLAG       (*(volatile uint8_t  *)0x20003003u)
#define REG_LED_TMR       (*(volatile uint16_t *)0x200039AAu)

/* --- Stock firmware Thumb functions (bit 0 set for BX/BLX) --- */
typedef void     (*fn_boot_init_t)(uint32_t cb);
typedef uint32_t (*fn_nvram_rw_t)(uint32_t off, uint32_t len, void *buf);
typedef void     (*fn_stage_reply_t)(uint8_t op, const void *buf, uint32_t len);
typedef uint32_t (*fn_i2c_rd_buf_t)(uint8_t dev, uint8_t reg, uint8_t *out, uint32_t len);
typedef uint32_t (*fn_i2c_rd_t)(uint8_t dev, uint8_t reg, uint8_t *out);
typedef uint32_t (*fn_i2c_wr_t)(uint8_t dev, uint8_t reg, uint8_t val);
typedef uint32_t (*fn_kbd_idx_t)(void);
typedef uint32_t (*fn_hid_send_t)(uint32_t idx, uint32_t len, const void *buf);
typedef void     (*fn_mouse_send_t)(const void *buf6);
typedef void     (*fn_conn_param_t)(const uint16_t *params);
typedef uint32_t (*fn_conn_get_t)(uint16_t *params);
typedef void     (*fn_gatt_reply_t)(uint32_t len, const void *buf);
typedef void     (*fn_adv_set_t)(void *a, uint32_t b, void *c, uint32_t d);
typedef void     (*fn_sel_ch_t)(uint32_t ch);
typedef void     (*fn_tmr_stop_t)(uint32_t id);
typedef void     (*fn_led_set_t)(uint32_t led, uint32_t on);
typedef void     (*fn_led_blink_t)(uint32_t led);
typedef void     (*fn_key_rel_t)(uint32_t keycode, void *list);
typedef uint32_t (*fn_ota_commit_t)(uint32_t mode, const uint8_t *ver, uint32_t size, uint32_t sum16);
typedef void     (*fn_mcu_reset_t)(void);
typedef uint32_t (*fn_rom_fread_t)(uint32_t addr, uint32_t len, void *dst);

#define fn_boot_init_orig    ((fn_boot_init_t)   0x100062C5u)
#define fn_nvram_read        ((fn_nvram_rw_t)    0x1000B07Du)
#define fn_nvram_write       ((fn_nvram_rw_t)    0x1000B0B1u)
#define fn_stage_ota_reply   ((fn_stage_reply_t) 0x10004EA5u)
#define fn_i2c_read_buf      ((fn_i2c_rd_buf_t)  0x10007E79u)
#define fn_i2c_read_byte     ((fn_i2c_rd_t)      0x10007E9Du)
#define fn_i2c_write_byte    ((fn_i2c_wr_t)      0x10007EBFu)
#define fn_kbd_report_idx    ((fn_kbd_idx_t)     0x100062AFu)
#define fn_hid_send          ((fn_hid_send_t)    0x10006575u)
#define fn_mouse_send        ((fn_mouse_send_t)  0x1000FA95u)
#define fn_conn_param_update ((fn_conn_param_t)  0x1000ADADu)
#define fn_conn_param_get    ((fn_conn_get_t)    0x1000B05Du) /* current {interval, latency, ...}; stock gives it 8 bytes */
#define fn_gatt_read_reply   ((fn_gatt_reply_t)  0x1000B045u)
#define fn_adv_set_data      ((fn_adv_set_t)     0x1000AB75u)
#define fn_select_channel    ((fn_sel_ch_t)      0x10007099u)
#define fn_ble_timer_stop    ((fn_tmr_stop_t)    0x1000A421u)
#define fn_led_set           ((fn_led_set_t)     0x1000C245u)
#define fn_led_blink         ((fn_led_blink_t)   0x1000C2A9u)
#define fn_key_release_orig  ((fn_key_rel_t)     0x10006FE5u)
#define fn_ota_verify_commit ((fn_ota_commit_t)  0x1000A9B5u)
#define fn_mcu_reset         ((fn_mcu_reset_t)   0x1000B265u)
#define fn_rom_flash_read    ((fn_rom_fread_t)   0x00005359u)

#define REG_BANK_TABLE_PTR   (*(volatile uint32_t *)0x20003A64u)
#define REG_RUNNING_BANK     (*(volatile uint8_t  *)0x20003A5Fu) /* 0x20003A58+7: running bank loaded at boot */
#endif /* K31_HOST_TEST */

/* --- Config & state layout --- */
#define K31_CONFIG_MAGIC     0x4B33314Du /* "K31M" little-endian */
#define K31_CONFIG_VERSION   7u
#define K31_CONFIG_SIZE      96u
#define K31_CONFIG_BODY_LEN  94u
#define K31_CONFIG_PAGES     6u
#define K31_STATUS_PAGE      6u
#define K31_NVRAM_OFFSET     0x200u
#define K31_PINCH_STEP       2
/* iPhone sideways scroll (AC Pan). Measured on hardware: the touchpad sends 5..8 counts per
 * report at any swipe speed (only the report rate changes), so the count itself is just noise.
 * Send a fixed number of units per K31_PAN_THRESHOLD counts, at most once per report.
 * 0 (what every earlier config holds) = default; 0xFF = raw stock passthrough. */
#define K31_PAN_THRESHOLD    5
#define K31_PAN_DEFAULT      2u
#define K31_PAN_MAX          4u
#define K31_PAN_RAW          0xFFu
#define K31_STEP_MAX         4u
#define K31_MAC_STEP_DEFAULT 1u

#define FLAG_MAC_GESTURES    (1u << 0)
#define FLAG_IPHONE_IPAD     (1u << 1) /* Retired: iOS iPhone BLE HID disconnects on 462B iPad map */
#define FLAG_SWAP_ALT_CMD    (1u << 2)
#define FLAG_CH3_ENABLED     (1u << 3)
#define FLAG_IOS_GESTURES    (1u << 4)
#define FLAG_IOS_TOUCHBAR    (1u << 5)
#if K31_STAGE1_ONLY
#define K31_ALLOWED_FLAGS    0u
#define FLAG_DEFAULTS        0u
#define K31_DEFAULT_LATENCY  23u
#define K31_DEFAULT_GAIN_Q4  4u
#else
/* Note: FLAG_IPHONE_IPAD is intentionally excluded from K31_ALLOWED_FLAGS so it
 * cannot be persisted or enabled to cause iOS BLE HID disconnects.
 */
#define K31_ALLOWED_FLAGS    (FLAG_MAC_GESTURES | FLAG_SWAP_ALT_CMD | FLAG_CH3_ENABLED | FLAG_IOS_GESTURES | FLAG_IOS_TOUCHBAR)
#define FLAG_DEFAULTS        (FLAG_MAC_GESTURES | FLAG_SWAP_ALT_CMD | FLAG_CH3_ENABLED | FLAG_IOS_GESTURES | FLAG_IOS_TOUCHBAR)
#define K31_DEFAULT_LATENCY  5u
#define K31_DEFAULT_GAIN_Q4  4u /* 1.00x untouched stock pointer curve by default */
#endif
#define K31_MIN_GAIN_Q4      4u  /* 1.00x (stock pass-through) */
#define K31_MAX_GAIN_Q4      16u /* 4.00x */

/* Gesture slot action encoding:
 *   mod <  0xFE -> standard 8-byte keyboard HID chord [mod, 0, key, 0..0]
 *   mod == 0xFE -> native 8-button Mouse HID Report ID 2 (6-byte report via 0x1000FA94):
 *     key = button bitmask (0x04 = Btn 3/Middle, 0x08 = Btn 4, 0x10 = Btn 5,
 *           0x20 = Btn 6, 0x40 = Btn 7, 0x80 = Btn 8). Bindable in iOS
 *           AssistiveTouch -> Devices -> WirelessKeyboard to App Switcher,
 *           Control Center, Notification Center, or any iOS Shortcut.
 *   mod == 0xFF -> native Consumer Control HID Report ID 3 (idx=7, 16-bit bitmap):
 *     key 0x00..0x0F: pulse bit (1u << key) in stock Consumer descriptor:
 *       0x00 = Eject / Toggle iOS Virtual Keyboard (0x00B8)
 *       0x02 = AC Home (0x0223)
 *       0x03 = Power / Lock (0x0030)
 *       0x04 = AC Search / Spotlight (0x0221)
 *       0x05 = Next Track (0x00B5)
 *       0x06 = Previous Track (0x00B6)
 *       0x07 = Play / Pause (0x00CD)
 *       0x08 = Brightness Up (0x006F)
 *       0x09 = Brightness Down (0x0070)
 *       0x0A = Mute (0x00E2)
 *       0x0B = Volume Up (0x00E9)
 *       0x0C = Volume Down (0x00EA)
 *       0x0D = Apple Globe / Next Keyboard Layout (0x029D)
 */
#define K31_ACTION_MOUSE_BTN    0xFEu
#define K31_ACTION_CONSUMER     0xFFu
#define K31_CONSUMER_REPORT_IDX 7u
#define K31_MOUSE_BTN_3         0x04u
#define K31_MOUSE_BTN_4         0x08u
#define K31_MOUSE_BTN_5         0x10u
#define K31_MOUSE_BTN_6         0x20u
#define K31_MOUSE_BTN_7         0x40u
#define K31_MOUSE_BTN_8         0x80u
#define K31_CONS_BIT_EJECT_KB   0x00u
#define K31_CONS_BIT_HOME       0x02u
#define K31_CONS_BIT_LOCK       0x03u
#define K31_CONS_BIT_SEARCH     0x04u
#define K31_CONS_BIT_NEXT       0x05u
#define K31_CONS_BIT_PREV       0x06u
#define K31_CONS_BIT_PLAY_PAUSE 0x07u
#define K31_CONS_BIT_BRIGHT_UP  0x08u
#define K31_CONS_BIT_BRIGHT_DN  0x09u
#define K31_CONS_BIT_MUTE       0x0Au
#define K31_CONS_BIT_VOL_UP     0x0Bu
#define K31_CONS_BIT_VOL_DN     0x0Cu
#define K31_CONS_BIT_GLOBE      0x0Du

/* Diagnostic slot tags reported in status page byte 11 (last_slot) for Live Gesture Detector */
#define K31_SLOT_NONE           0xFFu
#define K31_SLOT_PINCH_OUT      0x10u
#define K31_SLOT_PINCH_IN       0x11u
#define K31_SLOT_TOUCHBAR_BASE  0x20u /* 0x20..0x2C = Touch Bar zones 0..12 (Esc, F1..F12) */
#define K31_GID_TOUCHBAR        0xF0u

#define K31_STATE_ADDR       0x20006678u
#define K31_BANK_METADATA_SIZE 11u /* 5-byte version, 4-byte size, 2-byte checksum */

typedef struct __attribute__((packed)) {
    uint32_t magic;               /* 0x00: 0x4B33314D */
    uint8_t  version;             /* 0x04: 7 */
    uint8_t  flags;               /* 0x05: bitmask */
    uint8_t  slave_latency;       /* 0x06: 0..23 (default 5) */
    uint8_t  pointer_gain;        /* 0x07: 4..16 in 0.25x steps (default 4 = 1.00x stock) */
    uint8_t  gestures[12][2];     /* 0x08..0x1F: macOS [slot][0=mod, 1=key] */
    uint8_t  ios_gestures[12][2]; /* 0x20..0x37: iPhone Duo / iOS [slot][0=mod, 1=key] */
    uint8_t  ios_touchbar[13][2]; /* 0x38..0x51: iPhone Duo Touch Bar Esc, F1..F12 */
    uint8_t  mac_pinch[2][2];     /* 0x52..0x55: macOS [0=Pinch Out/Zoom In, 1=Pinch In/Zoom Out] */
    uint8_t  ios_pinch[2][2];     /* 0x56..0x59: iOS   [0=Pinch Out/Zoom In, 1=Pinch In/Zoom Out] */
    uint8_t  ios_pan_speed;       /* 0x5A: iPhone sideways scroll, 0=default, 1..4 units per report, 0xFF=raw */
    uint8_t  mac_scroll_step;     /* 0x5B: Mac scroll, both directions, 0=default, 1..4 units per report, 0xFF=raw */
    uint8_t  ios_scroll_step;     /* 0x5C: iPhone up/down scroll, 1..4 units per report, else raw (default) */
    uint8_t  reserved1[1];        /* 0x5D */
    uint16_t crc16;               /* 0x5E..0x5F: CRC-16/CCITT-FALSE over bytes 0..93 */
} K31Config;

typedef struct {
    K31Config cfg;                /* 96 bytes */
    uint8_t   initialized;
    uint8_t   last_gid;
    uint8_t   last_gsub;
    uint8_t   ch3_pressed;
    uint16_t  gesture_count;
    uint8_t   bksp_pressed;
    uint8_t   rollback_pressed;
    uint8_t   rollback_cnt;
    uint8_t   rollback_armed;
    uint8_t   rollback_bank;
    uint8_t   rollback_metadata[K31_BANK_METADATA_SIZE];
    uint8_t   swipe41_latched;
    int8_t    pinch_accum;
    uint8_t   touchbar_intercepted;
    uint8_t   last_slot;
    int8_t    pan_accum;
    uint8_t   mouse_reports;      /* wraps; lets the Mac tool work out the report rate */
    uint8_t   pad[4];
} K31State;

_Static_assert(sizeof(K31Config) == K31_CONFIG_SIZE, "K31Config must be 96 bytes");
_Static_assert(sizeof(K31State) == 128u, "K31State must fit in 128-byte reserved SRAM");

#ifdef K31_HOST_TEST
#define STATE ((K31State *)mock_state_mem)
#else
#define STATE ((K31State *)K31_STATE_ADDR)
#endif

/* Exact 18-byte advertising & GATT name for Channel 3 */
static const char k_name_ch3[] = "WirelessKeyboard 3";

/* --- Tiny freestanding helpers (avoid pulling libgcc/libc calls) --- */
static void k31_zero(void *dst, uint32_t n) {
    uint8_t *d = (uint8_t *)dst;
    for (uint32_t i = 0; i < n; i++) {
        d[i] = 0;
    }
}

static void k31_copy(void *dst, const void *src, uint32_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    for (uint32_t i = 0; i < n; i++) {
        d[i] = s[i];
    }
}

K31_STATIC uint16_t k31_crc16(const uint8_t *data, uint32_t len) {
    uint16_t crc = 0xFFFFu;
    for (uint32_t i = 0; i < len; i++) {
        crc ^= (uint16_t)((uint16_t)data[i] << 8);
        for (uint32_t b = 0; b < 8; b++) {
            if (crc & 0x8000u) {
                crc = (uint16_t)((crc << 1) ^ 0x1021u);
            } else {
                crc = (uint16_t)(crc << 1);
            }
        }
    }
    return crc;
}

K31_STATIC void k31_load_defaults(K31Config *c) {
    k31_zero(c, sizeof(*c));
    c->magic = K31_CONFIG_MAGIC;
    c->version = K31_CONFIG_VERSION;
    c->flags = FLAG_DEFAULTS;
    c->slave_latency = K31_DEFAULT_LATENCY;
    c->pointer_gain = K31_DEFAULT_GAIN_Q4;

    /* --- Default macOS gesture profile (REG_SYSTEM_TYPE == 3) --- */
    /* [0] 0x11: 3F Swipe Up -> Mission Control (Ctrl+Up) */
    c->gestures[0][0]  = 0x01u; c->gestures[0][1]  = 0x52u;
    /* [1] 0x12: 3F Swipe Down -> App Expose (Ctrl+Down) */
    c->gestures[1][0]  = 0x01u; c->gestures[1][1]  = 0x51u;
    /* [2] 0x14: Alt Swipe Left -> Space Left (Ctrl+Left) */
    c->gestures[2][0]  = 0x01u; c->gestures[2][1]  = 0x50u;
    /* [3] 0x13: Alt Swipe Right -> Space Right (Ctrl+Right) */
    c->gestures[3][0]  = 0x01u; c->gestures[3][1]  = 0x4Fu;
    /* [4] 0x1E: 3F Tap A -> Spotlight (Cmd+Space) */
    c->gestures[4][0]  = 0x08u; c->gestures[4][1]  = 0x2Cu;
    /* [5] 0x3F: 3F Tap -> Spotlight (Cmd+Space) */
    c->gestures[5][0]  = 0x08u; c->gestures[5][1]  = 0x2Cu;
    /* [6] Legacy slot retained in stored configs; 0x40 is a release. */
    c->gestures[6][0]  = 0x08u; c->gestures[6][1]  = 0x2Cu;
    /* [7] 0x41-L: 3F Swipe Left (hardware verified!) -> Space Left (Ctrl+Left) */
    c->gestures[7][0]  = 0x01u; c->gestures[7][1]  = 0x50u;
    /* [8] 0x41-R: 3F Swipe Right (hardware verified!) -> Space Right (Ctrl+Right) */
    c->gestures[8][0]  = 0x01u; c->gestures[8][1]  = 0x4Fu;
    /* [9] 0x41-U: Swipe Up -> Mission Control (Ctrl+Up) */
    c->gestures[9][0]  = 0x01u; c->gestures[9][1]  = 0x52u;
    /* [10] 0x41-D: Swipe Down -> App Expose (Ctrl+Down) */
    c->gestures[10][0] = 0x01u; c->gestures[10][1] = 0x51u;
    /* [11] spare */
    c->gestures[11][0] = 0x00u; c->gestures[11][1] = 0x00u;

    /* --- Default iPhone Duo / iOS gesture profile (REG_SYSTEM_TYPE == 4) --- */
    /* [0] 0x11: 3F Swipe Up -> iOS Home Screen (Consumer AC Home 0x0223) */
    c->ios_gestures[0][0]  = K31_ACTION_CONSUMER; c->ios_gestures[0][1]  = K31_CONS_BIT_HOME;
    /* [1] 0x12: 3F Swipe Down -> Spotlight Search (Cmd+Space) */
    c->ios_gestures[1][0]  = 0x08u;               c->ios_gestures[1][1]  = 0x2Cu;
    /* [2] 0x14: Alt Swipe Left -> Back (Cmd+[) */
    c->ios_gestures[2][0]  = 0x08u;               c->ios_gestures[2][1]  = 0x2Fu;
    /* [3] 0x13: Alt Swipe Right -> Forward (Cmd+]) */
    c->ios_gestures[3][0]  = 0x08u;               c->ios_gestures[3][1]  = 0x30u;
    /* [4] 0x1E: 3F Tap A -> Toggle iOS On-Screen Keyboard (Consumer Eject 0x00B8) */
    c->ios_gestures[4][0]  = K31_ACTION_CONSUMER; c->ios_gestures[4][1]  = K31_CONS_BIT_EJECT_KB;
    /* [5] 0x3F: 3F Tap -> Toggle iOS On-Screen Keyboard (Consumer Eject 0x00B8) */
    c->ios_gestures[5][0]  = K31_ACTION_CONSUMER; c->ios_gestures[5][1]  = K31_CONS_BIT_EJECT_KB;
    /* [6] Legacy slot retained in stored configs; 0x40 is a release. */
    c->ios_gestures[6][0]  = K31_ACTION_CONSUMER; c->ios_gestures[6][1]  = K31_CONS_BIT_HOME;
    /* [7] 0x41-L: 3F Swipe Left -> Back (Cmd+[; or map to Mouse Btn 4 for iOS App Switcher) */
    c->ios_gestures[7][0]  = 0x08u;               c->ios_gestures[7][1]  = 0x2Fu;
    /* [8] 0x41-R: 3F Swipe Right -> Forward (Cmd+]; or map to Mouse Btn 5 for iOS Control Center) */
    c->ios_gestures[8][0]  = 0x08u;               c->ios_gestures[8][1]  = 0x30u;
    /* [9] 0x41-U: Swipe Up -> iOS Home Screen (Consumer AC Home 0x0223) */
    c->ios_gestures[9][0]  = K31_ACTION_CONSUMER; c->ios_gestures[9][1]  = K31_CONS_BIT_HOME;
    /* [10] 0x41-D: Swipe Down -> Spotlight Search (Cmd+Space) */
    c->ios_gestures[10][0] = 0x08u;               c->ios_gestures[10][1] = 0x2Cu;
    /* [11] spare */
    c->ios_gestures[11][0] = 0x00u;               c->ios_gestures[11][1] = 0x00u;

    /* --- Default iPhone Duo Capacitive Touch Bar (Esc, F1..F12 on REG_SYSTEM_TYPE == 4) --- */
    /* [0]  Esc -> Escape (0x00, 0x29) */
    c->ios_touchbar[0][0]  = 0x00u;               c->ios_touchbar[0][1]  = 0x29u;
    /* [1]  F1  -> Home Screen (Consumer AC Home 0x0223) */
    c->ios_touchbar[1][0]  = K31_ACTION_CONSUMER; c->ios_touchbar[1][1]  = K31_CONS_BIT_HOME;
    /* [2]  F2  -> App Switcher (AssistiveTouch Mouse Button 4) */
    c->ios_touchbar[2][0]  = K31_ACTION_MOUSE_BTN; c->ios_touchbar[2][1] = K31_MOUSE_BTN_4;
    /* [3]  F3  -> Spotlight Search (Cmd+Space) */
    c->ios_touchbar[3][0]  = 0x08u;               c->ios_touchbar[3][1]  = 0x2Cu;
    /* [4]  F4  -> Brightness Down (Consumer 0x0070) */
    c->ios_touchbar[4][0]  = K31_ACTION_CONSUMER; c->ios_touchbar[4][1]  = K31_CONS_BIT_BRIGHT_DN;
    /* [5]  F5  -> Brightness Up (Consumer 0x006F) */
    c->ios_touchbar[5][0]  = K31_ACTION_CONSUMER; c->ios_touchbar[5][1]  = K31_CONS_BIT_BRIGHT_UP;
    /* [6]  F6  -> Show/Hide Virtual Keyboard (Consumer Eject 0x00B8) */
    c->ios_touchbar[6][0]  = K31_ACTION_CONSUMER; c->ios_touchbar[6][1]  = K31_CONS_BIT_EJECT_KB;
    /* [7]  F7  -> Previous Track (Consumer 0x00B6) */
    c->ios_touchbar[7][0]  = K31_ACTION_CONSUMER; c->ios_touchbar[7][1]  = K31_CONS_BIT_PREV;
    /* [8]  F8  -> Play / Pause (Consumer 0x00CD) */
    c->ios_touchbar[8][0]  = K31_ACTION_CONSUMER; c->ios_touchbar[8][1]  = K31_CONS_BIT_PLAY_PAUSE;
    /* [9]  F9  -> Next Track (Consumer 0x00B5) */
    c->ios_touchbar[9][0]  = K31_ACTION_CONSUMER; c->ios_touchbar[9][1]  = K31_CONS_BIT_NEXT;
    /* [10] F10 -> Mute (Consumer 0x00E2) */
    c->ios_touchbar[10][0] = K31_ACTION_CONSUMER; c->ios_touchbar[10][1] = K31_CONS_BIT_MUTE;
    /* [11] F11 -> Volume Down (Consumer 0x00EA) */
    c->ios_touchbar[11][0] = K31_ACTION_CONSUMER; c->ios_touchbar[11][1] = K31_CONS_BIT_VOL_DN;
    /* [12] F12 -> Volume Up (Consumer 0x00E9) */
    c->ios_touchbar[12][0] = K31_ACTION_CONSUMER; c->ios_touchbar[12][1] = K31_CONS_BIT_VOL_UP;

    /* --- Default 2-Finger Pinch to Zoom (0x09: Pinch Out = Zoom In, Pinch In = Zoom Out) --- */
    /* macOS: Cmd+= (0x08, 0x2E) / Cmd+- (0x08, 0x2D) */
    c->mac_pinch[0][0] = 0x08u; c->mac_pinch[0][1] = 0x2Eu;
    c->mac_pinch[1][0] = 0x08u; c->mac_pinch[1][1] = 0x2Du;
    /* iPhone Duo / iOS: Cmd+= (0x08, 0x2E) / Cmd+- (0x08, 0x2D) (customizable to Opt+Cmd+=/Opt+Cmd+- for Screen Zoom) */
    c->ios_pinch[0][0] = 0x08u; c->ios_pinch[0][1] = 0x2Eu;
    c->ios_pinch[1][0] = 0x08u; c->ios_pinch[1][1] = 0x2Du;

    c->crc16 = k31_crc16((const uint8_t *)c, K31_CONFIG_BODY_LEN);
}

static uint16_t k31_read_u16le(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

K31_STATIC void k31_ensure_init(void) {
    K31State *st = STATE;
    if (st->initialized == 1u) {
        return;
    }
    k31_zero(st, sizeof(*st));
    st->last_slot = K31_SLOT_NONE;
    fn_nvram_read(K31_NVRAM_OFFSET, sizeof(K31Config), &st->cfg);
    const uint8_t *raw = (const uint8_t *)&st->cfg;
    uint8_t ver = st->cfg.version;

    if (st->cfg.magic == K31_CONFIG_MAGIC &&
        ver == K31_CONFIG_VERSION &&
        st->cfg.crc16 == k31_crc16(raw, K31_CONFIG_BODY_LEN)) {
        uint8_t dirty = 0u;
        uint8_t clean_flags = (uint8_t)(st->cfg.flags & K31_ALLOWED_FLAGS);
        if (clean_flags != st->cfg.flags) {
            st->cfg.flags = clean_flags;
            dirty = 1u;
        }
#if K31_STAGE1_ONLY
        if (st->cfg.slave_latency != K31_DEFAULT_LATENCY) {
            st->cfg.slave_latency = K31_DEFAULT_LATENCY;
            dirty = 1u;
        }
        if (st->cfg.pointer_gain != K31_DEFAULT_GAIN_Q4) {
            st->cfg.pointer_gain = K31_DEFAULT_GAIN_Q4;
            dirty = 1u;
        }
#else
        if (st->cfg.slave_latency > 23u) {
            st->cfg.slave_latency = K31_DEFAULT_LATENCY;
            dirty = 1u;
        }
        if (st->cfg.pointer_gain < K31_MIN_GAIN_Q4 || st->cfg.pointer_gain > K31_MAX_GAIN_Q4) {
            st->cfg.pointer_gain = K31_DEFAULT_GAIN_Q4;
            dirty = 1u;
        }
#endif
        if (dirty) {
            st->cfg.crc16 = k31_crc16(raw, K31_CONFIG_BODY_LEN);
        }
    } else if (st->cfg.magic == K31_CONFIG_MAGIC &&
               (ver == 2u || ver == 4u || ver == 5u || ver == 6u) &&
               k31_read_u16le(raw + 62u) == k31_crc16(raw, 62u)) {
        /* Migrate 64-byte v2/v4/v5/v6 user config cleanly to 96-byte v7:
         * preserve saved gesture tables, latency, v6 pointer_gain, and flags (+ enable new iPhone Touch Bar),
         * while populating v7 defaults for ios_touchbar[13] and pinch-to-zoom slots.
         */
        K31Config migrated;
        k31_load_defaults(&migrated);
        k31_copy(migrated.gestures, st->cfg.gestures, sizeof(migrated.gestures));
        if (ver == 2u) {
            /* v2 (07B) had only the macOS table and no iPhone profile. It also had sideways 0x41 swipes
             * on Back/Forward (Cmd+[ / Cmd+]), since moved to Spaces: update those only if unchanged. */
            K31Config fresh;
            k31_load_defaults(&fresh);
            for (uint32_t i = 7u; i <= 8u; i++) {
                if (migrated.gestures[i][0] == 0x08u && migrated.gestures[i][1] == (uint8_t)(0x28u + i)) {
                    k31_copy(migrated.gestures[i], fresh.gestures[i], 2u);
                }
            }
            st->cfg.flags |= FLAG_IOS_GESTURES;
        } else {
            k31_copy(migrated.ios_gestures, st->cfg.ios_gestures, sizeof(migrated.ios_gestures));
        }
        migrated.flags = (uint8_t)((st->cfg.flags | FLAG_IOS_TOUCHBAR) & K31_ALLOWED_FLAGS);
#if K31_STAGE1_ONLY
        migrated.slave_latency = K31_DEFAULT_LATENCY;
        migrated.pointer_gain = K31_DEFAULT_GAIN_Q4;
#else
        migrated.slave_latency = (st->cfg.slave_latency <= 23u) ? st->cfg.slave_latency : K31_DEFAULT_LATENCY;
        migrated.pointer_gain = (ver == 6u && st->cfg.pointer_gain >= K31_MIN_GAIN_Q4 && st->cfg.pointer_gain <= K31_MAX_GAIN_Q4)
                              ? st->cfg.pointer_gain : K31_DEFAULT_GAIN_Q4;
#endif
        migrated.crc16 = k31_crc16((const uint8_t *)&migrated, K31_CONFIG_BODY_LEN);
        k31_copy(&st->cfg, &migrated, sizeof(K31Config));
    } else {
        k31_load_defaults(&st->cfg);
    }
    st->initialized = 1u;
}

static uint32_t k31_read_u32le(const uint8_t *p) {
    return (uint32_t)p[0]
         | ((uint32_t)p[1] << 8)
         | ((uint32_t)p[2] << 16)
         | ((uint32_t)p[3] << 24);
}

static uint32_t k31_read_boot_header(uint8_t *hdr) {
#ifdef K31_HOST_TEST
    if (REG_BANK_TABLE_PTR == 0) {
        return 0u;
    }
    const uint8_t *tbl = REG_BANK_TABLE_PTR;
#else
    uint32_t tbl_addr = REG_BANK_TABLE_PTR;
    if (tbl_addr < 0x10000000u) {
        return 0u;
    }
    const uint8_t *tbl = (const uint8_t *)tbl_addr;
#endif
    uint32_t hdr_addr = k31_read_u32le(tbl + 0x0Au);
#ifndef K31_HOST_TEST
    uint32_t primask = 0u;
    __asm__ volatile("mrs %0, primask\ncpsid i" : "=r"(primask) :: "memory");
#endif
    uint32_t ok = fn_rom_flash_read(hdr_addr, 87u, hdr);
#ifndef K31_HOST_TEST
    __asm__ volatile("msr primask, %0" :: "r"(primask) : "memory");
#endif
    return ok;
}

static const uint8_t *k31_bank_metadata(const uint8_t *hdr, uint8_t bank) {
    return hdr + (bank == 1u ? 76u : 33u);
}

/* Check the recorded selection without calling the ROM commit routine again. */
static uint32_t k31_check_pending_rollback(void) {
    K31State *st = STATE;
    uint8_t hdr[88] __attribute__((aligned(4)));
    if (!st->rollback_armed || k31_read_boot_header(hdr) != 1u || hdr[0] != st->rollback_bank) {
        st->rollback_armed = 0u;
        return 0u;
    }

    const uint8_t *metadata = k31_bank_metadata(hdr, st->rollback_bank);
    for (uint32_t i = 0; i < K31_BANK_METADATA_SIZE; i++) {
        if (metadata[i] != st->rollback_metadata[i]) {
            st->rollback_armed = 0u;
            return 0u;
        }
    }
    return 1u;
}

/* New selections require the boot header to agree with the running bank.
 * Retries use the bank and metadata captured for the verified selection.
 */
K31_STATIC uint32_t k31_commit_other_bank(void) {
    K31State *st = STATE;
    if (st->rollback_armed) {
        return k31_check_pending_rollback();
    }

    uint8_t running_bank = REG_RUNNING_BANK;
    uint8_t hdr[88] __attribute__((aligned(4)));
    if (running_bank > 1u || k31_read_boot_header(hdr) != 1u || hdr[0] != running_bank) {
        return 0u;
    }

    uint8_t target_bank = (uint8_t)(running_bank ^ 1u);
    const uint8_t *metadata = k31_bank_metadata(hdr, target_bank);
    uint32_t size = k31_read_u32le(metadata + 5u);
    uint16_t sum16 = k31_read_u16le(metadata + 9u);
    if (size < 1024u || size > 0x3F000u || fn_ota_verify_commit(0u, metadata, size, sum16) != 1u) {
        return 0u;
    }

    st->rollback_bank = target_bank;
    k31_copy(st->rollback_metadata, metadata, K31_BANK_METADATA_SIZE);
    st->rollback_armed = 1u;
    return k31_check_pending_rollback();
}

static uint32_t k31_take_rollback_reset(void) {
    uint32_t ready = k31_check_pending_rollback();
    STATE->rollback_armed = 0u;
    return ready;
}

static void k31_send_shortcut(uint8_t mod, uint8_t key) {
    uint8_t rep[8];
    k31_zero(rep, 8u);
    rep[0] = mod;
    rep[2] = key;
    uint32_t idx = fn_kbd_report_idx();
    fn_hid_send(idx, 8u, rep);
    k31_zero(rep, 8u);
    fn_hid_send(idx, 8u, rep);
}

static void k31_send_consumer_bit(uint8_t bit_idx) {
    if (bit_idx >= 16u) {
        return;
    }
    uint16_t mask = (uint16_t)(1u << bit_idx);
    uint8_t rep[2];
    rep[0] = (uint8_t)(mask & 0xFFu);
    rep[1] = (uint8_t)((mask >> 8) & 0xFFu);
    fn_hid_send(K31_CONSUMER_REPORT_IDX, 2u, rep);
    rep[0] = 0u;
    rep[1] = 0u;
    fn_hid_send(K31_CONSUMER_REPORT_IDX, 2u, rep);
}

static void k31_send_mouse_button(uint8_t btn_mask) {
    if (btn_mask == 0u) {
        return;
    }
    uint8_t rep[6];
    k31_zero(rep, 6u);
    rep[0] = btn_mask;
    fn_mouse_send(rep);
    rep[0] = 0u;
    fn_mouse_send(rep);
}

static void k31_send_gesture_action(uint8_t mod, uint8_t key) {
    if (mod == K31_ACTION_CONSUMER) {
        if (key < 16u) {
            k31_send_consumer_bit(key);
        }
        return;
    }
    if (mod == K31_ACTION_MOUSE_BTN) {
        k31_send_mouse_button(key);
        return;
    }
    if ((mod | key) != 0u) {
        k31_send_shortcut(mod, key);
    }
}

/* --- Hook 1: Boot init (replaces bl 0x100062C4 at 0x10009ACA) --- */
__attribute__((used))
void k31_boot_init_hook(uint32_t cb) {
    fn_boot_init_orig(cb);
    k31_ensure_init();
}

/* --- Hook 2: Live config and rollback commands 0x30..0x35 on FF01 --- */
__attribute__((used))
void k31_ota_hook(const uint8_t *buf, uint32_t len) {
    if (!buf || len == 0u) {
        return;
    }
    uint8_t op = buf[0];
    if (op < 0x30u || op > 0x35u) {
        /* The stock dispatcher has already handled the command. Retire any
         * custom rollback authorization when a native update can change it.
         */
        if (op == 0x18u || op == 0x25u || op == 0x27u || op == 0x28u) {
            STATE->rollback_armed = 0u;
        }
        return;
    }
    k31_ensure_init();
    K31State *st = STATE;
    uint8_t reply[16];
    k31_zero(reply, 16u);

    if (op == 0x30u) {
        /* Read config pages 0..5 (96 B) or live status page 6 */
        uint8_t page = (len >= 2u) ? buf[1] : 0u;
        if (page < K31_CONFIG_PAGES) {
            const uint8_t *src = (const uint8_t *)&st->cfg + (uint32_t)page * 16u;
            k31_copy(reply, src, 16u);
            fn_stage_ota_reply(0x30u, reply, 16u);
        } else if (page == K31_STATUS_PAGE) {
            reply[0] = K31_CONFIG_VERSION;
            reply[1] = REG_SYSTEM_TYPE;
            reply[2] = REG_CUR_CH;
            reply[3] = REG_BAT_PCT;
            reply[4] = st->last_gid;
            reply[5] = st->last_gsub;
            reply[6] = (uint8_t)(st->gesture_count & 0xFFu);
            reply[7] = (uint8_t)((st->gesture_count >> 8) & 0xFFu);
            reply[8] = st->cfg.flags;
            reply[9] = st->cfg.slave_latency;
            reply[10] = st->cfg.pointer_gain;
            reply[11] = st->last_slot;
            /* Link settings the host actually chose (interval in 1.25 ms units), not the ones requested */
            uint16_t link[4];
            k31_zero(link, sizeof(link));
            fn_conn_param_get(link);
            reply[12] = (uint8_t)(link[0] & 0xFFu);
            reply[13] = (uint8_t)(link[0] >> 8);
            reply[14] = (uint8_t)(link[1] > 0xFFu ? 0xFFu : link[1]);
            reply[15] = st->mouse_reports;
            fn_stage_ota_reply(0x30u, reply, 16u);
        } else {
            reply[0] = 0xFFu;
            fn_stage_ota_reply(0x30u, reply, 1u);
        }
    } else if (op == 0x31u) {
        /* Live RAM config patch: [0x31, off, cnt, data...] */
        if (len >= 3u) {
            uint8_t off = buf[1];
            uint8_t cnt = buf[2];
            if (cnt >= 1u && cnt <= 14u && (uint32_t)off + (uint32_t)cnt <= K31_CONFIG_BODY_LEN &&
                (uint32_t)len >= 3u + (uint32_t)cnt) {
                uint8_t *dst = (uint8_t *)&st->cfg;
                k31_copy(dst + off, buf + 3, cnt);
                st->cfg.magic = K31_CONFIG_MAGIC;
                st->cfg.version = K31_CONFIG_VERSION;
                st->cfg.flags &= (uint8_t)K31_ALLOWED_FLAGS;
#if K31_STAGE1_ONLY
                st->cfg.slave_latency = K31_DEFAULT_LATENCY;
                st->cfg.pointer_gain = K31_DEFAULT_GAIN_Q4;
                st->cfg.crc16 = k31_crc16(dst, K31_CONFIG_BODY_LEN);
#else
                if (st->cfg.slave_latency > 23u) {
                    st->cfg.slave_latency = 23u;
                }
                if (st->cfg.pointer_gain < K31_MIN_GAIN_Q4) {
                    st->cfg.pointer_gain = K31_DEFAULT_GAIN_Q4;
                } else if (st->cfg.pointer_gain > K31_MAX_GAIN_Q4) {
                    st->cfg.pointer_gain = K31_MAX_GAIN_Q4;
                }
                st->cfg.crc16 = k31_crc16(dst, K31_CONFIG_BODY_LEN);
                if (off <= 6u && (uint32_t)off + (uint32_t)cnt > 6u) {
                    uint16_t params[4];
                    params[0] = 6u;
                    params[1] = 6u;
                    params[2] = st->cfg.slave_latency;
                    params[3] = 430u;
                    fn_conn_param_update(params);
                }
#endif
                reply[0] = 0x00u;
                reply[1] = off;
                reply[2] = cnt;
                fn_stage_ota_reply(0x31u, reply, 3u);
            } else {
                reply[0] = 0xFFu;
                fn_stage_ota_reply(0x31u, reply, 1u);
            }
        } else {
            reply[0] = 0xFFu;
            fn_stage_ota_reply(0x31u, reply, 1u);
        }
    } else if (op == 0x32u) {
        /* Persist current RAM config to NVRAM 0x200 */
        st->cfg.magic = K31_CONFIG_MAGIC;
        st->cfg.version = K31_CONFIG_VERSION;
        st->cfg.flags &= (uint8_t)K31_ALLOWED_FLAGS;
#if K31_STAGE1_ONLY
        st->cfg.slave_latency = K31_DEFAULT_LATENCY;
        st->cfg.pointer_gain = K31_DEFAULT_GAIN_Q4;
#endif
        st->cfg.crc16 = k31_crc16((const uint8_t *)&st->cfg, K31_CONFIG_BODY_LEN);
        fn_nvram_write(K31_NVRAM_OFFSET, sizeof(K31Config), &st->cfg);
        reply[0] = 0x00u;
        reply[1] = (uint8_t)(st->cfg.crc16 & 0xFFu);
        reply[2] = (uint8_t)((st->cfg.crc16 >> 8) & 0xFFu);
        fn_stage_ota_reply(0x32u, reply, 3u);
    } else if (op == 0x33u) {
        /* Reset defaults and persist */
        k31_load_defaults(&st->cfg);
        fn_nvram_write(K31_NVRAM_OFFSET, sizeof(K31Config), &st->cfg);
        reply[0] = 0x00u;
        fn_stage_ota_reply(0x33u, reply, 1u);
    } else if (op == 0x34u) {
        /* Switch BLE channel (Stage 1: 0..1 only; Full: 0..2 with ch 2 gated on FLAG_CH3_ENABLED) */
#if K31_STAGE1_ONLY
        if (len >= 2u && buf[1] <= 1u) {
#else
        if (len >= 2u && buf[1] <= 2u &&
            (buf[1] < 2u || (st->cfg.flags & FLAG_CH3_ENABLED) != 0u)) {
#endif
            uint8_t ch = buf[1];
            reply[0] = 0x00u;
            reply[1] = ch;
            fn_stage_ota_reply(0x34u, reply, 2u);
            REG_CH_FLAG = 1u;
            if (ch == 2u) {
                fn_led_set(1u, 1u);
                fn_led_set(2u, 1u);
                REG_LED_TMR = 0xFAu;
            }
            fn_ble_timer_stop(6u);
            fn_select_channel(ch);
        } else {
            reply[0] = 0xFFu;
            fn_stage_ota_reply(0x34u, reply, 1u);
        }
    } else if (op == 0x35u) {
        /* Safety-gated rollback & armed direct reset:
         *   [0x35, 0xA5, 0x5A] -> verify & idempotently commit !running_bank; arms rollback_armed
         *   [0x35, 0x5A, 0xA5] -> recheck and consume the pending selection, then reset
         */
        if (len >= 3u && buf[1] == 0x5Au && buf[2] == 0xA5u) {
            if (k31_take_rollback_reset() == 1u) {
                fn_mcu_reset();
                return;
            }
            reply[0] = 0xFFu;
            fn_stage_ota_reply(0x35u, reply, 1u);
            return;
        }
        if (len >= 3u && buf[1] == 0xA5u && buf[2] == 0x5Au && k31_commit_other_bank() == 1u) {
            reply[0] = 0x00u;
        } else {
            st->rollback_armed = 0u;
            reply[0] = 0xFFu;
        }
        fn_stage_ota_reply(0x35u, reply, 1u);
    }
}

#ifndef K31_HOST_TEST
/* Naked entry stub called from 0x10009D76 where r4=buf, r5=len.
 * Stock caller frame at 0x10009C50 is 8-byte aligned (40 B).
 * Push 6 registers (24 B) to preserve AAPCS 8-byte stack alignment into C.
 */
__attribute__((naked, used))
void k31_ota_entry(void) {
    __asm__ volatile(
        "push {r0, r1, r2, r3, r4, lr}\n"
        "mov  r0, r4\n"
        "mov  r1, r5\n"
        "bl   k31_ota_hook\n"
        "pop  {r0, r1, r2, r3, r4, pc}\n"
    );
}
#endif

/* --- Optional mouse report pointer speed scaling (replaces bl 0x1000FA94 at 0x1000E330) ---
 * At default pointer_gain == 4 (1.00x), passes rep6 straight to fn_mouse_send untouched.
 */
static int16_t k31_scale_axis(int16_t d, uint32_t gain_q4) {
    if (d == 0) {
        return 0;
    }
    int32_t mag = (d < 0) ? -(int32_t)d : (int32_t)d;
    int32_t scaled = (mag * (int32_t)gain_q4 + 2) >> 2;
    if (scaled == 0) {
        scaled = 1;
    } else if (scaled > 2047) {
        scaled = 2047;
    }
    return (d < 0) ? (int16_t)(-scaled) : (int16_t)scaled;
}

/* Stock copies the touchpad's sideways count straight into AC Pan. iOS turns that into jerky
 * motion and skipped Home Screen pages, so send even steps instead. Counts beyond the threshold
 * are dropped, not queued, so scrolling stops with the fingers.
 */
static uint8_t k31_smooth_pan(uint8_t raw) {
    K31State *st = STATE;
    uint8_t speed = st->cfg.ios_pan_speed;
    if (speed == K31_PAN_RAW) {
        return raw;
    }
    if (speed == 0u || speed > K31_PAN_MAX) {
        speed = K31_PAN_DEFAULT;
    }
    int32_t d = (int32_t)(int8_t)raw;
    int32_t acc = (int32_t)st->pan_accum;
    if ((d > 0 && acc < 0) || (d < 0 && acc > 0)) {
        acc = 0; /* direction change */
    }
    acc += d;
    int32_t out = 0;
    if (acc >= K31_PAN_THRESHOLD) {
        out = (int32_t)speed;
        acc = 0;
    } else if (acc <= -K31_PAN_THRESHOLD) {
        out = -(int32_t)speed;
        acc = 0;
    }
    st->pan_accum = (int8_t)acc;
    return (uint8_t)(int8_t)out;
}

/* macOS accelerates wheel counts by their rate, so the touchpad's lumps of 2..4 (vertical) and 5..8
 * (sideways) counts turn similar swipes into anything from 4 to 57 lines. Send one even step instead. */
static uint8_t k31_even_step(uint8_t raw, uint8_t step) {
    if (raw == 0u || step == 0u || step > K31_STEP_MAX) {
        return raw;
    }
    return (raw & 0x80u) ? (uint8_t)(0u - step) : step;
}

__attribute__((used))
void k31_mouse_report_hook(uint8_t *rep6) {
    if (!rep6) {
        return;
    }
    k31_ensure_init();
    uint8_t gain = STATE->cfg.pointer_gain;
    if (gain > K31_MIN_GAIN_Q4) {
        int16_t dx = (int16_t)((uint16_t)rep6[1] | ((uint16_t)(rep6[2] & 0x0Fu) << 8));
        if (dx & 0x0800) {
            dx = (int16_t)((uint16_t)dx | 0xF000u);
        }
        int16_t dy = (int16_t)(((uint16_t)rep6[2] >> 4) | ((uint16_t)rep6[3] << 4));
        if (dy & 0x0800) {
            dy = (int16_t)((uint16_t)dy | 0xF000u);
        }
        if (dx != 0 || dy != 0) {
            int16_t sx = k31_scale_axis(dx, gain);
            int16_t sy = k31_scale_axis(dy, gain);
            uint16_t ux = (uint16_t)sx & 0x0FFFu;
            uint16_t uy = (uint16_t)sy & 0x0FFFu;
            rep6[1] = (uint8_t)(ux & 0xFFu);
            rep6[2] = (uint8_t)(((ux >> 8) & 0x0Fu) | ((uy & 0x0Fu) << 4));
            rep6[3] = (uint8_t)((uy >> 4) & 0xFFu);
        }
    }
    if (rep6[5] != 0u && REG_SYSTEM_TYPE == 4u) {
        rep6[5] = k31_smooth_pan(rep6[5]);
    }
    if (REG_SYSTEM_TYPE == 3u) {
        uint8_t step = STATE->cfg.mac_scroll_step;
        if (step == 0u) {
            step = K31_MAC_STEP_DEFAULT;
        }
        rep6[4] = k31_even_step(rep6[4], step);
        rep6[5] = k31_even_step(rep6[5], step);
    } else if (REG_SYSTEM_TYPE == 4u) {
        rep6[4] = k31_even_step(rep6[4], STATE->cfg.ios_scroll_step);
    }
    STATE->mouse_reports++;
    fn_mouse_send(rep6);
}

/* --- Capacitive Touch Bar hook (13 printed zones: Esc, F1..F12 in 0x1000D38C) ---
 * Intercepts the 26 press/release fn_hid_send calls at 0x1000D498..0x1000DB2C.
 * On iPhone Duo / iOS (REG_SYSTEM_TYPE == 4) with FLAG_IOS_TOUCHBAR enabled,
 * remaps each capacitive zone to K31's full action engine (Consumer 0xFF,
 * 8-Button AssistiveTouch Mouse 0xFE, or Keyboard Shortcut [mod, key]).
 * Also records Touch Bar taps in last_gid (0xF0) / last_gsub (0..12) / last_slot (0x20..0x2C)
 * so K31 Studio's Live Gesture Detector highlights tapped Touch Bar zones immediately.
 */
__attribute__((used))
uint32_t k31_touchbar_hid_hook(uint32_t idx, uint32_t len, const uint8_t *buf) {
    k31_ensure_init();
    K31State *st = STATE;
    if (buf && len == 8u) {
        uint8_t keycode = buf[2];
        if (keycode != 0u) {
            int zone = -1;
            if (keycode == 0x29u) {
                zone = 0; /* Esc */
            } else if (keycode >= 0x3Au && keycode <= 0x45u) {
                zone = 1 + (int)(keycode - 0x3Au); /* F1..F12 */
            }
            if (zone >= 0 && zone < 13) {
                st->last_gid = K31_GID_TOUCHBAR;
                st->last_gsub = (uint8_t)zone;
                st->last_slot = (uint8_t)(K31_SLOT_TOUCHBAR_BASE + (uint8_t)zone);
                st->gesture_count = (uint16_t)(st->gesture_count + 1u);
                if (REG_SYSTEM_TYPE == 4u && (st->cfg.flags & FLAG_IOS_TOUCHBAR) != 0u) {
                    st->touchbar_intercepted = 1u;
                    k31_send_gesture_action(
                        st->cfg.ios_touchbar[zone][0],
                        st->cfg.ios_touchbar[zone][1]
                    );
                    return 0u;
                }
            }
            st->touchbar_intercepted = 0u;
        } else if (st->touchbar_intercepted != 0u) {
            st->touchbar_intercepted = 0u;
            return 0u;
        }
    }
    return fn_hid_send(idx, len, buf);
}

/* --- Hook 3: macOS & iPhone Duo touchpad gesture handler (replaces bl 0x10007E9C at 0x1000DC2E) --- */
__attribute__((used))
uint32_t k31_tp_gesture_hook(uint8_t dev, uint8_t reg, uint8_t *out_gid) {
    uint32_t rc = fn_i2c_read_byte(dev, reg, out_gid);
    if (rc != 0u || !out_gid) {
        return rc;
    }
    uint8_t gid = *out_gid;
    if (gid == 0u) {
        return 0u;
    }

    k31_ensure_init();
    K31State *st = STATE;
    uint8_t sys = REG_SYSTEM_TYPE;

    /* Any non-0x41 event immediately unlatches 0x41; any non-0x09 event resets pinch_accum.
     * Normal 1F/2F pointer, tap-to-click (0x0B/0x0C), and scroll (0x07/0x08) packets are NEVER blocked!
     */
    if (gid != 0x41u) {
        st->swipe41_latched = 0u;
    }
    if (gid != 0x09u) {
        st->pinch_accum = 0;
    }
    /* A diagonal scroll interleaves 0x07 (vertical) with 0x08 (sideways). */
    if (gid != 0x07u && gid != 0x08u) {
        st->pan_accum = 0;
    }

    /* Release packets (0x0A after 0x09 pinch, 0x40 after 0x3F tap, 0x42 after 0x41 swipe):
     * Do NOT clobber last_gid/last_gsub/last_slot or increment gesture_count.
     * Swallow 0x0A when macOS/iOS custom pinch handled 0x09, and swallow 0x40/0x42 on iPhone
     * so stock does not emit redundant zero keyboard reports from 0x20003102.
     */
    if (gid == 0x0Au || gid == 0x40u || gid == 0x42u) {
        if ((sys == 4u && (st->cfg.flags & FLAG_IOS_GESTURES) != 0u) ||
            (gid == 0x0Au && sys == 3u && (st->cfg.flags & FLAG_MAC_GESTURES) != 0u)) {
            *out_gid = 0u;
        }
        return 0u;
    }

    const uint8_t (*table)[2] = 0;
    const uint8_t (*pinch_table)[2] = 0;
    if (sys == 3u && (st->cfg.flags & FLAG_MAC_GESTURES) != 0u) {
        table = (const uint8_t (*)[2])st->cfg.gestures;
        pinch_table = (const uint8_t (*)[2])st->cfg.mac_pinch;
    } else if (sys == 4u && (st->cfg.flags & FLAG_IOS_GESTURES) != 0u) {
        table = (const uint8_t (*)[2])st->cfg.ios_gestures;
        pinch_table = (const uint8_t (*)[2])st->cfg.ios_pinch;
    } else {
        st->last_gid = gid;
        st->last_gsub = 0u;
        st->last_slot = K31_SLOT_NONE;
        st->gesture_count = (uint16_t)(st->gesture_count + 1u);
        return 0u;
    }

    /* 2-Finger Pinch to Zoom (0x09):
     * Replaces stock's broken held RGUI + Keypad +/- (0x57/0x56) with stepped, direction-aware
     * pulses from mac_pinch / ios_pinch (default Cmd+= / Cmd+-, customizable to Opt+Cmd+=/Opt+Cmd+-
     * for iOS Accessibility Screen Zoom or Mouse Buttons for AssistiveTouch).
     */
    if (gid == 0x09u) {
        uint8_t sub = 0u;
        if (fn_i2c_read_byte(0x33u, 0x62u, &sub) == 0u) {
            int16_t d = (int16_t)(int8_t)sub;
            if ((d > 0 && st->pinch_accum < 0) || (d < 0 && st->pinch_accum > 0)) {
                st->pinch_accum = 0;
            }
            int16_t acc = (int16_t)st->pinch_accum + d;
            if (acc >= (int16_t)K31_PINCH_STEP) {
                st->pinch_accum = 0;
                st->last_gid = 0x09u;
                st->last_gsub = sub;
                st->last_slot = K31_SLOT_PINCH_OUT;
                st->gesture_count = (uint16_t)(st->gesture_count + 1u);
                k31_send_gesture_action(pinch_table[0][0], pinch_table[0][1]);
            } else if (acc <= -(int16_t)K31_PINCH_STEP) {
                st->pinch_accum = 0;
                st->last_gid = 0x09u;
                st->last_gsub = sub;
                st->last_slot = K31_SLOT_PINCH_IN;
                st->gesture_count = (uint16_t)(st->gesture_count + 1u);
                k31_send_gesture_action(pinch_table[1][0], pinch_table[1][1]);
            } else {
                st->pinch_accum = (int8_t)acc;
            }
        }
        *out_gid = 0u;
        return 0u;
    }

    /* Pure event-driven single-fire latch for continuous 0x41 swipe packets:
     * Fires immediately on the first 0x41 packet of a swipe and swallows
     * trailing 0x41 ticks until 0x42 (or any other touchpad event) unlatches it.
     */
    if (gid == 0x41u) {
        uint8_t xy[4] = {0u, 0u, 0u, 0u};
        uint32_t ok = (fn_i2c_read_buf(0x33u, 0x62u, xy, 4u) == 0u) ? 1u : 0u;
        if (st->swipe41_latched != 0u) {
            *out_gid = 0u;
            return 0u;
        }
        int slot = -1;
        uint8_t gsub = 0u;
        if (ok) {
            int8_t dx = (int8_t)xy[0];
            int8_t dy = (int8_t)xy[2];
            uint8_t ax = (dx < 0) ? (uint8_t)(-(int)dx) : (uint8_t)dx;
            uint8_t ay = (dy < 0) ? (uint8_t)(-(int)dy) : (uint8_t)dy;
            if (ax != 0u && ax >= ay) {
                gsub = xy[0];
                slot = (dx < 0) ? 7 : 8;   /* 3F Left / Right */
            } else if (ay != 0u) {
                gsub = xy[2];
                slot = (dy < 0) ? 9 : 10;  /* Swipe Up / Down */
            }
        }
        if (slot >= 0) {
            st->last_gid = gid;
            st->last_gsub = gsub;
            st->last_slot = (uint8_t)slot;
            st->gesture_count = (uint16_t)(st->gesture_count + 1u);
            st->swipe41_latched = 1u;
            k31_send_gesture_action(table[slot][0], table[slot][1]);
            *out_gid = 0u;
        }
        return 0u;
    }

    int slot = -1;
    uint8_t sub = 0u;
    if (gid == 0x11u) {
        slot = 0;
        fn_i2c_read_byte(0x33u, 0x62u, &sub);
    } else if (gid == 0x12u) {
        slot = 1;
        fn_i2c_read_byte(0x33u, 0x62u, &sub);
    } else if (gid == 0x14u) {
        slot = 2;
        fn_i2c_read_byte(0x33u, 0x62u, &sub);
    } else if (gid == 0x13u) {
        slot = 3;
        fn_i2c_read_byte(0x33u, 0x62u, &sub);
    } else if (gid == 0x1Eu) {
        slot = 4;
    } else if (gid == 0x3Fu) {
        slot = 5;
        fn_i2c_read_byte(0x33u, 0x62u, &sub);
    }

    st->last_gid = gid;
    st->last_gsub = sub;
    st->last_slot = (slot >= 0) ? (uint8_t)slot : K31_SLOT_NONE;
    st->gesture_count = (uint16_t)(st->gesture_count + 1u);

    if (slot >= 0) {
        k31_send_gesture_action(table[slot][0], table[slot][1]);
        *out_gid = 0u;
    }
    return 0u;
}

/* --- Hook 4: Keep iPhone in standard mouse+gesture mode (0x59) so iOS BLE HID never disconnects --- */
__attribute__((used))
uint32_t k31_iphone_os_hook(uint8_t dev, uint8_t reg, uint8_t val) {
    k31_ensure_init();
    return fn_i2c_write_byte(dev, reg, val);
}

/* --- Hook 5: Auto Option/Cmd swap on physical keyboard reports --- */
__attribute__((used))
uint32_t k31_send_kbd_report(uint32_t idx, uint32_t len, const uint8_t *buf) {
    k31_ensure_init();
    uint8_t sys = REG_SYSTEM_TYPE;
    if (buf && len == 8u && (STATE->cfg.flags & FLAG_SWAP_ALT_CMD) != 0u &&
        (sys == 2u || sys == 3u || sys == 4u)) {
        uint8_t tmp[8];
        k31_copy(tmp, buf, 8u);
        uint8_t m = tmp[0];
        uint8_t nm = (uint8_t)(m & ~0xCCu); /* clear bits 2,3,6,7 */
        if (m & 0x04u) nm |= 0x08u; /* LAlt -> LGUI */
        if (m & 0x08u) nm |= 0x04u; /* LGUI -> LAlt */
        if (m & 0x40u) nm |= 0x80u; /* RAlt -> RGUI */
        if (m & 0x80u) nm |= 0x40u; /* RGUI -> RAlt */
        tmp[0] = nm;
        return fn_hid_send(idx, len, tmp);
    }
    return fn_hid_send(idx, len, buf);
}

/* --- Hook 6: Live BLE slave latency --- */
__attribute__((used))
void k31_conn_param_hook(const uint16_t *params) {
    if (!params) {
        return;
    }
    k31_ensure_init();
    uint16_t p[4];
    k31_copy(p, params, 8u);
    uint8_t lat = STATE->cfg.slave_latency;
    if (lat > 23u) lat = 23u;
    p[2] = lat;
    fn_conn_param_update(p);
}

__attribute__((used))
void k31_gatt_2a04_hook(uint32_t len, uint8_t *buf) {
    k31_ensure_init();
    if (len == 8u && buf) {
        uint8_t lat = STATE->cfg.slave_latency;
        if (lat > 23u) lat = 23u;
        buf[4] = lat;
        buf[5] = 0u;
    }
    fn_gatt_read_reply(len, buf);
}

/* --- Hook 7: Channel 3 ("WirelessKeyboard 3" + Fn+Q) --- */
__attribute__((used))
void k31_gatt_name_hook(uint32_t len, uint8_t *buf) {
    k31_ensure_init();
    if (REG_CUR_CH == 2u && len >= 18u && buf) {
        k31_copy(buf, k_name_ch3, 18u);
    }
    fn_gatt_read_reply(len, buf);
}

__attribute__((used))
void k31_adv_name_hook(void *a, uint32_t b, void *c, uint32_t d) {
    k31_ensure_init();
    if (REG_CUR_CH == 2u) {
        uint8_t *dst = REG_ADV_BUF + REG_ADV_OFF + 2u;
        k31_copy(dst, k_name_ch3, 18u);
    }
    fn_adv_set_data(a, b, c, d);
}

/* --- Hook 8: Key release debounce reset (replaces bl 0x10006FE4 at 0x10008056) --- */
__attribute__((used))
void k31_key_release_hook(uint32_t keycode, void *list) {
    k31_ensure_init();
    K31State *st = STATE;
    if (keycode == 0x14u) {
        st->ch3_pressed = 0u;
    } else if (keycode == 0x2Bu) {
        st->bksp_pressed = 0u;
    } else if (keycode == 0x15u) {
        st->rollback_pressed = 0u;
    }
    fn_key_release_orig(keycode, list);
}

__attribute__((used))
uint32_t k31_normal_key_hook(uint32_t keycode, uint8_t *r7p) {
    k31_ensure_init();
    K31State *st = STATE;
    uint8_t fn_held = (uint8_t)((REG_FN_STATE & 0x20u) != 0u);
    if (!fn_held) {
        st->ch3_pressed = 0u;
        st->bksp_pressed = 0u;
        st->rollback_pressed = 0u;
        st->rollback_cnt = 0u;
    }

    if (fn_held && keycode == 0x2Bu) {
        /* Fn + Tab: hardware config reset to defaults (persists to NVRAM) */
        st->rollback_cnt = 0u;
        if (st->bksp_pressed == 0u) {
            st->bksp_pressed = 1u;
            k31_load_defaults(&st->cfg);
            fn_nvram_write(K31_NVRAM_OFFSET, sizeof(K31Config), &st->cfg);
            fn_led_set(1u, 1u);
            fn_led_set(2u, 1u);
            REG_LED_TMR = 0xFAu;
        }
        return 1u; /* suppress Tab */
    }

    if (fn_held && keycode == 0x15u) {
        /* Fn + R tapped 5x: hardware instant rollback to previous firmware bank */
        if (st->rollback_pressed == 0u) {
            st->rollback_pressed = 1u;
            st->rollback_cnt = (uint8_t)(st->rollback_cnt + 1u);
            fn_led_set(1u, 1u);
            REG_LED_TMR = 0xFAu;
            if (st->rollback_cnt >= 5u) {
                st->rollback_cnt = 0u;
                if (k31_commit_other_bank() == 1u && k31_take_rollback_reset() == 1u) {
                    fn_led_set(1u, 1u);
                    fn_led_set(2u, 1u);
                    fn_mcu_reset();
                }
            }
        }
        return 1u; /* suppress 'r' */
    }

    st->rollback_cnt = 0u;

#if !K31_STAGE1_ONLY
    if ((st->cfg.flags & FLAG_CH3_ENABLED) != 0u && fn_held && keycode == 0x14u) {
        REG_CH_FLAG = 1u;
        if (st->ch3_pressed == 0u) {
            st->ch3_pressed = 1u;
            fn_led_set(1u, 1u);
            fn_led_set(2u, 1u);
            REG_LED_TMR = 0xFAu;
            fn_ble_timer_stop(6u);
            fn_select_channel(2u);
        }
        return 1u; /* suppress 'q' keypress */
    }
#endif
    r7p[3] = 1u; /* original: movs r0, #1; strb r0, [r7, #3] */
    return 0u;
}

#ifndef K31_HOST_TEST
/*
 * Naked stub hooked at 0x1000BECC (replaces movs r0,#1; strb r0,[r7,#3]).
 * Stock caller frame at 0x1000B5F8 is 8-byte aligned (64 B).
 * Push 6 registers (24 B) to preserve AAPCS 8-byte stack alignment into C.
 * Returns 0 -> resumes at 0x1000BED0 (normal key emission).
 * Returns 1 -> skips emitting 'q' and branches to 0x1000BEE2.
 */
__attribute__((naked, used))
void k31_fn_q_entry(void) {
    __asm__ volatile(
        "push {r0, r1, r2, r3, r4, lr}\n"
        "mov  r0, r4\n"
        "mov  r1, r7\n"
        "bl   k31_normal_key_hook\n"
        "cmp  r0, #0\n"
        "bne  1f\n"
        "pop  {r0, r1, r2, r3, r4, pc}\n"
        "1:\n"
        "pop  {r0, r1, r2, r3, r4}\n"
        "add  sp, #4\n"
        "ldr  r0, =0x1000BEE3\n"
        "bx   r0\n"
    );
}
#endif
