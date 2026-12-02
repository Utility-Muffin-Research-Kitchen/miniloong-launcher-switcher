#!/bin/sh
# Clear the RK817 PMIC's POWER_EN_SAVE0/1 registers (0x99, 0xa4) when another
# bootloader has left them set, so stock's Shutdown powers the unit off again.
#
# Mainline U-Boot copies POWER_EN0-3 into these two registers every time it
# probes an RK817 (drivers/power/pmic/rk8xx.c), with no way to turn it off.
# Stock's device tree sets not-save-power-en, so a unit that has only ever
# booted stock reads 0x00 in both. The stock vendor kernel's rk817 reboot
# notifier (drivers/mfd/rk808.c, develop-5.10) writes the saved values back
# into POWER_EN on every power-off and restart whenever SAVE0 is nonzero. The
# PMIC keeps the registers while the battery is connected and nothing in stock
# clears them.
#
# Measured on an MLP1 (2026-12-02): a Green Genes card left 0x7f/0x07, which
# only switches rails off at power-off, and Shutdown still worked. One stock
# restart then zeroed 0xa4 but not 0x99, and with 0x7f/0x00 the restore also
# drops LDO5-7 (vcc3v3_pmu among them): Shutdown powered the unit off and
# straight back on. Cleared, it stayed off. AveyondFly/distribution_rocknix#6
# reports the same after AURKNIX, "not consistently", which fits.
#
# The vendor kernel reads every non-volatile RK817 register into its regmap
# cache at probe, these two included, and the notifier reads the cache. So
# the clear goes through the driver's own debug node, which writes chip and
# cache together. A plain i2cset clears the chip but leaves this boot's
# Shutdown restoring the old values; it is only the fallback when the node
# is missing, and fixes the boots after this one.

DT_COMPATIBLE="${UMRK_RK817_DT_COMPATIBLE:-/proc/device-tree/compatible}"
I2C_DEVICES="${UMRK_RK817_I2C_DEVICES:-/sys/bus/i2c/devices}"
DBG_NODE="${UMRK_RK817_DBG_NODE:-/sys/rk8xx/rk8xx_dbg}"

SAVE0=0x99
SAVE1=0xa4

log() {
    echo "rk817 power-en save: $*"
}

is_rk3566() {
    [ -r "$DT_COMPATIBLE" ] || return 1
    tr '\0' '\n' <"$DT_COMPATIBLE" | grep -qx 'rockchip,rk3566'
}

# The kernel names the RK817's I2C client "rk817", in a directory such as
# 0-0020 (bus 0, address 0x20). Sets BUS and ADDR.
find_rk817() {
    for dev in "$I2C_DEVICES"/*; do
        [ -r "$dev/name" ] || continue
        [ "$(cat "$dev/name" 2>/dev/null)" = rk817 ] || continue
        id="${dev##*/}"
        case "$id" in
            [0-9]*-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
            *) continue ;;
        esac
        BUS="${id%%-*}"
        ADDR="0x${id#*-}"
        return 0
    done
    return 1
}

# One register byte as i2cget prints it (0x7f), or nothing.
read_reg() {
    value="$(i2cget -f -y "$BUS" "$ADDR" "$1" 2>/dev/null)"
    case "$value" in
        0x[0-9a-fA-F][0-9a-fA-F]) echo "$value" ;;
    esac
}

clear_through_driver() {
    [ -e "$DBG_NODE" ] || return 1
    echo "w ${SAVE0#0x} 0" >"$DBG_NODE" 2>/dev/null || return 1
    echo "w ${SAVE1#0x} 0" >"$DBG_NODE" 2>/dev/null || return 1
}

clear_over_i2c() {
    i2cset -f -y "$BUS" "$ADDR" "$SAVE0" 0x00 2>/dev/null || return 1
    i2cset -f -y "$BUS" "$ADDR" "$SAVE1" 0x00 2>/dev/null || return 1
}

is_rk3566 || exit 0
find_rk817 || exit 0
if ! command -v i2cget >/dev/null 2>&1; then
    log "i2cget missing; registers not checked"
    exit 0
fi

before0="$(read_reg "$SAVE0")"
before1="$(read_reg "$SAVE1")"
if [ -z "$before0" ] || [ -z "$before1" ]; then
    log "could not read $SAVE0/$SAVE1 on i2c-$BUS $ADDR; left alone"
    exit 0
fi
case "$before0$before1" in
    0x000x00) exit 0 ;;
esac

log "found SAVE0 ($SAVE0)=$before0 SAVE1 ($SAVE1)=$before1 on i2c-$BUS $ADDR, left by a non-stock bootloader; clearing"
if clear_through_driver; then
    via="$DBG_NODE"
elif clear_over_i2c; then
    via="i2cset (no driver node: this boot's power-off may still restore the old values)"
else
    log "clear failed; Shutdown may turn the unit back on"
    exit 0
fi

after0="$(read_reg "$SAVE0")"
after1="$(read_reg "$SAVE1")"
if [ "$after0$after1" = 0x000x00 ]; then
    log "cleared via $via"
else
    log "still SAVE0=${after0:-?} SAVE1=${after1:-?} after writing via $via"
fi
