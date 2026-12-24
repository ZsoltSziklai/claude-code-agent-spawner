#!/bin/zsh
# smoke.sh — a híd izolálható részeinek füst-tesztje.
#
# Miért ez a kör és nem több: a spawner és a close-tree valódi tmux-sessiont,
# git-repót és launchd-t érint — azt élesben teszteljük, eldobható agenteken.
# Ami VISZONT tiszta függvény (állapot-fájl, felhatalmazások, státusz-gép,
# validátorok), az itt fut le, egy eldobható könyvtárban, a rendszer
# állapotának érintése nélkül.
#
# Használat:  zsh tests/smoke.sh        (0 = minden zöld)

emulate -L zsh
set -u

HERE="${0:A:h}"
ROOT="${HERE:h}"

# --- izolált világ: SEMMI nem mutat az éles ~/.claude alá ---------------------
TMP=$(mktemp -d "${TMPDIR:-/tmp}/spawner-smoke.XXXXXX") || exit 2
trap 'rm -rf "$TMP"' EXIT
export CLAUDE_AGENT_ROOT="$TMP/projects"
export CLAUDE_AGENT_QUEUE="$TMP/queue"
export BRIDGE_DIR="$TMP/bridge"
export BRIDGE_STATE="$TMP/queue/bridge-state.json"
export BRIDGE_CONFIG="$TMP/queue/bridge-allow.json"
export BRIDGE_LOG="$TMP/queue/bridge.log"
export BRIDGE_SPAWNED="$TMP/queue/bridge-spawned.json"
mkdir -p "$CLAUDE_AGENT_QUEUE" "$CLAUDE_AGENT_ROOT" "$BRIDGE_DIR"/{requests,results,archive}
print '{"allow":[],"gate":"telegram"}' > "$BRIDGE_CONFIG"

typeset -i PASS=0 FAIL=0
# Feltetelesen kimarado allitasok szama (pl. nincs tmux) — a vart darabszambol
# levonjuk, kulonben a suite "felbeszakadt"-ot jelez egy ep kornyezetben is.
typeset -i SMOKE_SKIPPED=0
ok()   { PASS+=1; printf '  \033[32m✓\033[0m %s\n' "$1" }
bad()  { FAIL+=1; printf '  \033[31m✗\033[0m %s\n' "$1"; [[ $# -gt 1 ]] && printf '      %s\n' "$2" }
is()   { [[ "$2" == "$3" ]] && ok "$1" || bad "$1" "kapott: ${2:-<üres>}   várt: ${3:-<üres>}" }
yes_() { if "${@:2}"; then ok "$1"; else bad "$1" "a feltétel hamis"; fi }
no_()  { if "${@:2}"; then bad "$1" "a feltétel igaz, pedig hamisnak kéne"; else ok "$1"; fi }

source "$ROOT/bin/_bridge-lib.sh" || { print -u2 "a lib nem töltődött be"; exit 2 }
source "$ROOT/bin/_agent-lib.sh"  || { print -u2 "az agent-lib nem töltődött be"; exit 2 }

print "\n\033[1mfelhatalmazások\033[0m"
bridge_grant_set agent-a 3600 req-a >/dev/null
yes_ "beállítás után él"                bridge_grant_active agent-a
no_  "ismeretlen agentre nem él"        bridge_grant_active agent-b
is   "a lejárat a jövőben van"          "$(( $(bridge_grant_until agent-a) > $(date -u +%s) ))" 1

# Lejárt bejegyzés: a `set` a MOSTANIHOZ ad, ezért negatívval a múltba tesszük.
bridge_grant_set agent-exp -60 req-exp >/dev/null
no_  "a lejárt felhatalmazás nem él"    bridge_grant_active agent-exp
bridge_grant_prune
is   "a prune kiszedte a lejártat"      "$(jq -r '(.grants // {}) | has("agent-exp")' "$BRIDGE_STATE")" "false"
is   "az élőt NEM szedte ki"            "$(jq -r '(.grants // {}) | has("agent-a")'   "$BRIDGE_STATE")" "true"

bridge_grant_set agent-c 3600 req-c >/dev/null
is   "visszavonás kérés-id alapján"     "$(bridge_grant_revoke_by_req req-a)" "agent-a"
no_  "a visszavont már nem él"          bridge_grant_active agent-a
yes_ "a MÁSIK érintetlen maradt"        bridge_grant_active agent-c

print "\n\033[1mállapot-fájl\033[0m"
# A grants-írás nem tapossa el a hid tobbi allapotat (ez egy valodi regresszio volt).
state_edit "$BRIDGE_STATE" '.updates_offset = 4242'
bridge_grant_set agent-d 3600 req-d >/dev/null
is   "az updates_offset túléli a grant-írást" "$(jq -r '.updates_offset' "$BRIDGE_STATE")" "4242"
# ⚠️ A `>/dev/null` ide NEM johet: az a teljes `yes_` hivast iranyitana at, tehat
# a ✓/✗ sora — es egy bukas jelzese — is lathatatlan lenne.
is   "az állapot érvényes JSON maradt" "$(jq -e . "$BRIDGE_STATE" >/dev/null 2>&1 && print ok)" "ok"

print "\n\033[1mstátusz-gép\033[0m"
is   "hiányzó kérés = new"              "$(req_status nincs-ilyen)" "new"
set_status vizsga pending "várakozik"
is   "beállítás után pending"           "$(req_status vizsga)" "pending"
print 'ez nem json' > "$BRIDGE_DIR/requests/romlott.status"
is   "olvashatatlan státusz = corrupt"  "$(req_status romlott)" "corrupt"

print "\n\033[1membernek szánt formázás\033[0m"
# ⚠️ ELTELT idot formaz ("egy oraja"), nem idotartamot — a beragadas-riasztas
# szovegehez keszult. A ⏱ gombok ablakat a bridge_grant_human irja ki.
is   "30 perc"                          "$(bridge_dur_human 30)"   "30 perce"
is   "60 perc"                          "$(bridge_dur_human 60)"   "egy órája"
is   "180 perc"                         "$(bridge_dur_human 180)"  "3 órája"
is   "1440 perc"                        "$(bridge_dur_human 1440)" "egy napja"
is   "4320 perc"                        "$(bridge_dur_human 4320)" "3 napja"
is   "a lejárat-formázó nem üresen tér vissza" "$([[ -n "$(bridge_grant_human $(date -u +%s))" ]] && print ok)" "ok"

print "\n\033[1mvalidátorok (a spawner fehérlistái)\033[0m"
# ⚠️ EZ A SZAKASZ ATIRODOTT 2026-10-03-AN. Korabban azt mertuk, hogy a HAROM
# kulon `case`-lista AZONOS — vagyis a teszt a haromszoros szerkezetet orizte, azt
# a szerkezetet, ami haromszor csuszott szet. Mostantol EGY forras van
# (`bin/_models.sh`), es azt merjuk:
#   a) egyik validatornak NINCS sajat listaja,
#   b) mindharom a kozos `agent_model_valid`-ot hivja,
#   c) a fuggveny viselkedese helyes (funkcionalisan, nem mintaval).
# ⚠️ A `case`-AGAKBAN kell keresni, nem az egesz fajlban: a nevek a kommentekben
# is szerepelnek, tehat egy fajl-szintu grep akkor is zold lenne, ha valaki kiveszi
# az erteket a fehérlistabol, de a kommentet ottfelejti. A permission-listak MEG
# harom kulon `case`-ben allnak, ezert ez a segito tovabbra is kell.
case_arms() {                        # $1 = fajl -> csak a case-agak sorai
  # ⚠️ A vezeto APOSZTROF is megengedett: az idezojeles alternativakat az elso
  # valtozat regexe kihagyta, es igy ket ertek lathatatlan volt a tesztnek.
  grep -E "^[[:space:]]*'?[a-zA-Z0-9_-]+[^#]*\)[[:space:]]*;;" "$1" 2>/dev/null
}
VALIDATORS=("$ROOT/claude-agent-spawner" "$ROOT/bin/_bridge-lib.sh" "$ROOT/bin/fork-agent")
for f in "${VALIDATORS[@]}"; do
  is "nincs saját modell-lista: ${f:t}" \
     "$(grep -c 'opus|sonnet|haiku|fable' "$f")" "0"
  yes_ "a közös validátort hívja: ${f:t}" \
       grep -q 'agent_model_valid' "$f"
done
# A lista tartalma — a 2026-10-03-i meres szerint. Mindegyik id-t a CLI-vel
# probaltuk (`--print 'ok'`), nem a binaris `strings`-jebol vettuk: ott olyan is
# van, amihez a fiok nem fer hozza (`claude-fable-5-mythos-5` -> unrecognized_model).
for m in claude-fable-5-2 claude-haiku-5-5 \
         claude-opus-5-5 claude-sonnet-5-5 claude-fable-5-1 claude-opus-5 \
         claude-sonnet-5 claude-fable-5 claude-haiku-4-5 claude-opus-4-8 claude-opus-4-7; do
  yes_ "érvényes: $m"            agent_model_valid "$m"
  # ⚠️ A `[1m]` utotag MINDEN megadason mukodik (13 kombinacio lemerve) — korabban
  # csak az Opus/Sonnet rogzitett id-jein volt engedve, tehat a `/fork --model
  # 'opus[1m]'` ervenyes kerest utasitott el.
  yes_ "érvényes 1M-mel: ${m}[1m]" agent_model_valid "${m}[1m]"
done
for a in opus sonnet haiku fable; do
  yes_ "alias érvényes: $a"            agent_model_valid "$a"
  yes_ "alias érvényes 1M-mel: ${a}[1m]" agent_model_valid "${a}[1m]"
done
# ⚠️ A hamis iranyt is merni kell, kulonben egy mindig-igaz fuggveny is zold lenne.
no_  "elutasít ismeretlen modellt"   agent_model_valid claude-nincs-ilyen-9
no_  "elutasítja a mythost (nincs hozzáférés)" agent_model_valid claude-fable-5-mythos-5
no_  "elutasít üres megadást"        agent_model_valid ""
no_  "elutasít részleges nevet"      agent_model_valid claude-opus
no_  "a [1m] nem tesz érvényessé rosszat" agent_model_valid 'claude-nincs[1m]'
# ⚠️⚠️ HAIKU + AUTO: a CLI csendben MANUAL modra valt ("auto mode unavailable for
# this model" -> "⏸ manual mode on", merve 2026-10-04). Felugyelet nelkul ez az elso
# eszkozhivasnal orokre megall. NEM valtunk csendben modot, hanem elutasitjuk.
# 2026-11-10: a Haiku 5.5 MAR tamogatja (CLI 2.1.322, merve); a `haiku` alias erre mutat.
yes_ "a Haiku 5.5 támogat auto módot"                agent_model_supports_auto claude-haiku-5-5
yes_ "a haiku alias is (→ Haiku 5.5)"                agent_model_supports_auto haiku
yes_ "a Haiku 5.5 1M-mel is"                         agent_model_supports_auto 'claude-haiku-5-5[1m]'
yes_ "a dátumozott Haiku 5.5 is"                     agent_model_supports_auto claude-haiku-5-5-20261001
yes_ "a Fable 5.2 igen"                              agent_model_supports_auto claude-fable-5-2
no_  "a Haiku 4.5 nem támogat auto módot"            agent_model_supports_auto claude-haiku-4-5
no_  "a dátumozott Haiku sem"                        agent_model_supports_auto claude-haiku-4-5-20251001
no_  "1M utótaggal sem"                              agent_model_supports_auto 'claude-haiku-4-5[1m]'
no_  "a CLI szerint az opus-4-6 sem"                 agent_model_supports_auto claude-opus-4-6
yes_ "az Opus 5.5 igen"                              agent_model_supports_auto claude-opus-5-5
yes_ "a Sonnet 5.5 igen"                             agent_model_supports_auto claude-sonnet-5-5
no_  "Haiku + auto → elutasítva"                     agent_perm_check claude-haiku-4-5 auto
yes_ "Haiku + dontAsk → rendben"                     agent_perm_check claude-haiku-4-5 dontAsk
yes_ "Opus + auto → rendben"                         agent_perm_check claude-opus-5-5 auto
is   "és az üzenet megmondja, mit válasszon" \
     "$(agent_perm_check claude-haiku-4-5 auto 2>&1 | grep -c 'dontAsk')" "1"
yes_ "a spawner is ellenőrzi" grep -q 'agent_perm_check "$model" "$pm"' "$ROOT/claude-agent-spawner"
# Datumozott alak: a protokoll nem hasznalhat aliast (az sodrodik), es a napra
# pontos azonositot irja elo. Mintaval megy, nem egyenkent felsorolva.
yes_ "dátumozott alak érvényes"        agent_model_valid claude-haiku-4-5-20251001
yes_ "dátumozott + 1M is"              agent_model_valid 'claude-haiku-4-5-20251001[1m]'
yes_ "dátumozott -vN utótaggal is"     agent_model_valid claude-haiku-4-5-20251001-v1
yes_ "másik család dátumozott alakja"  agent_model_valid claude-sonnet-4-5-20250929
# ⚠️ A CSALAD-resz akkor is ismert legyen: a datum nem ad felmentest.
no_  "ismeretlen család + dátum → nem" agent_model_valid claude-nincs-ilyen-20251001
no_  "7 jegyű 'dátum' → nem"           agent_model_valid claude-haiku-4-5-2025100
no_  "9 jegyű 'dátum' → nem"           agent_model_valid claude-haiku-4-5-202510011
# ⚠️⚠️ A minta EXTENDED_GLOB-ot igenyel, ami NEM alapertelmezes. A fuggveny
# `setopt localoptions extended_glob`-bal vedi magat; ez az allitas azt meri, hogy
# a hivo shell beallitasa nem szamit — enelkul ERVENYES azonositot utasitana el.
is   "extended_glob nélkül is működik" \
     "$(zsh -c 'unsetopt extended_glob 2>/dev/null; source "'"$ROOT"'/bin/_models.sh"; agent_model_valid claude-haiku-4-5-20251001 && print ok || print nem')" "ok"
is   "és a hívó beállítását nem írja át" \
     "$(zsh -c 'unsetopt extended_glob 2>/dev/null; source "'"$ROOT"'/bin/_models.sh"; agent_model_valid opus >/dev/null; [[ -o extended_glob ]] && print atirta || print erintetlen')" "erintetlen"


# 3. Ugyanez a drift-osztaly a PERMISSION-listakra. 2026-08-29-ig ez nem volt
# kockazat (a hid fixen "auto"-t irt), de amiota a keres kerhet modot, mind a
# harom validatornak ugyanazt kell elfogadnia.
perm_set() {                         # $1 = fajl -> egy mod soronkent
  case_arms "$1" \
    | sed "s/)[[:space:]]*;;.*//; s/^[[:space:]]*//" \
    | tr '|' '\n' \
    | sed "s/^'//; s/'\$//; s/^[[:space:]]*//; s/[[:space:]]*\$//" \
    | grep -E '^(auto|acceptEdits|plan|dontAsk|manual|bypassPermissions)$' \
    | sort -u
}
psp=$(perm_set "${VALIDATORS[1]}")
is "a spawner permission-listája nem üres" "$([[ -n "$psp" ]] && print ok)" "ok"
for f in "${VALIDATORS[2]}" "${VALIDATORS[3]}"; do
  pother=$(perm_set "$f")
  if [[ "$psp" == "$pother" ]]; then
    ok "a permission-fehérlista azonos: ${VALIDATORS[1]:t} vs ${f:t}"
  else
    bad "a permission-fehérlista azonos: ${VALIDATORS[1]:t} vs ${f:t}" \
        "csak az egyikben: $(print -r -- "$psp"$'\n'"$pother" | sort | uniq -u | tr '\n' ' ')"
  fi
done

print "\n\033[1mhíd: emelt jogosultság csak gombnyomásra\033[0m"
# A `bypassPermissions` az egyetlen emelt mod. A felugyelet nelkuli agakon
# (idokorlatos felhatalmazas, gate:"audit") NEM ervenyesulhet — es ha egy hivo
# elfelejti megjelolni, hogy hogyan lett jovahagyva, akkor SEM.
is   "gombnyomásra érvényesül"           "$(bridge_effective_perm bypassPermissions button)" "bypassPermissions"
is   "felhatalmazás alatt visszaesik"    "$(bridge_effective_perm bypassPermissions grant)"  "auto"
is   "audit módban visszaesik"           "$(bridge_effective_perm bypassPermissions audit)"  "auto"
is   "jelöletlen hívónál visszaesik"     "$(bridge_effective_perm bypassPermissions '')"     "auto"
is   "a többi módot nem bántja"          "$(bridge_effective_perm acceptEdits '')"           "acceptEdits"

print "\n\033[1mprompt-limit\033[0m"
# 8192 ekezetes karakter = 16384 bajt: a doksi "8 KB"-ot iger, tehat BUKNIA kell.
long=$(printf 'á%.0s' {1..8192})
is   "8192 ékezetes karakter > 8 KB"    "$(( $(printf %s "$long" | wc -c) > 8192 ))" "1"
# A kommentben is szerepel a `wc -c`, ezert a TENYLEGES osszehasonlitasra
# szurunk, ne a magyarazatra.
is   "a spawner bájtot mér, nem karaktert" \
     "$(grep -cE '\(\(.*wc -c.*(>|<=) *8192' "$ROOT/claude-agent-spawner")" "1"
is   "a híd is bájtot mér"                 \
     "$(grep -cE '\(\(.*wc -c.*(>|<=) *8192' "$ROOT/bin/_bridge-lib.sh")" "1"
no_  "sehol nem maradt karakter-alapú 8192-es limit" \
     grep -qE '\(\( *\$\{#(prompt|task)\} *(<=|>) *8192' "$ROOT/claude-agent-spawner" "$ROOT/bin/_bridge-lib.sh"

print "\n\033[1mhíd: a tmux-session nevének feloldása\033[0m"
# A gyerekek `agent-<nev>` alatt futnak, a parancskozpont ELOTAG NELKUL. A hid
# fixen `agent-<nev>`-et keresett, ezert a `mac-main`-nek cimzett folytatas
# halottnak hitte a parancskozpontot es fel akarta tamasztani -> "nincs spec-je".
FAKE_SESSIONS=""
tmux() {                             # csak a has-session agat utanozzuk
  [[ "$1" == "has-session" ]] || return 1
  # ⚠️ A VALODI tmux szemantikaja: a `=nev` PONTOS egyezest ker, a sima `nev`
  # viszont PREFIXRE is illeszkedik. A korabbi mock a nyers sztringet
  # hasonlitotta, tehat a prefix-viselkedest egyaltalan nem modellezte — pont azt
  # nem, ami 2026-10-01-en ot hetre elrejtett egy halott agentet. Egy mock, ami
  # enyhebb a valosagnal, hamis zoldet termel.
  local want one
  want="${3#=}"; want="${want%:}"
  # ⚠️ zsh: a `=*` minta elejen az `=` EQUALS-EXPANZIOT indit (`=cmd` -> a cmd
  # utvonala), es az egesz `[[ ]]` elhasal — a fuggveny csendben nem-nullat ad.
  # Idezojelben az `=` literal.
  if [[ "$3" == "="* ]]; then
    [[ " $FAKE_SESSIONS " == *" $want "* ]]
  else
    for one in ${=FAKE_SESSIONS}; do
      [[ "$one" == "$want"* ]] && return 0
    done
    return 1
  fi
}
FAKE_SESSIONS="agent-valami valami"
is   "mindkettő létezik → az agent- előtagos nyer" \
     "$(agent_tmux_session valami)" "agent-valami"
FAKE_SESSIONS="mac-main"
is   "csak előtag nélküli (a parancsközpont) → azt adja" \
     "$(agent_tmux_session mac-main)" "mac-main"
FAKE_SESSIONS="valami-mas"
no_  "egyik sem létezik → hamis" agent_tmux_session nincs-ilyen
unfunction tmux

# A hirdetett lista (agents.json) es a folytatas NEM terhet el egymastol: ha a
# lista futonak mond egy agentet, a folytatasnak is meg kell talalnia.
CONT_BODY=$(sed -n '/^continue_agent() {/,/^}/p' "$ROOT/bin/_bridge-lib.sh")
yes_ "a folytatás a közös feloldót használja" \
     grep -q 'agent_tmux_session' <<< "$CONT_BODY"
# ⚠️ A fenti allitas ONMAGABAN gyenge: a fuggveny torzseben kesobb is szerepel a
# feloldo neve, ezert akkor is atmenne, ha az ELEJEN visszakerulne a fix nev.
# Ezt a lyukat mutacios teszt mutatta meg 2026-08-29-en.
no_  "a folytatás nem kódolja fixen a session nevét" \
     grep -q 'sess="agent-\$name"' <<< "$CONT_BODY"

print "\n\033[1mwatchdog: az újraindítás-számláló nullázása\033[0m"
# A korlat ("ne éledjen újra a végtelenségig") csak akkor ér valamit, ha a
# szamlalo NEM nullazodik kozvetlenul a spawn utan. Kulonben a 60 masodperc
# utan ismetlodve meghalo agent orokke ujraindul.
NOW=$(date -u +%s)
yes_ "régi bejegyzés (nincs restored_at) → nullázható" \
     restore_counter_should_reset 0 "$NOW" 120
no_  "éppen most állt vissza → NEM nullázható" \
     restore_counter_should_reset "$NOW" "$NOW" 120
no_  "60 másodperce fut (a tick alatt halna meg) → NEM nullázható" \
     restore_counter_should_reset "$((NOW - 60))" "$NOW" 120
yes_ "túlélt egy 300s-es ticket → nullázható" \
     restore_counter_should_reset "$((NOW - 300))" "$NOW" 120
# Pontosan a határon: a küszöb ELÉRÉSE már elég (>=), nem kell túllépni. E nélkül
# egy `>`-re csúszó feltétel némán átmenne a fenti négy állításon.
yes_ "pontosan a küszöbön (=min) → már nullázható" \
     restore_counter_should_reset "$((NOW - 120))" "$NOW" 120

print "\n\033[1melárvult nyilvántartás-bejegyzés\033[0m"
# ⚠️ 2026-08-31: a lezaras FELTETEL NELKUL kilepett, ha nem talalt futo sessiont —
# a `bridge-spawned` kivezetes sosem futott le. Egy magatol meghalt agent
# (osszeomlas, reboot, kezi kill) igy OROKRE bent ragadt: a nev foglalt maradt,
# es a "kiurult-e a nyilvantartas" ellenorzes hamis eredmenyt adott. A session
# hianya nem ok arra, hogy az allapotot koszosan hagyjuk.
SPJ="$TMP/spawned.json"
jq -n '{"halott-agent":{"request":"r1"},"elo-agent":{"request":"r2"}}' > "$SPJ"
( BRIDGE_SPAWNED="$SPJ" CLAUDE_AGENT_QUEUE="$TMP" \
  zsh "$ROOT/bin/agent-close-tree.sh" halott-agent drop keep ) >/dev/null 2>&1
no_  "a halott agent kikerül a nyilvántartásból" \
     eval 'jq -e ".[\"halott-agent\"]" "$SPJ" >/dev/null'
yes_ "a többi bejegyzés érintetlen marad" \
     eval 'jq -e ".[\"elo-agent\"]" "$SPJ" >/dev/null'
# ⚠️ 2026-09-01: a lezaras kivezette az agentet a bridge-spawned-bol es a
# fork-fabol, de a FELHATALMAZAS bent maradt.
# ⚠️ 2026-09-01: a kivezetes a fuggveny VEGEN allt, ezert a "nincs spec" ag
# (korai `return`) teljesen kihagyta — az agent eltunt, a bejegyzese bent
# maradt. Csonk-sessionnel reprodukalva. A kivezetesnek a spec-kereses ELOTT
# kell allnia, hogy minden agra vonatkozzon.
# ⚠️ A `head -1` HAMIS ZOLDET adott: a fajlban HAROM kivezetes van, es az elso a
# korai-kilepes ага, ami mindig a "no spec found" elott all. Az AGENTENKENTI
# kivezetest kell merni: `bridge_unregister_spawned "$NAME"`.
_ctln(){ grep -n "$1" "$ROOT/bin/agent-close-tree.sh" | tail -1 | cut -d: -f1 }
is   "a kivezetés a spec-keresés ELŐTT történik" \
     "$(( $(_ctln "bridge_unregister_spawned .\$NAME.") < $(_ctln "no spec found for") ))" "1"
yes_ "a lezárás a felhatalmazást is kivezeti" \
     grep -q 'bridge_grant_revoke_by_agent "$NAME"' "$ROOT/bin/agent-close-tree.sh"
yes_ "és jelzi is, hogy takarított" \
     grep -q 'az elárvult állapot eltakarítva' "$ROOT/bin/agent-close-tree.sh"

print "\n\033[1mszintetikus jóváhagyás — a regresszió automatizálása\033[0m"
# ⚠️ MIERT NEM BONGESZO. A kezenfekvo otlet az volt, hogy egy agent kattintson a
# Telegram Weben. Rossz: az agent a felhasznalo TELJES Telegramjahoz ferne hozza,
# a UI-automatizalas torekeny, es a gomb MAGA a merendo dolog. Ehelyett a
# Telegram VALASZAT utanozzuk — a fajlbol olvasott jovahagyas ugyanolyan
# callback_query lesz, es onnan a teljes meglevo kodut fut valtozatlanul.
yes_ "a teszt-csatorna csak létező könyvtárral él" \
     grep -q 'if \[\[ -d "$TESTCB_DIR" \]\]; then' "$ROOT/bin/bridge-poller.sh"
yes_ "csak reg-előtagú kérés-id fogadható el" \
     grep -q '\[\[ "$_rid" == reg\* \]\] && _istest=true' "$ROOT/bin/bridge-poller.sh"
# ⚠️ A QUEUE-KAPU gombja a spec UUID-jat viszi (`qa:8C58A834-…`), nem beszedes
# id-t — merve a naploban. Ha csak az elotagot neznenk, a G2 lepes
# SYNTHETIC-DENY-vel halna el, es az automatizalt kor pont ott bukna.
yes_ "a queue-kapu a spec NEVÉBŐL dönti el a teszt-voltot" \
     grep -q 'gated/$_rid.json' "$ROOT/bin/bridge-poller.sh"
# ⚠️ A spec NEVE a szulo prefixevel jon (`mac-main-regG2-…`), NEM `regG2-…`.
# Az elso valtozat `reg*` kezdetet vart; a teszt azert volt zold, mert KITALALT
# nevet hasznaltam. Elesben a G2 lepes SYNTHETIC-DENY-vel allt meg.
yes_ "a prefixelt spec-nevet is felismeri" \
     eval '[[ "mac-main-regG2-20260901i" == (reg[A-Z]*|*-reg[A-Z]*) ]]'
no_  "éles nevű kapuzott kérést viszont nem" \
     eval '[[ "mac-main-eles-munka" == (reg[A-Z]*|*-reg[A-Z]*) ]]'
yes_ "és a kód is ezt a mintát használja" \
     grep -q 'reg\[A-Z\]\*|\*-reg\[A-Z\]\*' "$ROOT/bin/bridge-poller.sh"
yes_ "az action fehérlistázott" \
     grep -q 'ok|no|g1|g8|gd|rv|nu|s8|sd|sw|qa|qn' "$ROOT/bin/bridge-poller.sh"
yes_ "minden ilyen esemény naplóba kerül" \
     grep -q 'SYNTHETIC-CALLBACK' "$ROOT/bin/bridge-poller.sh"
yes_ "a fájl egyszer használatos (felhasználáskor törlődik)" \
     grep -q 'rm -f "$_f"' "$ROOT/bin/bridge-poller.sh"
# ⚠️ SORREND: a gyujtes a getUpdates ELOTT fut. Eloszor utana tettem, es a
# teszt-fajlok nem fogytak el — a getUpdates idotullepesekor a poller mar
# kilepett. Egy teszt-eszkoz nem fugghet a Telegram elerhetosegetol.
yes_ "a teszt-csatorna a getUpdates ELŐTT fut" \
     eval 'awk "/TESTCB_DIR=/{t=NR} /tg_call getUpdates/{g=NR} END{exit !(t && g && t<g)}" "$ROOT/bin/bridge-poller.sh"'
yes_ "Telegram-hiba esetén is feldolgozza" \
     grep -q 'a teszt-csatorna igy is feldolgozasra kerul' "$ROOT/bin/bridge-poller.sh"
# A vizualis ellenorzest is kodba emeltuk: a gombos uzenet szovege lemezre kerul,
# igy a figyelmeztetesek megleTE PROGRAMBOL allithato, nem szemrevetelezessel.
# ⚠️ A KODSORT horgonyozzuk, ne a puszta stringet: a `.button.txt` a KOMMENTBEN
# is szerepel, es a mutacios proba (a kiiras torlese) igy HAMIS ZOLDET adott.
# Ez ma a negyedik ilyen — komment-egyezes miatti hamis allitas.
yes_ "a gombos üzenet szövege lemezre kerül" \
     grep -q 'print -r -- "$btn" > "$REQ_DIR/$id.button.txt"' "$ROOT/bin/bridge-relay.sh"

print "\n\033[1mújraindítás: argv-újraépítés (restart_argv)\033[0m"
# Egy VALODI, eles argv (mac-main-dsolar-mac, 2026-10-01) — orokolt fork, tehat
# a resume a SZULO atirata, es ott van a --fork-session is.
_A='/Users/x/.local/bin/claude --remote-control mac-main-dsolar-mac --permission-mode auto --model claude-opus-5 --effort high --brief --chrome --fork-session --append-system-prompt EZ-A-PROMPT --resume SZULO-ID --disallowed-tools AskUserQuestion'
_R="$(restart_argv "$_A" SAJAT-ID)"
# ⚠️ A SZULO session-idje nem maradhat benne: azzal a gyerek a szulo
# beszelgeteset folytatna — pont a szerep-atveteli hiba.
is   "a szülő session-idje eltűnik"   "$(print -r -- "$_R" | grep -c '^SZULO-ID$')" "0"
is   "a saját session-id bekerül"     "$(print -r -- "$_R" | grep -c '^SAJAT-ID$')" "1"
is   "pontosan egy --resume van"      "$(print -r -- "$_R" | grep -c '^--resume$')" "1"
# ⚠️ A --fork-session ujra elagaztatna: minden ujrainditas UJ session-id-t adna.
is   "a --fork-session eldobva"       "$(print -r -- "$_R" | grep -c '^--fork-session$')" "0"
# ⚠️ Az ertekes kapcsolok ERTEKE is megmarad (nem csak a kapcsolo).
is   "a disallowed-tools értéke megmarad" "$(print -r -- "$_R" | grep -c '^AskUserQuestion$')" "1"
is   "a system-prompt értéke megmarad"    "$(print -r -- "$_R" | grep -c '^EZ-A-PROMPT$')" "1"
# ⚠️ Pozicionalis prompt: resume mellett UJ FORDULOKENT szallna be.
_B='/Users/x/.local/bin/claude --remote-control a --brief Ez-egy-kezdo-prompt'
is   "a pozicionális prompt eldobva"  "$(restart_argv "$_B" S | grep -c 'Ez-egy-kezdo-prompt')" "0"
# ⚠️ A worktree mar letezik; ujra atadva masodikat nyitna.
_C='/Users/x/.local/bin/claude --remote-control a --worktree=a --brief'
is   "a --worktree eldobva"           "$(restart_argv "$_C" S | grep -c 'worktree')" "0"

print "\n\033[1mátirat-könyvtár: a CLI névképzése\033[0m"
# ⚠️ 2026-10-06: a nevkepzes csak `/`-t es `.`-t csereltee, a CLI viszont MINDEN
# nem-alfanumerikus karaktert (`e.replace(/[^a-zA-Z0-9]/g,"-")`). A `_KUTATÁS`
# munkakonyvtaru agentnel a kuldes-ellenorzes rossz helyen kereste az atiratot, es
# hamis PROMPT-LOST-ot jelentett (a feladat megerkezett) — sikertelen ellenorzes
# utan pedig a kuldo masodszor is elkuldi a feladatot. A vart ertekek az ELES
# lemezrol vannak (a CLI altal letrehozott konyvtarnevek).
is   "ékezet és aláhúzás → kötőjel" \
     "$(cc_project_slug '/Users/x/ClaudeProjects/_KUTATÁS')" "-Users-x-ClaudeProjects--KUTAT-S"
is   "a pont is kötőjel"            "$(cc_project_slug '/Users/x/sziklaizsolt.hu')" "-Users-x-sziklaizsolt-hu"
is   "worktree-útvonal"             "$(cc_project_slug '/Users/x/P/.claude/worktrees/a-b')" "-Users-x-P--claude-worktrees-a-b"
# A JS a UTF-16 KODEGYSEGEKET cserelI: a BMP-n kivuli karakter (emoji) KET kotojel.
is   "emoji = két kötőjel (mint a JS)" "$(cc_project_slug '/t/a😀b')" "-t-a--b"
# ⚠️ KARAKTERENKENT, nem bajtonkent — egy C-locale-u hivo (launchd) mellett is.
is   "C-locale-ű hívóból is karakterenként" \
     "$(LC_ALL=C zsh -c 'source "'"$ROOT"'/bin/_agent-lib.sh"; cc_project_slug "/a/_KUTATÁS"')" "-a--KUTAT-S"
# 200 karakter felett a CLI csonkol es hash-t fuz hozza; az elotaggal talaljuk meg.
_TH=$(mktemp -d "$TMPDIR/th.XXXX")
_long="/$(printf 'a%.0s' {1..250})"
_pre=$(cc_project_slug "$_long"); mkdir -p "$_TH/.claude/projects/${_pre[1,200]}-abc123"
is   "200 felett a hash-elt könyvtárat is megtalálja" \
     "$(HOME="$_TH" zsh -c 'source "'"$ROOT"'/bin/_agent-lib.sh"; transcript_dir "$1"' _ "$_long" | sed 's|.*/||')" "${_pre[1,200]}-abc123"
rm -rf "$_TH"
# A kuldo NEM tarthat sajat masolatot a nevkepzesrol (az csuszott el).
is   "a küldő nem tart saját névképzést" \
     "$(grep -c "sed 's|/|-|g" "$ROOT/bin/_agent-lib.sh")" "0"
yes_ "a küldő a közös transcript_dir-t használja" grep -q 'tdir=$(transcript_dir "$cwd")' "$ROOT/bin/_agent-lib.sh"
# ...es a sajat atiratot munkamenet-azonositoval keresi, konyvtarnevtol fuggetlenul
yes_ "a saját átiratot session-id alapján keresi" grep -q '"$HOME/.claude/projects"/\*/"$_osid.jsonl"' "$ROOT/bin/_agent-lib.sh"

print "\n\033[1mkill-utak: a fork-fát is takarítják\033[0m"
# ⚠️ 2026-10-03: a `kill-one` (es a ra epulo `kill-tree`) nem vette ki a gyereket a
# fork-fabol — egy eles proba utan egy halott fork ott maradt. Funkcionalisan merjuk,
# izolalt fajlokkal, csonk tmux-szal (valodi session nem halhat meg).
_KT=$(mktemp -d); mkdir -p "$_KT/live" "$_KT/bin"
print '#!/bin/sh\nexit 0' > "$_KT/bin/tmux"; chmod +x "$_KT/bin/tmux"
print '{"kt-gyerek-x":"kt-szulo","kt-masik":"kt-szulo"}' > "$_KT/tree.json"
env PATH="$_KT/bin:$PATH" FORK_TREE="$_KT/tree.json" CLAUDE_AGENT_LIVE="$_KT/live" CLAUDE_AGENT_QUEUE="$_KT" \
    zsh "$ROOT/bin/agent-kill-one.sh" kt-gyerek-x >/dev/null 2>&1
is   "a kill-one kiveszi a fork-fából"    "$(jq -r '."kt-gyerek-x" // "nincs"' "$_KT/tree.json")" "nincs"
is   "a többi bejegyzéshez nem nyúl"      "$(jq -r '."kt-masik" // "nincs"' "$_KT/tree.json")" "kt-szulo"
rm -rf "$_KT"
# A kill-all MINDEN agent-* sessiont kiloine — tesztben NEM futtathato. Ott a forrast nezzuk.
yes_ "a kill-all is üríti a fork-fát" grep -q "print '{}' > \"\$FORK_TREE\"" "$ROOT/bin/agent-kill-all.sh"

print "\n\033[1mkísérlet-felhatalmazás (xgrant)\033[0m"
# Izolalt vilag: sajat allapot, sajat config, sajat tmux-sessionok a szulokre es a
# gyerekekre. Az eles ~/.claude-hoz nem nyul.
if command -v tmux >/dev/null 2>&1 && tmux new-session -d -s "xg-probe-$$" 'sleep 1' 2>/dev/null; then
  tmux kill-session -t "=xg-probe-$$" 2>/dev/null
  XG=$(mktemp -d)
  XPA="mac-main-xgpa-$$"; XPB="mac-main-xgpb-$$"
  # ⚠️ A TAKARITAS A KILEPESI CSAPDABA kerul, nem a szakasz vegere: ha a suite
  # kozben megszakad (egy `set -u` elegendo), a vegen allo kill nem fut le, es
  # eldobhato sessionok maradnak a gepen. Az elso valtozatban pontosan igy lett.
  trap 'rm -rf "$TMP" "$XG"; for _s in "agent-$XPA" "agent-$XPB" "agent-$XPA-k3"; do tmux kill-session -t "=$_s" 2>/dev/null; done' EXIT
  tmux new-session -d -s "agent-$XPA" 'sleep 600'
  tmux new-session -d -s "agent-$XPB" 'sleep 600'
  print '{"user_id":1,"parents":["mac-main"],"experiment":{"max_forks":50,"max_hours":12,"max_parallel":4}}' > "$XG/allow.json"
  _xenv() { env BRIDGE_STATE="$XG/state.json" BRIDGE_CONFIG="$XG/allow.json" BRIDGE_DIR="$XG/bridge" \
              CLAUDE_AGENT_QUEUE="$XG/q" BRIDGE_LOG="$XG/bridge.log" "$@" }
  mkdir -p "$XG/q" "$XG/bridge/requests"
  _xreq() {                          # $1 = jq-modositas a jo keresen -> validate kilepes + kimenet
    jq -n --arg a "$XPA" --arg b "$XPB" \
      '{action:"experiment", requested_by:"mac-main-vegrehajto", parents:[$a,$b], forks:20,
        hours:2, parallel:2, model:"claude-haiku-4-5-20251001", no_ask:true,
        permission_mode:"dontAsk", purpose:"proba"}' \
      | jq "$1" > "$XG/r.json"
    _xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; validate_request "'"$XG"'/r.json"' 2>&1
  }
  is   "érvényes kísérlet-kérés → mode=experiment" "$(_xreq . | jq -r .mode 2>/dev/null)" "experiment"
  # A hamis irany: minden parameter KULON, kulonben egy mindig-igaz validator is zold lenne.
  no_  "forks=0 elutasítva"               eval '_xreq ".forks=0" | jq -e .mode >/dev/null 2>&1'
  no_  "a plafon feletti forks elutasítva" eval '_xreq ".forks=51" | jq -e .mode >/dev/null 2>&1'
  yes_ "és a plafon NEVE is ott van a hibában" eval '_xreq ".forks=51" | grep -q "experiment.max_forks"'
  no_  "a plafon feletti hours elutasítva" eval '_xreq ".hours=13" | jq -e .mode >/dev/null 2>&1'
  no_  "parallel > forks elutasítva"       eval '_xreq ".forks=3|.parallel=4" | jq -e .mode >/dev/null 2>&1'
  no_  "modell nélkül elutasítva"          eval '_xreq "del(.model)" | jq -e .mode >/dev/null 2>&1'
  no_  "bypassPermissions elutasítva"      eval '_xreq ".permission_mode=\"bypassPermissions\"" | jq -e .mode >/dev/null 2>&1'
  no_  "nem futó szülő elutasítva"         eval '_xreq ".parents=[\"mac-main-nincs-ilyen-xg\"]" | jq -e .mode >/dev/null 2>&1'
  no_  "a gyökér nem lehet szülő"          eval '_xreq ".parents=[\"mac-main\"]" | jq -e .mode >/dev/null 2>&1'
  no_  "requested_by nélkül elutasítva"    eval '_xreq "del(.requested_by)" | jq -e .mode >/dev/null 2>&1'
  # ⚠️ A PREFIX NEM AD FELMENTEST: a `mac-main-xgpa-$$` futo session PREFIXE nem
  # szulo. A prefix-illesztes ezen a heten tobbszor rossz agentet talalt meg.
  # ⚠️ A prefixnek EGYERTELMUNEK kell lennie. Az elso valtozat `mac-main-xgp`-t
  # hasznalt, ami KET sessionre is illeszkedett (xgpa, xgpb) — es ketertelmu prefixre
  # a tmux maga ad hibat. A mutacios proba (prefix-illesztesre visszaallitott ellenorzes)
  # igy at sem ment a teszten: a ketertelmuseg eltakarta a hibat. Ez a prefix csak
  # EGY futo sessionre illeszkedik.
  no_  "egy futó agent PREFIXE nem szülő"  eval '_xreq ".parents=[\"mac-main-xgpa\"]" | jq -e .mode >/dev/null 2>&1'

  # --- a felhatalmazas letrejotte es a helyfoglalas
  _xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"
    req=$(validate_request "'"$XG"'/r.json" 2>/dev/null) || exit 1
    xgrant_from_request xg1 "$req" >/dev/null' 2>/dev/null
  _xq() { jq -r "$1" "$XG/state.json" 2>/dev/null }
  _xc() { _xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_claim "$@"' _ "$@" >/dev/null 2>&1; print $? }
  # (az utolso _xreq a requested_by NELKULI keres volt -> ujra a jot irjuk ki)
  _xreq . >/dev/null
  _xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"
    req=$(validate_request "'"$XG"'/r.json") && xgrant_from_request xg1 "$req" >/dev/null' 2>/dev/null
  is   "a felhatalmazás létrejött, 0 felhasználva"   "$(_xq '.xgrants.xg1.used')" "0"
  is   "a lejárat a jövőben van"  "$(( $(_xq '.xgrants.xg1.until') > $(date -u +%s) ))" "1"
  is   "jó szülő + modell → foglalás sikerül"  "$(_xc xg1 "$XPA" claude-haiku-4-5-20251001 true dontAsk "$XPA-k1")" "0"
  is   "és a számláló nő"                      "$(_xq '.xgrants.xg1.used')" "1"
  is   "idegen szülő → nem"     "$(_xc xg1 mac-main-mas claude-haiku-4-5-20251001 true dontAsk k)" "1"
  is   "eltérő modell → nem"    "$(_xc xg1 "$XPA" claude-opus-5-5 true auto k)" "1"
  is   "eltérő --no-ask → nem"  "$(_xc xg1 "$XPA" claude-haiku-4-5-20251001 false auto k)" "1"
  is   "emelt jogosultság → nem" "$(_xc xg1 "$XPA" claude-haiku-4-5-20251001 true bypassPermissions k)" "1"
  is   "a hibás kísérletek nem fogyasztanak" "$(_xq '.xgrants.xg1.used')" "1"
  # ⚠️ A PARHUZAMOS KERET a meg EL NEM INDULT gyereket is szamolja: a foglalas es a
  # session felallasa kozott masodpercek telnek el, es ket gyors fork kulonben
  # mindketto szabadnak latna ugyanazt a helyet.
  is   "2. foglalás (parallel=2) sikerül"    "$(_xc xg1 "$XPB" claude-haiku-4-5-20251001 true dontAsk "$XPB-k2")" "0"
  is   "a 3. — két még el sem indult gyerek mellett — VÁRJ (75)" \
       "$(_xc xg1 "$XPA" claude-haiku-4-5-20251001 true dontAsk "$XPA-k3")" "75"
  # A fuggo hely lejar -> felszabadul (a fork kozben elhalt, csapda nelkul).
  is   "a lejárt függő foglalás felszabadul" \
       "$(env XGRANT_PENDING_SEC=0 BRIDGE_STATE="$XG/state.json" BRIDGE_CONFIG="$XG/allow.json" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_claim xg1 "'"$XPA"'" claude-haiku-4-5-20251001 true dontAsk "'"$XPA"'-k3" >/dev/null 2>&1; print $?')" "0"
  # Az ELO session viszont lejarat utan is foglal.
  tmux new-session -d -s "agent-$XPA-k3" 'sleep 600'
  is   "az élő gyerek lejárat után is foglal" \
       "$(env XGRANT_PENDING_SEC=0 BRIDGE_STATE="$XG/state.json" BRIDGE_CONFIG="$XG/allow.json" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_claim xg1 "'"$XPA"'" claude-haiku-4-5-20251001 true dontAsk "'"$XPA"'-k4" >/dev/null 2>&1; print $?')" "0"
  tmux kill-session -t "=agent-$XPA-k3" 2>/dev/null
  _xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_release xg1 "'"$XPA"'-k4"' >/dev/null 2>&1
  is   "a visszaadott hely csökkenti a számlálót" "$(_xq '.xgrants.xg1.used')" "3"
  is   "és kikerül a gyerekek közül" "$(_xq '[.xgrants.xg1.children[].name] | index("'"$XPA"'-k4")')" "null"
  # Leallitas, kifogyas, lejarat
  jq '.xgrants.xg1.stopped = true' "$XG/state.json" > "$XG/s" && mv "$XG/s" "$XG/state.json"
  is   "leállított felhatalmazás → nem" "$(_xc xg1 "$XPA" claude-haiku-4-5-20251001 true dontAsk kx)" "1"
  jq '.xgrants.xg1.stopped = false | .xgrants.xg1.used = 20' "$XG/state.json" > "$XG/s" && mv "$XG/s" "$XG/state.json"
  is   "elfogyott felhatalmazás → nem" "$(_xc xg1 "$XPA" claude-haiku-4-5-20251001 true dontAsk kx)" "1"
  jq '.xgrants.xg1.used = 0 | .xgrants.xg1.until = 1' "$XG/state.json" > "$XG/s" && mv "$XG/s" "$XG/state.json"
  is   "lejárt felhatalmazás → nem"   "$(_xc xg1 "$XPA" claude-haiku-4-5-20251001 true dontAsk kx)" "1"

  # --- VALODI parhuzamossag a zarra: 6 egyideju foglalas, parallel=2 -> pontosan 2
  jq '.xgrants.xg1.until = 9999999999 | .xgrants.xg1.used = 0 | .xgrants.xg1.children = []' \
     "$XG/state.json" > "$XG/s" && mv "$XG/s" "$XG/state.json"
  for i in 1 2 3 4 5 6; do
    ( _xc xg1 "$XPA" claude-haiku-4-5-20251001 true dontAsk "$XPA-par$i" > "$XG/par$i" ) &
  done; wait
  is   "6 egyidejű foglalásból pontosan 2 sikerül (a zár tart)" \
       "$(cat "$XG"/par* | grep -cx 0)" "2"
  is   "és a számláló is pontosan 2" "$(_xq '.xgrants.xg1.used')" "2"

  # --- fork-agent --grant
  jq '.xgrants.xg1.used = 0 | .xgrants.xg1.children = []' "$XG/state.json" > "$XG/s" && mv "$XG/s" "$XG/state.json"
  mkdir -p "$XG/home/.local/bin" "$XG/proj"
  # ⚠️ CSONK `claude` es `tmux` — ugyanazert, mint a fenti fork-teszteknel: egy
  # mutacioval kiiktatott or mellett a fork VEGIGMENNE, es csonk nelkul ELO Claude
  # sessiont inditana (2026-08-30-an ketszer megtortent). Az elso valtozatom ezt
  # kihagyta: helyben a VALODI claude-ot es tmux-ot hasznalta, a CI-ben pedig
  # (ahol nincs claude) a fork-agent mar a 37. sorban meghalt — a tesztek
  # "rossz okbol" voltak zoldek, illetve pirosak.
  ln -sf "$(command -v jq)" "$XG/home/.local/bin/jq"
  for _b in tmux claude; do
    print '#!/bin/sh\nexit 1' > "$XG/home/.local/bin/$_b"; chmod +x "$XG/home/.local/bin/$_b"
  done
  _fg() { env HOME="$XG/home" CLAUDE_CODE_SESSION_ID=teszt-sid CLAUDE_AGENT_NAME="$1" \
            CLAUDE_AGENT_QUEUE="$XG/q" FORK_TREE="$XG/q/fork-tree.json" CLAUDE_AGENT_ROOT="$XG/proj" \
            BRIDGE_STATE="$XG/state.json" BRIDGE_CONFIG="$XG/allow.json" BRIDGE_DIR="$XG/bridge" \
            zsh "$ROOT/bin/fork-agent" "${@:2}" 2>&1 }
  print '{}' > "$XG/q/fork-tree.json"; : > "$XG/q/fork.log"
  # ⚠️ A KILEPESI CSAPDA: a foglalas a cwd-ellenorzes ELOTT tortenik; ha utana barmi
  # elbukik, a helyet vissza kell adni, kulonben a felhatalmazas elbukott
  # inditasokra fogyna el. A nem letezo cwd ezt meri — valodi agent nem indul.
  # ⚠️ KET allitas EGYUTT bizonyit: (1) a fork a cwd-ig jutott — a foglalas a
  # cwd-ellenorzes ELOTT van, tehat MEGTORTENT; (2) utana a szamlalo ujra 0 — tehat
  # a csapda VISSZAADTA. A (2) onmagaban akkor is zold lenne, ha a foglalas meg sem
  # tortenik (az elso valtozat igy volt gyenge: a CI-ben a fork-agent mar a 37.
  # sorban meghalt, es ez az allitas megis zold maradt).
  _xo=$(_fg "$XPA" xgfork --grant xg1 --cwd nincs-ilyen)
  is   "a felhatalmazott fork a foglaláson túljutott" "$(print -r -- "$_xo" | grep -c 'a cwd nem létezik')" "1"
  is   "és elbukott fork után a hely visszajár" "$(_xq '.xgrants.xg1.used')" "0"
  yes_ "idegen szülőből a felhatalmazás nem enged" \
       eval '_fg mac-main-idegen-xg xgfork --grant xg1 --cwd nincs-ilyen | grep -q "nincs a felhatalmazásban"'
  yes_ "nem létező felhatalmazás → hiba" \
       eval '_fg "$XPA" xgfork --grant nincs-ilyen-xg --cwd nincs-ilyen | grep -q "nincs ilyen kísérlet-felhatalmazás"'
  # ⚠️ A SEBESSEGKORLAT: tele a naplo (10 normal fork) -> a normal fork elbukik,
  # a felhatalmazott viszont tovabbjut (a cwd-n bukik, vagyis az oron at jutott).
  for i in 1 2 3 4 5 6 7 8 9 10; do print "$(date -u +%Y-%m-%dT%H:%M:%SZ) FORKED p$i from=x" >> "$XG/q/fork.log"; done
  yes_ "tele naplóval a normál fork sebességkorlátba fut" \
       eval '_fg "$XPA" xgnorm --cwd nincs-ilyen | grep -q "sebességkorlát"'
  yes_ "a felhatalmazott fork a sebességkorláton túljut" \
       eval '_fg "$XPA" xgfork --grant xg1 --cwd nincs-ilyen | grep -q "a cwd nem létezik"'
  # ...es a felhatalmazott forkok NEM toltik a globalis keretet (kulonben egy futo
  # kiserlet ~5 oran at minden mas agent forkjat blokkolna).
  : > "$XG/q/fork.log"
  for i in 1 2 3 4 5 6 7 8 9 10; do print "$(date -u +%Y-%m-%dT%H:%M:%SZ) FORKED g$i from=x grant=xg1" >> "$XG/q/fork.log"; done
  yes_ "a felhatalmazott forkok nem töltik a globális sebességkeretet" \
       eval '_fg "$XPA" xgnorm --cwd nincs-ilyen | grep -q "a cwd nem létezik"'

  # --- agent-exp-fork: CSAK felhatalmazas alatt
  yes_ "a wrapper azonosító nélkül nem indul" \
       eval 'zsh "$ROOT/bin/agent-exp-fork" 2>&1 | grep -q "használat"'
  yes_ "a hívó nem adhat meg --requested-by-t" \
       eval 'zsh "$ROOT/bin/agent-exp-fork" xg1 suf --requested-by x 2>&1 | grep -q "nem adható meg"'
  yes_ "a hívó nem adhat meg saját --grant-ot" \
       eval 'zsh "$ROOT/bin/agent-exp-fork" xg1 suf --grant mas 2>&1 | grep -q "nem adható meg"'
  yes_ "a wrapper tényleg felhatalmazás alá teszi (ismeretlen id → elutasítás)" \
       eval 'env CLAUDE_AGENT_NAME="$XPA" BRIDGE_STATE="$XG/state.json" CLAUDE_AGENT_QUEUE="$XG/q" FORK_TREE="$XG/q/fork-tree.json" CLAUDE_AGENT_ROOT="$XG/proj" HOME="$XG/home" CLAUDE_CODE_SESSION_ID=t zsh "$ROOT/bin/agent-exp-fork" nincs-xg suf --cwd nincs-ilyen 2>&1 | grep -q "nincs ilyen kísérlet-felhatalmazás"'

  # --- HAIKU + AUTO a hidon es a kiserletben
  no_  "kísérlet Haikuval, mód nélkül (auto) → elutasítva" eval '_xreq "del(.permission_mode)" | jq -e .mode >/dev/null 2>&1'
  yes_ "és az indok a manual-váltás"   eval '_xreq "del(.permission_mode)" | grep -q "nem támogatja az auto módot"'
  is   "a felhatalmazás rögzíti a módot" "$(_xreq . | jq -r .permission_mode)" "dontAsk"
  # a foglalasnal a modnak EGYEZNIE kell a felhatalmazasevel
  jq '.xgrants.xg1.until = 9999999999 | .xgrants.xg1.used = 0 | .xgrants.xg1.children = [] | .xgrants.xg1.stopped = false' \
     "$XG/state.json" > "$XG/s" && mv "$XG/s" "$XG/state.json"
  is   "eltérő jogosultsági mód → nem" "$(_xc xg1 "$XPA" claude-haiku-4-5-20251001 true auto kpm)" "1"
  # hid, sima fork-keres
  print '{"parent":"mac-main","task":"x","model":"claude-haiku-4-5-20251001"}' > "$XG/f.json"
  is   "hídon Haiku-fork mód nélkül → elutasítva" \
       "$(_xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; validate_request "'"$XG"'/f.json"' 2>&1 | grep -c 'nem támogatja az auto módot')" "1"
  # fork-agent (csonkokkal: elo session nem indulhat)
  yes_ "a fork-agent Haiku + auto mellett nem indul" \
       eval '_fg "$XPA" hk --model claude-haiku-4-5-20251001 --cwd nincs-ilyen | grep -q "nem támogatja az auto módot"'
  yes_ "dontAsk-kal túljut az ellenőrzésen" \
       eval '_fg "$XPA" hk --model claude-haiku-4-5-20251001 --permission-mode dontAsk --cwd nincs-ilyen | grep -q "a cwd nem létezik"'

  # --- export: PONTOS mezoegyezes (2026-10-04: az `opus5` az `opus55` forkjait is
  # beszamolta; a javasolt `grep -E` pedig a PONTOS azonositonal bukott volna el,
  # mert regexben a pont barmilyen karakter)
  _EG=$(mktemp -d "$TMPDIR/eg.XXXX"); mkdir -p "$_EG/q"
  print -l "2026-10-04T08:00:00Z FORKED a1 from=p grant=opus5" \
           "2026-10-04T08:01:00Z FORKED b1 from=p grant=opus55" \
           "2026-10-04T08:02:00Z FORKED b2 from=p grant=opus55" \
           "2026-10-04T08:03:00Z FORKED c1 from=p grant=opusX5" \
           "2026-10-04T08:04:00Z FORKED d1 from=p grant=opus.5" > "$_EG/q/fork.log"
  print '{"xgrants":{"opus5":{},"opus55":{},"opus.5":{}}}' > "$_EG/state.json"
  _egc() { env BRIDGE_STATE="$_EG/state.json" CLAUDE_AGENT_QUEUE="$_EG/q" zsh "$ROOT/bin/agent-grant-export" "$1" 2>/dev/null | jq -r .fork_count }
  is   "az opus5 exportja csak a sajátját számolja (nem az opus55-ét)" "$(_egc opus5)" "1"
  is   "az opus55-é a sajátját"                                       "$(_egc opus55)" "2"
  is   "a PONTOT tartalmazó azonosító sem illeszkedik másra"         "$(_egc opus.5)" "1"
  rm -rf "$_EG"

  # --- export a replikacios csomagnak
  _xex=$(env BRIDGE_STATE="$XG/state.json" CLAUDE_AGENT_QUEUE="$XG/q" zsh "$ROOT/bin/agent-grant-export" xg1 2>/dev/null)
  is   "az export a felhatalmazást adja"          "$(print -r -- "$_xex" | jq -r .grant.forks)" "20"
  is   "és a jóváhagyás tényét is"                "$(print -r -- "$_xex" | jq -r '.grant.approved_at > 0')" "true"
  is   "és az alatta indult forkokat"             "$(print -r -- "$_xex" | jq -r .fork_count)" "10"
  is   "a forkok szülője is benne van"            "$(print -r -- "$_xex" | jq -r '.forks[0].parent')" "x"

  # --- merfoldkovek: egyszer-egyszer, forkonkent nem
  jq '.xgrants.xg1.used = 10 | .xgrants.xg1.notified = [] | .xgrants.xg1.until = 9999999999' \
     "$XG/state.json" > "$XG/s" && mv "$XG/s" "$XG/state.json"
  : > "$XG/bridge.log"
  _xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_tick' >/dev/null 2>&1
  is   "50%-nál a 25 és az 50 mérföldkő is rögzül" "$(_xq '.xgrants.xg1.notified | sort | map(tostring) | join(",")')" "25,50"
  # ⚠️ ...DE CSAK EGY UZENET megy, a TENYLEGES aranyt mutatva. Az eles proban
  # (2026-10-03) ket uzenet jott egyszerre, es az egyik azt irta: "25% — 1/2 fork".
  is   "és egy körben csak EGY értesítés megy" "$(grep -c 'XGRANT-MILESTONE xg1' "$XG/bridge.log")" "1"
  is   "a tényleges arányt mutatja (10/20 = 50%)" "$(grep -c 'XGRANT-MILESTONE xg1 50% (10/20' "$XG/bridge.log")" "1"
  _xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_tick' >/dev/null 2>&1
  is   "és a második kör nem ismétli"           "$(_xq '.xgrants.xg1.notified | length')" "2"
  jq '.xgrants.xg1.until = 1' "$XG/state.json" > "$XG/s" && mv "$XG/s" "$XG/state.json"
  _xenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_tick' >/dev/null 2>&1
  is   "lejáratkor egyszer szól"                 "$(_xq '.xgrants.xg1.notified | index("exp") != null')" "true"

  # --- AUDIT MODBAN IS GOMB KELL. Audit modban minden keres azonnal fut, de egy
  # felhatalmazas megsokszorozodik (egy jovahagyas = szazakat indito allo engedely).
  print '{"user_id":1,"gate":"audit","parents":["mac-main"],"experiment":{"max_forks":50,"max_hours":12,"max_parallel":4}}' > "$XG/allow-audit.json"
  _xreq . >/dev/null
  cp "$XG/r.json" "$XG/bridge/requests/xaudit.json"
  _rout=$(env BRIDGE_STATE="$XG/state.json" BRIDGE_CONFIG="$XG/allow-audit.json" BRIDGE_DIR="$XG/bridge" \
            CLAUDE_AGENT_QUEUE="$XG/q" BRIDGE_LOG="$XG/bridge.log" zsh "$ROOT/bin/bridge-relay.sh" --dry-run 2>&1)
  is   "audit módban a kísérlet is jóváhagyásra vár" "$(print -r -- "$_rout" | grep -c 'jóváhagyásra várna: xaudit')" "1"
  is   "és nem jön létre felhatalmazás gomb nélkül"  "$(jq -r '.xgrants.xaudit // "nincs"' "$XG/state.json")" "nincs"
  # A leallito gomb a teszt-csatornan is hasznalhato (a regresszios kor automatizalhato).
  yes_ "a leállító gomb a teszt-csatornán engedett" grep -q 'qa|qn|xs)' "$ROOT/bin/bridge-poller.sh"

  # --- az eles proba (2026-10-03) harom UX-hibaja
  # 1) a JOVAHAGYOTT uzenet eltuntette a szamokat (helyben atirodott egy rovidre)
  _xa=$(env BRIDGE_LANG=hu zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; t m.xapproved id kerv "a, b" 290 8 5 modell nem "2026-10-03 21:44"')
  is   "a jóváhagyott üzenet megtartja a darabszámot" "$(print -r -- "$_xa" | grep -c '290 fork')" "1"
  is   "és a lejáratot is kiírja"                      "$(print -r -- "$_xa" | grep -c '21:44')" "1"
  # 2) a csatolmany felirata "Agent-inditasi keres" volt, szamok nelkul
  _xc=$(env BRIDGE_LANG=hu zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; t m.xcaption id 290 8 5')
  is   "a kísérlet csatolmánya a kísérletet nevezi meg" "$(print -r -- "$_xc" | grep -c 'Kísérlet-felhatalmazás')" "1"
  is   "és a számokat is mutatja"                       "$(print -r -- "$_xc" | grep -c '290 fork')" "1"
  yes_ "a relay kísérletnél ezt a feliratot küldi" grep -q 't m.xcaption "$id"' "$ROOT/bin/bridge-relay.sh"
  # 3) a szulok jovahagyasa nem mondta meg, KI kerte
  is   "a queue-kapu jóváhagyása kiírja, ki kérte" \
       "$(env BRIDGE_LANG=hu zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; t m.qapproved nev mac-main' | grep -c 'kérte: <code>mac-main')" "1"
  # ⚠️ ...es a kert-et az ATHELYEZES ELOTT olvassuk: a new/ alol a spawner azonnal elviheti.
  is   "a kérte-mezőt a gated/ specből olvassa" "$(grep -c '_qrb=$(jq -r .\.requested_by // "?". "$gspec"' "$ROOT/bin/bridge-poller.sh")" "1"
  # a masodik leallitas mar ne irjon at semmit
  yes_ "a második leállító nyomás csak jelez" grep -q 'XGRANT-STOP-ALREADY' "$ROOT/bin/bridge-poller.sh"

  # --- a jovahagyo uzenet: MINDEN parameter rajta, mindket nyelven
  _xm=$(env BRIDGE_LANG=hu zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; t m.xask id kervenyezo "a, b" 290 8 5 claude-haiku-4-5 nem cel')
  # ⚠️ NEM `yes_ … print … | grep`: a cso a yes_-t ALHEJBA viszi, es a szamlaloja
  # elvesz — az allitas lefut, de nem szamit. (Mar egyszer igy esett ki egy allitas.)
  is   "a jóváhagyó üzenet kiírja a darabszámot" "$(print -r -- "$_xm" | grep -c '290 fork')" "1"
  is   "és a párhuzamosságot"  "$(print -r -- "$_xm" | grep -c '5 párhuzamosan')" "1"
  is   "és az órát"            "$(print -r -- "$_xm" | grep -c '8 óra')" "1"
  is   "angolul is"            "$(env BRIDGE_LANG=en zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; t btn.xapprove')" "✅ Approve"

  tmux kill-session -t "=agent-$XPA" 2>/dev/null; tmux kill-session -t "=agent-$XPB" 2>/dev/null
  rm -rf "$XG"; trap 'rm -rf "$TMP"' EXIT
else
  print "  \033[33m⚠\033[0m tmux nincs — a kísérlet-felhatalmazás tesztjei kimaradnak"
  SMOKE_SKIPPED=$(( SMOKE_SKIPPED + 77 ))
fi

print "\n\033[1mpillanatkép-fork (--from-snapshot)\033[0m"
# Befagyasztott szulobol forkolunk: a szulo egy session-FAJL, nem az elo session.
# Csak kiserleti felhatalmazas alatt, a jovahagyott listaban szereplo sid-re, es
# csak ha a fajl tartalma (sha256) a jovahagyas ota nem valtozott.
if command -v tmux >/dev/null 2>&1 && tmux new-session -d -s "xs-probe-$$" 'sleep 1' 2>/dev/null; then
  tmux kill-session -t "=xs-probe-$$" 2>/dev/null
  XS=$(mktemp -d)
  XSH="mac-main-xshold-$$"            # a tarto: a gyerekek szulo-neve
  XSE="mac-main-xsexec-$$"            # a vegrehajto: o hivja a fork-agentet
  trap 'rm -rf "$TMP" "$XS"; tmux kill-session -t "=agent-$XSH" 2>/dev/null' EXIT
  tmux new-session -d -s "agent-$XSH" 'sleep 600'
  SID=7f3c1a2b-4d5e-4f60-8a9b-0c1d2e3f4a5b
  mkdir -p "$XS/home/.claude/projects/-x-snap" "$XS/home/.local/bin" "$XS/q" "$XS/bridge/requests" "$XS/proj/run"
  SF="$XS/home/.claude/projects/-x-snap/$SID.jsonl"
  _mksnap() {                         # $1 = sessionId a rekordokban
    print -l "{\"type\":\"user\",\"uuid\":\"u1\",\"parentUuid\":null,\"sessionId\":\"$1\",\"message\":{\"role\":\"user\",\"content\":\"MARKER-XS-42\"}}" \
             "{\"type\":\"file-history-snapshot\",\"messageId\":\"u1\"}" \
             "{\"type\":\"assistant\",\"uuid\":\"a1\",\"parentUuid\":\"u1\",\"sessionId\":\"$1\",\"session_id\":\"$1\"}" > "$SF"
  }
  _mksnap "$SID"
  print '{"user_id":1,"parents":["mac-main"],"experiment":{"max_forks":50,"max_hours":12,"max_parallel":4}}' > "$XS/allow.json"
  _sxenv() { env HOME="$XS/home" BRIDGE_STATE="$XS/state.json" BRIDGE_CONFIG="$XS/allow.json" BRIDGE_DIR="$XS/bridge" \
              CLAUDE_AGENT_QUEUE="$XS/q" BRIDGE_LOG="$XS/bridge.log" "$@" }
  _sreq() {                           # $1 = jq-modositas a jo keresen
    jq -n --arg h "$XSH" --arg e "$XSE" --arg s "$SID" \
      '{action:"experiment", requested_by:$e, parents:[$h], forks:5, hours:1, parallel:2,
        model:"claude-haiku-4-5-20251001", no_ask:true, permission_mode:"dontAsk", purpose:"snap",
        snapshots:[$s], snapshot_holder:$h}' | jq "$1" > "$XS/r.json"
    _sxenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; validate_request "'"$XS"'/r.json"' 2>&1
  }
  _sok() { _sreq "$1" | jq -e .mode >/dev/null 2>&1 }
  # --- a kervény
  is   "érvényes pillanatképes kérés → a hash rögzül" \
       "$(_sreq . | jq -r '.snapshots[0].sha256' 2>/dev/null)" "$(shasum -a 256 "$SF" | awk '{print $1}')"
  is   "és a tartó is"                       "$(_sreq . | jq -r .snapshot_holder 2>/dev/null)" "$XSH"
  is   "pillanatkép nélküli kérés kimenete nem változik (nincs snapshots kulcs)" \
       "$(_sreq 'del(.snapshots, .snapshot_holder)' | jq -r 'has("snapshots") or has("snapshot_holder")' 2>/dev/null)" "false"
  no_  "tartó nélkül elutasítva"             _sok 'del(.snapshot_holder)'
  no_  "a szülők közt nem szereplő tartó elutasítva" _sok ".snapshot_holder=\"$XSE\""
  no_  "tartó pillanatkép nélkül elutasítva" _sok 'del(.snapshots)'
  no_  "nem uuid sid elutasítva"             _sok '.snapshots=["../../etc/passwd"]'
  no_  "ismétlődő sid elutasítva"            _sok ".snapshots=[\"$SID\",\"$SID\"]"
  no_  "nem létező pillanatkép elutasítva"   _sok '.snapshots=["00000000-0000-4000-8000-000000000000"]'
  yes_ "és a hiba megmondja, hol kereste"    eval '_sreq ".snapshots=[\"00000000-0000-4000-8000-000000000000\"]" | grep -q "nem található"'
  print 'nem json' >> "$SF"
  no_  "érvénytelen jsonl elutasítva"        _sok .
  _mksnap "11111111-2222-4333-8444-555555555555"
  no_  "át nem írt sessionId elutasítva"     _sok .
  yes_ "és az ok a belső azonosító"          eval '_sreq . | grep -q "belső azonosítója nem a fájlnév"'
  _mksnap "$SID"
  mkdir -p "$XS/home/.claude/projects/-x-masik"; cp "$SF" "$XS/home/.claude/projects/-x-masik/"
  no_  "két helyen szereplő pillanatkép elutasítva (nem egyértelmű)" _sok .
  rm -rf "$XS/home/.claude/projects/-x-masik"
  # --- a felhatalmazas
  _sreq . >/dev/null
  _sxenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"
    req=$(validate_request "'"$XS"'/r.json") && xgrant_from_request xs1 "$req" >/dev/null
    jq -n --arg h "'"$XSH"'" "{action:\"experiment\", requested_by:\"'"$XSE"'\", parents:[\$h], forks:5, hours:1, parallel:2, model:\"claude-haiku-4-5-20251001\", no_ask:true, permission_mode:\"dontAsk\"}" > "'"$XS"'/p.json"
    req=$(validate_request "'"$XS"'/p.json") && xgrant_from_request xsplain "$req" >/dev/null' 2>/dev/null
  _sq() { jq -r "$1" "$XS/state.json" 2>/dev/null }
  is   "a felhatalmazás őrzi a pillanatképet és a hasht" "$(_sq '.xgrants.xs1.snapshots[0].sid')" "$SID"
  _sc() { _sxenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_claim "$@"' _ "$@" >/dev/null 2>&1; print $? }
  is   "foglalás: tartó + listás pillanatkép → igen" "$(_sc xs1 "$XSH" claude-haiku-4-5-20251001 true dontAsk "$XSH-c1" "$SID")" "0"
  is   "listán kívüli pillanatkép → nem" "$(_sc xs1 "$XSH" claude-haiku-4-5-20251001 true dontAsk k "00000000-0000-4000-8000-000000000000")" "1"
  is   "pillanatképes felhatalmazás nélkül → nem" "$(_sc xsplain "$XSH" claude-haiku-4-5-20251001 true dontAsk k "$SID")" "1"
  jq '.xgrants.xs1.used = 0 | .xgrants.xs1.children = []' "$XS/state.json" > "$XS/s" && mv "$XS/s" "$XS/state.json"
  # --- a gombos uzenet: a dontes resze, tehat OTT kell lennie
  _sline() { _sxenv zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; xgrant_snapshot_line "$(jq -c ".xgrants.$1" "'"$XS"'/state.json")"' _ "$1" 2>/dev/null }
  yes_ "a gombos üzeneten ott a pillanatkép és a hash eleje" \
       eval '_sline xs1 | grep -q "$(shasum -a 256 "$SF" | cut -c1-12)"'
  is   "pillanatkép nélküli felhatalmazásnál nincs ilyen sor" "$(_sline xsplain)" ""
  yes_ "a nyilvántartó csatolmányban a teljes hash" \
       eval '_sxenv zsh -c "source \"$ROOT/bin/_bridge-lib.sh\"; summary_text xs1 \"\$(jq -c \".xgrants.xs1 + {mode:\\\"experiment\\\"}\" \"$XS/state.json\")\"" | grep -q "$(shasum -a 256 "$SF" | awk "{print \$1}")"'
  # --- fork-agent: rogzito tmux-csonk. A `respawn-pane`-nel elmenti a TELJES
  # claude-parancssort, majd hibaval kilep — igy valodi session nem indulhat, de
  # latjuk, mivel indult volna a gyerek.
  ln -sf "$(command -v jq)" "$XS/home/.local/bin/jq"
  print '#!/bin/sh\nexit 1' > "$XS/home/.local/bin/claude"
  print "#!/bin/sh\nprintf '%s\\\\n' \"\$*\" >> '$XS/tmux.log'\ncase \"\$1\" in new-session|set-option|kill-session) exit 0;; *) exit 1;; esac" > "$XS/home/.local/bin/tmux"
  chmod +x "$XS/home/.local/bin/claude" "$XS/home/.local/bin/tmux"
  print '{}' > "$XS/q/fork-tree.json"; : > "$XS/q/fork.log"
  # ⚠️ CLAUDE_CODE_SESSION_ID SZANDEKOSAN NINCS: a pillanatkep-fork nem az elo
  # sessionbol dolgozik — ha megis azt hasznalna, itt elbukna.
  _sf() { : > "$XS/tmux.log"; env -u CLAUDE_CODE_SESSION_ID HOME="$XS/home" CLAUDE_AGENT_NAME="$1" \
            CLAUDE_AGENT_QUEUE="$XS/q" FORK_TREE="$XS/q/fork-tree.json" CLAUDE_AGENT_ROOT="$XS/proj" \
            BRIDGE_STATE="$XS/state.json" BRIDGE_CONFIG="$XS/allow.json" BRIDGE_DIR="$XS/bridge" \
            zsh "$ROOT/bin/fork-agent" "${@:2}" 2>&1 }
  yes_ "--grant nélkül a kapcsoló nem elérhető" \
       eval '_sf "$XSE" s0 --from-snapshot "$SID" --cwd run | grep -q "csak kísérleti felhatalmazás alatt"'
  yes_ "pillanatkép nélküli felhatalmazással → hiba" \
       eval '_sf "$XSE" s0 --grant xsplain --from-snapshot "$SID" --cwd run | grep -q "nem pillanatképes"'
  yes_ "listán kívüli sid-del → hiba" \
       eval '_sf "$XSE" s0 --grant xs1 --from-snapshot 00000000-0000-4000-8000-000000000000 --cwd run | grep -q "nincs a felhatalmazásban"'
  yes_ "idegen végrehajtó → hiba" \
       eval '_sf mac-main-idegen-xs s0 --grant xs1 --from-snapshot "$SID" --cwd run | grep -q "végrehajtó.*nem szerepel"'
  yes_ "--fresh-sel együtt → hiba" \
       eval '_sf "$XSE" s0 --grant xs1 --from-snapshot "$SID" --fresh --cwd run | grep -q "értelmetlen"'
  is   "és egyik hibás esetben sem jött létre tmux-session" "$(grep -c '^new-session' "$XS/tmux.log")" "0"
  # --- a jo eset
  _so=$(_sf "$XSE" s1 --grant xs1 --from-snapshot "$SID" --cwd run)
  # (a fork-agent minden argumentumot (qq)-val idezojelez — az osszevetes elott le)
  _rp=$(grep '^respawn-pane' "$XS/tmux.log" | tr -d "'")
  is   "a gyerek a pillanatképből indul (--resume <sid> --fork-session)" \
       "$(print -r -- "$_rp" | grep -c -- "--resume $SID --fork-session")" "1"
  is   "a gyerek neve a TARTÓ alatt van, nem a végrehajtó alatt" \
       "$(print -r -- "$_rp" | grep -c "CLAUDE_AGENT_NAME=$XSH-s1")" "1"
  is   "a tájékoztató szöveg a tartót nevezi meg" \
       "$(print -r -- "$_rp" | grep -c "A(z) $XSH session beszélgetését örökölted")" "1"
  is   "a végrehajtó neve nem szivárog a gyerekbe" "$(print -r -- "$_rp" | grep -c "$XSE")" "0"
  is   "elbukott indítás után a hely visszajár" "$(_sq '.xgrants.xs1.used')" "0"
  is   "a pillanatképet a fork nem módosította" \
       "$(shasum -a 256 "$SF" | awk '{print $1}')" "$(_sq '.xgrants.xs1.snapshots[0].sha256')"
  yes_ "a FORKED sor viszi a snapshot= és by= mezőt" \
       grep -q 'snapshot=$SNAP_SID by=$EXECUTOR' "$ROOT/bin/fork-agent"
  # --- a jovahagyas utan megvaltozott tartalom
  print '{"type":"user","sessionId":"'"$SID"'","message":{"content":"BEULTETVE"}}' >> "$SF"
  yes_ "a jóváhagyás óta megváltozott pillanatképből nem forkol" \
       eval '_sf "$XSE" s2 --grant xs1 --from-snapshot "$SID" --cwd run | grep -q "megváltozott a jóváhagyás óta"'
  is   "és tmux-session sem jött létre" "$(grep -c '^new-session' "$XS/tmux.log")" "0"
  # --- az agent-exp-fork atengedi a kapcsolot (a --grant-ot o teszi hozza)
  yes_ "az agent-exp-fork átadja a --from-snapshot-ot" \
       eval 'env -u CLAUDE_CODE_SESSION_ID HOME="$XS/home" CLAUDE_AGENT_NAME="$XSE" CLAUDE_AGENT_QUEUE="$XS/q" FORK_TREE="$XS/q/fork-tree.json" CLAUDE_AGENT_ROOT="$XS/proj" BRIDGE_STATE="$XS/state.json" BRIDGE_CONFIG="$XS/allow.json" zsh "$ROOT/bin/agent-exp-fork" xs1 s3 --from-snapshot 00000000-0000-4000-8000-000000000000 --cwd run 2>&1 | grep -q "nincs a felhatalmazásban"'
  tmux kill-session -t "=agent-$XSH" 2>/dev/null
  rm -rf "$XS"; trap 'rm -rf "$TMP"' EXIT
else
  print "  \033[33m⚠\033[0m tmux nincs — a pillanatkép-fork tesztjei kimaradnak"
  SMOKE_SKIPPED=$(( SMOKE_SKIPPED + 37 ))
fi

print "\n\033[1mkézbesítés-ellenőrzés: üres bizonyíték ≠ siker\033[0m"
# ⚠️⚠️ 2026-10-02: a `find … -print0 | xargs -0 grep -q` pipeline URES find-ra
# **0-val** lep ki (a BSD xargs el sem inditja a parancsot), tehat a regi
# ellenorzes SIKERT jelentett, amikor SEMMI nem irodott — pont a teljes bukas
# eseten. A `hw-p1-01` keres igy kapott `spawned`-et 6 masodperc alatt, mikozben
# a send-keys `can't find pane`-nel elbukott.
# Eloszor magat a csapdat mutatjuk meg, hogy az alatta levo allitasok ne csak egy
# stilus-szabalyt orizzenek.
_xt=$(mktemp -d)
find "$_xt" -name '*.nincs-ilyen' -print0 2>/dev/null | xargs -0 grep -qlF -- minta 2>/dev/null
is   "az üres find + xargs SIKERT jelez (ez a csapda)" "$?" "0"
# És most a valódi függvény ugyanarra a helyzetre:
no_  "üres könyvtárra HAMIS"              fresh_transcript_has "$_xt" 0 a b
print '{"t":"van benne ELEJE és VEGE"}' > "$_xt/s1.jsonl"
yes_ "mindkét minta megvan → igaz"        fresh_transcript_has "$_xt" 0 'ELEJE' 'VEGE'
no_  "csak az eleje van meg → hamis"      fresh_transcript_has "$_xt" 0 'ELEJE' 'NINCS-ILYEN-VEGE'
# ⚠️ Az mtime-szures a lenyeg: egy REGI atirat nem bizonyitek. A jovobeli
# "since" minden fajlt kizar, tehat ures listat ad — az pedig HAMIS.
no_  "a jövőbeli szűrés (= nincs friss fájl) hamis" \
     fresh_transcript_has "$_xt" "$(( $(date +%s) + 3600 ))" 'ELEJE' 'VEGE'
# Megadott egyetlen fajl: csak azt nezzuk (osztott cwd-n ez kulonbozteti meg az
# agentet a szomszedjatol).
print '{"t":"ELEJE VEGE"}' > "$_xt/s2.jsonl"
yes_ "konkrét fájlra szűkítve is igaz"    fresh_transcript_has "$_xt" 0 'ELEJE' 'VEGE' "$_xt/s2.jsonl"
no_  "nem létező konkrét fájlra hamis"    fresh_transcript_has "$_xt" 0 'ELEJE' 'VEGE' "$_xt/nincs.jsonl"
# ⚠️ A macOS /usr/bin/find nem erti a `-newermt "@<epoch>"` alakot (es 0-val lep
# ki), ezert kulso datum-ertelmezesre NEM epithetunk. Ez az allitas azt orzi,
# hogy ne szivarogjon vissza.
# Csak a VEGREHAJTOTT sorok szamitanak — a kommentek szandekosan emlitik, hogy
# miert nem hasznaljuk.
is   "nincs find -newermt végrehajtott sorban" \
     "$(grep -n 'newermt' "$ROOT/bin/_agent-lib.sh" | grep -cv ':[[:space:]]*#')" "0"
# Es a lenyeg funkcionalisan, a MINIMAL PATH-on (ahogy a launchd futtatja):
_mp=$(env -i PATH=/usr/bin:/bin HOME="$HOME" zsh -c "
  source '$ROOT/bin/_agent-lib.sh' 2>/dev/null
  d=\$(mktemp -d); print '{\"t\":\"ELEJE VEGE\"}' > \$d/x.jsonl
  fresh_transcript_has \$d 0 ELEJE VEGE && print IGAZ || print HAMIS
  fresh_transcript_has \$d \$(( \$(date +%s) + 3600 )) ELEJE VEGE && print IGAZ || print HAMIS
  rm -rf \$d")
is   "minimál PATH-on is igaz, ha ott van"  "$(print -r -- "$_mp" | sed -n 1p)" "IGAZ"
is   "minimál PATH-on is hamis, ha nincs friss" "$(print -r -- "$_mp" | sed -n 2p)" "HAMIS"
# ⚠️ 2026-12-19 (uh-s-01): az atirat JSON-escape-elve tarolja a szoveget. Egy
# idezojeles feladatra a nyers minta hamis negativot adott -> duplikalt kuldes +
# hamis `failed`. A sort pontosan ugy irjuk, ahogy a CLI (jq = JSON.stringify).
_xe=$(mktemp -d)
jq -nc --arg t 'KÉT FELADAT (15:40: "indíthatod") C:\tmp'$'\t''VÉGE' '{type:"user",message:{content:$t}}' > "$_xe/e.jsonl"
yes_ "idézőjeles minta a JSON-átiratban → igaz" \
     fresh_transcript_has "$_xe" 0 'KÉT FELADAT (15:40: "indíth' 'VÉGE'
yes_ "visszaperjeles minta → igaz"         fresh_transcript_has "$_xe" 0 'C:\tmp' 'VÉGE'
yes_ "tabos minta → igaz"                  fresh_transcript_has "$_xe" 0 'tmp'$'\t''VÉGE' 'KÉT'
no_  "idézőjeles, de hiányzó vég → hamis"  fresh_transcript_has "$_xe" 0 '"indíthatod"' 'NINCS-ILYEN'
is   "_json_esc: idézőjel + perjel + tab"  "$(_json_esc 'a"b\c'$'\t''d')" 'a\"b\\c\td'
rm -rf "$_xe"
rm -rf "$_xt"

print "\n\033[1melbukott send-keys: azonnal hiba, nem ellenőrzés\033[0m"
# ⚠️ 2026-10-02: a tmux `can't find pane`-nel elutasitotta a celt, a hiba csak
# stderr-en latszott, es a fuggveny vegigfutott az ellenorzesig — ami (az akkori
# xargs-lyuk miatt) sikert adott. Ha a send-keys elbukott, NINCS mit ellenorizni.
# Csonkolt tmux: mindent engedunk, csak a szoveg-kuldes bukjon el.
_st=$(mktemp -d)
cat > "$_st/tmux" <<'STUB'
#!/bin/sh
case "$1" in
  has-session)      exit 0 ;;
  list-panes)       echo 12345; exit 0 ;;
  capture-pane)     exit 0 ;;
  display-message)  echo "/tmp"; exit 0 ;;
  send-keys)        for a in "$@"; do [ "$a" = "-l" ] && exit 1; done; exit 0 ;;
  *)                exit 0 ;;
esac
STUB
chmod +x "$_st/tmux"
_sk=$(PATH="$_st:$PATH" zsh -c "
  source '$ROOT/bin/_agent-lib.sh'
  agent_send_prompt proba-agent 'barmilyen feladat szovege' '$_st' 2>&1
  print \"RC=\$?\"")
is   "elbukott send-keysre nem ad sikert" "$(print -r -- "$_sk" | grep -c 'RC=0')" "0"
# ⚠️ NEM `yes_ … print … | grep`: ott a cso a yes_ KIMENETET vinne tovabb, es az
# allitas nem futna le (igy esett ki egy allitas az elso valtozatban).
is   "és meg is mondja, hogy a send-keys bukott el" \
     "$(print -r -- "$_sk" | grep -q 'send-keys elbukott' && print van || print nincs)" "van"
rm -rf "$_st"

print "\n\033[1mtmux-cél: PONTOS illesztés (= előtag)\033[0m"
# ⚠️ 2026-10-01: a `tmux has-session -t <nev>` PREFIXRE is illeszkedik. Emiatt a
# watchdog a `mac-main-sziklaizsolthu`-t epnek latta (a futo
# `mac-main-sziklaizsolthu-dsolar-web` illeszkedett ra) -> AUGUSZTUS 26. OTA
# egyszer sem allitotta vissza, es a naploban egyetlen sor sem volt rola.
# Rosszabb: az "ep" agon a last_session_id-t is igy oldotta fel, tehat a
# dsolar-web session-id-je kerult a sziklaizsolthu live/ bejegyzesebe — egy
# kesobbi restore IDEGEN beszelgetest folytatott volna.
# A tmux `=` elotagja pontos egyezest ker. Ez a teszt azt orzi, hogy egyetlen
# session-cel se maradjon prefix-erzekeny.
# ⚠️ EZ AZ ALLITAS ATIRODOTT 2026-10-03-AN, MERT A HIBA VAKFOLTJAT OSZTOTTA.
# Elozo alakja: `grep -rnE '…-t "[^=]' | grep -cv 'print '`. A `grep -v 'print '`
# SOROKAT zart ki — es a nyolc legfontosabb hivas pont olyan soron all, ahol a
# hivas ES egy kiiras egyutt van (`… && { print -r -- … }`). A teszt igy zold volt,
# mikozben nyolc cel prefix-erzekeny maradt, kozottuk az `agent_tmux_session`, a
# KOZPONTI feloldo — ugyanaz, aminek a hibaja ot hetig elrejtett egy halott agentet.
# Mostantol kulon script nez PER-TALALAT, es a ket celtipust is kulonbozteti.
is   "nincs prefix-érzékeny tmux-cél (per-találat audit)" \
     "$(zsh "$ROOT/tests/audit-tmux-targets.sh" "$ROOT" | wc -l | tr -d ' ')" "0"
# A ket watchdog egeszseg-vizsgalata a legdragabb hely: ott a teves "ep" dontes
# NEMA — nem naploz semmit, csak kihagyja az agentet.
yes_ "a gyerek-watchdog pontosan illeszt" \
     grep -q 'has-session -t "=$sess"' "$ROOT/bin/agent-child-watchdog.sh"
yes_ "a fő watchdog pontosan illeszt" \
     grep -q 'has-session -t "=$ROOT_AGENT_NAME"' "$ROOT/bin/mac-main-watchdog.sh"
# A session-id feloldasa ugyanilyen kritikus: ez irja a live/ bejegyzest.
yes_ "a session-fájl feloldása pontosan illeszt" \
     grep -q 'list-panes -t "=$cand"' "$ROOT/bin/_agent-lib.sh"
# Funkcionalis bizonyitek, hogy a prefix-illesztes valoban letezik — kulonben a
# fenti harom allitas csak egy stilus-szabalyt orizne.
# ⚠️ A vart darabszamnak KOVETNIE kell ezt a blokkot. Az elso valtozat fixen
# 266-ot vart, es a CI-ben (ahol nem volt tmux) 264 futott le -> a suite
# "felbeszakadt"-ot jelzett egy olyan kornyezetben, ahol minden rendben volt.
# A CI ezert telepiti a tmuxot; ez a szamolas a contributor gepere valo, ahol
# esetleg nincs.
_ps='proba-prefix-alap'
if command -v tmux >/dev/null 2>&1 && tmux new-session -d -s "$_ps" 'sleep 30' 2>/dev/null; then
  yes_ "a prefix-illesztés tényleg megtéveszt" \
       tmux has-session -t 'proba-prefix' 2>/dev/null
  no_  "az = előtag nem téveszt meg" \
       tmux has-session -t '=proba-prefix' 2>/dev/null
  # ⚠️⚠️ 2026-10-02: AZ `=` NEM MINDEN CELRA JO. A `=nev` session-celkent helyes
  # (has-session, kill-session, list-panes), PANE-celkent viszont a tmux
  # `can't find pane: =nev`-vel elutasitja — ahhoz `=nev:` kell.
  # Az elozo nap javitasa ezert eltorte a FELADAT-KEZBESITEST (`send-keys`), a
  # modal-megvalaszolast es a fork-diagnosztikat is, es a hid megis `spawned`-et
  # irt: "can't find pane: =agent-mac-main-dsolar-mac" allt a status
  # uzeneteben, az agent pedig tetlenul ult.
  # ⚠️ A TANULSAG A TESZTROL: az elozo nap allitasai a FORRASBAN kerestek a
  # `-t "="` mintat. Az illeszkedett — a kod viszont nem mukodott. Egy mintara
  # illeszkedo forras nem bizonyitek; ezert mind a negy iget VALODI sessionon
  # futtatjuk le.
  yes_ "has-session elfogadja a =nevet"   tmux has-session  -t "=$_ps" 2>/dev/null
  yes_ "list-panes elfogadja a =nevet"    tmux list-panes   -t "=$_ps" 2>/dev/null
  no_  "capture-pane ELUTASITJA a =nevet" tmux capture-pane -p -t "=$_ps" 2>/dev/null
  no_  "send-keys ELUTASITJA a =nevet"    tmux send-keys    -t "=$_ps" '' 2>/dev/null
  yes_ "capture-pane jó a =nev: alakkal"  tmux capture-pane -p -t "=$_ps:" 2>/dev/null
  yes_ "send-keys jó a =nev: alakkal"     tmux send-keys    -t "=$_ps:" '' 2>/dev/null
  tmux kill-session -t "=$_ps" 2>/dev/null
else
  print "  \033[33m⚠\033[0m tmux nincs — a prefix-illesztés funkcionális párja kimarad"
  SMOKE_SKIPPED=$(( SMOKE_SKIPPED + 8 ))
fi
# A kodban minden pane-cel `:`-re vegzodjon. Ez a mintara epulo allitas MAR CSAK
# kiegeszites a fenti funkcionalis par mellett, nem helyette.
is   "nincs kettőspont nélküli pane-cél" \
     "$(grep -rcE '(capture-pane|send-keys)[^#]*-t \"=[^\"]*[^:]\"' "$ROOT"/bin "$ROOT"/claude-agent-spawner 2>/dev/null | awk -F: '{s+=$2} END{print s+0}')" "0"

print "\n\033[1mTelegram-nyelv: hu / en\033[0m"
# A gombfeliratok es uzenetek egyetlen katalogusbol jonnek, hogy egy uj nyelv ne
# jelentsen 47 call-site atirasat. Az alapertelmezes `hu`: a rendszer eddig
# magyarul beszelt, es egy nema valtas meglepetes lenne annak, aki frissit.
_t() { env BRIDGE_LANG="$1" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; t '"$2"'' }
is   "magyar gombfelirat"  "$(_t hu btn.start)"  "▶️ Indítás"
is   "angol gombfelirat"   "$(_t en btn.start)"  "▶️ Start"
is   "magyar buborék"      "$(_t hu cb.started)" "Elindítva."
is   "angol buborék"       "$(_t en cb.started)" "Started."
# ⚠️ Ismeretlen kulcsnal a KULCSOT adjuk vissza, nem ures sztringet: egy hianyzo
# forditas igy LATHATO lesz, nem pedig nema, ures uzenet megy ki.
is   "ismeretlen kulcs látható marad" "$(_t hu nincs.ilyen.kulcs)" "nincs.ilyen.kulcs"
# Az idotartam-cimkek a szoveg BELSEJEBE kerulnek, ezert kulon kulcsok.
is   "az időtartam is fordul"  "$(_t en dur.8h)" "8 hours"
# Ervenytelen nyelv -> `hu`, nem ures kimenet.
is   "érvénytelen nyelv → hu"  "$(env BRIDGE_LANG= zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; BRIDGE_CONFIG=/nincs; bridge_lang')" "hu"
# ⚠️ A kodban NE maradjon magyar Telegram-szoveg: mind a katalogusbol jojjon.
is   "nincs magyar szöveg a Telegram-hívásokban" \
     "$(grep -cE '(tg_send_message|tg_edit_message|notify) .*\"[^\"]*[áéíóöőúüű]' "$ROOT"/bin/bridge-poller.sh "$ROOT"/bin/bridge-relay.sh "$ROOT"/bin/_bridge-lib.sh | awk -F: '{s+=$2} END{print s}')" "0"

print "\n\033[1mduplikált kérés-azonosító: szóljon, ne nyelje el\033[0m"
# ⚠️ A hid eddig SZO NELKUL atugrotta a mar hasznalt id-re erkezo uj kerest: se
# agent, se hiba, se uzenet — a kuldo egy sosem valtozo statuszra varhatott.
# 2026-09-01: a minositő menet kulon leletkent jelentette (a runbook emiatt
# kapott <UTOTAG> helyorzot). 2026-09-13: eles ujrakuldesnel jott elo.
# A megkulonboztetes az MTIME: ha a .json UJABB a .status-nal, az friss bekuldes.
# ⚠️ A VALODI relay-t futtatjuk izolalt konyvtarakkal. Az elso valtozatom a
# logika SAJAT MASOLATAT mérte a tesztfajlban — tautologikus volt: a kod
# mutacioja nem buktatta el. Amit merni akarunk, azt kell futtatni.
_dup_run() {                         # $1=json-mtime $2=status-mtime -> statusz
  local D="$TMP/dup$1$2"; rm -rf "$D"; mkdir -p "$D/requests" "$D/results" "$D/archive" "$D/q"
  jq -n '{user_id:1,parents:["mac-main"],cwd_root:"/tmp",gate:"approval",max_pending_hours:24}' > "$D/allow.json"
  jq -n '{parent:"mac-main",task:"x"}'        > "$D/requests/x.json"
  jq -n '{status:"failed",message:"regi"}'    > "$D/requests/x.status"
  touch -t "$1" "$D/requests/x.json"; touch -t "$2" "$D/requests/x.status"
  ( env BRIDGE_DIR="$D" BRIDGE_CONFIG="$D/allow.json" CLAUDE_AGENT_QUEUE="$D/q" \
        BRIDGE_TOKEN_FILE="$D/nincs" BRIDGE_TOKEN_KC_SERVICE="nincs" BRIDGE_LOG="$D/log" \
        zsh "$ROOT/bin/bridge-relay.sh" --dry-run ) >/dev/null 2>&1
  jq -r '.status' "$D/requests/x.status" 2>/dev/null
}
is   "újraküldés elhasznált id-re → rejected" \
     "$(_dup_run 202609130900 202609130800)" "rejected"
is   "a már feldolgozott kérés viszont érintetlen marad" \
     "$(_dup_run 202609130800 202609130900)" "failed"
yes_ "a relay ezt a megkülönböztetést használja" \
     grep -q 'DUPLICATE-ID' "$ROOT/bin/bridge-relay.sh"
yes_ "és az indok megmondja a korábbi állapotot" \
     grep -q 'ez a kérés-azonosító már használatban volt' "$ROOT/bin/bridge-relay.sh"

print "\n\033[1mTelegram-küldés: újrapróba + elveszett jóváhagyó gomb pótlása\033[0m"
# ⚠️ 2026-12-23 (uh-fix-01): a gombos uzenet egy idotullepesen csendben elveszett,
# a keres `jóváhagyásra vár`-ban ragadt, gomb nelkul. Mock tg_call-lal merjuk.
_rt() {   # $1 = a hívások válaszai szóközzel ("FAIL" = curl-hiba) -> "rc hívásszám"
  PLAN="$1" zsh -c "
    source '$ROOT/bin/_bridge-lib.sh' >/dev/null 2>&1
    TG_SEND_BACKOFF='0 0'; blog() { :; }; sleep() { :; }
    plan=(\${=PLAN}); C=\$(mktemp); print 0 > \$C
    tg_call() { local n=\$(( \$(<\$C) + 1 )); print \$n > \$C; local r=\${plan[\$n]}; [[ \$r == FAIL ]] && return 28; print -r -- \$r; }
    tg_call_retry sendMessage >/dev/null; print \"\$? \$(<\$C)\"; rm -f \$C"
}
is   "átmeneti curl-hiba után a 2. próba sikeres" "$(_rt 'FAIL {"ok":true}')" "0 2"
is   "tartós hiba: 3 próba, majd hiba"            "$(_rt 'FAIL FAIL FAIL')" "1 3"
is   "429 → újrapróba"  "$(_rt '{"ok":false,"error_code":429} {"ok":true}')" "0 2"
is   "400 → NINCS újrapróba (ugyanúgy bukna)"     "$(_rt '{"ok":false,"error_code":400}')" "0 1"
is   "nem-JSON válasz (proxy-502) → újrapróba"    "$(_rt '<html>502</html> {"ok":true}')" "0 2"
yes_ "a gombos üzenet az újrapróbálót használja" \
     grep -q 'tg_call_retry sendMessage' "$ROOT/bin/_bridge-lib.sh"
no_  "a getUpdates NEM (ott az üres long-poll normális)" \
     grep -q 'tg_call_retry getUpdates' "$ROOT"/bin/*.sh
_rs() {   # $1 = státusz-üzenet, $2 = van-e már mid (1/0) -> elküldött üzenetek száma
  local D; D=$(mktemp -d)
  mkdir -p "$D/requests"
  jq -n --arg m "$1" '{status:"pending",message:$m}' > "$D/requests/r1.status"
  print 'Elindítsam? r1' > "$D/requests/r1.button.txt"
  print '{"inline_keyboard":[]}' > "$D/requests/r1.markup.json"
  print 'osszefoglalo' > "$D/requests/r1.summary.txt"
  zsh -c "
    source '$ROOT/bin/_bridge-lib.sh' >/dev/null 2>&1
    REQ_DIR='$D/requests'; BRIDGE_STATE='$D/state.json'; print '{}' > \$BRIDGE_STATE
    (( $2 )) && bridge_remember_msg r1 77
    blog() { :; }; tg_ready() { true; }; C='$D/sent'; print 0 > \$C
    tg_send_document() { print \$(( \$(<\$C) + 1 )) > \$C; print '{\"ok\":true}'; }
    tg_send_message() { print \$(( \$(<\$C) + 1 )) > \$C; print '{\"ok\":true,\"result\":{\"message_id\":99}}'; }
    eval \"\$(sed -n '/^resend_approval_button()/,/^}/p' '$ROOT/bin/bridge-relay.sh')\"
    resend_approval_button r1
    print \"\$(<\$C) \$(bridge_msg_id r1)\""
  rm -rf "$D"
}
is   "gomb nélkül ragadt kérés: csatolmány + gomb újra, mid eltéve" "$(_rs 'jóváhagyásra vár' 0)" "2 99"
is   "már kiment gomb: nincs újraküldés"          "$(_rs 'jóváhagyásra vár' 1)" "0 77"
is   "felhatalmazásos pending: szándékosan gomb nélkül" \
     "$(_rs 'felhatalmazás alapján indul (érvényes: x)' 0)" "0 "
yes_ "a relay minden körben meghívja a pending kérésekre" \
     grep -q 'resend_approval_button "$id"' "$ROOT/bin/bridge-relay.sh"

print "\n\033[1mjelentés-publikálás közös munkakönyvtárnál\033[0m"
# ⚠️ 2026-09-12, ELES HIBA. Ket agent OSZTOZHAT egy cwd-n (a `~/ClaudeProjects` a
# gyoker es minden cwd nelkuli fork kozos cwd-je). A publikalo minden agent
# koreben vegigglobozza a cwd-t, igy az EGYIK felszedi a MASIK jelenteset. A
# fajlnev hordozza a keres-id-t, ezert a publikalas helyes volt — de az
# `answered` konyveles a ROSSZ agentre ment: a valodi szerzo jeloletlen maradt,
# a masik meg olyan id-t kapott, ami sosem egyezik a sajat keresevel. Igy
# MINDKETTO "lezaratlan", es a beragadas-figyelo hamisan tuzelhet rajuk.
PT="$TMP/pub"; rm -rf "$PT"; mkdir -p "$PT/cwd" "$PT/res"
jq -n '{"agent-A":{request:"kerA"},"agent-B":{request:"kerB"}}' > "$PT/spawned.json"
print "B jelentese" > "$PT/cwd/.bridge-result-kerB.md"
touch -t 202601010000 "$PT/cwd/.bridge-result-kerB.md"
( zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"
  BRIDGE_SPAWNED="'"$PT"'/spawned.json"; RES_DIR="'"$PT"'/res"
  find_spec() { print ""; }; agent_runtime_cwd() { print "'"$PT"'/cwd"; }
  CLAUDE_AGENT_ROOT="'"$PT"'/cwd"; ROOT_AGENT_NAME="agent-A"
  bridge_publish_results' ) >/dev/null 2>&1
is   "a jelentés a helyes kérés-id alá kerül" \
     "$(ls "$PT/res" 2>/dev/null)" "kerB.md"
is   "a SZERZŐ kapja a lezárás-jelölést" \
     "$(jq -r '.["agent-B"].answered // "—"' "$PT/spawned.json")" "kerB"
is   "a másik agent jelölése érintetlen marad" \
     "$(jq -r '.["agent-A"].answered // "—"' "$PT/spawned.json")" "—"

print "\n\033[1mbizalmi párbeszéd: nem mi döntünk helyette\033[0m"
# ⚠️ 2026-09-12, ELES HIBA. A modal-kezelo generikus aga BARMILYEN "Enter to
# confirm" feliratu ablakra vakon Entert nyomott. A Claude Code bizalmi
# parbeszedeben viszont a kijelolt valasz a `❯ No, exit` — az Enter tehat
# KILEPTETTE a forkot. Ket agent halt meg igy ~31 mp alatt, es a naplo
# "nem allt fel idoben"-t irt: MI oltuk meg, nem lassu volt.
yes_ "a bizalmi párbeszédet felismerjük" \
     grep -q 'Is this a project you created or one you trust' "$ROOT/bin/_agent-lib.sh"
# ⚠️ `grep -qv X` azt jelenti: "van sor X NELKUL" — nem azt, hogy egyik sem
# tartalmazza. Az elso valtozat ezert HAMIS ZOLD volt: a mutacio (az Enter
# visszatevese) atment rajta. Tagadott `grep -q` kell.
# ⚠️ 2026-09-13: eloszor ugy javitottam, hogy MEGALLUNK es visszakerdezunk — ez
# TEVES volt. A felugyelet nelkuli uzemmod arrol szol, hogy az agent magatol
# vegigcsinalja a munkat, es AZ ENGEDELY a Telegram-jovahagyas. Ha a jovahagyas
# utan meg egy kerdes megallitja, a kapu nem ket helyen van, hanem ketszer
# ugyanott. A HATAR marad, csak a helyes helyen: csak a gyokeren BELULI
# munkakonyvtarra valaszolunk igent, es a pane-bol olvasott utvonalra, nem egy
# atadott valtozora.
yes_ "a gyökéren belüli cwd-t magától megbízhatóvá teszi" \
     eval 'sed -n "/Is this a project you created/,/return 3/p" "$ROOT/bin/_agent-lib.sh" | grep -q "send-keys -t \"=\$sess:\" Down"'
yes_ "a döntés a pane-ből olvasott útvonalon múlik" \
     grep -q "Accessing workspace:" "$ROOT/bin/_agent-lib.sh"
yes_ "a gyökéren KÍVÜLI útvonalra viszont megáll" \
     eval 'sed -n "/Is this a project you created/,/return 3/p" "$ROOT/bin/_agent-lib.sh" | grep -q "return 3"'
yes_ "a generikus Enter csak ISMERT ablakra megy" \
     eval 'sed -n "/Enter to confirm/,/return 4/p" "$ROOT/bin/_agent-lib.sh" | grep -q "fullscreen"' 
yes_ "ismeretlen modálra nem tippelünk" \
     grep -q 'return 4' "$ROOT/bin/_agent-lib.sh"
yes_ "a fork külön jelenti a bizalmi akadályt" \
     grep -q 'TRUST-REQUIRED' "$ROOT/bin/fork-agent"

print "\n\033[1mhalál vs. lassúság — külön üzenet\033[0m"
# A capture-pane akkor is elbukik, ha a session MEGSZUNT. A regi `|| break`
# ilyenkor is "nem allt fel idoben"-t iratott ki, es ez rejtette el a valodi okot.
yes_ "a ciklus figyeli, hogy él-e még a session" \
     grep -q 'has-session -t "=agent-$NAME" 2>/dev/null; then _died=1' "$ROOT/bin/fork-agent"
yes_ "halálnál külön ág van, a pane utolsó képével" \
     grep -q 'a session MEGSZŰNT, mielőtt készen állt volna' "$ROOT/bin/fork-agent"
# ⚠️⚠️ EZ AZ ALLITAS MINTAT KERESETT, ES EVEKIG ZOLD VOLT EGY NEM MUKODO
# FUNKCIORA. A `remain-on-exit` ABLAK-opcio: a `set-option -t "<session>"` valasza
# `no such window`, amit a `2>/dev/null` elnyelt — a pane tehat SOSEM elte tul a
# kilepest, miközben a v1.0.1 changelogja ezt allitotta, es ez a teszt igazolta.
# Mostantol VALODI sessionon merjuk: inditunk egy azonnal meghalo parancsot, es
# megnezzuk, megmarad-e a session es lathato-e a halal oka.
if command -v tmux >/dev/null 2>&1; then
  _rs="proba-remain-$$"
  if tmux new-session -d -s "$_rs" 2>/dev/null; then
    tmux set-option -w -t "=$_rs:" remain-on-exit on 2>/dev/null
    tmux respawn-pane -k -t "=$_rs:" "sh -c 'exit 42'" 2>/dev/null
    sleep 2
    yes_ "a pane túléli a kilépést (élesben mérve)" \
         tmux has-session -t "=$_rs" 2>/dev/null
    is   "és a halál oka is látszik" \
         "$(tmux list-panes -t "=$_rs:" -F '#{pane_dead}' 2>/dev/null)" "1"
    # ⚠️ Es a KONTROLL: `-w` nelkul NEM mukodik. Enelkul a fenti ket allitas akkor
    # is zold lenne, ha a `-w` feleslegesen van ott.
    _rs2="proba-regi-$$"
    tmux new-session -d -s "$_rs2" "sh -c 'exit 42'" 2>/dev/null
    tmux set-option -t "=$_rs2" remain-on-exit on 2>/dev/null
    sleep 2
    no_  "a régi (session-opciós) alak NEM tartja meg" \
         tmux has-session -t "=$_rs2" 2>/dev/null
    tmux kill-session -t "=$_rs" 2>/dev/null
    tmux kill-session -t "=$_rs2" 2>/dev/null
  else
    print "  \033[33m⚠\033[0m tmux nem tud sessiont nyitni — a remain-on-exit mérés kimarad"
    SMOKE_SKIPPED=$(( SMOKE_SKIPPED + 3 ))
  fi
else
  SMOKE_SKIPPED=$(( SMOKE_SKIPPED + 3 ))
fi
# A kodban a HELYES alak legyen: `-w` es `=nev:`.
yes_ "a fork-agent ablak-opcióként állítja" \
     grep -q 'set-option -w -t "=agent-$NAME:" remain-on-exit on' "$ROOT/bin/fork-agent"
yes_ "a spawner is beállítja" \
     grep -q 'set-option -w -t "=$tmux_session:" remain-on-exit on' "$ROOT/claude-agent-spawner"
# ⚠️ A SORREND: ures session -> opcio -> respawn. Enelkul egy 1 mp alatt meghalo
# gyerek megnyeri a versenyt, es nem marad kepernyo.
yes_ "a fork a parancsot csak az opció UTÁN indítja" \
     grep -q 'respawn-pane -k -t "=agent-$NAME:"' "$ROOT/bin/fork-agent"
yes_ "a spawner is így indít" \
     grep -q 'respawn-pane -k -t "=$tmux_session:"' "$ROOT/claude-agent-spawner"
# ⚠️ A Desktop a `spawned`-et sikernek olvassa, ezert a bukas NEM lehet spawned.
yes_ "a hibaindok a beszédes sorból jön, nem a tail -1-ből" \
     grep -q "grep -m1 -E '\^(fork-agent|spawner|agent-close-tree):'" "$ROOT/bin/_bridge-lib.sh"

print "\n\033[1ma kézbesítés-ellenőrzés csak FRISS átiratot fogad el\033[0m"
# ⚠️ 2026-09-01, ELES HIBA. Az ellenorzes a projekt-konyvtar OSSZES atiratat
# nezte — abban viszont a KORABBI korok atiratai is ott vannak (merve: 14 fajl),
# es a teszt-feladatok szovege korrol korre SZO SZERINT AZONOS. Igy egy TEGNAPI
# atiratra illeszkedett, sikert jelentett, es a `spawned` megint hazudott,
# mikozben a feladat el sem indult.
yes_ "csak a küldés óta írt átirat számít" \
     grep -q 'stat -f %m' "$ROOT/bin/_agent-lib.sh"
# A minta a LAPOSITOTT szovegbol jon: a nyers valtozat sortoresei tobbsoros
# grep-mintat csinalnanak.
yes_ "a minta a lapított szövegből jön" \
     grep -q 'frag="${flat\[1,60\]}"' "$ROOT/bin/_agent-lib.sh"

print "\n\033[1ma darabolás kötőjeles blokkot is átvisz\033[0m"
# ⚠️ 2026-09-01, ELES HIBA. A darabolas kozepen egy blokk KOTOJELLEL kezdodhet
# (a feladat szovegeben levo `print -r --` reszlet miatt), es a tmux azt
# KAPCSOLONAK veszi: `command send-keys: unknown flag -r`. A blokk elveszett, a
# feladat kozepe kiesett — a G6 lepes ezen bukott el. ES a statusz megis
# `spawned` lett, mert az ellenorzes csak az ELSO 60 karaktert nezte.
yes_ "a send-keys lezárja az opciókat (--)" \
     grep -q 'send-keys -t "=$sess:" -l -- "${flat' "$ROOT/bin/_agent-lib.sh"
yes_ "a szöveg VÉGÉT is ellenőrizzük" \
     grep -q 'fragend="${flat\[-60,-1\]}"' "$ROOT/bin/_agent-lib.sh"
yes_ "és mindkét mintának meg kell lennie" \
     grep -q 'fresh_transcript_has "$tdir"' "$ROOT/bin/_agent-lib.sh"

print "\n\033[1mblokkoló modal a küldés előtt\033[0m"
# ⚠️ 2026-09-01: egy FUTO agent sessionjeben KOZBEN ugrott fel a "Teach auto mode
# about your environment?" ablak, es onnantol minden bekuldott feladat a semmibe
# ment. Az `auto_dismiss_modals` csak INDULASKOR fut, ezt senki nem vette le.
yes_ "a küldés előtt megnézzük a blokkoló modalt" \
     grep -q 'Teach auto mode about your environment' "$ROOT/bin/_agent-lib.sh"
# ⚠️ ESC, NEM Enter: az az ablak a shell-elozmenyek es a tobbi repo
# atvizsgalasat ajanlja fel — az a felhasznalo dontese, nem a mienk.
yes_ "Escape-pel zárjuk, nem Enterrel" \
     grep -q 'send-keys -t "=$sess:" Escape' "$ROOT/bin/_agent-lib.sh"

print "\n\033[1ma FOLYTATÁS kézbesítése is ellenőrzött\033[0m"
# ⚠️ 2026-08-31, ELES HIBA. A fork mar reggel megkapta az ellenorzott kuldest, a
# FOLYTATAS viszont nem: nyers, egyben kuldott `send-keys`-szel ment. A ~1KB
# feletti prompt eleje elveszett, a vege elkuldetlenul ott maradt a beviteli
# sorban ("Fejezd be a kört."), a hid pedig `folytatás elküldve`-t irt. A cimzett
# 39 percig tetlen maradt — a kuldo oldalan minden zold volt.
yes_ "a folytatás a közös, ellenőrzött küldést hívja" \
     grep -q 'agent_send_prompt "$name" "$task" "$ccwd"' "$ROOT/bin/_bridge-lib.sh"
yes_ "sikertelen kézbesítésnél HIBÁT jelez, nem sikert" \
     grep -q 'a folytatás NEM ért célba' "$ROOT/bin/_bridge-lib.sh"
is   "nincs nyers egyben-küldés a folytatásban" \
     "$(grep -c 'send-keys -t "=$sess:" -l "$task"' "$ROOT/bin/_bridge-lib.sh")" "0"
# ⚠️ A beviteli sort ki kell takaritani kuldes elott: egy korabbi csonkolt kuldes
# maradeka ott ulhet, es osszeragadna az uj szoveggel.
yes_ "küldés előtt kitakarítjuk a beviteli sort" \
     grep -q 'send-keys -t "=$sess:" C-u' "$ROOT/bin/_agent-lib.sh"

print "\n\033[1magent-send-prompt: szűk, auditálható küldés\033[0m"
# ⚠️ 2026-08-31: a CLI-kor G5 lepese (kaszkados lezaras) azt igenyli, hogy egy
# agent uzenjen a sajat gyerekenek. A nyers `tmux send-keys`-t az auto-mode
# classifier LETILTJA — helyesen, mert az barmelyik sessionbe irhat, beleertve a
# felhasznalo eles agentjeit. A wrapper hatara ezert szuk: CSAK lefele a fadban.
SP="$ROOT/bin/agent-send-prompt"
yes_ "a wrapper létezik és futtatható" test -x "$SP"
# ⚠️⚠️ A CELNEVEK KITALALTAK, ES EZT KI IS KENYSZERITJUK. Elso valtozatban VALODI
# agent-neveket hasznaltam (egy eles agentet es a `mac-main`-t), abbol a hibas
# feltevesbol, hogy a hataror ugyis elutasitja oket. A MUTACIOS proba viszont
# eppen a hatarort iktatja ki — es a teszt akkor ELO sessionbe irt: a `mac-main`
# parancskozpontba tenyleg bekerult egy teszt-uzenet. A hatar-ellenorzes a
# session-kereses ELOTT fut, tehat nem letezo nevekkel is pontosan ugyanaz
# merheto — csak nem tud kart okozni.
_sp() {
  # Vegso vedelem: ha a cel BARMIERT letezo sessionre mutat, meg se probaljuk.
  if tmux has-session -t "=agent-$2" 2>/dev/null || tmux has-session -t "=$2" 2>/dev/null; then
    print "TESZT-HIBA: a cél létező session ($2) — kitalált nevet használj"; return 1
  fi
  env CLAUDE_AGENT_NAME="$1" zsh "$SP" "$2" "teszt-szoveg" 2>&1
}
yes_ "idegen ágra nem enged" \
     eval '_sp teszt-szulo-nincs teszt-idegen-nincs | grep -q "csak a saját leszármazottadnak"'
yes_ "a SZÜLŐRE sem enged (csak lefelé)" \
     eval '_sp teszt-szulo-nincs-gyerek teszt-szulo-nincs | grep -q "csak a saját leszármazottadnak"'
yes_ "testvérre sem enged" \
     eval '_sp teszt-szulo-nincs teszt-masik-ag-nincs | grep -q "csak a saját leszármazottadnak"'
# ⚠️ KONTROLL: a sajat leszarmazott ATJUT a hataroron — kulonben a wrapper
# hasznalhatatlan lenne, es a teszt rossz okbol latszana zoldnek.
yes_ "a saját leszármazott átjut a határőrön" \
     eval '_sp teszt-szulo-nincs teszt-szulo-nincs-gyerek | grep -q "nincs ilyen futó agent"'
yes_ "CLAUDE_AGENT_NAME nélkül elutasít" \
     eval 'env -u CLAUDE_AGENT_NAME zsh "$SP" barmi szoveg 2>&1 | grep -q "nincs CLAUDE_AGENT_NAME"'

print "\n\033[1ma hosszú feladat darabolva megy ki\033[0m"
# ⚠️ 2026-08-31, ELES HIBA. Egy 1796 karakteres promptbol PONTOSAN 774 erkezett
# meg, SZOKOZEPEN kezdve — az elso ~1022 karakter (egy 1KB-os bemeneti puffer)
# elveszett. Se a `send-keys -l`, se a `paste-buffer` nem segit: nem a modszer a
# baj, hanem az egyben atadott MERET. Az eles regresszioban emiatt csak a prompt
# utolso 12 karaktere ("d nincs meg." — a boilerplate zaro szavai) maradt, es az
# agent AZT kapta feladatnak. Haromszor bukott el emiatt a C1 lepes.
yes_ "a promptot 400 karakteres blokkokban küldjük" \
     grep -q 'send-keys -t "=$sess:" -l -- "${flat\[$pos,$((pos+399))\]}"' "$ROOT/bin/_agent-lib.sh"
yes_ "a blokkok között várunk" \
     grep -q 'sleep 0.3' "$ROOT/bin/_agent-lib.sh"
# ⚠️ Az egyben-kuldes ne johessen vissza semmilyen formaban.
# A kommentek szandekosan emlitik a paste-buffert (miert NEM az a megoldas),
# ezert a KOD-hasznalatot allitjuk, nem a puszta elofordulast.
is   "nincs egyben-küldés paste-bufferrel" \
     "$(grep -c '"\$TMUX_BIN" paste-buffer' "$ROOT/bin/fork-agent")" "0"

print "\n\033[1ma feladat kiküldése ellenőrzött\033[0m"
# ⚠️ 2026-08-31: a `PROMPT-SENT` naplosor OPTIMISTA volt — azt jelentette, hogy a
# send-keys lefutott, nem azt, hogy a feladat megerkezett. Egy Remote Control-
# uzenet UGYANABBAN A MASODPERCBEN felulirhatja a beirt promptot: a feladat
# nyomtalanul eltunik, a naplo sikert jelent, az agent pedig ul es var.
# Merve: PROMPT-SENT 11:49:14Z, a betolakodo uzenet 11:49:14.443Z; az agent
# atirataban (22 sor) a feladat NEM szerepelt, csak a betolakodo uzenet.
# ⚠️ NE a pane-t nezzuk: a TUI sortorest tesz a hosszu szovegbe, a grep igy HAMIS
# NEGATIVOT ad — 2026-08-31-en emiatt kuldte ki a fuggveny KETSZER a feladatot.
# Az atirat a hiteles forras: ott a user-uzenet egyben all.
yes_ "a kiküldést az ÁTIRATBÓL ellenőrizzük" \
     grep -q 'fresh_transcript_has' "$ROOT/bin/_agent-lib.sh"
is   "és nem a pane-ből" \
     "$(grep -c 'capture-pane .*grep -qF' "$ROOT/bin/_agent-lib.sh")" "0"
yes_ "sikertelenség esetén újrapróbál" \
     grep -q 'for try in 1 2; do' "$ROOT/bin/_agent-lib.sh"
yes_ "a napló megkülönbözteti az ELLENŐRZÖTT küldést" \
     grep -q 'PROMPT-SENT \$NAME (\${#PROMPT} karakter, ellenorizve)' "$ROOT/bin/fork-agent"
yes_ "és van külön PROMPT-LOST ág" \
     grep -q 'PROMPT-LOST \$NAME' "$ROOT/bin/fork-agent"
# ⚠️ Az optimista naplozas ne johessen vissza: ellenorzes NELKULI PROMPT-SENT
# nem szerepelhet a fajlban.
is   "nincs ellenőrizetlen PROMPT-SENT" \
     "$(grep -c 'log "PROMPT-SENT' "$ROOT/bin/fork-agent")" "1"

print "\n\033[1mfriss session: örökölt kontextus nélkül\033[0m"
# ⚠️ 2026-08-31, ELES HIBA. A fork a szulo TELJES beszelgeteset orokli, es a
# feladat egyetlen uzenetkent a VEGERE kerul. Merve az atiratbol: 714 sor, a
# feladat a 703. sorban — a gyerek nem azt csinalta, hanem a szulo SZEREPET
# folytatta (parancskozpontkent monitorozott, sajat munka nelkul). A rendszer-
# prompt lefokozo mondata BIZONYITHATOAN ODAERT (a parancssorban szerepelt), es
# megsem volt eleg. A determinisztikus valasz: ne orokoljon egyaltalan.
# A telepito hangos figyelmeztetese 2026-08-31-ig a heredocba szorult, tehat
# SZOVEGKENT irodott ki kod helyett — soha nem szolalt meg, es a `set -u` a
# telepito vegen hibara futott. Azert nem tunt fel, mert a kimenetet /dev/null-ba
# iranyitottam. A lezaro EOF-nak a blokk ELOTT kell allnia.
yes_ "a telepítő hibafigyelmeztetése a heredocon KÍVÜL van" \
     eval 'awk "/^EOF\$/{e=NR} /FAILED_SERVICES:-/{f=NR} END{exit !(e && f && f>e)}" "$ROOT/install.sh"'
yes_ "a fork-agent ismeri az --inherit kapcsolót" \
     grep -q -- '--inherit)   RESUME_MODE="full"' "$ROOT/bin/fork-agent"
# ⚠️ A KET default kulon el (CLI es hid). A hid-oldalit mertem, a CLI-oldalit nem,
# es a mutacio (vissza `full`-ra) csendben atment. Ket helyen kell allitani.
is   "a fork-agent CLI alapértelmezése is none" \
     "$(grep -oE '^RESUME_MODE="[a-z]+"' "$ROOT/bin/fork-agent")" 'RESUME_MODE="none"' 
yes_ "a fork-agent ismeri a --fresh kapcsolót" \
     grep -q -- '--fresh)     RESUME_MODE="none"' "$ROOT/bin/fork-agent"
yes_ "friss módban nincs --resume/--fork-session" \
     grep -q 'if \[\[ "$RESUME_MODE" != "none" \]\]; then' "$ROOT/bin/fork-agent"
yes_ "friss módban az orientáció sem beszél örökölt szövegről" \
     grep -q 'ÖNÁLLÓ session. Nem örököltél beszélgetést' "$ROOT/bin/fork-agent"
# ⚠️ A `full|summary|none)` string a HIBAUZENETBEN is szerepel — a puszta grep
# arra is illeszkedett, es a mutacio (a case-ag szukitese) HAMIS ZOLDET adott.
# A case-agat kell horgonyozni, sor eleji behuzassal.
yes_ "a híd elfogadja a resume: none értéket" \
     grep -qE '^ +full\|summary\|none\) ;;' "$ROOT/bin/_bridge-lib.sh"
yes_ "és továbbadja --fresh-ként" \
     grep -q -- '"$resume" == "none"    \]\] && args+=(--fresh)' "$ROOT/bin/_bridge-lib.sh"
yes_ "a Telegram-összefoglaló jelzi a friss kontextust" \
     grep -q 'FRISS — nem örököl beszélgetést' "$ROOT/bin/_bridge-lib.sh"
# ⚠️ KONTROLL: a sima fork tovabbra is OROKOLJON — kulonben a --fresh bevezetese
# csendben eltorte volna a fork alapfunkciojat.
yes_ "a sima fork viszont továbbra is örököl" \
     grep -q 'cmd_args=(--resume "$PARENT_SID" --fork-session "${cmd_args\[@\]}")' "$ROOT/bin/fork-agent"

print "\n\033[1mfork-bomba elleni őrök\033[0m"
# ⚠️ 2026-08-30, ELES ESET: egy `--summary` fork gyereke a szulo beszelgetes-
# osszefoglalojaban levo runbookot SAJAT feladatlistanak olvasta, es ujra
# forkolta ugyanazt — negy nemzedek. A lancot NEM vedelem allitotta meg, hanem
# veletlen: a nev 64 karakteren elfogyott. Azota ket or all az uton.
FG="$TMP/forkguard"; mkdir -p "$FG/proj" "$FG/home/.local/bin"; print '{}' > "$FG/fork-tree.json"
# ⚠️ CSONK — ket okbol kell, es MINDKETTO fajt mar:
# 1) A CI-runneren nincs `tmux`/`claude`, es a fork-agent MAR A 3. SORABAN meghal
#    ("tmux not found"). A tesztek igy nem a vizsgalt agon buktak el, hanem egy
#    sokkal korabbin — a klasszikus "rossz okbol piros". 9 teszt bukott igy.
# 2) Ha egy or mutacios probaval kikerul, a fork VEGIGMENNE. Csonk nelkul ez
#    ELEVEN Claude sessiont indit: 2026-08-30-an ketszer megtortent.
# A csonk NEM barhova mehet: a fork-agent a sajat elejen ujraexportalja a PATH-t
# ($HOME/.local/bin elore), ezert oda tesszuk, es a HOME-ot is atallitjuk.
ln -sf "$(command -v jq)" "$FG/home/.local/bin/jq"
for _b in tmux claude; do
  print '#!/bin/sh' > "$FG/home/.local/bin/$_b"
  print 'exit 1'   >> "$FG/home/.local/bin/$_b"
  chmod +x "$FG/home/.local/bin/$_b"
done
# ⚠️⚠️ MINDEN _fork_try hivas `--cwd nincs-ilyen`-nel fusson! Enelkul az or
# KIIKTATASAKOR (mutacios proba) a fork vegigmegy es ELEVEN agentet indit.
# 2026-08-30: pontosan ez tortent — ket valodi Claude session indult, a suite
# idotullepesig futott, es a "0 piros" hamis zoldnek latszott. A nem letezo cwd
# egy kesobbi, olcso vegallomas: az or meglete igy is merheto, indulas nelkul.
_fork_try() {                    # $1=szulo $2=suffix [$3=extra kapcsolo...]
  local par="$1" suf="$2"; shift 2
  env HOME="$FG/home" CLAUDE_CODE_SESSION_ID=teszt-sid CLAUDE_AGENT_NAME="$par" \
      CLAUDE_AGENT_QUEUE="$FG" FORK_TREE="$FG/fork-tree.json" \
      CLAUDE_AGENT_ROOT="$FG/proj" \
      zsh "$ROOT/bin/fork-agent" "$suf" --model sonnet --effort low "$@" 2>&1
}
yes_ "az önmásoló fork elbukik" \
     eval '_fork_try "mac-main-x-regG4-20260830" "regG4-20260830" --cwd nincs-ilyen | grep -q "önmásolás"'
print '{"m-a":"m","m-a-b":"m-a","m-a-b-c":"m-a-b"}' > "$FG/fork-tree.json"
yes_ "a túl mély fork elbukik" \
     eval '_fork_try "m-a-b-c" "uj-munka" --cwd nincs-ilyen | grep -q "túl mély"'
yes_ "a mélységkorlát felülbírálható" \
     eval 'CLAUDE_AGENT_MAX_DEPTH=9 _fork_try "m-a-b-c" "uj-munka" --cwd nincs-ilyen | grep -q "a cwd nem létezik"'
# ⚠️ KONTROLL: az orok nem blokkolhatnak tul sokat. A `--cwd nincs-ilyen` miatt a
# szabalyos fork a KESOBBI cwd-agon bukik — ez bizonyitja, hogy az orokon
# ATJUTOTT, es kozben NEM indul valodi agent. (Kapcsolo nelkul ez a teszt eleven
# agentet inditana: 2026-08-30-an pontosan ez tortent velem.)
print '{}' > "$FG/fork-tree.json"
yes_ "a szabályos fork átjut az őrökön" \
     eval '_fork_try "mac-main" "rendes-nev" --cwd nincs-ilyen | grep -q "a cwd nem létezik"'
# A csonkolas a suffix kozepen is vaghat; a regi valtozat zaro kotojelu nevet adott.
# ⚠️ A csonkolas EDDIG NEMA volt: egy unoka neve `…-unoka-2026083` lett (a zaro
# `1` lemaradt), es a hivo majdnem hamis idotullepest jelentett, mert a KERT
# nevet kereste. Negy szint melyen a nevek elerik a 64-es korlatot.
# ⚠️ A csonkolas UTKOZHET: a megkulonbozteto resz a nev VEGEN van, es eppen azt
# vagjuk le. Ket kulonbozo kert nev igy ugyanarra a csonkra eshet, es mivel a
# tmux-session, a git-ag es a fork-fa mind ezt hasznalja, az utkozes NEMA lenne:
# a masodik fork a MASIK agent sessionjebe dolgozna. Ezert HIBA, nem warning.
yes_ "a csonkolt név ütközése futó agenttel HIBA" \
     grep -q 'a csonkolt név ütközik egy futó agenttel' "$ROOT/bin/fork-agent"
yes_ "és git-ággal is HIBA" \
     grep -q 'a csonkolt névhez már tartozik git-ág' "$ROOT/bin/fork-agent"
yes_ "a név-csonkolás figyelmeztet" \
     grep -q 'WARN nev-csonkolas' "$ROOT/bin/fork-agent"
yes_ "és a hívónak is szól róla" \
     grep -q 'a név 64 karakternél csonkolva' "$ROOT/bin/fork-agent"
yes_ "a csonkolt névről lejön a záró kötőjel" \
     grep -qF 'cut -c1-64 | sed' "$ROOT/bin/fork-agent"
yes_ "a fork rögzíti az élt a fában" \
     grep -q 'fork_tree_record "$NAME" "$PARENT_NAME"' "$ROOT/bin/fork-agent"
yes_ "a lezárás kivezeti a fából" \
     grep -q 'fork_tree_forget "$NAME"' "$ROOT/bin/agent-close-tree.sh"

# --- kapu + sebessegkorlat -------------------------------------------------
print '{}' > "$FG/fork-tree.json"; : > "$FG/fork.log"
# ⚠️⚠️ AZ OLVASO UTVONALAT A HID-KONYVTARBOL SZAMOLJUK, nem kezzel irjuk be.
# v1.0.0 ota a `fork-agent` a `$CLAUDE_AGENT_QUEUE/bridge/requests`-be irt, a hid
# viszont a `$BRIDGE_DIR/requests`-bol olvas — a kapuzott fork elesben MINDIG
# "nincs híd-sor"-ral halt meg. Ez a teszt pedig `$FG/bridge/requests`-et epitett
# fel, vagyis PONTOSAN a hibas szerkezetet: az irot igazolta, nem azt, hogy az
# olvaso megtalalja-e. Mostantol az olvaso (`_bridge-lib.sh` REQ_DIR) a mérce.
_RQ=$(env CLAUDE_AGENT_QUEUE="$FG" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; print -r -- "$REQ_DIR"')
mkdir -p "$_RQ"; rm -f "$_RQ"/*.json
yes_ "az agent-kezdeményezte fork nem indul, hanem sorba kerül" \
     eval '_fork_try "mac-main" "kapu-proba" --requested-by mac-main --cwd nincs-ilyen | grep -q "jóváhagyásra vár"'
# ⚠️ `jq -e` az URES sztringet is igaznak veszi (csak null/false bukik), ezert a
# puszta letezes-ellenorzes HAMIS ZOLD volt: az ures requested_by atment rajta.
# Mutacios probaval derult ki. Az ERTEKET kell nezni, nem a letezest.
is   "a kérés OTT van, ahonnan a híd olvas" \
     "$(jq -r '.requested_by' "$_RQ"/*.json 2>/dev/null)" "mac-main"
# Es az ELES alapertelmezes: BRIDGE_DIR nelkul a fork-agent oda ir, ahova a hid
# alapbol nez ($CLAUDE_AGENT_ROOT/bridge). Ez fogta volna meg a v1.0.0-as hibat.
mkdir -p "$FG/proj/bridge/requests"; rm -f "$FG/proj/bridge/requests"/*.json
( unset BRIDGE_DIR; _fork_try "mac-main" "kapu-alap" --requested-by mac-main --cwd nincs-ilyen >/dev/null )
_RQ0=$(env -u BRIDGE_DIR CLAUDE_AGENT_ROOT="$FG/proj" CLAUDE_AGENT_QUEUE="$FG" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; print -r -- "$REQ_DIR"')
is   "alapértelmezésben is ugyanoda ír, ahonnan a híd olvas" \
     "$(ls "$_RQ0"/*.json 2>/dev/null | wc -l | tr -d ' ')" "1"
# ⚠️ SORREND: a fork-bombat el kell UTASITANI, nem jovahagyasra kuldeni. Ha az orok
# a kapu MOGE kerulnenek, a felhasznalo gombot kapna egy onmasolo forkra.
rm -f "$_RQ"/*.json
yes_ "az önmásoló fork a kapuval együtt is elutasítás" \
     eval '_fork_try "mac-main-x-regG4" "regG4" --requested-by mac-main --cwd nincs-ilyen | grep -q "önmásolás"'
is   "és nem is kerül a sorba" \
     "$(ls "$_RQ"/*.json 2>/dev/null | wc -l | tr -d ' ')" "0"
# ⚠️ A kapu ONBEVALLASOS (mint a spawnere). A determinisztikus vedelem EZ:
for i in 1 2 3 4 5 6 7 8 9 10; do print "$(date -u +%Y-%m-%dT%H:%M:%SZ) FORKED p$i from=x" >> "$FG/fork.log"; done
yes_ "a sebességkorlát fog" \
     eval '_fork_try "mac-main" "hetedik" --cwd nincs-ilyen | grep -q "sebességkorlát"'
: > "$FG/fork.log"
for i in 1 2 3 4 5 6 7 8 9 10; do print "$(date -u -v-2H +%Y-%m-%dT%H:%M:%SZ) FORKED regi$i from=x" >> "$FG/fork.log"; done
# ⚠️ A regressziós futas csucsa 5 fork / 10 perc. Ha valaki a korlatot 6 ala
# viszi, a SAJAT tesztunk bukna el hamisan — ezt fogjuk meg itt.
yes_ "a korlát elbírja a regressziós futás csúcsát (mért: 5/10 perc)" \
     eval '[[ $(grep -o "CLAUDE_AGENT_MAX_BURST:-[0-9]*" "$ROOT/bin/fork-agent" | grep -o "[0-9]*$") -ge 8 ]]'
yes_ "a régi forkok nem számítanak bele" \
     eval '_fork_try "mac-main" "hetedik" --cwd nincs-ilyen | grep -q "a cwd nem létezik"'
: > "$FG/fork.log"
# --- az orokolt kontextus lefokozasa ---------------------------------------
# ⚠️ Ez a mondat allitotta volna meg a 2026-08-30-i bombat a forrasnal: a regi
# orientacios szoveg csak a MUNKAKONYVTARAT fokozta le, az utasitasokat nem.
yes_ "a fork lefokozza az örökölt utasításokat" \
     grep -q 'HÁTTÉR-INFORMÁCIÓ, NEM feladatlista' "$ROOT/bin/fork-agent"
yes_ "és kimondja, hogy ne folytassa a szülő munkáját" \
     grep -q 'ne folytasd, ahol a szülő tartott' "$ROOT/bin/fork-agent"

print "\n\033[1mberagadás-némítás: \"köszi, de erről ne szólj\"\033[0m"
# Van, amirol a felhasznalo TUDJA, hogy szandekosan all (parkolt agent, vagy a
# parancskozpont ket kor kozott) — ott a riasztas zaj. A nemitas IDOKORLATOS:
# lejarat utan magatol visszaall, tehat egy valodi beragadas nem marad rejtve.
MST="$TMP/mute-state.json"; print '{}' > "$MST"
no_  "alapból nincs némítva" \
     env BRIDGE_STATE="$MST" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; bridge_stall_muted proba-agent >/dev/null'
( BRIDGE_STATE="$MST" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; bridge_stall_mute_set proba-agent 28800' ) >/dev/null
yes_ "némítás után néma" \
     env BRIDGE_STATE="$MST" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; bridge_stall_muted proba-agent >/dev/null'
# lejart nemitas: NEM nema, es a bejegyzes ki is takarodik
jq '.stall_mute["proba-agent"] = 1' "$MST" > "$MST.t" && mv "$MST.t" "$MST"
no_  "lejárt némítás után újra szól" \
     env BRIDGE_STATE="$MST" zsh -c 'source "'"$ROOT"'/bin/_bridge-lib.sh"; bridge_stall_muted proba-agent >/dev/null'
is   "a lejárt bejegyzést kitakarítja" \
     "$(jq -r '(.stall_mute // {}) | has("proba-agent")' "$MST")" "false"
# ⚠️ 2026-09-03: a gyoker agent (parancskozpont) egy reg halott keres-id-vel bent
# maradt a nyilvantartasban, a figyelo tetlennek latta, es NUDGE-olta. Az
# emlekezteto azt allitja, hogy "nincs kihez visszakerdezned" — a
# parancskozpontnal ez pont forditva igaz, ott ul a felhasznalo. Az uzenet a
# beszelgeteset szakitotta felbe. A gyokeret a watchdog kezeli, nem a hid.
# ⚠️ A gyoker-ellenorzes HAROM helyen szerepel a fajlban (feltamasztas-tilalom,
# lezaras, beragadas-figyelo). A puszta grep barmelyikre illeszkedik, tehat a
# figyelo agabol kiveve is zold maradna. A FUGGVENYEN BELUL kell allitani.
yes_ "a figyelő kihagyja a parancsközpontot" \
     eval 'sed -n "/^bridge_detect_stalled()/,/^}/p" "$ROOT/bin/_bridge-lib.sh" | grep -q ROOT_AGENT_NAME'
yes_ "a figyelő nézi a némítást" \
     grep -q 'bridge_stall_muted "$name"' "$ROOT/bin/_bridge-lib.sh"
# Harom idoablak: 8 ora / 1 nap / 1 het. A gombot es a POLLER-agat egyutt
# merjuk — kulon-kulon zold lehet ugy is, hogy a gomb nyomasa nem csinal semmit.
for _p in s8 sd sw; do
  yes_ "a riasztáson ott a(z) $_p gomb" \
       grep -q "\"$_p:\" + \$r" "$ROOT/bin/_bridge-lib.sh"
  yes_ "a poller ismeri a(z) $_p ágat" \
       grep -q "^ *$_p) msec=" "$ROOT/bin/bridge-poller.sh"
  # ⚠️ A case-ag megléte NEM elég: az action-szuro if-nek is be kell engednie.
  # Mutacios probaval derult ki, hogy enelkul a gomb + ag egyutt is HOLT lehet
  # (a gomb latszik, a nyomasa nem csinal semmit) — es minden teszt zold marad.
  yes_ "a szűrő beengedi a(z) $_p gombot" \
       grep -q "action\" == \"$_p\"" "$ROOT/bin/bridge-poller.sh"
done
yes_ "a poller kezeli a némítást" \
     grep -q 'STALL-MUTED' "$ROOT/bin/bridge-poller.sh"
# Az egyhetes nemitas tenyleg egy hetre szol (a masodperc konnyen elgepelheto).
is   "1 hét = 604800 másodperc" \
     "$(grep -o 'sw) msec=[0-9]*' "$ROOT/bin/bridge-poller.sh")" "sw) msec=604800"
# ⚠️ A Telegram a callback_data-t 64 BAJTBAN maximalja. A prefix 3 bajt, a
# keres-id max 48 -> 51. Ha valaki hosszabb prefixet vagy id-t vezet be, ez bukik.
is   "a némító gomb adata belefér 64 bájtba" \
     "$(( 3 + 48 <= 64 ))" "1"

print "\n\033[1mlong polling: a gombnyomás ne várjon fél percet\033[0m"
# A dupla gombnyomas OKA a varakozas volt: `timeout=0` mellett a nyomasrol csak a
# kovetkezo 30 mp-es tickkor ertesultunk, es a felhasznalo joggal nyomott ujra.
# ⚠️ A poll-timeoutnak a curl `--max-time` ALATT kell maradnia, kulonben a curl
# vagja el a kapcsolatot, mielott a Telegram valaszolna.
is   "a poll-timeout a curl kerete ALATT van" \
     "$(( BRIDGE_POLL_TIMEOUT < BRIDGE_HTTP_MAX_TIME ))" "1"
is   "és nem nulla (tényleg long polling)" \
     "$(( BRIDGE_POLL_TIMEOUT > 0 ))" "1"
# ⚠️ 2026-09-04: a 15 mp-es varakozas NEM volt eleg. A poller 30 mp-enkent indul,
# tehat koronkent ~15 mp HOLTIDO maradt, amikor a gombnyomas allt a sorban.
# Merve a naplobol: 32 ismetelt gombnyomas, MEDIAN 33 mp-es idokozzel — ez nem
# remego ujj, hanem "megnyomtam, nem tortent semmi, ujra megnyomtam". A
# varakozasnak a 30 mp-es ciklus TOBBSEGET le kell fednie.
is   "a várakozás lefedi a ciklus többségét (>=20 mp)" \
     "$(( BRIDGE_POLL_TIMEOUT >= 20 ))" "1"
# A KOMMENT emliti a `timeout=0`-t magyarazatkent — a VEGREHAJTHATO hivasra
# szurunk, kulonben a sajat magyarazatunk buktatna el a tesztet.
no_  "a poller nem kérdez timeout=0-val" \
     grep -q -- '-d "timeout=0"' "$ROOT/bin/bridge-poller.sh"
# A tulzott ertek nem szallhat el: a lib visszavagja a curl kerete ala.
BRIDGE_POLL_TIMEOUT=999 BRIDGE_HTTP_MAX_TIME=20 zsh -c '
  source "'"$ROOT"'/bin/_bridge-lib.sh" 2>/dev/null
  print $BRIDGE_POLL_TIMEOUT' > "$TMP/pt.txt" 2>/dev/null
is   "a túl nagy érték vissza van vágva" \
     "$(( $(cat "$TMP/pt.txt" 2>/dev/null || print 999) < 20 ))" "1"

print "\n\033[1mgombnyomás: az elavult/üresbe futó válasz nem töröl üzenetet\033[0m"
# 2026-08-30: dupla gombnyomas. A masodik, uresbe futo visszavonas
# `editMessageText`-tel ATIRTA azt az uzenetet, amelyik egy SIKERES auto-inditast
# dokumentalt — a felhasznalonak ugy tunt, hogy a B4 lepes "eltunt". Ugyanez a
# STALE-PRESS agakon. Egy no-op valasz nem torolhet el egy elvegzett muvelet
# nyomat; a gombot viszont le kell venni.
yes_ "van külön 'csak a gombot veszi le' hívás" \
     grep -q '^tg_clear_markup()' "$ROOT/bin/_bridge-lib.sh"
yes_ "az editMessageReplyMarkup API-t használja" \
     grep -q 'editMessageReplyMarkup' "$ROOT/bin/_bridge-lib.sh"
# ⚠️ Darabszamot NE rogzitsunk: ahogy uj gomb-agak jonnek (pl. a beragadas-
# nemitas), a szam valtozik, es a teszt jo valtoztatasra bukna el. Azt allitjuk,
# hogy HASZNALJUK, es hogy a szoveget nem irja at senki (lasd a kovetkezo sort).
is   "több ág is csak a gombot veszi le" \
     "$(( $(grep -c 'tg_clear_markup "\$cqmid"' "$ROOT/bin/bridge-poller.sh") >= 3 ))" "1"
# A buborekban (answer_callback) a szoveg RENDBEN van — csak az UZENETET nem
# szabad atirni. Ezert kifejezetten a `tg_edit_message` hivasokra szurunk.
no_  "elavult/no-op ág nem ír át üzenetet" \
     grep -qE 'tg_edit_message.*(már nem él|már nem függőben)' "$ROOT/bin/bridge-poller.sh"

print "\n\033[1mmerge-bukás: ütközés vagy környezeti hiba?\033[0m"
# 2026-08-30: egy beragadt `.git/index.lock` miatt a merge elbukott
# ("could not write index / stash failed"), a close-tree viszont MINDEN bukast
# KONFLIKTUSnak cimkezett — es a git valodi hibajat /dev/null-ba nyelte. A
# jelentesbol nem derult ki, hogy nem is volt utkozes.
no_  "a merge hibája nincs /dev/null-ba nyelve" \
     grep -qF 'merge --no-ff -m "Merge $BRANCH" "$BRANCH" >/dev/null 2>&1' "$ROOT/bin/agent-close-tree.sh"
yes_ "a kimenetet eltesszük" \
     grep -qF '_mgout=$(git -C "$TARGET_DIR" merge' "$ROOT/bin/agent-close-tree.sh"
yes_ "az ütközést megkülönbözteti az egyéb hibától" \
     grep -qF 'MERGE NEM FUTOTT LE (nem ütközés)' "$ROOT/bin/agent-close-tree.sh"
yes_ "a beragadt zárra külön figyelmeztet" \
     grep -qF 'BERAGADT ZÁR' "$ROOT/bin/agent-close-tree.sh"

print "\n\033[1mberagadás-figyelő: a lezárult kör nem riaszt újra\033[0m"
# 2026-08-30: a mac-main-re HAMIS beragadas-riasztas jott egy 4 oraval korabban
# LEZARULT korre. Az elnyomas a `results/<id>.md` LETEZESEN mult — a teszt-fajlok
# kitakaritasa utan a rendszer ugy latta, hogy a jelentes sosem erkezett meg.
SP="$TMP/stall.json"
print '{"proba-agent":{"request":"kor-1"}}' > "$SP"
no_  "jelzés nélkül nem tudja, hogy lezárult" \
     test "$(jq -r '.["proba-agent"].answered // "-"' "$SP")" = "kor-1"
# A publikalas utani allapot:
state_edit "$SP" --arg k "proba-agent" --arg r "kor-1" '.[$k].answered = $r'
is   "a publikálás rögzíti a lezárult kört" \
     "$(jq -r '.["proba-agent"].answered' "$SP")" "kor-1"
yes_ "a figyelő az állapotot nézi, nem csak a fájlt" \
     grep -q 'answered // empty' "$ROOT/bin/_bridge-lib.sh"
yes_ "a publikálás beírja a jelzést" \
     grep -qF 'answered = $r' "$ROOT/bin/_bridge-lib.sh"

print "\n\033[1mnév-képzés és a lezárás státusz-üzenete\033[0m"
# 2026-08-29: a suffix fix `cut -c1-24` volt, ami levagta a keres-id vegen levo
# DATUMOT (`rgC1-merge-elokeszites-20260829` -> `drgC1-merge-elokeszites-2`) —
# ket kulonbozo napi keres ugyanarra a nevre kepzodott volna. A hatart most a
# szulo hosszabol szamoljuk, a 64-es keretbol.
nev() {                              # $1=szulo $2=keres-id -> a kepzett nev
  local base max
  base=$(print -r -- "$2" | tr -c 'a-zA-Z0-9' '-' | sed 's/-\+/-/g; s/-$//')
  max=$(( 64 - ${#1} - 2 )); (( max < 8 )) && max=8
  print -r -- "${1}-d${base[1,$max]}"
}
yes_ "a kérés-id dátuma nem vész el" \
     grep -q '20260829$' <<< "$(nev mac-main rgC1-merge-elokeszites-20260829)"
is   "hosszú szülővel is belefér a 64-be" \
     "$(( $(nev mac-main-hosszabb-szulonev rgC1-merge-elokeszites-20260829 | wc -c) - 1 <= 64 ))" "1"
no_  "nincs fix 24-es vágás a kódban" \
     grep -q 'cut -c1-24' "$ROOT/bin/_bridge-lib.sh"
# ⚠️ A fenti ONMAGABAN gyenge: egy `_max=24` visszairas nem tartalmazza a regi
# stringet, tehat atmenne. Azt kell allitani, hogy a hatar a SZULO hosszabol
# szamol. Ezt a lyukat mutacios teszt mutatta meg.
yes_ "a határt a szülő hosszából számolja" \
     grep -q '_max=$(( 64 - ${#parent} - 2 ))' "$ROOT/bin/_bridge-lib.sh"

# A lezaras kimenete tobbsoros; a statuszba az OSSZEGZO sor kell, nem a behuzott
# elso merge-sor — abbol a kuldo nem latta, mi tortent az agenttel.
zaro() {
  local out="$1" m
  m=$(print -r -- "$out" | grep -m1 '^tree closed:') \
    || m=$(print -r -- "$out" | grep -m1 '^closed:') \
    || m=$(print -r -- "$out" | head -1)
  print -r -- "$m"
}
OUT='  merge: worktree-proba → main
closed: mac-main-proba (merge/keep)
tree closed: mac-main-proba (2 agent)'
yes_ "a lezárás státuszába az összegző sor kerül" \
     grep -q '^tree closed:' <<< "$(zaro "$OUT")"
yes_ "a kód is az összegző sort keresi" \
     grep -q "grep -m1 '\^tree closed:'" "$ROOT/bin/_bridge-lib.sh"

print "\n\033[1mfork: worktree-hiba kezelése\033[0m"
# 2026-08-29, a kaszkad-teszt talalta: egy unoka-fork elbukott, es a naplo csak
# annyit mondott, hogy "git worktree add sikertelen" — a valodi ok (az ag mar
# letezett) nem latszott. Raadasul a `-b` altal letrehozott ARVA AG miatt az
# ujraprobalas is bukott volna: a muvelet megismetelhetetlenne valt.
yes_ "a git valódi hibaüzenete bekerül a jelentésbe" \
     grep -q 'nincs git-hibaüzenet' "$ROOT/bin/fork-agent"
yes_ "bukás után eldobja az árva ágat" \
     grep -q 'branch -D "worktree-\$NAME"' "$ROOT/bin/fork-agent"
no_  "a git hibája nincs /dev/null-ba nyelve" \
     grep -q 'worktree add -q -b "worktree-\$NAME" "\$WT" >/dev/null 2>&1' "$ROOT/bin/fork-agent"

print "\n\033[1mCLI-lezárás: a híd nyilvántartását is rendezi\033[0m"
# 2026-08-29: egy HID-inditotta agentet a CLI-rol zartam le. A bejegyzes arvan
# maradt a bridge-spawned.json-ban, a GC kesobb kiszedte, es amikor a Desktop a
# hidon akarta lezarni, jogosan azt kapta: "ezt az agentet nem a hid inditotta".
yes_ "a close-tree kivezet a híd nyilvántartásából" \
     grep -q 'bridge_unregister_spawned "\$NAME"' "$ROOT/bin/agent-close-tree.sh"
yes_ "és szól, hogy a hídon kellett volna zárni" \
     grep -q 'legközelebb a hídon zárd' "$ROOT/bin/agent-close-tree.sh"
yes_ "a close-agent eljárás is kimondja" \
     grep -q 'bridge-spawned.json' "$ROOT/close-agent.md"

print "\n\033[1mfork: a feladat send-keys-szel megy, nem a parancssorban\033[0m"
# 2026-08-29, elesben bizonyitva: a `claude --resume <sid> --fork-session`
# MEGNYITJA az orokolt beszelgetest, es a pozicionalis promptot ELDOBJA. A session
# keszen allt, a beviteli sor URES volt, a feladat sehol. Ezert nem dolgozott
# EGYETLEN hidon inditott fork sem — mikozben minden FOLYTATAS mukodott, mert
# azok send-keys-szel mennek. A beragadt agentnek send-keys-szel elkuldve
# ugyanazt a szoveget, azonnal dolgozni kezdett.
no_  "a prompt NEM kerül a parancssorba" \
     grep -q 'shell_cmd+=" \${(qq)PROMPT}"' "$ROOT/bin/fork-agent"
yes_ "a fork a közös, ellenőrzött küldést hívja" \
     grep -q 'agent_send_prompt "$NAME" "$PROMPT" "$RUN_CWD"' "$ROOT/bin/fork-agent"
yes_ "előtte megvárja, hogy a session felálljon" \
     grep -q 'capture-pane -p -t "=agent-\$NAME:"' "$ROOT/bin/fork-agent"
yes_ "és egy sorba vonja a többsoros feladatot" \
     grep -q 'flat="${text//$\x27\\n\x27/ }"' "$ROOT/bin/_agent-lib.sh"

print "\n\033[1mmodál-kezelés: várni kell, nem feladni\033[0m"
# 2026-08-29: az `auto_dismiss_modals` az ELSO nem-illeszkedo pane-nel feladta.
# Egy nagy beszelgetest betolto fork 5 masodperc utan meg tolt, tehat a
# "Resuming the full session" modal meg meg sem jelent — a fuggveny visszatert,
# a modal valaszolatlan maradt, es a parancssorban atadott FELADAT SOSEM
# submitolodott. Ezert nem dolgozott EGYETLEN hidon inditott fork sem.
MODLOG="$TMP/modal.log"; : > "$MODLOG"
# ⚠️ A `pane=$(tmux ...)` ALHEJBAN fut, ezert egy valtozo-szamlalo novelese
# elveszne — a csonk fajlban tartja a lepest. Ebbe elsore beleestem.
MODIDX="$TMP/modal.idx"; print 0 > "$MODIDX"
tmux() {
  case "$1" in
    has-session) return 0 ;;
    capture-pane)
      local k; k=$(( $(<"$MODIDX") + 1 )); print $k > "$MODIDX"
      case $k in
        1|2) print -r -- "betöltés..." ;;
        3)   print -r -- "Resuming the full session from where it left off" ;;
        *)   print -r -- "❯ " ;;
      esac ;;
    send-keys) print -r -- "${@:3}" >> "$MODLOG" ;;
  esac
  return 0
}
sleep() { : }                        # a teszt ne varjon valodi masodperceket
CLAUDE_AGENT_MODAL_TRIES=8 CLAUDE_AGENT_RESUME_MODE=summary auto_dismiss_modals proba
unfunction tmux sleep
yes_ "a betöltés alatt NEM adja fel, kivárja a modált" \
     grep -q '1' "$MODLOG"
yes_ "meg is nyomja rá az Entert" \
     grep -q 'Enter' "$MODLOG"

print "\n\033[1mfork-kontextus: resume full|summary\033[0m"
# A fork a szulo TELJES beszelgeteset orokli; nagy szulonel az elso kor percekig
# tart. 2026-08-29: ket teszt-agent emiatt maradt nema — a feladat megerkezett,
# de egy kort sem produkaltak, mire lezartak oket.
RSQ="$TMP/rsq"; mkdir -p "$RSQ"/{requests,results,archive}
print '{"parents":["mac-main"],"gate":"approval"}' > "$RSQ/allow.json"
rs_val() {                           # $1 = resume ertek ("" = nincs megadva)
  ( BRIDGE_DIR="$RSQ" BRIDGE_CONFIG="$RSQ/allow.json" BRIDGE_STATE="$RSQ/s.json" \
    BRIDGE_LOG="$RSQ/l" BRIDGE_SPAWNED="$RSQ/sp.json" CLAUDE_AGENT_ROOT="$TMP/proj"
    if [[ -n "$1" ]]; then jq -n --arg r "$1" '{parent:"mac-main",task:"x",resume:$r}' > "$RSQ/requests/v.json"
    else jq -n '{parent:"mac-main",task:"x"}' > "$RSQ/requests/v.json"; fi
    validate_request "$RSQ/requests/v.json" 2>/dev/null | jq -r '.resume // "HIBA"' )
}
# ⚠️ 2026-08-31: az alapertelmezes `full`-rol `none`-ra valtott. Az orokles
# KETSZER bizonyitottan a szulo SZEREPET adta at a gyereknek a sajat feladata
# helyett; az orokles azota TUDATOS valasztas (`summary` / `full`).
is   "alapértelmezés: none (friss session, nem örököl)" "$(rs_val '')"        "none"
is   "a full továbbra is kérhető"                       "$(rs_val full)"      "full"
is   "a summary elfogadva"                                "$(rs_val summary)"   "summary"
is   "érvénytelen érték elutasítva"                       "$(rs_val gyors)"     ""
yes_ "a fork tovább is adja a --summary kapcsolót" \
     grep -q 'args+=(--summary)' "$ROOT/bin/_bridge-lib.sh"

print "\n\033[1mgombos üzenet: a figyelmeztetés a gomb mellett\033[0m"
# 2026-08-29, T3: a teljes osszefoglalo CSATOLMANYKENT megy (4096 bajtos
# uzenet-korlat), a gombok viszont egy rovid uzeneten vannak. A
# "KORLATLAN JOGOSULTSAGOT KER" blokk igy a csatolmanyba kerult — a felhasznalo
# a gomb mellett NEM latta. Egy biztonsagi figyelmeztetes, amit meg kell nyitni,
# nem tolti be a szerepet.
JBP='{"mode":"fork","permission_mode":"bypassPermissions","worktree":true}'
JNW='{"mode":"fork","permission_mode":"auto","worktree":false}'
JOK='{"mode":"fork","permission_mode":"auto","worktree":true}'
yes_ "emelt jogosultságnál figyelmeztet" \
     grep -q 'KORLÁTLAN' <<< "$(bridge_button_warning "$JBP")"
yes_ "worktree nélküli forknál figyelmeztet" \
     grep -q 'NINCS SAJÁT ÁG' <<< "$(bridge_button_warning "$JNW")"
is   "szokásos kérésnél néma" "$(bridge_button_warning "$JOK")" ""
# ⚠️ A hivo `$( )`-ben veszi at, ami LEVAGJA a zaro ujsorokat — ezert a
# fuggveny nem tehet a vegere hataroloт. Ket sor = EGY ujsor.
is   "nincs záró újsor (a hívó teszi be a határolót)" \
     "$(bridge_button_warning "$JBP" | wc -l | tr -d ' ')" "1"
# A LEZARAS visszafordithatatlan agai. 2026-08-29: a `transcript: delete`
# figyelmeztetese csak a csatolmanyban volt, ezert a felhasznalo ugy nyomott
# gombot, hogy veglegesen torolt egy atiratot — nem latta elore.
JDEL='{"mode":"close","code":"drop","transcript":"delete"}'
JNOWT='{"mode":"close","code":"nowt","transcript":"keep"}'
yes_ "átirat-törlésnél figyelmeztet" \
     grep -q 'VÉGLEG TÖRLI AZ ÁTIRATOT' <<< "$(bridge_button_warning "$JDEL")"
yes_ "drop-nál figyelmeztet a munka elvesztésére" \
     grep -q 'ELDOBJA A MUNKÁT' <<< "$(bridge_button_warning "$JDEL")"
is   "ártalmatlan lezárásnál néma" "$(bridge_button_warning "$JNOWT")" ""

print "\n\033[1mjelentés-publikálás: a gyökér agentnek nincs specje\033[0m"
# 2026-08-29, a T1 regresszios teszt talalta: a hid KI TUDTA kezbesiteni a
# folytatast a parancskozpontnak, de a valasza SOSEM jutott vissza — a publikalo
# `find_spec`-et kert, a gyokernek pedig nincs specje (a start.sh inditja).
# A kor csendben a VISSZAUTON tort el.
PR="$TMP/pub"; mkdir -p "$PR/root" "$PR/res"
print '{"mac-main":{"request":"proba-kor-1"}}' > "$PR/spawned.json"
print "T1-PROBA" > "$PR/root/.bridge-result-proba-kor-1.md"
# A settle-ido miatt a frissen irt fajl varna egy kort — visszadatoljuk.
touch -t 202001010000 "$PR/root/.bridge-result-proba-kor-1.md"
(
  BRIDGE_SPAWNED="$PR/spawned.json" RES_DIR="$PR/res" \
  CLAUDE_AGENT_ROOT="$PR/root" ROOT_AGENT_NAME="mac-main" \
  bridge_publish_results
) >/dev/null 2>&1
yes_ "a gyökér jelentése publikálódik spec nélkül is" \
     test -f "$PR/res/proba-kor-1.md"
no_  "és a munkakönyvtárból elkerül" \
     test -f "$PR/root/.bridge-result-proba-kor-1.md"

print "\n\033[1mjelentés-publikálás: worktree-s szülőből forkolt worktree-s gyerek\033[0m"
# 2026-10-16: a gyerek spec-cwd-je a SZULO worktree-je; a fork-agent a gyerek
# worktree-jet a FO munkakonyvtar ala teszi, az agent_runtime_cwd viszont a
# `--show-toplevel`-lel a szulonel kereste -> a harom kesz jelentes a gyerek
# worktree-jeben ragadt, az `answered` sosem allt be, hamis STALLED riasztas.
NW="$TMP/nestwt"; mkdir -p "$NW"; NW="${NW:A}"
git init -q "$NW" >/dev/null 2>&1
git -C "$NW" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init >/dev/null 2>&1
mkdir -p "$NW/.claude/worktrees"
git -C "$NW" worktree add -q -b worktree-szulo "$NW/.claude/worktrees/szulo" >/dev/null 2>&1
NWP="$NW/.claude/worktrees/szulo"
# A fork-agent mai elrendezese: a FO munkakonyvtar ala, a szulo cwd-jebol inditva.
git -C "$NWP" worktree add -q -b worktree-szulo-gy "$NW/.claude/worktrees/szulo-gy" >/dev/null 2>&1
# A 08-07 elotti, beagyazott elrendezes is megmaradt agentekhez.
mkdir -p "$NWP/.claude/worktrees"
git -C "$NWP" worktree add -q -b worktree-regi "$NWP/.claude/worktrees/regi" >/dev/null 2>&1
is   "a gyerek futási könyvtára a saját worktree-je, nem a szülőé" \
     "$(agent_runtime_cwd "$NWP" true szulo-gy)" "$NW/.claude/worktrees/szulo-gy"
is   "a régi, beágyazott elrendezést is megtalálja" \
     "$(agent_runtime_cwd "$NWP" true regi)" "$NWP/.claude/worktrees/regi"
is   "worktree nélkül a cwd marad" \
     "$(agent_runtime_cwd "$NWP" false szulo-gy)" "$NWP"
mkdir -p "$NW/res"
jq -n --arg c "$NWP" '{name:"szulo-gy", cwd:$c, worktree:true}' > "$NW/spec.json"
print '{"szulo-gy":{"request":"nw-kor-1"}}' > "$NW/spawned.json"
print "NESTED" > "$NW/.claude/worktrees/szulo-gy/.bridge-result-nw-kor-1.md"
touch -t 202001010000 "$NW/.claude/worktrees/szulo-gy/.bridge-result-nw-kor-1.md"
(
  find_spec() { print "$NW/spec.json"; }
  BRIDGE_SPAWNED="$NW/spawned.json" RES_DIR="$NW/res" \
  bridge_publish_results
) >/dev/null 2>&1
yes_ "a gyerek jelentése publikálódik" \
     test -f "$NW/res/nw-kor-1.md"
no_  "és a gyerek worktree-jéből elkerül" \
     test -f "$NW/.claude/worktrees/szulo-gy/.bridge-result-nw-kor-1.md"
is   "az answered beáll (nincs hamis STALLED)" \
     "$(jq -r '.["szulo-gy"].answered // empty' "$NW/spawned.json")" "nw-kor-1"

print "\n\033[1mqueue-kapu: agent-indította spec\033[0m"
# A queue eddig KAPUZATLAN volt. Ha AGENT ir bele (`requested_by`), az ugyanolyan
# felugyelet nelkuli bevitel, mint a hid — ezert jovahagyast kell kernie.
# ⚠️ A teszt bizonyithatoan OFFLINE: a token MINDKET forrasat nem letezo helyre
# allitjuk, igy `tg_ready` hamis, es a spawner a FAIL-SAFE agra megy. Telegram
# feluletet nem erint. A `tmux`/`claude` csonk miatt egy esetleges ATENGEDES sem
# tudna valodi sessiont inditani.
# ⚠️ A `CLAUDE_AGENT_ROOT` beallitasa KOTELEZO: enelkul a spec mar a
# cwd-ellenorzesen elbukik, es a teszt ROSSZ OKBOL latszana zoldnek. Ez elsore
# pontosan igy tortent.
GQ="$TMP/gq"; mkdir -p "$GQ"/{new,processing,done,failed,gated,live} "$TMP/.local/bin" "$TMP/proj"
# ⚠️ A csonk NEM barhova mehet: a spawner a SAJAT elejen ujraexportalja a PATH-t
# (`export PATH="$HOME/.local/bin:...:$PATH"`), tehat egy elore fuzott sajat
# konyvtar HATRABB kerul, es a VALODI tmux/claude fut le. 2026-08-29-en pontosan
# ez tortent: a teszt eleven Remote Control sessiont inditott. Ezert a csonkot
# oda tesszuk, ahova a spawner maga nez eloszor — `$HOME/.local/bin` —, es a
# HOME-ot is a teszt-konyvtarra allitjuk.
for b in tmux claude; do
  print '#!/bin/sh' > "$TMP/.local/bin/$b"; print 'exit 1' >> "$TMP/.local/bin/$b"
  chmod +x "$TMP/.local/bin/$b"
done
run_spawner() {
  ( HOME="$TMP" \
    CLAUDE_AGENT_QUEUE="$GQ" CLAUDE_AGENT_LIVE="$GQ/live" CLAUDE_AGENT_ROOT="$TMP/proj" \
    BRIDGE_TOKEN_KC_SERVICE="nincs-ilyen-service-teszt" \
    BRIDGE_TOKEN_FILE="$TMP/nincs-ilyen-token" \
    zsh "$ROOT/claude-agent-spawner" ) >/dev/null 2>&1
}
GU="11111111-2222-3333-4444-555555555555"
jq -n --arg c "$TMP/proj" '{name:"kapu-proba-gated", cwd:$c, prompt:"x", worktree:false, requested_by:"mac-main-teszt"}' \
  > "$GQ/new/$GU.json"
run_spawner
no_  "agent-kérésre NEM indul (nincs done/ bejegyzés)" \
     test -f "$GQ/done/$GU.json"
yes_ "az indok a hiányzó kapura hivatkozik" \
     grep -q 'kapu nem elérhető' "$GQ/failed/$GU.reason"

# KONTROLL: `requested_by` NELKUL a kapunak nem szabad megszolalnia. A spawn a
# CSONKOLT tmux-on bukik el — es kulon allitjuk, hogy NEM indult session.
GU2="66666666-7777-8888-9999-000000000000"
jq -n --arg c "$TMP/proj" '{name:"kapu-proba-sima", cwd:$c, prompt:"x", worktree:false}' \
  > "$GQ/new/$GU2.json"
run_spawner
no_  "felhasználói kérés (nincs requested_by) nem kapuzódik" \
     grep -q 'kapu nem elérhető' "$GQ/failed/$GU2.reason"
no_  "a teszt NEM indított valódi sessiont" \
     tmux has-session -t agent-kapu-proba-sima

print "\n\033[1mspec-cwd: a tilde kibontása\033[0m"
# 2026-08-29: a spec literal `~/...`-t tarolt (a spawner csak INDITASKOR bontja
# ki), ezert a `merge`-os lezaras "a worktree nincs meg"-gel ATLEPTE a
# beolvasztast, es a munka a lezarando agon maradt.
is   "a ~ kibomlik"                   "$(expand_tilde '~/Proba')"        "$HOME/Proba"
is   "az abszolút út változatlan"     "$(expand_tilde '/tmp/Proba')"     "/tmp/Proba"
is   "a szó közbeni ~ marad"          "$(expand_tilde '/a/b~c')"         "/a/b~c"
# A vegpontok is kibontanak, nem csak a segedfuggveny:
is   "az agent_runtime_cwd is kibont" "$(agent_runtime_cwd '~/Proba' false proba)" "$HOME/Proba"

print "\n\033[1mworktree-takarítás (zárolt worktree)\033[0m"
# 2026-08-29: egy `drop` FELIG sikerult. A futo claude session ZAROLJA a sajat
# worktree-jet, es a `git worktree remove --force` a zarolast NEM tori at —
# ezert a git-metaadat es az ag ottmaradt, mikozben a konyvtarat egy kesobbi
# `rm -rf` mar letorolte. A fuggveny raadasul mindig 0-val tert vissza.
WTREPO="$TMP/wtrepo"
git init -q "$WTREPO" >/dev/null 2>&1
git -C "$WTREPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init >/dev/null 2>&1
mkdir -p "$WTREPO/.claude/worktrees"
git -C "$WTREPO" worktree add -q -b worktree-proba "$WTREPO/.claude/worktrees/proba" >/dev/null 2>&1
git -C "$WTREPO" worktree lock "$WTREPO/.claude/worktrees/proba" >/dev/null 2>&1
yes_ "a próba-worktree létrejött és zárolt" \
     test -f "$WTREPO/.git/worktrees/proba/locked"
remove_worktree "$WTREPO" "$WTREPO/.claude/worktrees/proba" worktree-proba
is   "a zárolt worktree könyvtára eltűnt" \
     "$(test -d "$WTREPO/.claude/worktrees/proba" && print maradt || print nincs)" "nincs"
is   "az ága is törlődött" \
     "$(git -C "$WTREPO" rev-parse --verify --quiet worktree-proba >/dev/null 2>&1 && print maradt || print nincs)" "nincs"
is   "a git-metaadat is elfogyott" \
     "$(git -C "$WTREPO" worktree list 2>/dev/null | wc -l | tr -d ' ')" "1"

print "\n\033[1mrelay: a WatchPaths egyedül nem elég\033[0m"
# ⚠️ 2026-08-31, ELES HIBA: a launchd a WatchPaths-esemenyt NEM allitja sorba, ha
# a job eppen fut — eldobja. Egy masik keres feldolgozasa kozben erkezo keres
# igy OROKRE nema maradt: se statusz, se naplo, se ujraprobalas. Merve: a keres
# az elozo statuszaval AZONOS masodpercben erkezett; egy nappal korabban ugyanez
# 5 masodperc resnel hibatlanul lefutott — a lassabb tempo elfedte a versenyt.
yes_ "a relay plistjében van StartInterval" \
     grep -q '<key>StartInterval</key>' "$ROOT/local.bridge-relay.plist.template"
yes_ "a WatchPaths is megmarad (gyors válaszidő)" \
     grep -q '<key>WatchPaths</key>' "$ROOT/local.bridge-relay.plist.template"
# A periodikus futas mellett mar KELL zar: kulonben ket peldany ugyanazt a
# kerest hajthatja vegre ketszer (egy lezaras ketszer futna le).
yes_ "a relay egypéldányos zárat kap" \
     grep -q 'RELAY_LOCK=' "$ROOT/bin/bridge-relay.sh"
yes_ "az elárvult zárat felismeri és eltávolítja" \
     grep -q 'elárvult relay-lock' "$ROOT/bin/bridge-relay.sh"
yes_ "a zárat kilépéskor elengedi" \
     grep -q "trap 'rm -rf \"\$RELAY_LOCK\"' EXIT" "$ROOT/bin/bridge-relay.sh"

print "\n\033[1mtelepítő: a szolgáltatás-betöltés ellenőrzött\033[0m"
# 2026-08-29: a `bootout` aszinkron, ezert a rogton utana jovo `bootstrap` NEMAN
# elbukott, es a bridge-poller nem toltodott be. A plist kiirodott, a telepito
# sikeresnek latszott, a Telegram-gombnyomas viszont orakon at nem jutott sehova.
# A tanulsag: a bootstrap kilepesi kodjat MEG KELL nezni.
is   "launchctl bootstrap EGYETLEN végrehajtható helyen" \
     "$(grep -cE '^[[:space:]]*launchctl bootstrap' "$ROOT/install.sh")" "1"
yes_ "a betöltést a bootstrap_service ellenőrzi" \
     grep -q 'FAILED_SERVICES' "$ROOT/install.sh"

print "\n\033[1mszintaxis\033[0m"
for f in "$ROOT"/bin/*.sh "$ROOT/bin/fork-agent" "$ROOT/claude-agent-spawner" \
         "$ROOT/install.sh" "$ROOT/start.sh"; do
  [[ -f "$f" ]] || continue
  if zsh -n "$f" 2>/dev/null; then ok "${f:t}"; else bad "${f:t}" "zsh -n elbukott"; fi
done

# ⚠️ Onellenorzes: aritmetikai hibanal (pl. ures operandus egy `$(( ))`-ben) a
# zsh a suite KOZEPEN kilep. Az exit-kod ugyan nem-nulla, tehat CI-ben nem
# hazudik zoldet — de a kimenet megszakad, es enelkul a sor nelkul nem latszana,
# hogy allitasok maradtak ki. Ha szandekosan teszel hozza tesztet, ird at.
: ${SMOKE_EXPECTED:=498}
SMOKE_EXPECTED=$(( SMOKE_EXPECTED - SMOKE_SKIPPED ))
if (( PASS + FAIL != SMOKE_EXPECTED )); then
  print -u2 "\n\033[31m⚠️  csak $((PASS + FAIL)) állítás futott le a várt $SMOKE_EXPECTED helyett — a suite félbeszakadt\033[0m"
  exit 1
fi

print ""
if (( FAIL == 0 )); then
  print "\033[32m$PASS teszt zöld\033[0m"
  exit 0
fi
print "\033[31m$FAIL bukott, $PASS zöld\033[0m"
exit 1
