# Linux-Prüfstand für den Opus-Kern (Spec 049). Gleicher Kern und gleiche libopus-Optionen wie
# auf dem Gerät, nur mit dem Host-Compiler.
#   make -C playdate/c/test OPUS_DIR=<entpacktes opus-1.5.2> [CC=gcc]
# Ergebnis: build/opusrec_test

OPUS_DIR ?= ../third_party/opus-1.5.2
CC ?= cc
OBJDIR = build

include ../opus.mk

CFLAGS = -Os -std=gnu11 -Wall -Wno-unused-function $(OPUS_DEFS) -include ../opusrec_alloc.h \
         -I.. $(addprefix -I,$(OPUS_INC))
# Nur für den eigenen Code strenger
CORE_CFLAGS = -Wextra -Wno-sign-compare -Werror

CORE = ../opusrec_core.c opusrec_test.c
OPUS_OBJS = $(patsubst $(OPUS_DIR)/%.c,$(OBJDIR)/opus/%.o,$(OPUS_SRC))

all: $(OBJDIR)/opusrec_test

$(OBJDIR)/opus/%.o: $(OPUS_DIR)/%.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@

$(OBJDIR)/opusrec_test: $(CORE) ../opusrec_core.h ../fir_taps.h $(OPUS_OBJS)
	$(CC) $(CFLAGS) $(CORE_CFLAGS) $(CORE) $(OPUS_OBJS) -lm -o $@

clean:
	rm -rf $(OBJDIR)

.PHONY: all clean
