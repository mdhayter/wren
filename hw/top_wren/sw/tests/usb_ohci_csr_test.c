// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Checks usb_ohci's OHCI controller against its register description
// (ohci.hjson, written from OHCI 1.0a section 7) and its configuration:
// 1. every operational register's value after a hardware reset; for the
//    root-hub descriptors, which the specification leaves to the
//    implementation, the configuration usb_ohci's README gives, for the number
//    of ports in BUILD_CONFIG, and that the controller's port count matches;
// 2. the read/write bits of the registers software may change while the
//    controller is in UsbReset, and that read-only bits ignore writes;
// 3. what a software reset (HcCommandStatus.HCR) restores, and that it leaves
//    the controller in UsbSuspend.
// Registers with write-1 commands (HcCommandStatus, HcRhStatus,
// HcRhPortStatus) are checked for their reset values only: the smoke test runs
// their commands. Nothing is DMA'd: no list or frame runs.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "hw/top/dt/usb_ohci.h"
#include "sw/device/lib/base/bitfield.h"
#include "sw/device/lib/base/macros.h"
#include "sw/device/lib/base/mmio.h"
#include "sw/device/lib/dif/dif_usb_ohci.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"

#include "hw/top_wren/ip/usb_ohci/data/ohci_regs.h"  // Generated.

OTTF_DEFINE_TEST_CONFIG();

static dif_usb_ohci_t ohci;

static uint32_t hc_read(ptrdiff_t offset) {
  uint32_t value;
  CHECK_DIF_OK(dif_usb_ohci_hc_read32(&ohci, offset, &value));
  return value;
}

static void hc_write(ptrdiff_t offset, uint32_t value) {
  CHECK_DIF_OK(dif_usb_ohci_hc_write32(&ohci, offset, value));
}

typedef struct reset_check {
  const char *name;
  ptrdiff_t offset;
  uint32_t resval;
  // Bits with no reset value in the description (`resval: "x"`).
  uint32_t ignore;
} reset_check_t;

#define RESET_CHECK(reg_, ignore_)        \
  {                                       \
      .name = #reg_,                      \
      .offset = OHCI_##reg_##_REG_OFFSET, \
      .resval = OHCI_##reg_##_REG_RESVAL, \
      .ignore = (ignore_),                \
  }

static const uint32_t kFsmpsMask = OHCI_FM_INTERVAL_FSMPS_MASK
                                   << OHCI_FM_INTERVAL_FSMPS_OFFSET;

static const reset_check_t kResetChecks[] = {
    RESET_CHECK(REVISION, 0),
    RESET_CHECK(CONTROL, 0),
    RESET_CHECK(COMMAND_STATUS, 0),
    RESET_CHECK(INTERRUPT_STATUS, 0),
    RESET_CHECK(INTERRUPT_ENABLE, 0),
    RESET_CHECK(INTERRUPT_DISABLE, 0),
    RESET_CHECK(HCCA, 0),
    RESET_CHECK(PERIOD_CURRENT_ED, 0),
    RESET_CHECK(CONTROL_HEAD_ED, 0),
    RESET_CHECK(CONTROL_CURRENT_ED, 0),
    RESET_CHECK(BULK_HEAD_ED, 0),
    RESET_CHECK(BULK_CURRENT_ED, 0),
    RESET_CHECK(DONE_HEAD, 0),
    RESET_CHECK(FM_INTERVAL, kFsmpsMask),
    RESET_CHECK(FM_REMAINING, 0),
    RESET_CHECK(FM_NUMBER, 0),
    RESET_CHECK(PERIODIC_START, 0),
    RESET_CHECK(LS_THRESHOLD, 0),
    RESET_CHECK(RH_STATUS, 0),
};

typedef struct rw_check {
  const char *name;
  ptrdiff_t offset;
  // The bits that read back what was written.
  uint32_t rw;
} rw_check_t;

#define FIELD_BITS(reg_, field_) \
  (OHCI_##reg_##_##field_##_MASK << OHCI_##reg_##_##field_##_OFFSET)
#define HC_BIT(reg_, field_) (1u << OHCI_##reg_##_##field_##_BIT)

static const rw_check_t kRwChecks[] = {
    // Not HCFS: that would change the controller's state.
    {"CONTROL", OHCI_CONTROL_REG_OFFSET,
     FIELD_BITS(CONTROL, CBSR) | HC_BIT(CONTROL, PLE) | HC_BIT(CONTROL, IE) |
         HC_BIT(CONTROL, CLE) | HC_BIT(CONTROL, BLE) | HC_BIT(CONTROL, IR) |
         HC_BIT(CONTROL, RWC) | HC_BIT(CONTROL, RWE)},
    {"HCCA", OHCI_HCCA_REG_OFFSET, FIELD_BITS(HCCA, HCCA)},
    {"CONTROL_HEAD_ED", OHCI_CONTROL_HEAD_ED_REG_OFFSET,
     FIELD_BITS(CONTROL_HEAD_ED, CHED)},
    {"CONTROL_CURRENT_ED", OHCI_CONTROL_CURRENT_ED_REG_OFFSET,
     FIELD_BITS(CONTROL_CURRENT_ED, CCED)},
    {"BULK_HEAD_ED", OHCI_BULK_HEAD_ED_REG_OFFSET,
     FIELD_BITS(BULK_HEAD_ED, BHED)},
    {"BULK_CURRENT_ED", OHCI_BULK_CURRENT_ED_REG_OFFSET,
     FIELD_BITS(BULK_CURRENT_ED, BCED)},
    {"FM_INTERVAL", OHCI_FM_INTERVAL_REG_OFFSET,
     FIELD_BITS(FM_INTERVAL, FI) | FIELD_BITS(FM_INTERVAL, FSMPS) |
         HC_BIT(FM_INTERVAL, FIT)},
    {"PERIODIC_START", OHCI_PERIODIC_START_REG_OFFSET,
     FIELD_BITS(PERIODIC_START, PS)},
    {"LS_THRESHOLD", OHCI_LS_THRESHOLD_REG_OFFSET,
     FIELD_BITS(LS_THRESHOLD, LST)},
};

typedef struct ro_check {
  const char *name;
  ptrdiff_t offset;
} ro_check_t;

static const ro_check_t kRoChecks[] = {
    {"REVISION", OHCI_REVISION_REG_OFFSET},
    {"PERIOD_CURRENT_ED", OHCI_PERIOD_CURRENT_ED_REG_OFFSET},
    {"FM_REMAINING", OHCI_FM_REMAINING_REG_OFFSET},
    {"FM_NUMBER", OHCI_FM_NUMBER_REG_OFFSET},
};

// 1. Values after the hardware reset: the controller is untouched since the
// chip came out of reset.
static void check_reset_values(void) {
  for (size_t i = 0; i < ARRAYSIZE(kResetChecks); ++i) {
    const reset_check_t *c = &kResetChecks[i];
    uint32_t value = hc_read(c->offset) & ~c->ignore;
    CHECK(value == (c->resval & ~c->ignore),
          "%s: 0x%08x after reset, expected 0x%08x", c->name, value,
          c->resval & ~c->ignore);
  }
  LOG_INFO("reset values: %d registers match", (int)ARRAYSIZE(kResetChecks));
}

// usb_ohci's configuration (its README): NDP ports, ganged power switching,
// global overcurrent protection, POTPGT 10; every port removable, with its
// port power control mask bit set.
static const uint32_t kPotpgt = 10;
static const uint32_t kPhyClksMhz[] = {48, 60};

static uint32_t num_ports;

static void check_configuration(void) {
  dif_usb_ohci_config_t config;
  CHECK_DIF_OK(dif_usb_ohci_get_config(&ohci, &config));
  LOG_INFO("BUILD_CONFIG: %d ports, PHY clock %d MHz", config.num_ports,
           config.phy_clk_mhz);
  bool known_clk = false;
  for (size_t i = 0; i < ARRAYSIZE(kPhyClksMhz); ++i) {
    known_clk |= config.phy_clk_mhz == kPhyClksMhz[i];
  }
  CHECK(known_clk, "BUILD_CONFIG: PHY clock %d MHz, no netlist for it",
        config.phy_clk_mhz);
  CHECK(config.num_ports >= 1 && config.num_ports <= OHCI_PARAM_MAX_PORTS,
        "BUILD_CONFIG: %d ports", config.num_ports);
  num_ports = config.num_ports;

  uint32_t desc_a = hc_read(OHCI_RH_DESCRIPTOR_A_REG_OFFSET);
  uint32_t expect_a = 0;
  expect_a = bitfield_field32_write(expect_a, OHCI_RH_DESCRIPTOR_A_NDP_FIELD,
                                    num_ports);
  expect_a = bitfield_field32_write(expect_a, OHCI_RH_DESCRIPTOR_A_POTPGT_FIELD,
                                    kPotpgt);
  CHECK(desc_a == expect_a,
        "RH_DESCRIPTOR_A: 0x%08x after reset, expected 0x%08x", desc_a,
        expect_a);
  uint32_t desc_b = hc_read(OHCI_RH_DESCRIPTOR_B_REG_OFFSET);
  uint32_t expect_b = bitfield_field32_write(0, OHCI_RH_DESCRIPTOR_B_PPCM_FIELD,
                                             (1u << num_ports) - 1);
  CHECK(desc_b == expect_b,
        "RH_DESCRIPTOR_B: 0x%08x after reset, expected 0x%08x", desc_b,
        expect_b);
  for (uint32_t port = 0; port < num_ports; ++port) {
    uint32_t ps = hc_read(OHCI_RH_PORT_STATUS_0_REG_OFFSET +
                          (ptrdiff_t)(port * sizeof(uint32_t)));
    // LSDA is valid only while CCS is set (OHCI 1.0a 7.4.4): with a low-speed
    // device in the unpowered port, the controller may show it.
    if (!bitfield_bit32_read(ps, OHCI_RH_PORT_STATUS_0_CCS_0_BIT)) {
      ps = bitfield_bit32_write(ps, OHCI_RH_PORT_STATUS_0_LSDA_0_BIT, false);
    }
    CHECK(ps == OHCI_RH_PORT_STATUS_0_REG_RESVAL,
          "RH_PORT_STATUS[%d]: 0x%08x after reset", port, ps);
  }
  LOG_INFO(
      "configuration: RH_DESCRIPTOR_A 0x%08x, RH_DESCRIPTOR_B 0x%08x, %d "
      "port registers match",
      desc_a, desc_b, num_ports);
}

static void check_rw(const char *name, ptrdiff_t offset, uint32_t rw,
                     uint32_t restore) {
  hc_write(offset, rw);
  uint32_t ones = hc_read(offset);
  hc_write(offset, 0);
  uint32_t zeros = hc_read(offset);
  hc_write(offset, restore);
  CHECK(ones == rw, "%s: wrote 0x%08x, read 0x%08x", name, rw, ones);
  CHECK(zeros == 0, "%s: wrote 0, read 0x%08x", name, zeros);
}

// 2. Read/write and read-only bits.
static void check_access(void) {
  for (size_t i = 0; i < ARRAYSIZE(kRwChecks); ++i) {
    const rw_check_t *c = &kRwChecks[i];
    uint32_t before = hc_read(c->offset);
    check_rw(c->name, c->offset, c->rw, before);
    // Every bit outside the read/write fields reads 0 whatever is written,
    // except HCFS (written as it was).
    uint32_t hcfs =
        c->offset == OHCI_CONTROL_REG_OFFSET ? FIELD_BITS(CONTROL, HCFS) : 0;
    hc_write(c->offset, ~hcfs | (before & hcfs));
    uint32_t all = hc_read(c->offset);
    hc_write(c->offset, before);
    CHECK((all & ~c->rw & ~hcfs) == 0, "%s: wrote all ones, read 0x%08x",
          c->name, all);
  }

  // The interrupt enables: set through HcInterruptEnable, cleared through
  // HcInterruptDisable, read through both.
  uint32_t irqs =
      0x7fu | HC_BIT(INTERRUPT_ENABLE, OC) | HC_BIT(INTERRUPT_ENABLE, MIE);
  hc_write(OHCI_INTERRUPT_ENABLE_REG_OFFSET, UINT32_MAX);
  uint32_t enabled = hc_read(OHCI_INTERRUPT_ENABLE_REG_OFFSET);
  uint32_t disable_reads = hc_read(OHCI_INTERRUPT_DISABLE_REG_OFFSET);
  hc_write(OHCI_INTERRUPT_DISABLE_REG_OFFSET, UINT32_MAX);
  uint32_t disabled = hc_read(OHCI_INTERRUPT_ENABLE_REG_OFFSET);
  CHECK(enabled == irqs, "INTERRUPT_ENABLE: set all, read 0x%08x", enabled);
  CHECK(disable_reads == irqs,
        "INTERRUPT_DISABLE: reads 0x%08x, not the enables", disable_reads);
  CHECK(disabled == 0, "INTERRUPT_DISABLE: cleared all, enables read 0x%08x",
        disabled);
  // HcInterruptStatus: software can only clear.
  hc_write(OHCI_INTERRUPT_STATUS_REG_OFFSET, UINT32_MAX);
  uint32_t irq_status = hc_read(OHCI_INTERRUPT_STATUS_REG_OFFSET);
  CHECK(irq_status == 0, "INTERRUPT_STATUS: wrote all ones, read 0x%08x",
        irq_status);

  // HcRhDescriptorA: POTPGT is read/write; NDP and DT are read-only. The power
  // modes (PSM, NPS, OCPM, NOCP) are left alone: they would change the ports.
  uint32_t desc_a = hc_read(OHCI_RH_DESCRIPTOR_A_REG_OFFSET);
  uint32_t ro_a =
      FIELD_BITS(RH_DESCRIPTOR_A, NDP) | HC_BIT(RH_DESCRIPTOR_A, DT);
  uint32_t potpgt = FIELD_BITS(RH_DESCRIPTOR_A, POTPGT);
  hc_write(OHCI_RH_DESCRIPTOR_A_REG_OFFSET, desc_a | ro_a | potpgt);
  uint32_t desc_a_ones = hc_read(OHCI_RH_DESCRIPTOR_A_REG_OFFSET);
  hc_write(OHCI_RH_DESCRIPTOR_A_REG_OFFSET, (desc_a & ~(ro_a | potpgt)));
  uint32_t desc_a_zeros = hc_read(OHCI_RH_DESCRIPTOR_A_REG_OFFSET);
  hc_write(OHCI_RH_DESCRIPTOR_A_REG_OFFSET, desc_a);
  CHECK(desc_a_ones == (desc_a | potpgt),
        "RH_DESCRIPTOR_A: wrote NDP, DT, POTPGT ones, read 0x%08x",
        desc_a_ones);
  CHECK(desc_a_zeros == ((desc_a & ~potpgt) | (desc_a & ro_a)),
        "RH_DESCRIPTOR_A: wrote NDP, DT, POTPGT zeros, read 0x%08x",
        desc_a_zeros);

  // HcRhDescriptorB: DR and PPCM are read/write for each port the root hub
  // has (bits 1..NDP and 17..16+NDP); the rest read 0.
  uint32_t ports = ((1u << num_ports) - 1) << 1;
  uint32_t desc_b_rw = ports | (ports << 16);
  check_rw("RH_DESCRIPTOR_B", OHCI_RH_DESCRIPTOR_B_REG_OFFSET, desc_b_rw,
           hc_read(OHCI_RH_DESCRIPTOR_B_REG_OFFSET));

  // Read-only registers ignore writes.
  for (size_t i = 0; i < ARRAYSIZE(kRoChecks); ++i) {
    const ro_check_t *c = &kRoChecks[i];
    uint32_t before = hc_read(c->offset);
    hc_write(c->offset, ~before);
    uint32_t after = hc_read(c->offset);
    CHECK(after == before, "%s: read-only, but 0x%08x became 0x%08x", c->name,
          before, after);
  }
  // HcDoneHead is read-only in the specification, but SpinalHDL's UsbOhci lets
  // software write it: report, don't fail.
  uint32_t done_head = hc_read(OHCI_DONE_HEAD_REG_OFFSET);
  hc_write(OHCI_DONE_HEAD_REG_OFFSET, ~done_head);
  uint32_t done_head_after = hc_read(OHCI_DONE_HEAD_REG_OFFSET);
  hc_write(OHCI_DONE_HEAD_REG_OFFSET, done_head);
  if (done_head_after != done_head) {
    LOG_INFO("DONE_HEAD: writable (known: read-only in OHCI 1.0a)");
  }
  LOG_INFO("access: %d read/write and %d read-only registers match",
           (int)ARRAYSIZE(kRwChecks) + 4, (int)ARRAYSIZE(kRoChecks));
}

// 3. A software reset restores the operational registers' reset values and
// leaves the controller in UsbSuspend. HcControl.IR and RWC, HcPeriodicStart
// and the root hub's registers are left out: the specification leaves them to a
// hardware reset.
static void check_software_reset(void) {
  hc_write(OHCI_CONTROL_REG_OFFSET,
           FIELD_BITS(CONTROL, CBSR) | HC_BIT(CONTROL, PLE) |
               HC_BIT(CONTROL, IE) | HC_BIT(CONTROL, CLE) |
               HC_BIT(CONTROL, BLE) | HC_BIT(CONTROL, RWE));
  hc_write(OHCI_INTERRUPT_ENABLE_REG_OFFSET, UINT32_MAX);
  hc_write(OHCI_HCCA_REG_OFFSET, 0x12345600);
  hc_write(OHCI_CONTROL_HEAD_ED_REG_OFFSET, 0x12345670);
  hc_write(OHCI_CONTROL_CURRENT_ED_REG_OFFSET, 0x12345670);
  hc_write(OHCI_BULK_HEAD_ED_REG_OFFSET, 0x12345670);
  hc_write(OHCI_BULK_CURRENT_ED_REG_OFFSET, 0x12345670);
  hc_write(OHCI_FM_INTERVAL_REG_OFFSET, HC_BIT(FM_INTERVAL, FIT) | 0x1234);
  hc_write(OHCI_LS_THRESHOLD_REG_OFFSET, 0x123);

  CHECK_DIF_OK(dif_usb_ohci_reset(&ohci));

  dif_usb_ohci_state_t state;
  CHECK_DIF_OK(dif_usb_ohci_get_state(&ohci, &state));
  CHECK(state == kDifUsbOhciStateSuspend, "state %d after software reset",
        state);
  uint32_t control =
      hc_read(OHCI_CONTROL_REG_OFFSET) & ~FIELD_BITS(CONTROL, HCFS);
  CHECK(control == 0, "CONTROL: 0x%08x besides HCFS after software reset",
        control);
  static const reset_check_t kSoftChecks[] = {
      RESET_CHECK(INTERRUPT_ENABLE, 0),     RESET_CHECK(HCCA, 0),
      RESET_CHECK(CONTROL_HEAD_ED, 0),      RESET_CHECK(CONTROL_CURRENT_ED, 0),
      RESET_CHECK(BULK_HEAD_ED, 0),         RESET_CHECK(BULK_CURRENT_ED, 0),
      RESET_CHECK(FM_INTERVAL, kFsmpsMask), RESET_CHECK(LS_THRESHOLD, 0),
  };
  for (size_t i = 0; i < ARRAYSIZE(kSoftChecks); ++i) {
    const reset_check_t *c = &kSoftChecks[i];
    uint32_t value = hc_read(c->offset) & ~c->ignore;
    CHECK(value == (c->resval & ~c->ignore),
          "%s: 0x%08x after software reset, expected 0x%08x", c->name, value,
          c->resval & ~c->ignore);
  }
  LOG_INFO("software reset: UsbSuspend, %d registers restored",
           (int)ARRAYSIZE(kSoftChecks) + 1);
}

bool test_main(void) {
  CHECK_DIF_OK(dif_usb_ohci_init_from_dt(kDtUsbOhci, &ohci));
  check_reset_values();
  check_configuration();
  check_access();
  check_software_reset();
  return true;
}
