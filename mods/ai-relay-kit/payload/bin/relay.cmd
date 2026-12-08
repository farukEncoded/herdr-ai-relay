@echo off
rem Interactive AI relay: asks for project, goal and roles, then runs the agents in Herdr.
rem   relay --version     (also -v, version) this relay's version (T-057)
rem   relay overnight [-Until 08:00 ^| -Until done] [-MaxCycles 10 ^| 0]
rem                     switch the relay running in this project to overnight mode (again: new limits)
rem   relay switch executor=claude:sonnet@high[,tester=haiku] [-SwitchScope run]
rem                     change agent/model/effort for the running relay's next stage (or the rest of the run)
rem   relay switch clear  drop earlier switches
rem   relay explain [T-037[,T-038]] [-Team X] [-Folder X] [-Quality standard^|high^|max]
rem                     show which agent, model and effort each role would get, and why (starts nothing)
rem   relay explain -Lanes N [T-042,T-043] [-Json]   also plan which tasks could share time, N at once (T-042; plans only, runs nothing)
rem   relay -Queue -Lanes N   run up to N queued tasks at once in git worktrees (T-047); relay config set lanes N does it for every queue run
rem   relay -Quality standard^|high^|max   this run's Quality level (a task's "Quality:" line wins)
rem   relay quality standard^|high^|max [-SwitchScope run]
rem                     change the Quality level for the running relay's next stage (or the rest of the run)
rem   relay cleanup [-Folder X]
rem                     close this project's finished relay tabs and orphaned stage processes
rem   relay resume [-Folder X] [-Until 08:00] [-Yes] [-Json]
rem                     carry on a run that did not finish: the tasks it left, in queue order, as a new queue run with its
rem                     options (T-052). Shows the plan first; -Yes starts it; -Json only prints the plan; a running relay refuses
rem   relay team [list] [-Json]          every team the relay can load here, and where it comes from
rem   relay team show NAME               roles, models, skills, human gates and the guide of one team
rem   relay team validate [NAME^|FOLDER]  check team packs (no name: every pack)
rem   relay team new NAME [-From PACK] [-Project]   scaffold a pack in ~\.agents\teams (or this project's .ai\teams)
rem   relay team install NAME            copy a team's skills to ~\.agents\skills and ~\.claude\skills
rem   relay team install NAME -Studio FOLDER [-Force]   also set up the team's working folder (tools, skeleton)
rem   relay team check [NAME] [-Folder X] [-Json]   what that team (or each team of this project) needs on this PC, and
rem                     what is missing; read-only, installs nothing (T-057, docs\team-authoring.md)
rem   relay org show [-Folder X]         company rules (org.md) each team's stages get, and from which files
rem   relay org init [-Project] [-Folder X]   create ~\.agents\org.md (-Project: .ai\org.md); never overwrites
rem   relay report [today^|yesterday^|yyyy-MM-dd] [-Open]   the day's roll-up across projects (usage\daily), printed; -Open opens it (T-036)
rem   relay config keys [FILTER]         every setting: key, type, default, what it does (T-038, docs\config.md)
rem   relay config get KEY [-Project] [-Folder X] [-Json]   a setting's value and where it comes from
rem   relay config validate [FILE^|all] [-Project] [-Folder X]   check the settings files; writes nothing
rem   relay config set KEY VALUE [-Project] [-Folder X] [-Yes] [-Json]   change a setting: shows the diff, asks, backs up
rem                     (-ValueFile F instead of VALUE for JSON; -Yes only after the user saw the diff and said yes)
rem   relay config unset KEY [same options]   remove a setting from its file, the same way
rem   relay config diff [FILE] [-Project]     what the last change did    relay config undo [FILE] [-Yes]   put it back
rem   relay guide [-Folder X] [-Json]    new here: what is ready, what is missing, step by step; -Json only prints it
rem   relay templates [install [-Yes]]   our reviewer and tester as hc templates (hc run reviewer "..."); install shows a
rem                     dry run, asks, backs up a differing file; never runs on its own (T-046)
rem   relay machine list [-Json]   machines in the "machines" setting and whether Herdr knows them (T-043)
rem   relay machine check [NAME] [-Folder X] [-Json]   is that machine ready for relay work? read-only (T-043, docs\machines.md)
if /i "%~1"=="version" goto :version
if /i "%~1"=="--version" goto :version
if /i "%~1"=="-v" goto :version
if /i "%~1"=="overnight" (
  shift
  goto :overnight
)
if /i "%~1"=="switch" goto :switch
if /i "%~1"=="quality" goto :quality
if /i "%~1"=="explain" goto :explain
if /i "%~1"=="cleanup" goto :cleanup
if /i "%~1"=="resume" goto :resume
if /i "%~1"=="team" goto :team
if /i "%~1"=="org" goto :org
if /i "%~1"=="report" goto :report
if /i "%~1"=="config" goto :config
if /i "%~1"=="guide" goto :guide
if /i "%~1"=="templates" goto :templates
if /i "%~1"=="machine" goto :machine
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" %*
exit /b %errorlevel%

:version
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -ShowVersion
exit /b %errorlevel%

:overnight
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -MakeOvernight %1 %2 %3 %4 %5 %6
exit /b %errorlevel%

:switch
rem PowerShell passes executor=claude:sonnet@high on unquoted, and cmd splits it into two words at the "=" (also at
rem "," and ";"). So every word before the first -option belongs to the spec: the words go on joined with ";" and
rem ai-relay.ps1 pairs a role with the word after it. A quoted spec typed in cmd is one word and arrives unchanged.
setlocal
shift
set "SPEC="
:switch_word
set "W=%~1"
if not defined W goto :switch_run
if "%W:~0,1%"=="-" goto :switch_run
set "SPEC=%SPEC%;%W%"
shift
goto :switch_word
:switch_run
if not defined SPEC goto :switch_usage
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -Switch "%SPEC:~1%" %1 %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%
:switch_usage
echo Use: relay switch role=agent[:model][@effort][,role=...] [-SwitchScope run]   or   relay switch clear
exit /b 1

:quality
rem No second argument, or one that starts with "-", means no level was given: say how to use it.
setlocal
set "A2=%~2"
if "%A2%"=="" goto :quality_usage
if "%A2:~0,1%"=="-" goto :quality_usage
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -SwitchQuality "%~2" %3 %4 %5 %6
exit /b %errorlevel%
:quality_usage
echo Use: relay quality standard^|high^|max [-SwitchScope run]
exit /b 1

:explain
rem Task ids are the words before the first -option, also after a leading -Tasks. cmd splits T-001,T-002 at the comma,
rem so they are joined with "," again. A first word that starts with "-" is an option (relay explain -Team video).
setlocal
shift
set "IDS="
set "TOPT="
if /i not "%~1"=="-Tasks" goto :explain_word
set "TOPT=-Tasks"
shift
:explain_word
set "W=%~1"
if not defined W goto :explain_run
if "%W:~0,1%"=="-" goto :explain_run
set "IDS=%IDS%,%W%"
shift
goto :explain_word
:explain_run
if not defined IDS goto :explain_options
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -Explain -Tasks "%IDS:~1%" %1 %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%
:explain_options
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -Explain %TOPT% %1 %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%

:cleanup
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -Cleanup %2 %3
exit /b %errorlevel%

:resume
rem T-052: -CarryOn reads .ai\relay\run.json; the options after "resume" are -Folder, -Until, -Yes, -Json.
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -CarryOn %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%

:team
setlocal
set "TCMD=%~2"
if "%TCMD%"=="" goto :team_list
if "%TCMD:~0,1%"=="-" goto :team_list
set "TARG=%~3"
if "%TARG%"=="" goto :team_noname
if "%TARG:~0,1%"=="-" goto :team_noname
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -TeamCmd "%~2" -TeamArg "%~3" %4 %5 %6 %7 %8 %9
exit /b %errorlevel%
:team_noname
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -TeamCmd "%~2" %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%
:team_list
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -TeamCmd list %2 %3 %4 %5 %6 %7 %8 %9
exit /b %errorlevel%

:org
rem Only: show or init, then -Project and -Folder X. Anything else would bind to another parameter of ai-relay.ps1.
setlocal
set "OCMD=%~2"
set "OPROJ="
set "OFOLDER="
if /i not "%OCMD%"=="show" if /i not "%OCMD%"=="init" goto :org_usage
shift
shift
:org_word
if "%~1"=="" goto :org_run
if /i "%~1"=="-Folder" goto :org_folder
if /i not "%~1"=="-Project" goto :org_usage
if /i not "%OCMD%"=="init" goto :org_usage
set "OPROJ=-Project"
shift
goto :org_word
:org_folder
set "OFOLDER=%~2"
if not defined OFOLDER goto :org_usage
rem PowerShell 7 doubles a last "\" when it quotes a folder with a space ("C:\my proj\\"): keep one.
if "%OFOLDER:~-2%"=="\\" set "OFOLDER=%OFOLDER:~0,-1%"
rem A folder that ends with "\" would escape the closing quote below.
if "%OFOLDER:~-1%"=="\" set "OFOLDER=%OFOLDER%."
shift
shift
goto :org_word
:org_run
if not defined OFOLDER goto :org_here
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -OrgCmd %OCMD% %OPROJ% -Folder "%OFOLDER%"
exit /b %errorlevel%
:org_here
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -OrgCmd %OCMD% %OPROJ%
exit /b %errorlevel%
:org_usage
echo Use: relay org show [-Folder X]   or   relay org init [-Project] [-Folder X]
exit /b 1

:report
rem Only a day word or yyyy-MM-dd and -Open. The tool checks the day and prints the usage line when it is wrong.
setlocal
set "RDAY=%~2"
set "ROPT="
if "%RDAY%"=="" set "RDAY=today"
if /i "%RDAY%"=="-Open" (set "ROPT=-Open" & set "RDAY=today")
rem Any other option in the day's place (-Quiet, -Days) is not a day: the usage line, not PowerShell's error.
if "%RDAY:~0,1%"=="-" goto :report_usage
if /i "%~3"=="-Open" set "ROPT=-Open"
if not "%~3"=="" if /i not "%~3"=="-Open" goto :report_usage
if not "%~4"=="" goto :report_usage
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\tools\daily-rollup.ps1" -Date "%RDAY%" %ROPT%
exit /b %errorlevel%
:report_usage
echo Use: relay report [today^|yesterday^|yyyy-MM-dd] [-Open]
exit /b 1

:config
rem keys [FILTER] | get KEY | validate [FILE|all], then -Project, -Folder X, -Json (get only). Anything else would bind
rem to another parameter of ai-relay.ps1, so it gets the usage line.
setlocal
set "CCMD=%~2"
rem set, unset, diff and undo: bin\config-args.ps1 reads the words as typed. Parsed here, cmd would cut a value at "=",
rem "," and ";" (executor=high, a list).
if /i "%CCMD%"=="set" goto :config_write
if /i "%CCMD%"=="unset" goto :config_write
if /i "%CCMD%"=="diff" goto :config_write
if /i "%CCMD%"=="undo" goto :config_write
set "CARG="
set "CPROJ="
set "CJSON="
set "CFOLDER="
if /i not "%CCMD%"=="keys" if /i not "%CCMD%"=="get" if /i not "%CCMD%"=="validate" goto :config_usage
shift
shift
set "W=%~1"
if not defined W goto :config_word
if "%W:~0,1%"=="-" goto :config_word
set "CARG=%~1"
shift
:config_word
if "%~1"=="" goto :config_check
if /i "%~1"=="-Folder" goto :config_folder
if /i "%~1"=="-Project" goto :config_project
if /i not "%~1"=="-Json" goto :config_usage
if /i not "%CCMD%"=="get" goto :config_usage
set "CJSON=-Json"
shift
goto :config_word
:config_project
if /i "%CCMD%"=="keys" goto :config_usage
set "CPROJ=-Project"
shift
goto :config_word
:config_folder
set "CFOLDER=%~2"
if not defined CFOLDER goto :config_usage
rem PowerShell 7 doubles a last "\" when it quotes a folder with a space ("C:\my proj\\"): keep one.
if "%CFOLDER:~-2%"=="\\" set "CFOLDER=%CFOLDER:~0,-1%"
rem A folder that ends with "\" would escape the closing quote below.
if "%CFOLDER:~-1%"=="\" set "CFOLDER=%CFOLDER%."
shift
shift
goto :config_word
:config_check
if /i "%CCMD%"=="get" if not defined CARG goto :config_usage
set "AOPT="
if defined CARG set AOPT=-ConfigArg "%CARG%"
if not defined CFOLDER goto :config_here
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -ConfigCmd %CCMD% %AOPT% %CPROJ% %CJSON% -Folder "%CFOLDER%"
exit /b %errorlevel%
:config_here
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -ConfigCmd %CCMD% %AOPT% %CPROJ% %CJSON%
exit /b %errorlevel%
:config_usage
echo Use: relay config keys [filter]   or   get KEY [-Project] [-Folder X] [-Json]   or   validate [file^|all] [-Project] [-Folder X]
echo      or   set KEY VALUE   or   unset KEY   or   diff [file]   or   undo [file]   (docs\config.md)
exit /b 1

:config_write
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\bin\config-args.ps1" %*
exit /b %errorlevel%

:guide
rem Only -Folder X and -Json. Anything else would bind to another parameter of ai-relay.ps1.
setlocal
set "GJSON="
set "GFOLDER="
shift
:guide_word
if "%~1"=="" goto :guide_run
if /i "%~1"=="-Json" goto :guide_json
if /i not "%~1"=="-Folder" goto :guide_usage
set "GFOLDER=%~2"
if not defined GFOLDER goto :guide_usage
if "%GFOLDER:~0,1%"=="-" goto :guide_usage
rem PowerShell 7 doubles a last "\" when it quotes a folder with a space ("C:\my proj\\"): keep one.
if "%GFOLDER:~-2%"=="\\" set "GFOLDER=%GFOLDER:~0,-1%"
rem A folder that ends with "\" would escape the closing quote below.
if "%GFOLDER:~-1%"=="\" set "GFOLDER=%GFOLDER%."
shift
shift
goto :guide_word
:guide_json
set "GJSON=-Json"
shift
goto :guide_word
:guide_run
if not defined GFOLDER goto :guide_here
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -Guide %GJSON% -Folder "%GFOLDER%"
exit /b %errorlevel%
:guide_here
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\ai-relay.ps1" -Guide %GJSON%
exit /b %errorlevel%
:guide_usage
echo Use: relay guide [-Folder X] [-Json]
exit /b 1

:templates
rem Only: (nothing) | list | install, then -Yes for install. Anything else would bind to another parameter of ai-relay.ps1.
setlocal
set "TCMD=%~2"
set "TYES="
if not defined TCMD set "TCMD=list"
if "%TCMD:~0,1%"=="-" goto :templates_usage
if /i not "%TCMD%"=="list" if /i not "%TCMD%"=="install" goto :templates_usage
if not "%~3"=="" (
  if /i not "%~3"=="-Yes" goto :templates_usage
  if /i not "%TCMD%"=="install" goto :templates_usage
  set "TYES=-Yes"
)
if not "%~4"=="" goto :templates_usage
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\relay-templates.ps1" -Cmd %TCMD% %TYES%
exit /b %errorlevel%
:templates_usage
echo Use: relay templates [list]   or   relay templates install [-Yes]
exit /b 1

:machine
rem list | check [NAME], then -Folder X and -Json: bin\machine-args.ps1 reads the words as typed (cmd cuts at "=" and ",").
powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\.agents\protocol\bin\machine-args.ps1" %*
exit /b %errorlevel%
