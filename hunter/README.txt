hunter - a modular monster-hunting addon for Windower 4
=======================================================

Hunter finds monsters near you, targets one, walks up, engages, fights, uses weaponskills, and
then picks the next one. Job modules add the things your job should be doing while it fights
(buffs, abilities, spells, magic burst). Watch it the first few times you run a new job.


INSTALL
  Copy the whole "hunter" folder into Windower4/addons/ so you have
    addons/hunter/hunter.lua
    addons/hunter/trusts.lua
    addons/hunter/mb.lua
    addons/hunter/gui.lua
    addons/hunter/gui.html
    addons/hunter/jobs/RDM.lua   (and WAR, NIN, DRG, SAM, DNC, DRK, WHM, COR, RUN, PLD, BRD, PUP, SMN, SCH)
  Then: //lua load hunter
  It can run next to the old "hunt" addon without touching it; use //hunter instead of //hunt.
  Settings are saved in addons/hunter/data/ (settings.xml for the core, one file per job).
  They start from defaults, so set your weaponskill first:  //hunter ws "Savage Blade"


QUICK START
  1. Stand in the area you want to hunt. That spot is the start point.
  2. //hunter ws "<weaponskill>"        (optional: //hunter target <name>)
  3. //hunter start        and  //hunter stop  to stop.
  Hunter also stops by itself when you zone or die.
  //hunter show lists every setting. //hunter help lists every command, including job commands.


HOW IT WORKS
  hunter.lua       the core: finding and locking onto a target, moving, engaging, weaponskills,
                   skillchain following, spell-casting rules (stand still while casting, back
                   off a spell that keeps failing: after an interrupt the same spell is tried
                   again later, never a lower tier of it), and the commands below.
  trusts.lua       Trust resummon (//hunter trusts). If this file is missing the rest of Hunter still works.
  gui.lua/.html    the web GUI (//hunter gui). If gui.lua is missing the rest of Hunter still works.
  jobs/<JOB>.lua   everything specific to a job. The core loads the file for your main job and
                   the one for your sub job (RDM/NIN loads RDM.lua and NIN.lua). A job with no
                   file, such as THF, simply fights without extras.
                   Spells: Hunter only casts what the game says you have learned. A spell your main job
                   cannot cast is only cast through the sub job if the sub job's level allows it (so no
                   Cure V with WHM as the sub job).
  Job abilities are used in melee, between weaponskills, when they are ready and the buff is
  missing. Buffs are also put up before a pull and between fights.


CORE COMMANDS (any job)
  //hunter start | stop            start or stop hunting
  //hunter target [name]           only hunt monsters whose name matches (blank = closest)
  //hunter substr on|off           match the name as part of a name (on, default) or exactly
  //hunter range <yalms>           how far away to look for monsters (default 40)
  //hunter leash <yalms>           how far from the start point to roam (default 30, minimum 5)
  //hunter ws <name>               first weaponskill
  //hunter ws2 <name>              second weaponskill; it alternates with the first
  //hunter wstp <1000-3000>        TP needed before a weaponskill (default 1000)
  //hunter swingtimeout <sec>      engaged and close but not swinging this long: if you have already
                                   fought the target it is re-engaged once, or up to 3 times if it is
                                   claimed by you or your party (you landed a hit, so it is a real fight);
                                   otherwise (or if that fails) it is dropped and another picked
                                   (default 20, 0 = off)
  //hunter movedebug               writes hunter/move_debug.log with every movement decision and
                                   every "too far away" message; for tracking down odd movement
                                   (also lists each chosen target's full details and any stale monster entries it ignored)
  //hunter show                    print all current settings
  //hunter help                    print every command

Priority target (killing placeholders for an NM)
  //hunter nm <name>        hunt the normal target as usual, but the moment a monster with this
                           exact name (not case-sensitive) is up and in scan range, attack it
                           first. //hunter nm off  clears it.
  Typical use: //hunter target <placeholder name> and //hunter nm <NM name>. The NM is picked
  between fights, never in the middle of one, so a placeholder you are already fighting is
  finished first. It also skips an NM that another player has claimed, and nothing else
  steals the lock away from it once it is chosen.
  When the NM is first seen (even while you are still fighting a placeholder) hunter says so
  in the status box and plays hunter/nm.wav, a short chime. //hunter nmsound off  turns the
  chime off; replace nm.wav with your own .wav if you want a different sound.

Magian WS mode (for trials that need a weaponskill to land the killing blow)
  //hunter mws [on|off]            turn it on or off
  //hunter mws <hold %> <kill %>   the two target HP thresholds, e.g. //hunter mws 25 10
  Above the first threshold hunter fights normally. At or under it (25% here) weaponskills stop
  and TP is saved. At or under the second (10%) hunter uses your first weaponskill (ws, never
  ws2) as soon as it has the TP, hoping it lands the kill. While holding, magic burst from the
  job modules is also paused so a spell does not steal the kill. The first number must be
  higher than the second. Defaults 25 / 10, off. Hunter can't stop auto-attacks or your party
  from killing the monster first, so pick thresholds with some margin for your weapon.

Skillchain following
  //hunter chain [on|off|<name>]   Instead of using the TP threshold, hunter waits for a named
                                   party member to use a weaponskill, then closes the
                                   skillchain with one of yours. "//hunter chain Bob" picks the
                                   partner and turns it on (the default partner is Ayame).
  //hunter chaindelay <0.5-5>      seconds to wait after their weaponskill (default 2.5)
  //hunter chaininfo               their last weaponskill, and which of yours chain with it
  With chain on, hunter checks ws and ws2 and uses whichever one actually makes a chain. If
  neither does, it skips that one.

Movement notes
  If the game says "unable to see", hunter turns to face the target and backs up, but only
  while it is actually locked on to the target (backing up without a lock just sends you
  running in a random direction). If the target is out of range three times in a row while
  you are not connecting (usually a monster behind a wall), hunter drops it and switches to
  whatever is actually hitting you. If it keeps backing up and stepping aside without getting
  any closer (a mob on a ledge, behind a wall or on another level), after four rounds it says
  "Cannot reach <name> - skipping it", ignores that mob for a minute and scans for another.
  Hunter does not spam /attack while it walks up to a monster: when the game answers "too far away" it
  remembers the distance it tried from and sends /attack again only once it is at least 1 yalm closer
  (it also tries once every 4 seconds regardless, in case it is not getting closer). If /attack keeps
  answering "too far away" three times in a row WITHOUT the distance getting shorter (a monster on the
  other side of a wall, say), before you are even engaged, it says "Cannot engage
  <name> - skipping it" and does the same. Failures while the distance is shrinking never count. A lock on a mob that has vanished is also dropped. If movement looks odd, run //hunter movedebug and send
  the log.


MAGIC BURST (any job whose main or sub job can cast elemental magic; RUN has its own, see below)
  One engine (mb.lua) does the bursting for every job, so there is one set of commands. When a skillchain forms
  on the monster you are fighting, it waits mbdelay, then casts a spell that bursts it. The job files only say
  which spell to use:
    RDM, SCH   Fire / Blizzard / Aero / Stone / Thunder / Water, the best tier you can cast up to mbtier
               (SCH main only; RDM main or sub)
    DRK        the same, tier I to III (DRK main only)
    any other   If your main job has no burst of its own (WHM, BLM, ...), or its own burst has nothing it can cast
               (NIN with a BLM sub job), the same Fire / Blizzard / Aero / Stone / Thunder / Water spells are used
               when either job can cast them: WHM/SCH, WHM/BLM, BLM/WHM and so on. A sub job only gets spells up to
               its own level (half your level). With no job able to cast them, Hunter does nothing and does not
               even report the skillchains.
    NIN        Katon / Hyoton / Huton / Doton / Raiton / Suiton: San (NIN main only), then Ni, then Ichi.
               It uses ninja tools and MP and only fires within 16 yalms
    PLD        Light and Radiance chains only: Holy, or Divine Emblem then Holy II (PLD main only).
               //hunter pldemblem [on|off] picks whether Divine Emblem is used
  When several of your jobs could burst, the main job's burst is used, else the sub job's.
  Spells your level does not allow are skipped (main job only; read from the game's spell list).
  //hunter mb [on|off]         turn bursting on or off
  //hunter mbtier <n>          the highest tier to use, 1-5 (default 4). You get the best tier you can cast up to
                               this. At tier 2 the tier 1 spell follows right after.
  //hunter mbdelay <sec>       wait after the chain forms before bursting (default 1.5)
  //hunter mbstop <percent>    stop bursting under this MP % (default 25)
  //hunter mbresume <percent>  start again at this MP % (default 75)
  //hunter mbdebug             toggle burst debug messages (troubleshooting)
  //hunter mbmp <percent>      under this MP %, burst only the big Light and Darkness chains
                               (default 50)
  //hunter mbfollow <sec>      tier 2 follow-up: latest start after the chain (default 9, 0 = off)
  //hunter mbfollowwait <sec>  tier 2 follow-up: pause after the tier 2 cast lands (default 3.0)
  The old names (pldmb, ninmb, schmb, pldmbdelay, ninmbdelay, schmbdelay, schmbstop, schmbresume) still work and
  are forwarded to the ones above, with a note. The settings are in data/MB.xml. Settings from before this change
  (the mb lines in data/RDM.xml, DRK.xml, NIN.xml, PLD.xml and SCH.xml) are not read any more, so set the tier and
  timings again once. NIN used to wait 1.0 s by default; the shared default is 1.5 (mbdelay 1).
  The RUN module bursts differently (Swipe / Lunge); see RUN below.
  If mb.lua cannot be loaded, Hunter says so and magic burst is off; everything else still works.


AEONIC MODE
  //hunter aeonic <weaponskill name>   e.g. //hunter aeonic Realmrazer. Sets the weaponskill and turns the mode on.
  //hunter aeonic on|off              switch it (the weaponskill is remembered).
  While you do NOT have Aftermath: Lv.3, Hunter holds TP until 3000 and then uses that weaponskill.
  Once Aftermath: Lv.3 is on you, it goes back to the normal behavior (chain mode, or ws1/ws2 at wstp).
  When Aftermath: Lv.3 runs out, it holds TP for 3000 again. This works in chain mode too: the held TP
  is spent on the aeonic weaponskill first. Magian WS mode (mws) still takes priority near the end of a fight.
  Use the weaponskill that gives your weapon its Aftermath; Hunter does not check what the weapon is.

CAPACITY POINT RINGS
  //hunter endorsement [on|off]     Endorsement Ring (+200%, once every 2 hours)
  //hunter trizek [on|off]          Trizek Ring (+150%, once every 2 hours)
  //hunter facility [on|off]        Facility Ring (+150%, 3 charges, 15 minutes between uses)
  //hunter capacity [on|off]        Capacity Ring (+50%, 7 charges, 15 minutes between uses)
  //hunter rings                    shows the rings: on/off, where they are, charges, time until ready
  All off by default. When no capacity point bonus is active (Commitment or Dedication), you are not engaged
  (right after a kill is fine, even if the next target is already picked; Hunter holds still for the few seconds it takes) and a switched-on ring is ready, Hunter equips it in the Ring2 slot, waits
  8 seconds (its use delay is 5; 6 seconds was too short and the game refused the ring), uses it, then puts the ring that was in Ring2 back. A new bonus replaces the old
  one, so no ring is used while a bonus is still running. The order is Endorsement, Trizek, Facility, Capacity: the
  rings that recharge go first and the ones with limited charges last. Facility and Capacity switch themselves
  off when they are out of charges. If a ring does not take effect (still recharging, wrong bag) it is left alone
  for 10 minutes. The rings must be in your inventory or a wardrobe, not a satchel, sack or case.
  If you engage or a monster hits you after it has started, the ring is swapped back at once.

CAPACITY POINT MANTLE
  The Capacity Point bonus is given when the monster dies, so the mantle only needs to be on at the end of the fight.
  //hunter mantle [on|off]        off by default. Turn it off on jobs that are not leveling (master level).
  When your target is at or below mantlehp percent HP, Hunter puts the mantle on in the back slot. When the target is
  dead (or you stop fighting it, or Hunter stops) it puts back what was in the back slot before.
  //hunter mantlehp <percent>     default 15. Higher = on earlier, lower = on later (less margin if the kill is quick).
  //hunter mantlegs [on|off]      default on. GearSwap would put its own back piece on again at the next swap, so Hunter
                                  sends //gs disable back when the mantle goes on and //gs enable back when it comes off.
                                  Hunter checks that GearSwap is loaded first and skips the commands if it is not.
                                  Turn this off to never send them.
  The mantle is set with the mantle_item setting in data/settings.xml (default "Aptitude Mantle +1"). It has to be
  in your inventory or a wardrobe. If the back slot was empty, the mantle just stays on afterwards.

FOOD
  //hunter food <item name>   e.g. //hunter food Grape Daifuku. Whenever the Food effect is gone, Hunter eats
                              one from your inventory (an exact item name; case does not matter).
  //hunter food off           stop.   //hunter food   shows what is set.
  It only eats from your main inventory (food in a satchel, sack or case cannot be used from there). It tries
  again no sooner than every 20 seconds and tells you once when you run out. It can eat in the middle of a
  fight; Hunter stands still for a few seconds while it does.

ASSIST MODE
  //hunter assist <name>   a party member picks the targets and fights; you fight what they fight.
  //hunter assist off      back to picking its own targets.   //hunter assist   shows who it is.
  //hunter assistfollow [on|off]   between fights, walk toward the leader so you are in range when they
                                   engage (default on; it stops about 5 yalms away).
  When the leader is engaged (within about 50 yalms) Hunter sends /assist <name>. It only takes that target
  once a party member has actually claimed it, so if the leader has one mob targeted but attacks another,
  Hunter waits (and tries /assist again every couple of seconds) until the mob they are really fighting is
  claimed. In this mode it does not pick targets, go for NMs, switch to something that hits you, or walk
  back to the start point (the leash does not apply).
  //hunter assistwarp [on|off]   if the leader is no longer in your party (it was there before), no fight is
                                 going on and 5 seconds have passed, Hunter equips the Warp Ring in your
                                 second ring slot, waits 10 seconds and uses it. Default on. The ring has
                                 to be in your inventory or a wardrobe, and it has a 10 minute reuse. It
                                 asks GearSwap not to change that ring slot for a few seconds.
                                 Note: a Trust leader that is dismissed also counts as the party disbanding.

TRUSTS
  When you start Hunter it notes the Trusts in your party. If one of them dies during a fight, then once
  the fight is over and nothing is attacking you or your party, Hunter stands still and summons it again
  before it picks the next target. It keeps going until the Trust is back (up to 3 tries each).
  - A Trust that disappears when no fight was going on is treated as dismissed and is dropped from the list.
  - If the Trust's spell is still on recast or cannot be cast, Hunter carries on hunting and tries again later.
  - The spell used is the one you last cast for that Trust while Hunter was loaded; otherwise the newest
    version you know (for example Shantotto II over Shantotto).
  - If a real player joins or leaves your party, the game dismisses all Trusts. Hunter sees that and stops tracking
    them (it does not count it as a death and does not summon them). Summon them yourself and use //hunter trusts now.
  - Zoning or stopping Hunter clears the list. Trusts you summon after starting are not tracked until you
    use //hunter trusts now.
  //hunter trusts [on|off|now]   on/off (default on). With no argument it shows what is tracked.
  //hunter trustmp [on|off]        Koru-Moru with 0 MP does nothing. When he has been at 0 MP for 5 seconds, Hunter
                                   finishes the fight as usual, then before it picks the next target it targets him,
                                   releases him (/returntrust) and summons him again, then carries on. Default on. Only
                                   Koru-Moru is checked; no other Trust's MP is looked at. With no argument it shows
                                   the MP the game reports for him (so you can see the MP is being read). Needs him within
                                   30 yalms and your weapon sheathed. If he cannot be released after 3 tries he is no
                                   longer tracked.
  //hunter bar <name> [off]        keep a Bar spell up on yourself, e.g. //hunter bar sleep. Status: sleep, poison,
                                   paralyze, blind, silence, petrify, virus, amnesia. Element: fire, ice, wind, earth,
                                   thunder, water. One of each kind can be up at once (bar sleep + bar fire), and each is
                                   set separately: //hunter bar sleep off clears just that one, //hunter bar off clears both.
                                   It is recast when it wears off, and keeps going with buffs off, like the En-spell.
  //hunter stoneskin [on|off|auto] Stoneskin by itself: auto (default) = part of the buffs switch below, on = kept up
                                   even with buffs off, off = never
  //hunter buffs [on|off]          keep self-buffs up, and Haste II / Refresh on the party slots; off stops those. The En-spell
                                   is separate (//hunter en) and keeps going with buffs off
  //hunter debuffs [on|off]        keep enfeebles on the target (Slow II, Paralyze II, Distract III); the switch for all
  //hunter slow [on|off]           Slow II on its own, while debuffs is on
  //hunter paralyze [on|off]       Paralyze II on its own, while debuffs is on
  //hunter distract [on|off]       Distract III on its own, while debuffs is on (e.g. slow off, paralyze off = Distract III only)
  //hunter dia [on|only|off]       Dia as a debuff, separate from the switch above: on = cast it first, only = just
                                   Dia, off = not used. It works with debuffs off (then Slow II etc. are not cast).
  //hunter diatier [1|2|3]         which Dia: 1 = Dia, 2 = Dia II, 3 = Dia III (default 3). It is cast again a little before
                                   it wears off (Dia III 150s, Dia II 100s, Dia 45s; those lengths come from bg-wiki, except
                                   Dia's, which I worked out from its damage table). Saboteur is skipped for all of them.
  //hunter en [on|off|<element>]   En-spell on/off, or pick fire, ice, wind, earth, thunder, water
  //hunter haste [0|1 x6]          Haste II on party slots p0-p5, e.g. //hunter haste 1 1 0 1 0 1
  //hunter gain [str|dex|vit|agi|int|mnd|chr|off]   which Gain- spell to keep up (default STR)
  //hunter gaininfo                 debug: the buff id Hunter expects for your Gain- spell and what it sees
  //hunter refresh [1|2|3|off]     which Refresh to keep up (1 = Refresh, 2 = II, 3 = III)
  //hunter refreshslots [0|1 x6]   Refresh on party slots p0-p5
  //hunter bufftime <sec>          how long your Haste II lasts (default 480)
  //hunter refreshtime <sec>       how long your Refresh lasts (default 150)
  //hunter partybuffs              show the buffs the script can see on your party
  //hunter rdmstatus               why Refresh III is or is not being cast right now
  //hunter rdmfile                 debug: saved RDM settings next to what is in memory
  Magic burst: see MAGIC BURST above.

WAR  Warrior
  Retaliation, Berserk and Warcry before weaponskills.   //hunter retaliation [on|off]

NIN  Ninja
  Utsusemi: whenever no shadows are left it casts San (NIN main only, if you know it), then Ni,
    then Ichi. Ni needs Shihei; if a cast fails, the next tier gets tried. Shadows go up
    before other buffs.   //hunter utsusemi [on|off]
  Innin or Yonin (NIN main only; neither can be used as a sub): whichever you choose is used
    whenever it is ready and its buff is off. They share one recast and cancel each other, so
    only one is kept up.   //hunter innin   //hunter yonin   //hunter stance innin|yonin|off
    (default Innin; "innin off" or "yonin off" turns off the one that is selected)
  Magic burst (NIN main or sub): see MAGIC BURST above.

COR  Corsair
  Keeps Corsair's Roll up, plus an optional second roll. A COR sub job can only bestow one roll,
  so the second roll works with COR as your main job only.
  //hunter roll [on|off]          Corsair's Roll on/off
  //hunter roll2 <name>|off       second roll, e.g. roll2 samurai, roll2 fighter. "off" leaves it out.
  //hunter doubleup [on|off]      After each roll it uses Double-Up to try for that roll's lucky number
                                  (lucky numbers from bg-wiki). It stops when the roll reaches or passes the
                                  lucky number, or when the total is 6 or higher, so it never Doubles-Up
                                  from a high number. A bust is simply rolled again when Phantom Roll is ready.
  //hunter ranged [on|off|<sec>]  One ranged attack (/ra <t>) every 90 seconds (or <sec>, 10-3600) during a
                                  fight to train Marksmanship. It needs a ranged weapon and ammo equipped
                                  and only fires in the gaps when nothing else is being sent.

RUN  Rune Fencer
  Runes are the heart of RUN. You hold up to three at once (3 as main from level 65, 2 from
  level 35, otherwise 1). Each gives resistance to its element and adds that element's damage
  to your melee hits; three of the same rune adds the most. Hunter keeps the runes of the
  current mode up and replaces them as they run out.

  Modes:  //hunter runmode <tank|melee|burst>
    tank    runes + a ward + Swordplay. For holding a monster's attention.
    melee   runes + Swordplay. For damage: the runes add elemental damage to melee hits.
    burst   everything melee does, plus Swipe / Lunge to magic burst skillchains (below).
  Each mode has its own rune list:
    //hunter runes <mode> <rune> [rune] [rune]
    e.g.  //hunter runes melee sulpor sulpor sulpor
          //hunter runes burst ignis tellus sulpor
    Runes: Ignis (fire), Gelus (ice), Flabra (wind), Tellus (earth), Sulpor (thunder),
           Unda (water), Lux (light), Tenebrae (dark).
    Defaults: tank = Unda x3, melee = Sulpor x3, burst = Ignis Tellus Sulpor.
  //hunter runward <vallation|valiance|off>   ward used in tank mode (default Vallation)
  //hunter swordplay [on|off]                 keep Swordplay up (default on)
  //hunter pulse [on|off]                     Vivacious Pulse when HP is low, in every mode
  //hunter pulsehpp <1-99>                    HP % that triggers it (default 40)

  Magic burst (burst mode): Swipe and Lunge are elemental damage that can magic burst. When a
  skillchain forms on the target, hunter works out which rune elements fit the chain (for
  example Fusion = fire or light, Gravitation = earth or dark, Light = fire/wind/thunder/light)
  and then:
    - Swipe uses only your NEWEST rune, so hunter uses it when your newest rune fits the chain.
    - Lunge uses ALL your runes, so hunter uses it only when every rune you hold is the same
      fitting element. It is the bigger but rarer burst.
    - If none of your runes fits and runswitch is on, hunter first uses the rune ability of a
      fitting element (it becomes the newest rune; when you are full the oldest drops off),
      then Swipe.
    //hunter runswitch [on|off]   switch to a matching rune first when none fits (default on)
  //hunter rundelay <0-4>       seconds to wait after the chain forms before bursting (default 1.0)
  Burst mode needs a skillchain on the target, so pair it with a partner who makes chains, or
  turn on //hunter chain so hunter makes them.
  Troubleshooting: //hunter rundebug on writes hunter/run_debug.log: your RUN settings, which
  abilities and runes the game says you know (and their buff / recast ids), every skillchain
  message it sees, the reason for each burst decision (or why none was made), and whatever the
  game says in chat for 6 seconds after hunter sends Swipe or Lunge. Fight a
  while in burst mode with a chain going, then //hunter rundebug off and send the log.
  //hunter rundebug dump writes just the settings snapshot.
  Not verified: the recast of the rune abilities, and which element Lunge takes when your runes
  are mixed (so Lunge is only used with a single element, to be safe). This module has not
  been tested in game yet.

DRG  Dragoon
  Jump and High Jump (main or sub); Spirit Jump and Soul Jump (main only).
  //hunter jumpgap <sec>   minimum seconds between any two jumps (default 8)

PUP  Puppetmaster
  Once you are engaged with the monster Hunter is fighting, it sends your automaton at it with Deploy
  (/pet "Deploy" <t>). It only does this when the automaton is out and not already fighting, tries again
  after 6 seconds if it still is not, and gives up after 3 tries in that fight. It does not Activate,
  Repair, use Maneuvers or anything else yet. This module has not been tested in game.
  //hunter deploy [on|off]   switch the Deploy on engage (default on)

  Activate: if the automaton is gone (killed, or never called out) and Activate is ready, Hunter uses
  Activate on you (/ja "Activate" <me>), between fights or in the middle of one. The automaton has to be
  missing for 3 seconds first, so a zone change does not look like a death, and it waits at least 8 seconds
  between tries. If Activate is still on recast it simply waits until it is ready.
  //hunter activate [on|off]   switch it (default on)

  Repair: while you are fighting, if the automaton's HP is below 50%, Hunter uses Repair on you
  (/ja "Repair" <me>) as soon as it is ready. Repair needs an Automaton Oil (any of the four) EQUIPPED in the
  ammo slot, and uses one up each time. Hunter does not equip the oil for you: if the automaton is low and
  no oil is in the ammo slot it says so in chat (at most once a minute) and does not repair.
  //hunter cooldown [on|off]       PUP: when the automaton is overloaded, use Cooldown (removes the Overload and halves
                                   the burden) if it is ready. Overload wipes the maneuvers, so the maneuver timer is
                                   cleared and the maneuver is used again afterwards. Default on.
  //hunter maneuver <element>|off   PUP: use this elemental maneuver (fire, ice, wind, earth, thunder, water, light,
                                   dark) while fighting with the automaton out, then again every maneuverinterval
                                   seconds. It counts as used when the game starts the maneuver recast, otherwise it
                                   is retried. If the automaton goes away, it is used again once the automaton is back.
  //hunter maneuverinterval <sec>   PUP: seconds between uses of the maneuver (default 180, at least 15)
  //hunter repair [on|off]      switch it (default on)
  //hunter repair <percent>     set the HP percent (1-99) and turn it on, e.g. //hunter repair 60
  //hunter repair check         shows what Hunter sees: automaton HP, the item in your ammo slot, whether it counts as an oil

SMN  Summoner
  //hunter avatar <name>|off   the avatar to summon with the summoning spell whenever none is out (e.g. Ifrit).
                               Between fights, or in a fight, once the avatar has been gone for 3 seconds (so a
                               zone change does not count). It does not swap an avatar that is out for a different one.
  //hunter rage <pact>|off     a Blood Pact: Rage on your target, repeating (e.g. //hunter rage Flaming Crush)
  //hunter ward <pact>|off     a Blood Pact: Ward, repeating (e.g. //hunter ward Hastega). Used on you, unless the
                               game lists it as aimed only at an enemy
  //hunter bpinterval <sec>    how often each pact is used (default 180, minimum 30)
  //hunter summonmp <percent>      SMN: an avatar is not summoned while MP is below this percent (default 50;
                                   0 = always summon). Hunter keeps trying once MP is back above it.
  //hunter perpetual on|off        SMN: on (default) keeps the avatar out all the time. Off = pacts only: every
                                   bpinterval seconds (default 180), during a fight, Hunter summons the avatar, uses the
                                   ward and the rage that are set, waits releasedelay seconds, then releases it. Assault
                                   is disabled while perpetual is off. Needs an avatar and at least one pact set.
  //hunter releasedelay <seconds>   SMN: with perpetual off, how long after the last pact to wait before releasing (6)
  //hunter assault [on|off]   shortly after you engage the monster Hunter is fighting (1.5 seconds), the avatar is sent
                               at your target with Assault, once per fight. That sets the avatar's target to yours, even
                               if it had already picked another monster by itself. Default on.
  The game gives rages and wards separate 60 second recasts, so the interval is simply how often you want each one.
  Pacts are used while you are fighting and the avatar is out. A pact only counts as used once the game starts its
  recast, so one the game refused (wrong avatar, not enough MP) is tried again after 20 seconds. Pick pacts that
  belong to the avatar you set; Hunter does not check which avatar owns which pact. //hunter rage|ward|avatar with
  no name shows the current settings. Not tested in game.

SAM  Samurai
  Hasso and Meditate. No commands.

DRK  Dark Knight
  Keeps Arcane Circle and Last Resort up; optional Souleater (costs HP) and Endark. In melee it
  casts Absorb-ACC and Absorb-DEX on the target (when MP is above absorbmpp) and Aspir II when
  MP is low (not on undead). Magic burst when DRK is main (see MAGIC BURST).
  As a support job DRK only uses what the support job can have at its level: Last Resort (15), Souleater (30) and
  Absorb-DEX (41). Arcane Circle, Absorb-ACC, Aspir II, Endark and the magic burst are main-job only.
  //hunter arcanecircle [on|off]      //hunter lastresort [on|off]
  //hunter souleater [on|off]         only used above 80% HP
  //hunter endark [1|2|off]           Endark (1) or Endark II (2; needs the job point gift)
  //hunter absorbacc [on|off]         //hunter absorbdex [on|off]
  //hunter absorbmpp <0-100>          Absorbs only above this MP % (default 50)
  //hunter aspir [on|off]             //hunter aspirmpp <1-100>   Aspir II under this MP % (default 50)

WHM  White Mage  (basic; a skeleton rather than a full healer)
  Heals the lowest-HP party member by tier, keeps self-buffs up, keeps Afflatus Solace up (only when WHM is your main job).
  //hunter heal [on|off]        heal party members under the threshold
  //hunter heal [0|1 x6]        which party slots get healed (p0 = you)
  //hunter healhpp <percent>    heal members under this HP % (default 70)
  //hunter whmbuffs [on|off]    //hunter solace [on|off]

PLD  Paladin  (basic; works on yourself only)
  Cure: when your HP is under curehpp (default 75%) it casts a low tier (Cure II, else Cure); under the
  second number (default 50%) it casts the strongest it can (Cure IV, III, II, Cure). Works while
  idle and while you are being hit. Cure IV needs PLD level 55 (a sub job needs a Master Leveled main).
  Flash (level 37, 25 MP, range 20') is cast once on each new target when the fight starts.
  A resisted Flash is not retried.
  Magic burst (PLD main): Light and Radiance chains, with Holy or Divine Emblem + Holy II. See MAGIC BURST above.
  Phalanx (level 77), Enlight (level 85), Crusade (level 88, 18 MP, lasts 5 minutes, Enmity +30) and Reprisal (level 61) are kept up when PLD is your MAIN
  job and are recast when the buff is gone. Enlight can be Enlight II instead (enlight 2; needs the
  job point gift). Reprisal lasts 1 minute with a 3 minute recast, so it is up about a third of the time. Sentinel is used whenever
  it is ready and you are fighting (30 second duration, 5 minute recast, so it is not always up).
  //hunter pldcure [on|off]          //hunter phalanx [on|off]
  //hunter enlight [1|2|off]         Enlight, Enlight II, or neither (default 1)
  //hunter reprisal [on|off]         //hunter crusade [on|off]         //hunter sentinel [on|off]
  //hunter flash [on|off]
  //hunter bash [on|off]            default on. When your target starts a TP move ("readies" an ability), Hunter uses
                                    Shield Bash at once if it is ready (PLD main, or PLD sub at level 15+; needs a shield;
                                    the stun is not guaranteed). Only the target Hunter is fighting counts.
  //hunter pldemblem [on|off]        when Divine Emblem is ready, use it and burst with Holy II instead
  //hunter curehpp <start%> [<strongest tier under %>]    e.g. curehpp 75 50
  //hunter pld off                   turn the whole PLD module off (see below)

SCH  Scholar  (SCH main job only; nothing runs with SCH as a sub job)
  Arts: Hunter keeps Dark Arts (default) or Light Arts on. Dark Arts helps your Helix and black magic, Light Arts
  helps Regen and cures. A Dark Arts / Light Arts switch is only made when the other one is missing.
  Buffs: Regen, Protect, Shell, Stoneskin and Aquaveil are kept up, using the strongest tier you can cast at your
  level. Hunter looks at the status effect the game lists for the spell. If the game gives none it recasts 150 seconds
  after the last cast.
  Sublimation (level 35): when it is not running and your HP is at least subhpp (70%), Hunter starts it. When it has
  finished charging ("Sublimation: Complete") and your MP is under submpp (70%), Hunter uses it again to take the
  stored MP. It does not take the MP early while it is still charging. A second use right after the first would
  collect nothing, so Hunter waits a few seconds after each use.
  Helix: the Helix of your chosen element (default dark) is kept on the target you are fighting. It is cast again
  helixtime seconds (default 90) after the last one on the same target. Not on a target under 30% HP, not under 30% MP,
  not beyond 20 yalms. A resisted Helix is tried again after about 10 seconds. The Helix has a 5 second cast time.
  Magic burst (SCH main): see MAGIC BURST above (the biggest Stone IV / Fire III / Thunder III and so on you can cast).
  Cure: under 75% HP a low tier (Cure II, Cure), under 50% the strongest (Cure IV to Cure).
  Party heal (SCH main only, on by default): the party member in slots p1 to p5, within 20 yalms, with the lowest HP %
  under schhealhpp (70%) gets a Cure tier by how much HP they are missing: Cure IV from 500 missing, Cure III from 250,
  Cure II from 100, otherwise Cure (the numbers are rough guesses). It works while you are being hit, after your own cure.
  With Dark Arts on, white magic casts about 20% slower than with Light Arts, so a healer may want //hunter arts light.
  With WHM as the sub job the WHM module heals as well (it goes first); this one covers every other sub job.
  Spells are only tried when your SCH level allows them (read from the game's spell list).
  //hunter arts light|dark|off      Hunter waits 15 s after using Arts. If it has used it twice and the game never shows the
                                   status, it stops, and lists your status effects in chat. Setting arts again re-arms it.
                                   Addendum: Black counts as Dark Arts being on, Addendum: White as Light Arts.
  //hunter schbuffs [on|off]         //hunter schbuff regen|protect|shell|stoneskin|aquaveil [on|off]
  //hunter sublimation [on|off]      //hunter subhpp <percent>      //hunter submpp <percent>
  //hunter helix <fire|ice|wind|earth|thunder|water|light|dark|off>      //hunter helixtime <seconds>
  //hunter schcure [on|off]          //hunter schcurehpp <start%> [<strongest tier under %>]
  //hunter schheal [on|off]          //hunter schheal [0|1 x5]      //hunter schhealhpp <percent>
  //hunter sch off                   turn the whole SCH module off (see below)

BRD  Bard
  Keeps two songs up on yourself (the party gets them if in range): the best Haste song and the best
  Attack song you can sing right now. Haste: Honor March (only while Marsyas is equipped, BRD main),
  else Victory March (level 60, BRD main), else Advancing March. Attack: Valor Minuet V, IV, III, II, I.
  A song is sung when you do not have that kind of song on you. Without an instrument you can only hold
  one song, so with BRD as a SUB job only the march is sung. Songs are sung while idle, between
  fights and during a fight.
  //hunter march [on|off]            the haste song
  //hunter march 1|2                 how many marches to keep up (default 1). Two marches are two different
                                     songs (Victory + Advancing; Honor March needs Marsyas, which is your only
                                     instrument), so you need a third song slot: for example a Blurred Harp
                                     ("Grants one additional song effect") or a Daurdabla.
  //hunter minuet [on|off]           the attack song
  A song that fails to go off is tried again at the same tier; it does not drop to a lower one.
  Hunter reads the song slots from the description of the instrument you are holding (2, plus any
  "additional song effect"). If you ask for more songs than that, the order is march, minuet, second march,
  and it tells you once what it left out.
  //hunter elegy [on|off]            slow the enemy you are fighting: Carnage Elegy (50% slower attacks), else
                                     Battlefield Elegy (25%)
  //hunter requiem [on|off]          the best Foe Requiem you can sing on the enemy (damage over time)
  //hunter threnody [on|off|<element>]   Threnody on the enemy (off by default). An element (fire, ice, wind,
                                     earth, lightning, water, light, dark) sets it and turns it on. It uses
                                     <element> Threnody II if you have it, otherwise Threnody (I).
  Debuff songs are only sung in a fight, at the enemy Hunter is fighting within 20 yalms, and not below 30%
  enemy HP or 25% MP. Each is sung once per enemy and again after about 100 seconds. A resisted song is
  retried up to 3 times, then skipped for that enemy. Both are on by default.
  //hunter brd off                   turn the whole BRD module off (see below)

WEB GUI
  //hunter gui on        starts a small web server that listens only on this computer and prints an address in the
                         chat, like http://127.0.0.1:8765/?t=k0123456789abcdef0123 . Open it in any browser on this PC.
  //hunter gui           shows the address again.      //hunter gui off      stops it.
  //hunter gui port <n>  use another port (1024-65535, default 8765) if something else is using it.
  //hunter gui redirect on|off   (default off) with it on, http://127.0.0.1:8765/ alone (no ?t=...) sends the browser on to
                         the full address, so that is all you type. Trade-off: anyone or anything that can reach that
                         port on this PC (another Windows account, a local program) gets in without the secret, so
                         the secret protects nothing. Bookmarking the full address once does the same without that.
  //hunter gui newtoken  makes a new secret (the part after ?t=) and restarts; the old address stops working.
  What the page shows:
    - Settings: the core settings, the magic burst settings, and the settings of the job modules you have on now (main
      and sub job). Each has its help text. Change one and it is saved at once, the same as typing the command.
      Settings that only take one of a few words (SCH arts and helix, RDM dia / stoneskin / gain / bars / En-element,
      NIN stance, PLD Enlight, RUN mode and ward, BRD Threnody element, PUP maneuver) are dropdowns. Others are
      checkboxes, number boxes or text boxes.
      The page follows a job change by itself. The search box filters the list.
    - Output: a live copy of every line Hunter shows in its on-screen window (the last 500), with a command box
      that runs //hunter <command>, and Start / Stop buttons at the top.
  Notes:
    - The GUI sets the value directly, and does the follow-up the command does for the name filter (target), chain and nm.
      Some other //hunter commands also check the value or do something extra, so if a setting seems off, use its
      command. The command box sends any //hunter command except "gui" and cannot chain commands (no ; or line breaks).
    - Safety: only requests from this computer are answered; every request needs the secret in the address, and the
      Host / Origin headers are checked, so another web page cannot use it. The secret is kept in data/settings.xml
      (gui_token), so the address stays the same next time. Do not post the address. The server is off until you turn
      it on; "gui on" is remembered and starts it again after Hunter loads.
    - If this Windower has no LuaSocket the server cannot start. Hunter then writes a read-only page instead,
      addons/hunter/gui_view.html (output and settings, refreshes every 2 seconds); open that file from the folder.
    - The page is one plain file (gui.html). Nothing needs to be installed.


SWITCHING A JOB OFF
  //hunter <job> on|off     e.g. //hunter nin off, //hunter pld on. A switched-off job does nothing
                            (no abilities, spells or magic bursts) but all of its settings stay as they
                            are, and its commands still work. With no on/off it just tells you the state.
                            //hunter show lists the jobs that are switched off. The list is saved.
                            (//hunter on and //hunter off still start and stop hunting.)

DNC  Dancer
  Haste Samba, Box Step, Presto, Reverse Flourish, No Foot Rise, Healing Waltz (when
  paralyzed), and Animated Flourish when the target is running away. Each can be switched off with its
  own command (//hunter dnc on|off is the switch for the whole DNC module, see above):
  //hunter dancer                     show what is on
  //hunter <name> [on|off]            name = waltz, samba, nofootrise, reverse, presto, boxstep, animated
                                      (no on/off flips it), e.g. //hunter samba off
  //hunter dancer on|off              all of them


ADDING A JOB
  Make jobs/<JOB>.lua that starts with "local core = ..." and ends with "return mod".
  mod can define:
    mod.ja = { {name=, tgt=, need=function(c) ... end, gap=, gate=, after=, para=} }   abilities
    mod.idle(player, mob, buffs, now)   buffs before a pull / between fights; return true if it
                                        sent something
    mod.first(...)                      melee, first priority
    mod.gap(...)                        melee, in the gaps between weaponskills and abilities
    mod.pre_ws(player, buffs)           before a weaponskill (WAR buffs)
    mod.running(player, mob, buffs, recasts)   target is running away
    mod.on_action(act) / on_cast_finish / on_chunk / on_text / reset
  Magic burst: register how the job bursts with the shared engine, e.g.
    core.mb.register('RDM', {main_only = false, pick = core.mb.nuke_picker{name = core.mb.standard_names, top = 5}})
  pick(ctx) may also be your own function returning {spell=, label=, data=} or {ja='Ability name'} (see mb.lua).
    mod.command(cmd, args) / mod.show(say, onoff) / mod.help
  See jobs/COR.lua (tiny) or jobs/NIN.lua for small examples.

STALE MONSTER ENTRIES
  After a portal or zone change the game can keep a monster in its list that is no longer really there, with a distance
  that does not match its own position. Hunter ignores any monster whose reported distance disagrees with its coordinates
  by more than 3 yalms (a real monster always agrees with itself). With //hunter movedebug on, each one it skips is logged.

CASTING
  Every spell Hunter casts (Flash, cures, buffs, nukes, trusts) first stops all movement and waits a moment (0.15 s)
  before the spell is sent, then stands still until the game says the cast finished or was interrupted. Moving cancels
  a cast, and before this the character could keep walking for up to a second after the spell was sent.
