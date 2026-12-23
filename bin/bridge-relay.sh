#!/bin/zsh
# bridge-relay.sh — a Desktop által letett kéréseket veszi fel.
#
# launchd WatchPaths a ~/ClaudeProjects/bridge/requests/ könyvtárra (ugyanaz a
# minta, mint a local.agent-spawner). A Desktop device-bridge nem tud a
# ~/.claude/-ba írni és nem tud natív parancsot futtatni — a csatolt mappa az
# egyetlen csatorna, a trigger ezért ül itt, a Mac oldalán.
#
# ⚠️ A WatchPaths EGYEDUL NEM ELEG (2026-08-31-i eles hiba). A launchd nem
# allitja sorba az esemenyt, ha a job eppen fut — eldobja. Egy masik keres
# feldolgozasa kozben erkezo keres igy OROKRE nema maradt. A plist ezert
# StartInterval-t is kapott; az garantalja a feldolgozast, a WatchPaths pedig
# a gyors valaszidot.
#
# Kapu: whitelist + Telegram-értesítés csatolmánnyal. A jóváhagyást a
# bridge-poller.sh veszi át (getUpdates). `gate: audit` esetén azonnal indít,
# és utólag értesít.
emulate -L zsh
setopt nullglob
set -u
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
unset CLAUDE_CODE_OAUTH_TOKEN
unset TMUX

source "$(dirname "${(%):-%x}")/_bridge-lib.sh"
source "$(dirname "${(%):-%x}")/_agent-lib.sh"

# --- egypeldanyos zar ------------------------------------------------------
# ⚠️ Ez a lock KORABBAN SZANDEKOSAN HIANYZOTT, es az indoklas helyes is volt:
# tisztan WatchPaths-triggerelt jobnal a zar miatti kilepes egy triggert DOBNA
# EL, es az a keres soha nem indulna el. A StartInterval bevezetesevel viszont
# a feltevés megdolt: a kihagyott kor 20 masodperc mulva magatol megismetlodik,
# tehat a kihagyas mar ingyen van — a parhuzamos futas viszont nem. A statusz
# check-then-act nelkul ket peldany ugyanazt a kerest hajthatna vegre ketszer
# (egy lezaras ketszer futna le).
RELAY_LOCK="$CLAUDE_AGENT_QUEUE/bridge-relay.lock"
if ! mkdir "$RELAY_LOCK" 2>/dev/null; then
  _rpid=$(cat "$RELAY_LOCK/pid" 2>/dev/null)
  if [[ -n "$_rpid" ]] && kill -0 "$_rpid" 2>/dev/null; then
    exit 0                             # tenyleg fut egy masik peldany
  fi
  blog "WARN elárvult relay-lock eltávolítva (pid=${_rpid:-?})"
  rm -rf "$RELAY_LOCK"
  mkdir "$RELAY_LOCK" 2>/dev/null || exit 0
fi
print -r -- "$$" > "$RELAY_LOCK/pid"
trap 'rm -rf "$RELAY_LOCK"' EXIT INT TERM
rotate_log "$BRIDGE_LOG" 2>/dev/null || true

DRY_RUN=false
[[ "${1-}" == "--dry-run" ]] && DRY_RUN=true

mkdir -p "$REQ_DIR" "$RES_DIR" "$ARCHIVE_DIR"

# A Desktop ebbol tudja meg, mi elerheto -- ne hardcode-olja.
bridge_write_agents

GATE=$(bridge_cfg '.gate' 'approval')

notify() {                            # $1 = szöveg, $2 = markup
  $DRY_RUN && { print "  [dry-run] Telegram: $1"; return 0 }
  tg_ready || { blog "WARN nincs token — az értesítés kimarad"; return 0 }
  tg_send_message "$1" "${2-}" >/dev/null 2>&1
}

# ⚠️⚠️ 2026-12-23 (uh-fix-01): 17:19-kor a csatolmany kiment, a GOMBOS uzenet egy
# Telegram-idotullepesen elveszett. A statusz `jóváhagyásra vár` maradt, a
# message_id nem lett eltéve — es senki nem kuldte ujra: a felhasznalo nem latott
# mit megnyomni, a kero agent egy orat vart. A tg_call_retry a rovid kieseseket
# fogja meg; ez a hosszabbakat: amig a keres jovahagyasra var es nincs eltett
# message_id, minden relay-kor (20 mp) ujra megprobalja.
# Csak a GOMBOS agra: a felhatalmazasos/audit `pending` szandekosan gomb nelkuli.
resend_approval_button() {           # $1 = keres id
  local id="$1" msg mid resp
  msg=$(jq -r '.message // empty' "$REQ_DIR/$id.status" 2>/dev/null)
  [[ "$msg" == "jóváhagyásra vár" ]] || return 0
  [[ -z "$(bridge_msg_id "$id")" ]] || return 0
  [[ -r "$REQ_DIR/$id.button.txt" && -r "$REQ_DIR/$id.markup.json" ]] || return 0
  tg_ready || return 0
  # A csatolmany is: lehet, hogy az sem ment ki. Duplikat csatolmany olcsobb,
  # mint egy jovahagyas, amirol a felhasznalo nem tudja, mit enged el.
  [[ -r "$REQ_DIR/$id.summary.txt" ]] \
    && tg_send_document "$REQ_DIR/$id.summary.txt" "$(t m.reqcaption "$id")" >/dev/null 2>&1
  resp=$(tg_send_message "$(<"$REQ_DIR/$id.button.txt")" "$(<"$REQ_DIR/$id.markup.json")" 2>/dev/null)
  mid=$(print -r -- "$resp" | jq -r '.result.message_id // empty' 2>/dev/null)
  if [[ -n "$mid" ]]; then
    bridge_remember_msg "$id" "$mid"
    blog "RESEND $id: a jóváhagyó gomb utólag kiment (mid=$mid)"
  fi
}

for f in "$REQ_DIR"/*.json; do
  id="${f:t:r}"
  # A callback_data 64 bájtos kerete miatt az azonosító rövid és szűk.
  [[ "$id" =~ '^[A-Za-z0-9._-]{1,48}$' ]] || { blog "SKIP érvénytelen id: $id"; continue }
  # ⚠️ A DUPLIKALT KERES-ID EDDIG NEMAN ELNYELODOTT. Ha egy mar hasznalt id-re
  # erkezett uj `.json`, ez a sor szo nelkul atugrotta: se agent, se hiba, se
  # uzenet — a kuldo egy sosem valtozo statuszra varhatott. 2026-09-01-en a
  # minositő menet ezt kulon leletkent jelentette (a runbook emiatt kapott
  # `<UTOTAG>` helyorzot), 2026-09-13-an pedig eles ujrakuldesnel jott elo.
  #
  # A megkulonboztetes: ha a `.json` UJABB, mint a `.status`, akkor ez egy friss
  # bekuldes egy elhasznalt id-re — azt meg kell mondani. Ha nem ujabb, akkor ez
  # csak a mar feldolgozott keres, amit minden korben ujra latunk: azt tovabbra
  # is csendben atugorjuk, kulonben minden tick uzenetet kuldene.
  _st=$(req_status "$id")
  if [[ "$_st" != "new" ]]; then
    # Jovahagyasra var, de a gomb sosem ert ki -> most potoljuk (uh-fix-01).
    [[ "$_st" == pending ]] && ! $DRY_RUN && resend_approval_button "$id"
    _jmt=$(stat -f %m "$f" 2>/dev/null) || continue
    _smt=$(stat -f %m "$REQ_DIR/$id.status" 2>/dev/null) || continue
    (( _jmt > _smt )) || continue
    blog "DUPLICATE-ID $id (korabbi allapot: $_st)"
    set_status "$id" rejected "ez a kérés-azonosító már használatban volt (korábbi állapota: $_st) — adj új id-t"
    notify "$(t m.dupfull "$id")"$'\n'"$(t m.dupnote "$_st")"
    mv -f "$f" "$ARCHIVE_DIR/$id.dup.$(date -u +%s).json" 2>/dev/null
    continue
  fi

  blog "REQUEST $id"
  if ! req=$(validate_request "$f" 2>"$REQ_DIR/$id.err"); then
    reason=$(<"$REQ_DIR/$id.err")
    set_status "$id" rejected "validáció: $reason"
    notify "$(t m.rejectedfull "$id")"$'\n'"$reason"
    rm -f "$REQ_DIR/$id.err"
    print "elutasítva: $id ($reason)"
    continue
  fi
  rm -f "$REQ_DIR/$id.err"

  # .txt, NEM .md: a Telegram ismeretlen kiterjesztésnél eldobja a megadott
  # MIME-típust (mérve: a .md feltöltésre nem is rögzített mime_type-ot, a
  # .txt-re text/plain-t), és a beépített előnézet ilyenkor rosszul találja ki
  # a kódolást — az ékezetek elromlanak. A tartalom továbbra is markdown.
  sum="$REQ_DIR/$id.summary.txt"
  summary_text "$id" "$req" > "$sum"

  # ⚠️ A KISERLET-FELHATALMAZAS AUDIT MODBAN IS GOMBOT KER. Audit modban minden
  # keres azonnal fut, es utolag szolunk — egy felhatalmazas viszont MEGSOKSZOROZODIK
  # (egy jovahagyas = akar szazakat inditó, allo engedely). Ennel a felhasznalo
  # kifejezetten azt kerte, hogy O hagyja jova; ezt egy globalis kapcsolo nem irhatja felul.
  _mode0=$(print -r -- "$req" | jq -r '.mode // "fork"')
  if [[ "$GATE" == "audit" && "$_mode0" != "experiment" ]]; then
    # Audit-ág: indul, és utólag szólunk.
    # ⚠️ Ugyanaz a versenyhelyzet, mint a felhatalmazásos ágon: a relay
    # WatchPaths-triggerelt és nincs rajta a poller egypéldányos lockja, ezért a
    # státuszt a VÉGREHAJTÁS ELŐTT kell elvenni a `new`-ból.
    set_status "$id" pending "audit mód — jóváhagyás nélkül indul"
    # Felugyelet nelkuli ag: a `bypassPermissions` itt NEM ervenyesul, a hid
    # `auto`-ra fokozza vissza (lasd _bridge-lib.sh: spawn_from_request).
    BRIDGE_APPROVAL=audit
    if run_request "$id" "$req"; then
      $DRY_RUN || { tg_ready && tg_send_document "$sum" "$(t m.auditstarted "$id")" >/dev/null 2>&1 }
      print "elindítva (audit): $id"
    else
      notify "$(t m.failedshort "$id")"
      print "sikertelen: $id"
    fi
    continue
  fi

  # --- felhatalmazas: idokorlatos allando jovahagyas -------------------------
  # Ha az agentre el felhatalmazas, a folytatas/reconnect gombnyomas nelkul
  # indul. Fork es close SOHA nem esik bele.
  mode=$(print -r -- "$req" | jq -r '.mode // "fork"')
  target=$(print -r -- "$req" | jq -r '.target // empty')
  if [[ "$mode" == "continue" || "$mode" == "reconnect" ]] \
     && [[ -n "$target" ]] && guntil=$(bridge_grant_until "$target"); then
    greq=$(jq -r --arg a "$target" '(.grants // {})[$a].req // empty' "$BRIDGE_STATE" 2>/dev/null)
    # ⚠️ A statusz a VEGREHAJTAS ELOTT valtozik. A relay WatchPaths-triggerelt,
    # es nincs rajta a poller egypeldanyos lockja: ha az execute_request sokaig
    # tart, egy masodik trigger a `new` statuszt latva UJRA elinditana ugyanazt.
    set_status "$id" pending "felhatalmazás alapján indul (érvényes: $(bridge_grant_human "$guntil"))"
    if $DRY_RUN; then
      print "  [dry-run] felhatalmazás alapján indulna: $id (érvényes $(bridge_grant_human "$guntil")-ig)"
      continue
    fi
    # Felugyelet nelkuli ag: a `bypassPermissions` itt NEM ervenyesul, a hid
    # `auto`-ra fokozza vissza (lasd _bridge-lib.sh: spawn_from_request).
    BRIDGE_APPROVAL=grant
    if run_request "$id" "$req"; then
      blog "AUTO-RUN $id (felhatalmazás: $target, lejár: $(bridge_grant_human "$guntil"))"
      if tg_ready; then
        rvmk=$(jq -nc --arg r "$greq" --arg sRv "$(t btn.revoke)" \
          '{inline_keyboard:[[{text:$sRv,callback_data:("rv:" + $r)}]]}')
        tg_send_message "$(t m.autostart "$id")"$'\n'"<pre>$(print -r -- "$BRIDGE_LAST_OUT" | head -3)</pre>"$'\n'"$(t m.autonote "$(bridge_grant_human "$guntil")")" "$rvmk" >/dev/null 2>&1
      fi
      print "felhatalmazás alapján elindítva: $id"
    else
      blog "AUTO-FAILED $id"
      notify "$(t m.autofailed "$id")"
      print "sikertelen (felhatalmazás): $id"
    fi
    continue
  fi

  # Jóváhagyásos ág: semmi nem indul a gombnyomás előtt.
  set_status "$id" pending "jóváhagyásra vár"
  # Az idoablakos gombok a `close`-on NEM jelennek meg: a lezaras kaszkadol,
  # agat es worktree-t torol, visszafordithatatlan — arra allando jovahagyas
  # nem adhato. A prefixek rovidek, mert a callback_data 64 bajt (id max 48).
  if [[ "$mode" == "experiment" ]]; then
    # Kiserlet: igen vagy nem, a teljes csomagra. Nincs idoablak-gomb (a
    # felhatalmazas sajat lejaratot hordoz), es a szamokat sem irja felul senki:
    # a kervenyezo adja meg, a felhasznalo az egeszrol dont.
    markup=$(jq -nc --arg id "$id" \
        --arg sOk "$(t btn.xapprove)" --arg sReject "$(t btn.reject)" \
      '{inline_keyboard:[[{text:$sOk,callback_data:("ok:" + $id)},
                          {text:$sReject,callback_data:("no:" + $id)}]]}')
  elif [[ "$mode" == "close" ]]; then
    markup=$(jq -nc --arg id "$id" \
        --arg sIndit "$(t btn.start)" --arg sReject "$(t btn.reject)" \
      '{inline_keyboard:[[{text:$sIndit,callback_data:("ok:" + $id)},
                          {text:$sReject,callback_data:("no:" + $id)}]]}')
  else
    markup=$(jq -nc --arg id "$id" \
        --arg sIndit "$(t btn.start)" --arg sReject "$(t btn.reject)" \
        --arg sG1 "$(t btn.grant1h)" --arg sG8 "$(t btn.grant8h)" --arg sGd "$(t btn.grant1d)" \
      '{inline_keyboard:[[{text:$sIndit,callback_data:("ok:" + $id)},
                          {text:$sReject,callback_data:("no:" + $id)}],
                         [{text:$sG1,callback_data:("g1:" + $id)},
                          {text:$sG8,callback_data:("g8:" + $id)},
                          {text:$sGd,callback_data:("gd:" + $id)}]]}')
  fi
  if $DRY_RUN; then
    print "  [dry-run] jóváhagyásra várna: $id"
    print "  [dry-run] összefoglaló: $sum"
  elif tg_ready; then
    # ⚠️ A FELIRAT a kerés FAJTAJAT nevezze meg. Kiserletnel eddig is
    # "Agent-inditasi keres" allt rajta, szamok nelkul (2026-10-03, eles proba) —
    # holott nem indul agent, es a dontes a szamokrol szol.
    if [[ "$mode" == "experiment" ]]; then
      tg_send_document "$sum" "$(t m.xcaption "$id" \
        "$(print -r -- "$req" | jq -r .forks)" "$(print -r -- "$req" | jq -r .hours)" \
        "$(print -r -- "$req" | jq -r .parallel)")" >/dev/null 2>&1
    else
      tg_send_document "$sum" "$(t m.reqcaption "$id")" >/dev/null 2>&1
    fi
    # A message_id-t eltesszuk: LEJARATKOR ebbol tudjuk levenni a gombokat
    # (ott nincs gombnyomas, amibol kiolvashatnank).
    # A figyelmeztetes a GOMBOS uzenetre kerul, nem (csak) a csatolmanyba: amit a
    # csatolmany megnyitasa nelkul nem latsz, az nem tolti be a szerepet.
    if [[ "$mode" == "experiment" ]]; then
      # ⚠️ MINDEN parameter a gombos uzeneten: errol szol a dontes, es a
      # csatolmanyt a telefonon senki nem nyitja meg gombnyomas elott.
      _x() { print -r -- "$req" | jq -r "$1" }
      if [[ "$(_x .no_ask)" == true ]]; then _xna="$(t m.xnoask_on)"; else _xna="$(t m.xnoask_off)"; fi
      # A pillanatkep-sor a cel ALA, a kerdes ELE: a dontes resze, nem utoirat.
      _xpu="$(_x '.purpose // ""')"
      _xs=$(xgrant_snapshot_line "$req"); [[ -n "$_xs" ]] && _xpu+=$'\n'"$_xs"
      btn="$(t m.xask "$id" "$(_x .requested_by)" "$(_x '.parents | join(", ")')" \
              "$(_x .forks)" "$(_x .hours)" "$(_x .parallel)" "$(_x .model)" "$_xna" \
              "$_xpu")"
    else
      btn="$(t m.askstart "$id")"
    fi
    warn=$(bridge_button_warning "$req")
    [[ -n "$warn" ]] && btn="$warn"$'\n\n'"$btn"
    # ⚠️ A GOMBOS UZENET SZOVEGET LEMEZRE IS KIIRJUK. Eddig a "megjelent-e a
    # figyelmeztetes" ellenorzes azon mult, hogy valaki elolvassa a telefonjan —
    # felejtheto, es utolag nem visszakereshetó. A `.button.txt` fajlbol a teszt
    # PROGRAMBOL allithatja, hogy ott volt-e az atirat-torles, a munka eldobasa
    # vagy a KORLATLAN JOGOSULTSAG figyelmeztetes. Ez erosebb a szemrevetelezesnel.
    print -r -- "$btn" > "$REQ_DIR/$id.button.txt" 2>/dev/null
    # A gombsort is lemezre tesszuk: ha a kuldes elbukik, a kovetkezo kor ebbol
    # kuldi ujra (resend_approval_button), a kerest nem kell ujra ertelmezni.
    print -r -- "$markup" > "$REQ_DIR/$id.markup.json" 2>/dev/null
    resp=$(tg_send_message "$btn" "$markup" 2>/dev/null)
    mid=$(print -r -- "$resp" | jq -r '.result.message_id // empty' 2>/dev/null)
    if [[ -n "$mid" ]]; then
      bridge_remember_msg "$id" "$mid"
    else
      blog "WARN $id: a jóváhagyó gomb NEM ment ki — a következő relay-körben újraküldöm"
    fi
  else
    blog "WARN nincs token — $id jóváhagyásra vár, de nem tudtam szólni"
  fi
  print "jóváhagyásra vár: $id"
done
