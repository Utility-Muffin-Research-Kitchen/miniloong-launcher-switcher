SHELL := /bin/bash

BUILD ?= build
SD_DIR := $(BUILD)/sd

# Launcher payload location. The workspace orchestrator assembles the payload
# (build Jawaka + gather Catastrophe/RetroArch/cores) and points BUNDLE_ROOT at
# it; standalone use defaults to this repo's build/package.
BUNDLE_ROOT ?= $(BUILD)/package
SYSTEM_DIR := $(BUNDLE_ROOT)/.system/leaf
PLATFORM_ID ?= mlp1
PLATFORM_DIR := $(SYSTEM_DIR)/platforms/$(PLATFORM_ID)
BUNDLE_DIR := $(PLATFORM_DIR)/launcher

.PHONY: help sd-payload sd-payload-marked \
        runtime-env-fixtures release-version-test mount-stub-test storage-repair-test power-transition-test stock-handoff-test pulseaudio-supervisor-test shutdown-pause-test compositor-card-test wifi-resume-test usb-adb-test rk817-save-test \
        bundled-themes-test boot-animation-test \
        adb-install-wrapper adb-uninstall-wrapper \
        adb-stage-sd-bundle adb-stage-sd-bundle-no-marker \
        adb-enable-marker adb-disable-marker adb-restart-loong adb-tail-logs \
        clean

help:
	@echo "miniloong-launcher-switcher — MLP1 Leaf init-hook mechanism."
	@echo "Consumes an assembled launcher payload (BUNDLE_ROOT=$(BUNDLE_ROOT))."
	@echo ""
	@echo "  make sd-payload [BUNDLE_ROOT=<dir>]    generate the SD OTA install payload"
	@echo "  make sd-payload-marked                 ... with the activation marker"
	@echo "  make adb-stage-sd-bundle               stage payload to device + enable marker"
	@echo "  make adb-stage-sd-bundle-no-marker     stage without activating"
	@echo "  make adb-enable-marker | adb-disable-marker"
	@echo "  make adb-restart-loong | adb-tail-logs"
	@echo "  make adb-install-wrapper | adb-uninstall-wrapper  compatibility aliases for init-hook install/remove"
	@echo "  make runtime-env-fixtures              validate configured dual-source exports"
	@echo "  make release-version-test              validate release id/version separation"
	@echo "  make mount-stub-test                    validate immutable rootfs mount stubs"
	@echo "  make storage-repair-test                validate SD repair requests, holds and boot runner"
	@echo "  make leftover-ledd-test                 validate no orphaned LED engine keeps a card open"
	@echo "  make wifi-resume-test                   validate Wi-Fi recovery and worker cleanup"
	@echo "  make pulseaudio-supervisor-test         validate PulseAudio is restarted and stopped cleanly"
	@echo "  make bundled-themes-test                validate shipped themes reach the card"
	@echo "  make boot-animation-test                validate uninstall restores the stock boot animation"
	@echo "  make compositor-card-test               validate Weston never keeps an SD card from closing"
	@echo "  make usb-adb-test                       validate the ADB pin and USB gadget start at boot"
	@echo "  make rk817-save-test                    validate the RK817 POWER_EN_SAVE clear at boot"
	@echo ""
	@echo "Payload assembly and ADB staging live in Leaf: 'make -C ../Leaf stage-jawaka'."

runtime-env-fixtures:
	@tools/runtime-env-fixtures.sh

release-version-test:
	@python3 tests/test_release_version.py

rk817-save-test:
	@sh -n device/mlp1/platform.d/01-rk817-power-en-save.sh
	@python3 tests/test_rk817_power_en_save.py

wifi-resume-test:
	@sh -n device/mlp1/platform.d/00-wifi-dhcpv4.sh device/umrk-leaf-session
	@python3 tests/test_wifi_resume.py

bundled-themes-test:
	@python3 tests/test_bundled_themes.py

power-transition-test:
	@sh -n device/umrk-power-transition device/umrk-leaf-session
	@python3 tests/test_power_transition.py

stock-handoff-test:
	@sh -n device/umrk-leaf-session
	@python3 tests/test_stock_handoff.py
	@python3 tests/test_stock_ota_trigger.py

pulseaudio-supervisor-test:
	@sh -n device/umrk-leaf-session
	@python3 tests/test_pulseaudio_supervisor.py

shutdown-pause-test:
	@sh -n device/umrk-leaf-session
	@python3 tests/test_shutdown_pause.py

compositor-card-test:
	@sh -n device/umrk-leaf-session
	@python3 tests/test_compositor_card_holders.py

boot-animation-test:
	@sh -n device/umrk-launcher-switcher-uninstall.sh device/umrk-leaf-session
	@python3 tests/test_uninstall_boot_animation.py

storage-repair-test:
	@sh -n device/umrk-storage-repair device/umrk-leaf-session device/umrk-launcher-switcher-uninstall.sh
	@tools/storage-repair-fixtures.sh
	@python3 tests/test_session_log_fallback.py
	@python3 tests/test_storage_display.py

mount-stub-test:
	@sh -n device/umrk-mount-stubs device/S50leaf device/umrk-launcher-switcher-uninstall.sh
	@tools/mount-stub-fixtures.sh
	@python3 tests/test_release_version.py

usb-adb-test:
	@sh -n device/umrk-leaf-session
	@python3 tests/test_usb_adb.py

.PHONY: leftover-ledd-test
leftover-ledd-test:
	@sh -n device/umrk-leaf-session
	@python3 tests/test_leftover_ledd.py

# Generate the SD-root OTA install payload around an assembled launcher bundle.
sd-payload:
	@test -x "$(BUNDLE_DIR)/bin/loong_pangu" || { \
		echo "no launcher payload at $(BUNDLE_DIR)" >&2; \
		echo "assemble it first (workspace: make assemble-jawaka), or pass BUNDLE_ROOT=<dir>" >&2; \
		exit 1; }
	@rm -rf "$(SD_DIR)"
	python3 make_launcher_switcher_sd.py --force "$(SD_DIR)"
	@mkdir -p "$(SD_DIR)/.system/leaf"
	@if [ -d "$(SYSTEM_DIR)/platforms" ]; then cp -R "$(SYSTEM_DIR)/platforms" "$(SD_DIR)/.system/leaf/platforms"; fi
	@if [ ! -f "$(SD_DIR)/.system/leaf/platforms/$(PLATFORM_ID)/launcher/env.sh" ]; then cp -f device/umrk-env.sh "$(SD_DIR)/.system/leaf/platforms/$(PLATFORM_ID)/launcher/env.sh"; fi
	@find "$(SD_DIR)" -maxdepth 8 -type f | sort

sd-payload-marked: sd-payload
	@mkdir -p "$(SD_DIR)/.system/leaf/platforms/$(PLATFORM_ID)"
	@touch "$(SD_DIR)/.system/leaf/platforms/$(PLATFORM_ID)/enabled"
	@echo "Added marker: $(SD_DIR)/.system/leaf/platforms/$(PLATFORM_ID)/enabled"

adb-stage-sd-bundle:
	BUNDLE_ROOT="$(BUNDLE_ROOT)" scripts/adb-stage-sd-bundle.sh --marker

adb-stage-sd-bundle-no-marker:
	BUNDLE_ROOT="$(BUNDLE_ROOT)" scripts/adb-stage-sd-bundle.sh --no-marker

adb-install-wrapper:
	scripts/adb-install-wrapper.sh

adb-uninstall-wrapper:
	scripts/adb-uninstall-wrapper.sh

adb-enable-marker:
	scripts/adb-set-marker.sh on

adb-disable-marker:
	scripts/adb-set-marker.sh off

adb-restart-loong:
	scripts/adb-restart-loong.sh

adb-tail-logs:
	scripts/adb-tail-logs.sh

clean:
	rm -rf "$(BUILD)"
