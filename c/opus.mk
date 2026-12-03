# libopus-Quellen und Optionen für Gerät (../Makefile) und Linux-Prüfstand (test/Makefile), Spec 049.
# libopus liegt nicht im Repo: die CI lädt opus-1.5.2.tar.gz (gepinnt, SHA-256 geprüft) nach
# playdate/c/third_party/ (siehe .github/workflows/pdx-build.yml und playdate/README.md).
#
# Optionen:
#   FIXED_POINT                Festkomma (Cortex-M7 hat nur eine float-FPU, Festkomma ist der
#                              erprobte Weg für eingebettete Geräte)
#   DISABLE_FLOAT_API          keine float-Schnittstelle (opus_encode_float entfällt)
#   NONTHREADSAFE_PSEUDOSTACK  temporäre Felder aus einem Heap-Block statt VLA/alloca auf dem
#                              echten Stack; Größe GLOBAL_STACK_SIZE, Höchststand misst
#                              opusrec_core.c (orc_scratch_peak), die CI prüft den Abstand
#   OPUS_BUILD                 interne Header von libopus

OPUS_DIR ?= third_party/opus-1.5.2

include $(OPUS_DIR)/celt_sources.mk
include $(OPUS_DIR)/silk_sources.mk
include $(OPUS_DIR)/opus_sources.mk

# Mehrkanal und Projektion braucht die Aufnahme nicht
OPUS_SOURCES_USED = $(filter-out src/opus_multistream% src/opus_projection% src/mapping_matrix.c,$(OPUS_SOURCES))

OPUS_SRC = $(addprefix $(OPUS_DIR)/,$(CELT_SOURCES) $(SILK_SOURCES) $(SILK_SOURCES_FIXED) $(OPUS_SOURCES_USED))

OPUS_INC = $(OPUS_DIR)/include $(OPUS_DIR)/celt $(OPUS_DIR)/silk $(OPUS_DIR)/silk/fixed $(OPUS_DIR)/src

OPUS_STACK ?= 32000
OPUS_DEFS = -DOPUS_BUILD -DFIXED_POINT -DDISABLE_FLOAT_API -DNONTHREADSAFE_PSEUDOSTACK \
            -DGLOBAL_STACK_SIZE=$(OPUS_STACK)
