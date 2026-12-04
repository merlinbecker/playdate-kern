/*
 * Lua-Anbindung des Kerns (Spec 053): Tabelle `opusrec` registrieren und beim Beenden die Datei abschließen.
 * Nur nötig für Apps mit eigenem C-Code (gebaut mit -DKERN_APP_EVENTHANDLER): deren eventHandler ruft
 * kern_opusrec_event() mit denselben Argumenten auf.
 */
#ifndef OPUSREC_PD_H
#define OPUSREC_PD_H
#include "pd_api.h"
int kern_opusrec_event(PlaydateAPI *playdate, PDSystemEvent event, uint32_t arg);
#endif
