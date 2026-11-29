"""exclusions.py: what the fuzzer (gen.py) never generates, one entry per command or system constant,
with the reason. gen.py draws only from its own tables; this is the documented complement, and
`fuzz.py --check-exclusions` checks that no generated script uses an excluded name."""

EXCLUDED = {
    # interactive: needs a user at the terminal or a menu (the script would wait for ever)
    "getInput": "interactive (waits for a line from the terminal user)",
    "getConsoleInput": "interactive (waits for a key)",
    "openMenu": "interactive menu", "closeMenu": "interactive menu",
    "addMenu": "menu (only observable through openMenu)", "getMenuValue": "menu", "setMenuValue": "menu",
    "setMenuHelp": "menu", "setMenuOptions": "menu", "setMenuKey": "menu",
    "waitFor": "waits for server text that never comes offline: hangs until the master's timeout",
    "waitOn": "macro for waitFor (generated only as a compile-error case)",
    # networking / game server
    "send": "networking: with no server the text goes nowhere a script can observe",
    "connect": "networking", "disconnect": "networking", "processOut": "networking (sends to the server)",
    "setTextOutTrigger": "needs text typed by the client", "getOutText": "needs text typed by the client",
    "setAutoTrigger": "answers server text (sends to the server)", "setAutoTextTrigger": "answers server text",
    "reqRecording": "needs a recording session", "logging": "the session log (timestamps)",
    "getCourse": "needs a mapped game (the offline database is empty)", "getDistance": "needs a mapped game",
    "getAllCourses": "needs a mapped game", "getNearestWarps": "needs a mapped game",
    "setAvoid": "course plotting state", "clearAvoid": "course plotting state",
    "clearAllAvoids": "course plotting state", "listAvoids": "course plotting state",
    "sync": "waits for the server", "updateQS": "sends to the server", "updateQuickStats": "sends to the server",
    # GUI, sound, windows
    "window": "GUI script window (headless logs it by design: docs/not-ported.md)", "killWindow": "GUI window",
    "setWindowContents": "GUI window", "windowStyle": "GUI window", "defaultStyle": "GUI window",
    "appendWindow": "GUI window", "clearWindow": "GUI window", "draw": "GUI window",
    "sound": "sound (NotPorted in headless: docs/not-ported.md)",
    "saveHelp": "MessageDlg (GUI dialog)",
    # time and randomness
    "getDate": "reads the clock", "getTime": "reads the clock", "getDateTime": "reads the clock",
    "getDateOnly": "reads the clock", "getTimer": "reads the CPU counter (rdtsc)", "startTimer": "timing",
    "stopTimer": "timing", "sleep": "timing",
    "getRnd": "random: generated only with equal or invalid bounds (deterministic result or error)",
    "DATE": "system constant: reads the clock", "TIME": "system constant: reads the clock",
    # other scripts, instances, the program
    "load": "loads another script (the master does the loading)", "stop": "could stop the master",
    "stopAll": "stops the master", "systemScript": "changes how the master sees the script",
    "listActiveScripts": "lists the master (depends on the harness)", "switchBot": "bot switching (loads scripts)",
    "getBotList": "the program's bot configuration", "openInstance": "NotPorted (docs/not-ported.md)",
    "closeInstance": "kills processes (NotPorted off Windows)", "call": "library calls load other scripts",
    "setEventTrigger": "program events of other scripts (depends on the harness)",
    "setDeafClients": "changes what the terminal client receives", "getDeafClients": "terminal client state",
    "setProgVar": "changes program settings", "setSystemVar": "changes program settings",
    "reqVersion": "the version check text depends on the build string", "getScriptVersion": "needs compiled scripts",
    "addQuickText": "global program state that later scripts would see", "clearQuickText": "global program state",
    # databases
    "createDatabase": "database management (changes the session's database)", "deleteDatabase": "database management",
    "editDatabase": "database management", "openDatabase": "database management",
    "closeDatabase": "database management", "resetDatabase": "database management",
    "copyDatabase": "database management", "listDatabases": "lists data\\ (depends on the harness)",
    # system constants that differ by build or by session
    "VERSION": "the build's version string", "LICENSENAME": "registration",
    "TWXCMDLINE": "the program's command line (harness)", "TWXPARAM": "only TWXPARAM[0] (the script name) is used",
    "ACTIVEBOT": "bot configuration", "ACTIVEBOTS": "bot configuration", "ACTIVEBOTDIR": "bot configuration",
    "ACTIVEBOTSCRIPT": "bot configuration", "ACTIVEBOTNAME": "bot configuration", "BOTLIST": "bot configuration",
    "GAMEDATA": "the program directory's path", "RAWPACKET": "server data",
    "LIBPARM": "library calls", "LIBPARMS": "library calls", "LIBSUBSPACE": "library calls",
    "LIBMULTILINE": "library calls", "LIBMSG": "library calls",
    # internal
    "sys_check": "internal (registration)", "sys_fail": "internal (registration)", "sys_kill": "internal (registration)",
    "sys_noAuth": "internal (registration)", "sys_nop": "internal", "sys_showMsg": "internal (dialog)",
    "textVar": "reads server text",
}

# generated only in the restricted form the reason above names (not an error for the check)
PARTIAL = {"getRnd", "TWXPARAM", "waitOn"}
