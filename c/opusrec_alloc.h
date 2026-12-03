/*
 * Wird per -include vor jeden libopus-Quelltext gesetzt (Spec 049).
 *
 * libopus läuft mit NONTHREADSAFE_PSEUDOSTACK: Temporäre Felder liegen nicht auf dem echten
 * Stack (VLA/alloca), sondern in einem einmal angelegten Heap-Block der Größe GLOBAL_STACK_SIZE.
 * libopus prüft diesen Block nicht auf Überlauf. Deshalb legt opusrec_core.c den Block selbst an
 * (OVERRIDE_OPUS_ALLOC_SCRATCH), füllt ihn mit einem Muster und misst den Höchststand
 * (orc_scratch_peak). Die CI prüft unter Linux, dass der Höchststand mit Abstand unter
 * GLOBAL_STACK_SIZE bleibt.
 */
#ifndef OPUSREC_ALLOC_H
#define OPUSREC_ALLOC_H
#include <stddef.h>
#define OVERRIDE_OPUS_ALLOC_SCRATCH
void *opus_alloc_scratch(size_t size);
#endif
