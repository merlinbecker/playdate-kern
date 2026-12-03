# C-Teil der Playdate-App (Spec 049): Opus-Aufnahme und C-Netztest, gebaut mit der Build-
# Unterstützung des SDK (C_API/buildsupport/common.mk) und arm-none-eabi-gcc.
#
#   make -C playdate/c device-elf PLAYDATE_SDK_PATH=<sdk> [OPUS_DIR=third_party/opus-1.5.2]
#
# Ergebnis: playdate/c/build/pdex.elf. Die CI kopiert es nach playdate/source/pdex.elf; pdc macht
# daraus pdex.bin im .pdx. (Das Ziel device_bin aus common.mk erwartet einen Ordner "Source" und
# baut auch den Simulator-Teil; beides brauchen wir nicht.)

HEAP_SIZE  = 8388208
STACK_SIZE = 61800

PRODUCT = PocketConcierge.pdx

SDK = ${PLAYDATE_SDK_PATH}
ifeq ($(SDK),)
$(error PLAYDATE_SDK_PATH fehlt)
endif

OPUS_DIR ?= third_party/opus-1.5.2
include opus.mk

SRC = main.c opusrec_core.c $(OPUS_SRC)
UINCDIR = $(OPUS_INC)
UDEFS = $(OPUS_DEFS) -include opusrec_alloc.h
ULIBS = -lm

include $(SDK)/C_API/buildsupport/common.mk

# Nach common.mk: klein statt schnell (Spec 049); Stack-Verbrauch je Funktion in build/**/*.su
OPT = -Os -falign-functions=16 -fomit-frame-pointer
CPFLAGS += -fstack-usage

device-elf: $(OBJDIR)/pdex.elf

.PHONY: device-elf
