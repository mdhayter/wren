// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Copied (and modified) from Mocha's sw/device/tests/usb_ohci/tinyusb_enum.c.

// Enumerates a USB device on usb_ohci with TinyUSB's host stack: waits for a
// device to mount, reads its device descriptor and its manufacturer and product
// strings and its configuration descriptor, and checks that it is a full-speed
// mass storage device (a flash drive) with a well-formed device descriptor. Its
// IDs and strings are logged, not checked, so any flash drive will do. Board
// setup as for usb_ohci_smoketest, with the drive directly on a root port (J7
// on the Genesys 2, either of the PMOD-USBHOST's ports on the Nexys Video).

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "sw/device/lib/runtime/ibex.h"
#include "sw/device/lib/runtime/log.h"
#include "sw/device/lib/testing/test_framework/check.h"
#include "sw/device/lib/testing/test_framework/ottf_main.h"
#include "tusb.h"

OTTF_DEFINE_TEST_CONFIG();

static const uint16_t kLanguageId = 0x0409;  // English (US)
static const uint32_t kTimeoutUsec = 10 * 1000 * 1000;

// Transfer buffers: the controller writes them by DMA (main SRAM).
CFG_TUH_MEM_SECTION CFG_TUH_MEM_ALIGN static tusb_desc_device_t desc_device;
CFG_TUH_MEM_SECTION CFG_TUH_MEM_ALIGN static uint16_t desc_string[64];
// 255 bytes, not 256: the configuration descriptor is asked for with wLength
// the buffer's size, and some devices (a USB 1.1 flash drive, 0c76:0007) answer
// a request for 256 bytes with none, as if they read only wLength's low byte.
// Windows asks for 255 too.
CFG_TUH_MEM_SECTION CFG_TUH_MEM_ALIGN static uint8_t desc_config[255];
static uint16_t desc_config_len;

typedef enum step {
  kStepWaitMount,
  kStepGetDevice,
  kStepGetManufacturer,
  kStepGetProduct,
  kStepGetConfig,
  kStepDone,
  kStepFailed,
} step_t;

static volatile step_t step = kStepWaitMount;
static volatile uint8_t dev_addr;
static volatile bool busy;

void tuh_mount_cb(uint8_t daddr) {
  LOG_INFO("device mounted at address %d", daddr);
  dev_addr = daddr;
  step = kStepGetDevice;
}

void tuh_umount_cb(uint8_t daddr) {
  LOG_INFO("device %d unmounted", daddr);
  step = kStepFailed;
}

// Logs a string descriptor's UTF-16 as ASCII (anything else as '?').
static void log_string(const char *what) {
  uint8_t len = ((const uint8_t *)desc_string)[0];
  char text[64];
  size_t n = 0;
  for (size_t i = 1; i < len / 2 && n < sizeof(text) - 1; ++i) {
    uint16_t c = desc_string[i];
    text[n++] = (c >= 0x20 && c < 0x7f) ? (char)c : '?';
  }
  text[n] = '\0';
  LOG_INFO("%s: \"%s\"", what, text);
}

static void xfer_done(tuh_xfer_t *xfer) {
  busy = false;
  if (xfer->result != XFER_RESULT_SUCCESS) {
    LOG_INFO("transfer failed (result %d) at step %d", xfer->result, step);
    step = kStepFailed;
    return;
  }
  switch (step) {
    case kStepGetDevice:
      LOG_INFO(
          "device descriptor: USB %x, class %d, max packet %d, VID %04x, PID "
          "%04x, release %x, %d configuration(s)",
          desc_device.bcdUSB, desc_device.bDeviceClass,
          desc_device.bMaxPacketSize0, desc_device.idVendor,
          desc_device.idProduct, desc_device.bcdDevice,
          desc_device.bNumConfigurations);
      step = kStepGetManufacturer;
      break;
    case kStepGetManufacturer:
      log_string("manufacturer");
      step = kStepGetProduct;
      break;
    case kStepGetProduct:
      log_string("product");
      step = kStepGetConfig;
      break;
    case kStepGetConfig:
      desc_config_len = (uint16_t)xfer->actual_len;
      LOG_INFO("configuration descriptor: %d bytes", desc_config_len);
      step = kStepDone;
      break;
    default:
      break;
  }
}

// Starts the next request once the previous one has finished.
static bool request(void) {
  if (busy) {
    return true;
  }
  bool ok = true;
  busy = true;
  switch (step) {
    case kStepGetDevice:
      ok = tuh_descriptor_get_device(dev_addr, &desc_device,
                                     sizeof(desc_device), xfer_done, 0);
      break;
    case kStepGetManufacturer:
      if (desc_device.iManufacturer == 0) {
        busy = false;
        step = kStepGetProduct;
        return true;
      }
      ok = tuh_descriptor_get_manufacturer_string(
          dev_addr, kLanguageId, desc_string, sizeof(desc_string), xfer_done,
          0);
      break;
    case kStepGetProduct:
      if (desc_device.iProduct == 0) {
        busy = false;
        step = kStepGetConfig;
        return true;
      }
      ok = tuh_descriptor_get_product_string(dev_addr, kLanguageId, desc_string,
                                             sizeof(desc_string), xfer_done, 0);
      break;
    case kStepGetConfig:
      ok = tuh_descriptor_get_configuration(dev_addr, 0, desc_config,
                                            sizeof(desc_config), xfer_done, 0);
      break;
    default:
      busy = false;
      break;
  }
  if (!ok) {
    busy = false;
  }
  return ok;
}

// Whether the configuration descriptor has an interface of `class_code`.
static bool has_interface_class(uint8_t class_code) {
  size_t offset = 0;
  while (offset + 2 <= desc_config_len) {
    uint8_t len = desc_config[offset];
    if (len < 2 || offset + len > desc_config_len) {
      break;
    }
    if (desc_config[offset + 1] == TUSB_DESC_INTERFACE &&
        len >= sizeof(tusb_desc_interface_t)) {
      const tusb_desc_interface_t *itf =
          (const tusb_desc_interface_t *)&desc_config[offset];
      LOG_INFO("interface %d: class %d, subclass %d, protocol %d",
               itf->bInterfaceNumber, itf->bInterfaceClass,
               itf->bInterfaceSubClass, itf->bInterfaceProtocol);
      if (itf->bInterfaceClass == class_code) {
        return true;
      }
    }
    offset += len;
  }
  return false;
}

bool test_main(void) {
  tusb_rhport_init_t host_init = {.role = TUSB_ROLE_HOST,
                                  .speed = TUSB_SPEED_AUTO};
  CHECK(tusb_init(BOARD_TUH_RHPORT, &host_init), "tusb_init failed");
  LOG_INFO("host started");

  ibex_timeout_t timeout = ibex_timeout_init(kTimeoutUsec);
  while (step != kStepDone && step != kStepFailed) {
    // Polled: service the controller, then let the stack run.
    tuh_int_handler(BOARD_TUH_RHPORT, false);
    tuh_task();
    if (step != kStepWaitMount && !request()) {
      LOG_INFO("request refused at step %d", step);
      step = kStepFailed;
    }
    if (ibex_timeout_check(&timeout)) {
      LOG_INFO("timed out at step %d", step);
      step = kStepFailed;
    }
  }
  CHECK(step == kStepDone, "enumeration failed");
  // A well-formed device descriptor (USB 2.0 9.6.1): its length and type, a
  // control endpoint packet size a full- or low-speed device may have, and at
  // least one configuration.
  uint8_t max_packet = desc_device.bMaxPacketSize0;
  CHECK(desc_device.bLength == sizeof(tusb_desc_device_t) &&
            desc_device.bDescriptorType == TUSB_DESC_DEVICE,
        "device descriptor: length %d, type %d", desc_device.bLength,
        desc_device.bDescriptorType);
  CHECK(max_packet == 8 || max_packet == 16 || max_packet == 32 ||
            max_packet == 64,
        "device descriptor: max packet %d", max_packet);
  CHECK(desc_device.bNumConfigurations >= 1,
        "device descriptor: no configurations");
  tusb_speed_t speed = tuh_speed_get(dev_addr);
  LOG_INFO("speed: %s", speed == TUSB_SPEED_FULL  ? "full"
                        : speed == TUSB_SPEED_LOW ? "low"
                                                  : "other");
  CHECK(speed == TUSB_SPEED_FULL, "device not at full speed (%d)", speed);
  CHECK(has_interface_class(TUSB_CLASS_MSC),
        "no mass storage interface: not a flash drive");
  LOG_INFO("enumerated");
  return true;
}
