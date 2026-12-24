mbhelper - magic burst helper for Windower 4

Install: put the mbhelper folder in Windower4/addons/, then  //lua load mbhelper
(add "lua load mbhelper" to init.txt to load it at login).

When a skillchain lands on the monster you have targeted, it casts a nuke of a matching
element. It has no MP limits of its own: it casts whenever it can. It does not move, target, melee or buff. Any job that knows the spells will do.

Commands (//mbh or //mbhelper):
  //mbh [on|off]        turn it on or off
  //mbh tier <3|4|5>    spell tier (default 4)
  //mbh delay <sec>     wait after the chain forms before casting (default 1.5)
  //mbh retry [on|off]  send the cast once more if the game never started it (default on)
  //mbh undead [on|off] Light / Radiance bursts with fire first instead of thunder (default off)
  //mbh status          show the settings
  //mbh debug           log what it sees (writes mb_debug.log)

Notes:
- Only within 20 yalms of the target.
- Do not run it with hunter's own burst: use  //hunter mb off  first.
- Settings are saved in data/settings.xml.
- If the game never starts a burst cast (the command was dropped), it sends it once more while
  the chain is still fresh. Turn that off with //mbh retry off once your delay is tuned.
- When it does not burst, it says why: you changed target, out of range, spell on recast or not
  known, not enough MP, silenced / asleep, or too late.
- Skips the burst (and any retry) if the target is already dead, for example killed by the chain.
- Only bursts chains that land on the monster you currently have targeted (checked when the chain is
  detected, so chains on other monsters are ignored without a message). Engaged or not does not matter.
