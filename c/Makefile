# C-Teil des Playdate-Kerns (Spec 049, seit Spec 053 im Kern): Opus-Aufnahme und C-Netztest, gebaut mit
# der Build-Unterstützung des SDK (C_API/buildsupport/common.mk) und arm-none-eabi-gcc.
#
#   make -C <kern>/c device-elf PLAYDATE_SDK_PATH=<sdk> [OPUS_DIR=third_party/opus-1.5.2]
#                               [APP_SRC="<eigene .c>" APP_DEFS=-DKERN_APP_EVENTHANDLER]
#
# Ergebnis: <kern>/c/build/pdex.elf. Die App kopiert es nach source/pdex.elf; pdc macht daraus pdex.bin
# im .pdx. (Das Ziel device_bin aus common.mk erwartet einen Ordner "Source" und baut auch den
# Simulator-Teil; beides brauchen wir nicht.)
# APP_SRC: zusätzliche C-Quellen der App (Pfade relativ zu diesem Ordner oder absolut). Mit eigenem
# eventHandler APP_DEFS=-DKERN_APP_EVENTHANDLER setzen und darin kern_opusrec_event() aufrufen.

HEAP_SIZE  ?= 8388208
STACK_SIZE ?= 61800

PRODUCT ?= Kern.pdx

SDK = ${PLAYDATE_SDK_PATH}
ifeq ($(SDK),)
$(error PLAYDATE_SDK_PATH fehlt)
endif

OPUS_DIR ?= third_party/opus-1.5.2
include opus.mk

SRC = opusrec_pd.c opusrec_core.c $(APP_SRC) $(OPUS_SRC)
UINCDIR = $(OPUS_INC)
UDEFS = $(OPUS_DEFS) $(APP_DEFS) -include opusrec_alloc.h
ULIBS = -lm

include $(SDK)/C_API/buildsupport/common.mk

# Nach common.mk: klein statt schnell (Spec 049); Stack-Verbrauch je Funktion in build/**/*.su
OPT = -Os -falign-functions=16 -fomit-frame-pointer
CPFLAGS += -fstack-usage

device-elf: $(OBJDIR)/pdex.elf

.PHONY: device-elf
