procedure BuildSysConstList(ScriptRef : TScriptRef);
begin
  with (ScriptRef) do
  begin
    AddSysConstant('ANSI_0', SCAnsi_0);
    AddSysConstant('ANSI_1', SCAnsi_1);
    AddSysConstant('ANSI_2', SCAnsi_2);
    AddSysConstant('ANSI_3', SCAnsi_3);
    AddSysConstant('ANSI_4', SCAnsi_4);
    AddSysConstant('ANSI_5', SCAnsi_5);
    AddSysConstant('ANSI_6', SCAnsi_6);
    AddSysConstant('ANSI_7', SCAnsi_7);
    AddSysConstant('ANSI_8', SCAnsi_8);
    AddSysConstant('ANSI_9', SCAnsi_9);
    AddSysConstant('ANSI_10', SCAnsi_10);
    AddSysConstant('ANSI_11', SCAnsi_11);
    AddSysConstant('ANSI_12', SCAnsi_12);
    AddSysConstant('ANSI_13', SCAnsi_13);
    AddSysConstant('ANSI_14', SCAnsi_14);
    AddSysConstant('ANSI_15', SCAnsi_15);
    AddSysConstant('CONNECTED', SCConnected);
    AddSysConstant('CURRENTANSILINE', SCCurrentANSILine);
    AddSysConstant('CURRENTLINE', SCCurrentLine);
    AddSysConstant('DATE', SCDate);
    AddSysConstant('FALSE', SCFalse);
    AddSysConstant('GAME', SCGame);
    AddSysConstant('GAMENAME', SCGameName);
    AddSysConstant('LICENSENAME', SCLicenseName);
    AddSysConstant('LOGINNAME', SCLoginName);
    AddSysConstant('PASSWORD', SCPassword);
    AddSysConstant('PORT.CLASS', SCPort_Class);
    AddSysConstant('PORT.BUYFUEL', SCPort_BuyFuel);
    AddSysConstant('PORT.BUYORG', SCPort_BuyOrg);
    AddSysConstant('PORT.BUYEQUIP', SCPort_BuyEquip);
    AddSysConstant('PORT.EXISTS', SCPort_Exists);
    AddSysConstant('PORT.FUEL', SCPort_Fuel);
    AddSysConstant('PORT.NAME', SCPort_Name);
    AddSysConstant('PORT.ORG', SCPort_Org);
    AddSysConstant('PORT.EQUIP', SCPort_Equip);
    AddSysConstant('PORT.PERCENTFUEL', SCPort_PercentFuel);
    AddSysConstant('PORT.PERCENTORG', SCPort_PercentOrg);
    AddSysConstant('PORT.PERCENTEQUIP', SCPort_PercentEquip);
    AddSysConstant('SECTOR.ANOMOLY', SCSector_Anomaly);
    AddSysConstant('SECTOR.BACKDOORCOUNT', SCSector_BackDoorCount);
    AddSysConstant('SECTOR.BACKDOORS', SCSector_BackDoors);
    AddSysConstant('SECTOR.DENSITY', SCSector_Density);
    AddSysConstant('SECTOR.EXPLORED', SCSector_Explored);
    AddSysConstant('SECTOR.FIGS.OWNER', SCSector_Figs_Owner);
    AddSysConstant('SECTOR.FIGS.QUANTITY', SCSector_Figs_Quantity);
    AddSysConstant('SECTOR.LIMPETS.OWNER', SCSector_Limpets_Owner);
    AddSysConstant('SECTOR.LIMPETS.QUANTITY', SCSector_Limpets_Quantity);
    AddSysConstant('SECTOR.MINES.OWNER', SCSector_Mines_Owner);
    AddSysConstant('SECTOR.MINES.QUANTITY', SCSector_Mines_Quantity);
    AddSysConstant('SECTOR.NAVHAZ', SCSector_Navhaz);
    AddSysConstant('SECTOR.PLANETCOUNT', SCSector_PlanetCount);
    AddSysConstant('SECTOR.PLANETS', SCSector_Planets);
    AddSysConstant('SECTOR.SHIPCOUNT', SCSector_ShipCount);
    AddSysConstant('SECTOR.SHIPS', SCSector_Ships);
    AddSysConstant('SECTOR.TRADERCOUNT', SCSector_TraderCount);
    AddSysConstant('SECTOR.TRADERS', SCSector_Traders);
    AddSysConstant('SECTOR.UPDATED', SCSector_Updated);
    AddSysConstant('SECTOR.WARPCOUNT', SCSector_WarpCount);
    AddSysConstant('SECTOR.WARPS', SCSector_Warps);
    AddSysConstant('SECTOR.WARPSIN', SCSector_WarpsIn);
    AddSysConstant('SECTOR.WARPINCOUNT', SCSector_WarpInCount);
    AddSysConstant('SECTORS', SCSectors);
    AddSysConstant('STARDOCK', SCStardock);
    AddSysConstant('TIME', SCTime);
    AddSysConstant('TRUE', SCTrue);
    // SysConstants added in 2.04
    AddSysConstant('ALPHACENTAURI', SCAlphaCentauri);
    AddSysConstant('CURRENTSECTOR', SCCurrentSector);
    AddSysConstant('RYLOS', SCRylos);
    // Added in 2.04a
    AddSysConstant('PORT.BUILDTIME', SCPort_BuildTime);
    AddSysConstant('PORT.UPDATED', SCPort_Updated);
    AddSysConstant('RAWPACKET', SCRAWPACKET);
    AddSysConstant('SECTOR.BEACON', SCSector_Beacon);
    AddSysConstant('SECTOR.CONSTELLATION', SCSector_Constellation);
    AddSysConstant('SECTOR.FIGS.TYPE', SCSector_Figs_Type);
    AddSysConstant('SECTOR.ANOMALY', SCSector_Anomaly);

    // Added in 2.07
    AddSysConstant('TURNS', SCCurrentTurns);
    AddSysConstant('CREDITS', SCCurrentCredits);
    AddSysConstant('FIGHTERS', SCCurrentFighters);
    AddSysConstant('SHIELDS', SCCurrentShields);
    AddSysConstant('TOTALHOLDS', SCCurrentTotalHolds);
    AddSysConstant('OREHOLDS', SCCurrentOreHolds);
    AddSysConstant('ORGHOLDS', SCCurrentOrgHolds);
    AddSysConstant('EQUHOLDS', SCCurrentEquHolds);
    AddSysConstant('COLHOLDS', SCCurrentColHolds);
    AddSysConstant('EMPTYHOLDS', SCCurrentEmptyHolds);
    AddSysConstant('PHOTONS', SCCurrentPhotons);
    AddSysConstant('ARMIDS', SCCurrentArmids);
    AddSysConstant('LIMPETS', SCCurrentLimpets);
    AddSysConstant('GENTORPS', SCCurrentGenTorps);
    AddSysConstant('TWARPTYPE', SCCurrentTwarpType);
    AddSysConstant('CLOAKS', SCCurrentCloaks);
    AddSysConstant('BEACONS', SCCurrentBeacons);
    AddSysConstant('ATOMICS', SCCurrentAtomics);
    AddSysConstant('CORBOMITE', SCCurrentCorbomite);
    AddSysConstant('EPROBES', SCCurrentEprobes);
    AddSysConstant('MINEDISR', SCCurrentMineDisr);
    AddSysConstant('PSYCHICPROBE', SCCurrentPsychicProbe);
    AddSysConstant('PLANETSCANNER', SCCurrentPlanetScanner);
    AddSysConstant('SCANTYPE', SCCurrentScanType);
    AddSysConstant('ALIGNMENT', SCCurrentAlignment);
    AddSysConstant('EXPERIENCE', SCCurrentExperience);
    AddSysConstant('CORP', SCCurrentCorp);
    AddSysConstant('SHIPNUMBER', SCCurrentShipNumber);
    AddSysConstant('SHIPCLASS', SCCurrentShipClass);
    AddSysConstant('ANSIQUICKSTATS',SCCurrentAnsiQuickStats);
    AddSysConstant('QUICKSTATS',SCCurrentQuickStats);
    AddSysConstant('QS',SCCurrentQS);
    AddSysConstant('QSTAT',SCCurrentQSTAT);
    AddSysConstant('UPDATED', SCCurrentUpdated);


    // Added in 2.06
    AddSysConstant('GAMEDATA',SCGameData);
    AddSysConstant('BOTLIST',SCBotList);
    AddSysConstant('ACTIVEBOT',SCActiveBot);
    AddSysConstant('ACTIVEBOTS',SCActiveBots);
    AddSysConstant('ACTIVEBOTDIR',SCActiveBotDir);
    AddSysConstant('ACTIVEBOTSCRIPT',SCActiveBotScript);
    AddSysConstant('ACTIVEBOTNAME',SCActiveBotName);
    AddSysConstant('VERSION',SCTWXVersion);
    AddSysConstant('TWGSTYPE',SCTWGSTYPE);
    AddSysConstant('TWGSVER',SCTWGSVer);
    AddSysConstant('TW2002VER',SCTW2002Ver);
    AddSysConstant('SECTOR.DEADEND', SCSector_DeadEnd);

    // Added in 2.06 - replaced in 2.07 with shorted names,
     //but keeping this for compatability.
    AddSysConstant('CURRENTTURNS', SCCurrentTurns);
    AddSysConstant('CURRENTCREDITS', SCCurrentCredits);
    AddSysConstant('CURRENTFIGHTERS', SCCurrentFighters);
    AddSysConstant('CURRENTSHIELDS', SCCurrentShields);
    AddSysConstant('CURRENTTOTALHOLDS', SCCurrentTotalHolds);
    AddSysConstant('CURRENTOREHOLDS', SCCurrentOreHolds);
    AddSysConstant('CURRENTORGHOLDS', SCCurrentOrgHolds);
    AddSysConstant('CURRENTEQUHOLDS', SCCurrentEquHolds);
    AddSysConstant('CURRENTCOLHOLDS', SCCurrentColHolds);
    AddSysConstant('CURRENTEMPTYHOLDS', SCCurrentEmptyHolds);
    AddSysConstant('CURRENTPHOTONS', SCCurrentPhotons);
    AddSysConstant('CURRENTARMIDS', SCCurrentArmids);
    AddSysConstant('CURRENTLIMPETS', SCCurrentLimpets);
    AddSysConstant('CURRENTGENTORPS', SCCurrentGenTorps);
    AddSysConstant('CURRENTTWARPTYPE', SCCurrentTwarpType);
    AddSysConstant('CURRENTCLOAKS', SCCurrentCloaks);
    AddSysConstant('CURRENTBEACONS', SCCurrentBeacons);
    AddSysConstant('CURRENTATOMICS', SCCurrentAtomics);
    AddSysConstant('CURRENTCORBOMITE', SCCurrentCorbomite);
    AddSysConstant('CURRENTEPROBES', SCCurrentEprobes);
    AddSysConstant('CURRENTMINEDISR', SCCurrentMineDisr);
    AddSysConstant('CURRENTPSYCHICPROBE', SCCurrentPsychicProbe);
    AddSysConstant('CURRENTPLANETSCANNER', SCCurrentPlanetScanner);
    AddSysConstant('CURRENTSCANTYPE', SCCurrentScanType);
    AddSysConstant('CURRENTALIGNMENT', SCCurrentAlignment);
    AddSysConstant('CURRENTEXPERIENCE', SCCurrentExperience);
    AddSysConstant('CURRENTCORP', SCCurrentCorp);
    AddSysConstant('CURRENTSHIPNUMBER', SCCurrentShipNumber);
    AddSysConstant('CURRENTSHIPCLASS', SCCurrentShipClass);
    AddSysConstant('CURRENTANSIQUICKSTATS',SCCurrentAnsiQuickStats);
    AddSysConstant('CURRENTQUICKSTATS',SCCurrentQuickStats);
    AddSysConstant('CURRENTQS',SCCurrentQS);
    AddSysConstant('CURRENTQSTAT',SCCurrentQSTAT);
    AddSysConstant('TWXCMDLINE',SCTwxCmdLine);
    AddSysConstant('TWXPARAM',SCTwxParam);
    AddSysConstant('TWXPARAMCOUNT',SCTwxParamCount);
    AddSysConstant('ANSI', SCCurrentANSILine);
    AddSysConstant('LINE', SCCurrentLine);


    // MB - Internal system vars for library Parms and Parm count.
    AddSysConstant('LIBPARM', SCLIBPARM);
    AddSysConstant('LIBPARMS', SCLIBPARMS);
    AddSysConstant('LIBPARMCOUNT', SCLIBPARMCOUNT);
    AddSysConstant('LIBSUBSPACE', SCLIBSUBSPACE);
    AddSysConstant('LIBSILENT', SCLIBSILENT);
    AddSysConstant('LIBMULTILINE', SCLIBMULTILINE);
    AddSysConstant('LIBMSG', SCLIBMSG);
  end;
end;

procedure BuildCommandList(ScriptRef : TScriptRef);
begin
  with (ScriptRef) do
  begin
    AddCommand('ADD', 2, 2, CmdAdd, [pkVar, pkValue], pkValue);
    AddCommand('ADDMENU', 7, 7, CmdAddMenu, [pkValue, pkValue, pkValue, pkValue, pkValue, pkValue], pkValue);
    AddCommand('AND', 2, 2, CmdAnd, [pkVar, pkValue], pkValue);
    AddCommand('BRANCH', 2, 2, CmdBranch, [pkValue, pkValue], pkValue);
    AddCommand('CLIENTMESSAGE', 1, 1, CmdClientMessage, [pkValue], pkValue);
    AddCommand('CLOSEMENU', 0, 0, CmdCloseMenu, [], pkValue);
    AddCommand('CONNECT', 0, 0, CmdConnect, [], pkValue);
    AddCommand('CUTTEXT', 3, 4, CmdCutText, [pkValue], pkValue);
    AddCommand('DELETE', 1, 1, CmdDelete, [pkValue], pkValue);
    AddCommand('DISCONNECT', 0, 1, CmdDisconnect, [], pkValue);

    AddCommand('DIVIDE', 2, 2, CmdDivide, [pkVar, pkValue], pkValue);
    AddCommand('ECHO', 1, -1, CmdEcho, [pkValue], pkValue);
    AddCommand('FILEEXISTS', 2, 2, CmdFileExists, [pkVar, pkValue], pkValue);
    AddCommand('GETCHARCODE', 2, 2, CmdGetCharCode, [pkValue, pkVar], pkValue);
    AddCommand('GETCONSOLEINPUT', 1, 2, CmdGetConsoleInput, [pkVar, pkValue], pkValue);
    AddCommand('GETCOURSE', 3, 3, CmdGetCourse, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('GETDATE', 1, 1, CmdGetDate, [pkVar], pkValue);
    AddCommand('GETDISTANCE', 3, 3, CmdGetDistance, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('GETINPUT', 2, 3, CmdGetInput, [pkVar, pkValue], pkValue);
    AddCommand('GETLENGTH', 2, 2, CmdGetLength, [pkValue, pkVar], pkValue);

    AddCommand('GETMENUVALUE', 2, 2, CmdGetMenuValue, [pkValue, pkValue], pkValue);
    AddCommand('GETOUTTEXT', 1, 1, CmdGetOutText, [pkVar], pkValue);
    AddCommand('GETRND', 3, 3, CmdGetRnd, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('GETSECTOR', 2, 2, CmdGetSector, [pkValue, pkVar], pkValue);
    AddCommand('GETSECTORPARAMETER', 3, 3, CmdGetSectorParameter, [pkValue, pkValue, pkVar], pkValue);
    AddCommand('GETTEXT', 3, 4, CmdGetText, [pkValue], pkValue);
    AddCommand('GETTIME', 1, 2, CmdGetTime, [pkVar, pkValue], pkValue);
    AddCommand('GOSUB', 1, 1, CmdGosub, [pkValue], pkValue);
    AddCommand('GOTO', 1, 1, CmdGoto, [pkValue], pkValue);
    AddCommand('GETWORD', 2, 4, CmdGetWord, [pkValue], pkValue);

    AddCommand('GETWORDPOS', 2, 3, CmdGetWordPos, [pkValue], pkValue);
    AddCommand('HALT', 0, 0, CmdHalt, [], pkValue);
    AddCommand('ISEQUAL', 3, 3, CmdIsEqual, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('ISGREATER', 3, 3, CmdIsGreater, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('ISGREATEREQUAL', 3, 3, CmdIsGreaterEqual, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('ISLESSER', 3, 3, CmdIsLesser, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('ISLESSEREQUAL', 3, 3, CmdIsLesserEqual, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('ISNOTEQUAL', 3, 3, CmdIsNotEqual, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('ISNUMBER', 2, 2, CmdIsNumber, [pkVar, pkValue], pkValue);
    AddCommand('KILLWINDOW', 1, 1, CmdKillWindow, [pkValue], pkValue);

    AddCommand('KILLALLTRIGGERS', 0, 0, CmdKillAllTriggers, [], pkValue);
    AddCommand('KILLTRIGGER', 1, -1, CmdKillTrigger, [pkValue], pkValue);
    AddCommand('LOAD', 1, -1, CmdLoad, [pkValue], pkValue);
    AddCommand('LOADVAR', 1, 1, CmdLoadVar, [pkVar], pkValue);
    AddCommand('LOGGING', 1, 1, CmdLogging, [pkValue], pkValue);
    AddCommand('LOWERCASE', 1, 1, CmdLowerCase, [pkVar], pkValue);
    AddCommand('MERGETEXT', 2, 3, CmdMergeText, [pkValue, pkValue, pkVar], pkValue);
    AddCommand('MULTIPLY', 2, 2, CmdMultiply, [pkVar, pkValue], pkValue);
    AddCommand('OPENMENU', 1, 2, CmdOpenMenu, [pkValue, pkValue], pkValue);
    AddCommand('OR', 2, 2, CmdOr, [pkVar, pkValue], pkValue);

    AddCommand('PAUSE', 0, 0, CmdPause, [], pkValue);
    AddCommand('PROCESSIN', 2, 2, CmdProcessIn, [pkValue, pkValue], pkValue);
    AddCommand('PROCESSOUT', 1, 1, CmdProcessOut, [pkValue], pkValue);
    AddCommand('READ', 3, 3, CmdRead, [pkValue, pkVar, pkValue], pkValue);
    AddCommand('RENAME', 2, 2, CmdRename, [pkValue, pkValue], pkValue);
    AddCommand('REPLACETEXT', 3, 3, CmdReplaceText, [pkVar, pkValue, pkValue], pkValue);
    AddCommand('REQRECORDING', 0, 0, CmdReqRecording, [], pkValue);
    AddCommand('RETURN', 0, 0, CmdReturn, [], pkValue);
    AddCommand('ROUND', 1, 2, CmdRound, [pkVar, pkValue], pkValue);
    AddCommand('SAVEVAR', 1, 1, CmdSaveVar, [pkVar], pkValue);

    AddCommand('SEND', 1, -1, CmdSend, [pkValue], pkValue);
    AddCommand('SETARRAY', 2, -1, CmdSetArray, [pkVar, pkValue], pkValue);
    AddCommand('SETDELAYTRIGGER', 3, 3, CmdSetDelayTrigger, [pkValue, pkValue, pkValue], pkValue);
    AddCommand('SETEVENTTRIGGER', 3, 4, CmdSetEventTrigger, [pkValue, pkValue, pkValue], pkValue);
    AddCommand('SETMENUHELP', 2, 2, CmdSetMenuHelp, [pkValue, pkValue], pkValue);
    AddCommand('SETMENUVALUE', 2, 2, CmdSetMenuValue, [pkValue, pkValue], pkValue);
    AddCommand('SETMENUOPTIONS', 4, 4, CmdSetMenuOptions, [pkValue, pkValue, pkValue], pkValue);
    AddCommand('SETPRECISION', 1, 1, CmdSetPrecision, [pkValue], pkValue);
    AddCommand('SETPROGVAR', 2, 2, CmdSetProgVar, [pkValue, pkValue], pkValue);
    AddCommand('SETSECTORPARAMETER', 3, 3, CmdSetSectorParameter, [pkValue, pkValue, pkValue], pkValue);

    AddCommand('SETTEXTLINETRIGGER', 2, 3, CmdSetTextLineTrigger, [pkValue, pkValue, pkValue], pkValue);
    AddCommand('SETTEXTOUTTRIGGER', 2, 3, CmdSetTextOutTrigger, [pkValue, pkValue, pkValue], pkValue);
    AddCommand('SETTEXTTRIGGER', 2, 3, CmdSetTextTrigger, [pkValue, pkValue, pkValue], pkValue);
    AddCommand('SETVAR', 2, -1, CmdSetVar, [pkVar, pkValue], pkValue);
    AddCommand('SETWINDOWCONTENTS', 2, -1, CmdSetWindowContents, [pkValue], pkValue);
    AddCommand('SOUND', 1, 1, CmdSound, [pkValue], pkValue);
    AddCommand('STOP', 1, 1, CmdStop, [pkValue], pkValue);
    AddCommand('STRIPTEXT', 2, -1, CmdStripText, [pkVar, pkValue], pkValue);
    AddCommand('SUBTRACT', 2, 2, CmdSubtract, [pkVar, pkValue], pkValue);
    AddCommand('SYS_CHECK', 0, 0, CmdSys_Check, [pkValue], pkValue);

    AddCommand('SYS_FAIL', 0, 0, CmdSys_Fail, [pkValue], pkValue);
    AddCommand('SYS_KILL', 0, 0, CmdSys_Kill, [pkValue], pkValue);
    AddCommand('SYS_NOAUTH', 0, 0, CmdSys_NoAuth, [pkValue], pkValue);
    AddCommand('SYS_NOP', 0, 0, CmdSys_Nop, [pkValue], pkValue);
    AddCommand('SYS_SHOWMSG', 0, 0, CmdSys_ShowMsg, [pkValue], pkValue);
    AddCommand('SYSTEMSCRIPT', 0, 0, CmdSystemScript, [], pkValue);
    AddCommand('UPPERCASE', 1, 1, CmdUpperCase, [pkVar], pkValue);
    AddCommand('XOR', 2, 2, CmdXor, [pkVar, pkValue], pkValue);
    AddCommand('WAITFOR', 1, 1, CmdWaitFor, [pkValue], pkValue);
    AddCommand('WINDOW', 4, 5, CmdWindow, [pkValue, pkValue, pkValue, pkValue, pkValue], pkValue);

    AddCommand('WRITE', 2, -1, CmdWrite, [pkValue, pkValue], pkValue);
    // Commands added for 2.04beta
    AddCommand('GETTIMER', 1, 1, CmdGetTimer, [pkVar], pkValue);
    AddCommand('READTOARRAY', 2, 2, CmdReadToArray, [pkValue, pkValue], pkValue);
    // Commands added for 2.04final
    AddCommand('CLEARALLAVOIDS', 0, 0, CmdClearAllAvoids, [], pkValue);
    AddCommand('CLEARAVOID', 1, 1, CmdClearAvoid, [pkValue], pkValue);
    AddCommand('GETALLCOURSES', 2, 2, CmdGetAllCourses, [pkVar, pkValue], pkValue);
    AddCommand('GETFILELIST', 1, 2, CmdGetFileList, [pkVar, pkValue], pkValue);
    AddCommand('GETNEARESTWARPS', 2, 2, CmdGetNearestWarps, [pkVar, pkValue], pkValue);
    AddCommand('GETSCRIPTVERSION', 2, 2, CmdGetScriptVersion, [pkValue, pkVar], pkValue);
    AddCommand('LISTACTIVESCRIPTS', 1, 1, CmdListActiveScripts, [pkVar], pkValue);

    AddCommand('LISTAVOIDS', 1, 1, CmdListAvoids, [pkVar], pkValue);
    AddCommand('LISTSECTORPARAMETERS', 2, 2, CmdListSectorParameters, [pkValue, pkVar], pkValue);
    AddCommand('SETAVOID', 1, 1, CmdSetAvoid, [pkValue], pkValue);

    // Commands added for 2.05beta
    AddCommand('CUTLENGTHS', 3, 3, CmdCutLengths, [pkValue, pkVar, pkValue], pkValue);
    AddCommand('FORMAT', 3, 3, CmdFormat, [pkValue, pkVar, pkValue], pkValue);
    AddCommand('GETDIRLIST', 1, 3, CmdGetDirList, [pkVar, pkValue], pkValue);
    AddCommand('GETWORDCOUNT', 1, 2, CmdGetWordCount, [pkValue], pkValue);
    AddCommand('MAKEDIR', 1, 1, CmdMakeDir, [pkValue], pkValue);
    AddCommand('PADLEFT', 2, 3, CmdPadLeft, [pkVar, pkValue], pkValue);
    AddCommand('PADRIGHT', 2, 3, CmdPadRight, [pkVar, pkValue], pkValue);
    AddCommand('REMOVEDIR', 1, 1, CmdRemoveDir, [pkValue], pkValue);
    AddCommand('SETMENUKEY', 1, 1, CmdSetMenuKey, [pkValue], pkValue);
    AddCommand('SPLITTEXT', 2, 3, CmdSplitText, [pkValue, pkVar], pkValue);
    AddCommand('TRIM', 1, 1, CmdTrim, [pkVar], pkValue);
    AddCommand('TRUNCATE', 1, 1, CmdTruncate, [pkVar], pkValue);

    // Commands added for 2.06
    AddCommand('GETDEAFCLIENTS', 1, 1, CmdGetDeafClients, [pkValue], pkValue);
    AddCommand('SETDEAFCLIENTS', 0, 1, CmdSetDeafClients, [pkValue], pkValue);
    AddCommand('SAVEGLOBAL', 1, 1, CmdSaveGlobal, [pkValue], pkValue);
    AddCommand('LOADGLOBAL', 1, 1, CmdLoadGlobal, [pkValue], pkValue);
    AddCommand('CLEARGLOBALS', 0, 0, CmdClearGlobals, [], pkValue);
    AddCommand('SWITCHBOT', 0, 2, CmdSwitchBot, [pkValue], pkValue);
    AddCommand('STRIPANSI', 2, 2, CmdStripANSI, [pkValue, pkValue], pkValue);
    AddCommand('ADDQUICKTEXT', 2, 2, CmdAddQuickText, [pkValue], pkValue);
    AddCommand('CLEARQUICKTEXT', 0, 1, CmdClearQuickText, [pkValue], pkValue);
    AddCommand('GETBOTLIST', 1, 1, CmdGetBotList, [pkVar], pkValue);
    AddCommand('SETAUTOTRIGGER', 4, -1, CmdSetAutoTrigger, [pkValue], pkValue);
    AddCommand('SETAUTOTEXTTRIGGER', 4, -1, CmdSetAutoTrigger, [pkValue], pkValue);
    AddCommand('REQVERSION', 1, 1, CmdReqVersion, [pkValue], pkValue);
    AddCommand('SORT', 2, 2, CmdSort, [pkValue], pkValue);
    AddCommand('FIND', 3, 4, CmdFind, [pkValue], pkValue);
    AddCommand('FINDALL', 3, 3, CmdFindAll, [pkValue], pkValue);
    AddCommand('MODULUS', 2, 2, CmdModulus, [pkValue], pkValue);
    AddCommand('DIREXISTS', 2, 2, CmdDirExists, [pkValue], pkValue);
    AddCommand('LABELEXISTS', 2, 2, CmdLabelExists, [pkValue], pkValue);
    AddCommand('OPENINSTANCE', 0, -1, CmdOpenInstance, [pkValue], pkValue);
    AddCommand('CLOSEINSTANCE', 1, 1, CmdCloseInstance, [pkValue], pkValue);

    AddCommand('COPYDATABASE', 2, 2, CmdCopyDatabase, [pkValue], pkValue);
    AddCommand('CREATEDATABASE', 2, -1, CmdCreateDatabase, [pkValue], pkValue);
    AddCommand('DELETEDATABASE', 1, 2, CmdDeleteDatabase, [pkValue], pkValue);
    AddCommand('EDITDATABASE', 1, -1, CmdEditDatabase, [pkValue], pkValue);
    AddCommand('LISTDATABASES', 1, 1, CmdListDatabases, [pkValue], pkValue);
    AddCommand('OPENDATABASE', 1, 1, CmdOpenDatabase, [pkValue], pkValue);
    AddCommand('CLOSEDATABASE', 0, 0, CmdCloseDatabase, [pkValue], pkValue);
    AddCommand('RESETDATABASE', 1, 2, CmdResetDatabase, [pkValue], pkValue);

    AddCommand('STARTTIMER', 1, 1, CmdStartTimer, [pkValue], pkValue);
    AddCommand('STOPTIMER', 1, 1, CmdStopTimer, [pkValue], pkValue);
    AddCommand('STOPALL', 0, 1, CmdStopAll, [pkValue], pkValue);
    AddCommand('CONCAT', 2, -1, CmdConcat, [pkVar, pkValue], pkValue);

    // MB - This is not implimented... TODO... Maaybe...
    AddCommand('SAVEHELP', 2, 5, CmdSaveHelp, [pkValue, pkValue], pkValue);

   // Commands added for 2.07
    AddCommand('LISTGLOBALS', 2, 2, CmdListGlobals, [pkValue], pkValue);
    AddCommand('ECHOEX', 1, -1, CmdEchoEx, [pkValue], pkValue);

    // MB - This is not implimented...
    //      Will not work due to memory allocation.
    AddCommand('CALL', 1, -1, CmdLibCmd, [pkValue], pkValue);

    AddCommand('GETDATETIME', 1, 2, CmdGetDateTime, [pkVar], pkValue);
    AddCommand('DATETIMEDIFF', 3, 4, CmdDateTimeDiff, [pkVar, pkValue], pkValue);
    AddCommand('DATETIMETOSTR', 2, 3, CmdDateTimeToStr, [pkVar, pkValue], pkValue);
    AddCommand('CENTER', 2, 3, CmdCenter, [pkVar, pkValue], pkValue);
    AddCommand('REPEAT', 2, 3, CmdRepeat, [pkVar, pkValue], pkValue);
    AddCommand('SETSYSTEMVAR', 2, -1, CmdSetSystemVar, [pkValue], pkValue);
    AddCommand('GETDATEONLY', 1, 1, CmdGetDateOnly, [pkVar], pkValue);
    AddCommand('DATETIMEADD', 3, 3, CmdDateTimeADD, [pkVar, pkValue], pkValue);
    AddCommand('TEXTVAR', 2, -1, CmdTextVar, [pkValue], pkValue);
    AddCommand('SYNC', 0, 0, CmdSync, [pkValue], pkValue);
    AddCommand('UPDATEQS', 0, 0, CmdUpdateQS, [pkValue], pkValue);
    AddCommand('UPDATEQUICKSTATS', 0, 0, CmdUpdateQS, [pkValue], pkValue);
    AddCommand('SLEEP', 1, 1, CmdSleep, [pkValue], pkValue);
    AddCommand('GETWORDS', 1, -1, CmdGetWords, [pkValue], pkValue);

    AddCommand('DEFAULTSTYLE', 2, -1, CmdDefaultStyle, [pkValue], pkValue);
    AddCommand('WINDOWSTYLE', 3, -1, CmdWindowStyle, [pkValue], pkValue);
    AddCommand('APPENDWINDOW', 2, -1, CmdAppendWindow, [pkValue], pkValue);
    AddCommand('CLEARWINDOW', 1, 1, CmdClearWindow, [pkValue], pkValue);
    AddCommand('WRITEEX', 2, -1, CmdWriteEx, [pkValue, pkValue], pkValue);

    // MB - These is not implimented... TODO... Maaybe...
    AddCommand('DRAW', 2, -1, CmdDrawOnWindow, [pkValue], pkValue);


    // gosub :label $Param $P2 "const"
    // return result
    // parseCmsLine TWX/Bot $BuyDownFuel "F" "FO" "FE" "FOE" "ALL"
    // default bot name AutoStart
     // keyboard and mose events from window
    // multi wait
    // grab trigger

    //AddCommand('', 2, 2, Cmd, [pkVar, pkValue], pkValue);



    //    AddCommand('', 1, 1, Cmd, [pkValue], pkValue);
    // GETGAMESETTINGS CmdGotoPrompt ??? Switchboard ??? Maybe

  end;
end;
